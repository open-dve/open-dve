// Reference model of the TAP chain: one odve_jtag_tap_model per TAP, tap[0]
// nearest TDI. For every scan the monitor reports, the chain is rebuilt from
// what each TAP captures (Capture-IR 0001, or the data register its
// instruction selects), shifted bit by bit exactly as long as the scan was
// (TDI into tap[0]'s MSB, each TAP's LSB into the next one, the last TAP's
// LSB on TDO), every bit out compared with TDO, and what is left in each
// TAP's register applied at Update. A reset selects IDCODE everywhere; one
// through TRST_n also clears USERDATA and the boundary latch.
//
// TAP state, every TCK (tap_check): an independent copy of the TAP
// controller, the 16 x 2 table ieee_next[][] transcribed from the IEEE
// 1149.1 state diagram (Figure 6-1) - not odve_jtag_next() - advanced by the
// TMS level at every rising TCK (TLR on TRST_n). At the following falling
// edge the RTL TAP (vif.dbg_state, tap[0], which follows the bus TMS in
// every +jtag_slave mode), the monitor's, the master driver's and the slave
// agent's state must all equal it (SCB_TAP). Every (state, TMS) arc taken
// is recorded in arc_seen; arcs_seen() counts them (tap_arc_test needs 32).
`uvm_analysis_imp_decl(_jtag)

class scb extends uvm_component;
    `uvm_component_utils(scb)

    uvm_analysis_imp_jtag #(odve_jtag_item, scb) jtag_imp;

    odve_jtag_tap_model taps [$];
    int unsigned n_ir = 0, n_dr = 0, n_rst = 0, n_bits = 0, n_mismatch = 0;
    bit          ignore_ir_tdo = 0;     // set by a test injecting a Capture-IR fault

    // per-TCK TAP state check (set by env)
    virtual odve_jtag_if   vif;
    odve_jtag_mon          mon;
    odve_jtag_mst_drv_base mdrv;
    odve_jtag_slv_drv      sdrv;
    bit [3:0]              ieee_next [16][2];
    bit                    arc_seen  [16][2];
    int unsigned           n_tck = 0, n_tap_err = 0;

    function new(string name = "scb", uvm_component parent = null);
        super.new(name, parent);
    endfunction

    virtual function void build_phase(uvm_phase phase);
        super.build_phase(phase);
        jtag_imp = new("jtag_imp", this);
        // IEEE 1149.1 Figure 6-1, {next on TMS=0, next on TMS=1}; state
        // numbers as odve_jtag_state_e / the RTL (0 TLR, 1 RTI, 2 Select-DR,
        // 3 Capture-DR, 4 Shift-DR, 5 Exit1-DR, 6 Pause-DR, 7 Exit2-DR,
        // 8 Update-DR, 9 Select-IR ... 15 Update-IR)
        ieee_next[ 0] = '{ 1,  0};   // Test-Logic-Reset: Run-Test/Idle | Test-Logic-Reset
        ieee_next[ 1] = '{ 1,  2};   // Run-Test/Idle:    Run-Test/Idle | Select-DR-Scan
        ieee_next[ 2] = '{ 3,  9};   // Select-DR-Scan:   Capture-DR | Select-IR-Scan
        ieee_next[ 3] = '{ 4,  5};   // Capture-DR:       Shift-DR | Exit1-DR
        ieee_next[ 4] = '{ 4,  5};   // Shift-DR:         Shift-DR | Exit1-DR
        ieee_next[ 5] = '{ 6,  8};   // Exit1-DR:         Pause-DR | Update-DR
        ieee_next[ 6] = '{ 6,  7};   // Pause-DR:         Pause-DR | Exit2-DR
        ieee_next[ 7] = '{ 4,  8};   // Exit2-DR:         Shift-DR | Update-DR
        ieee_next[ 8] = '{ 1,  2};   // Update-DR:        Run-Test/Idle | Select-DR-Scan
        ieee_next[ 9] = '{10,  0};   // Select-IR-Scan:   Capture-IR | Test-Logic-Reset
        ieee_next[10] = '{11, 12};   // Capture-IR:       Shift-IR | Exit1-IR
        ieee_next[11] = '{11, 12};   // Shift-IR:         Shift-IR | Exit1-IR
        ieee_next[12] = '{13, 15};   // Exit1-IR:         Pause-IR | Update-IR
        ieee_next[13] = '{13, 14};   // Pause-IR:         Pause-IR | Exit2-IR
        ieee_next[14] = '{11, 15};   // Exit2-IR:         Shift-IR | Update-IR
        ieee_next[15] = '{ 1,  2};   // Update-IR:        Run-Test/Idle | Select-DR-Scan
        foreach (arc_seen[i, j]) arc_seen[i][j] = 0;
    endfunction

    function int unsigned arcs_seen();
        int unsigned n = 0;
        foreach (arc_seen[i, j]) n += arc_seen[i][j];
        return n;
    endfunction

    function void tap_cmp(string who, int unsigned got, bit [3:0] exp);
        if (got != exp) begin
            n_tap_err++;
            `uvm_error("SCB_TAP", $sformatf("TCK %0d: %s TAP state %s (%0d), IEEE table says %s (%0d)", n_tck, who,
                                            odve_jtag_state_e'(got), got, odve_jtag_state_e'(exp), exp))
        end
    endfunction

    virtual task run_phase(uvm_phase phase);
        bit [3:0] exp = 0;      // power-on reset: Test-Logic-Reset
        bit       tms;
        if (vif == null) return;
        wait (vif.rst_n === 1'b1);
        forever begin
            @(posedge vif.tck or negedge vif.trst_n);
            if (vif.trst_n !== 1'b1) begin
                exp = 0;
                wait (vif.trst_n === 1'b1);
                continue;
            end
            tms = vif.tms;
            arc_seen[exp][tms] = 1;
            exp = ieee_next[exp][tms];
            n_tck++;
            // the edge has settled everywhere by the falling edge
            @(negedge vif.tck or negedge vif.trst_n);
            if (vif.trst_n !== 1'b1) begin
                exp = 0;
                wait (vif.trst_n === 1'b1);
                continue;
            end
            tap_cmp("RTL (dbg_state)", vif.dbg_state, exp);
            if (mon  != null) tap_cmp("monitor", mon.state, exp);
            if (mdrv != null) tap_cmp("master driver", mdrv.state, exp);
            if (sdrv != null) tap_cmp("slave agent", sdrv.state, exp);
        end
    endtask

    function void write_jtag(odve_jtag_item tr);
        odve_jtag_vec_t reg_v [$];
        int unsigned    reg_len [$];
        odve_jtag_vec_t exp_tdo = '0;
        bit             in_bit, out_bit;
        int unsigned    n = taps.size();
        if (tr.kind == JTAG_RESET) begin
            n_rst++;
            foreach (taps[k]) taps[k].reset(tr.via_trst);
            return;
        end
        // Capture
        for (int unsigned k = 0; k < n; k++) begin
            odve_jtag_vec_t v = '0;
            int unsigned    l;
            if (tr.kind == JTAG_IR) begin
                l = 4;
                v[3:0] = taps[k].capture_ir();
            end else taps[k].capture_dr(taps[k].ir, l, v);
            reg_v.push_back(v);
            reg_len.push_back(l);
        end
        // Shift
        for (int unsigned i = 0; i < tr.len; i++) begin
            in_bit = tr.tdi[i];
            for (int unsigned k = 0; k < n; k++) begin
                out_bit = reg_v[k][0];
                reg_v[k] = reg_v[k] >> 1;
                reg_v[k][reg_len[k] - 1] = in_bit;
                in_bit = out_bit;
            end
            exp_tdo[i] = in_bit;
        end
        // Compare
        if (!(tr.kind == JTAG_IR && ignore_ir_tdo)) begin
            for (int unsigned i = 0; i < tr.len; i++) begin
                if (tr.tdo[i] !== exp_tdo[i]) begin
                    n_mismatch++;
                    `uvm_error("SCB_TDO", $sformatf("%s: TDO bit %0d is %b, expected %b (expected TDO 0x%0h)",
                                                    tr.convert2string(), i, tr.tdo[i], exp_tdo[i], exp_tdo))
                    break;
                end
            end
        end
        n_bits += tr.len;
        // Update
        for (int unsigned k = 0; k < n; k++) begin
            if (tr.kind == JTAG_IR) taps[k].update_ir(reg_v[k]);
            else                    taps[k].update_dr(taps[k].ir, reg_v[k]);
        end
        if (tr.kind == JTAG_IR) n_ir++; else n_dr++;
    endfunction

    // instruction / user register of TAP k as the model has them (for tests)
    function bit [3:0]  ir_of(int unsigned k);   return taps[k].ir;   endfunction
    function bit [31:0] user_of(int unsigned k); return taps[k].user; endfunction

    virtual function void report_phase(uvm_phase phase);
        `uvm_info(get_name(), $sformatf("%0d TAP(s): %0d IR scans, %0d DR scans, %0d resets, %0d TDO bits checked, %0d mismatches; %0d TCKs state-checked, %0d of 32 TAP arcs taken, %0d state mismatches",
                                        taps.size(), n_ir, n_dr, n_rst, n_bits, n_mismatch, n_tck, arcs_seen(), n_tap_err), UVM_LOW)
        if (n_ir + n_dr == 0)
            `uvm_error(get_name(), "no JTAG scans observed")
    endfunction
endclass : scb
