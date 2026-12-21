// Bus park / SDATA ownership injection (REQ-SPMI-006, 007, 008, 034): the
// master driver breaks its own bus park cycle (MISSING: not driven, only the
// bus keeper holds the line; EARLY: released before the falling edge; LATE:
// released one SCLK half period after it) on writes, PM commands and reads,
// or parks the slave's cycle of a read no slave answers (WRONG_OWNER). The
// monitor runs with cfg.chk_park cleared and counts each class; every count
// must equal the number injected - no more (no false positive on the clean
// sequences in between), no less. Then clean traffic with the checks on.
class park_err_test extends base_test;
    `uvm_component_utils(park_err_test)

    int unsigned exp[5];

    function new(string name = "park_err_test", uvm_component parent = null);
        super.new(name, parent);
    endfunction : new

    function void inj(odve_spmi_item it, odve_spmi_park_e k);
        it.inj_park = k;
        exp[int'(k)]++;
    endfunction

    function int unsigned nb(odve_spmi_kind_e k, int unsigned n);
        return (k == ODVE_SPMI_REG_RD) ? 1 : n;
    endfunction

    virtual task run_phase(uvm_phase phase);
        odve_spmi_base_seq w = rand_seq("w", 16, 11'b00000101011);   // writes: data to read back
        odve_spmi_base_seq c = rand_seq("c", 30, 11'h07F);           // clean traffic afterwards
        odve_spmi_dir_seq  d = dir_seq("d");
        odve_spmi_kind_e   rk[3] = '{ODVE_SPMI_REG_RD, ODVE_SPMI_EXT_RD, ODVE_SPMI_EXTL_RD};
        bit [3:0]          u[2];
        int unsigned       base[5];
        bit [7:0]          b[];
        odve_spmi_mon      mon = env_o.agt.mon;
        bit                bad = 0;
        super.run_phase(phase);
        phase.raise_objection(this);
        u = '{env_o.cc_o.sid_prim, env_o.cc_o.sid_sec};
        foreach (exp[k]) exp[k] = 0;
        run_seq(w);
        env_o.cfg.chk_park = 0;
        foreach (base[k]) base[k] = mon.n_park[k];
        for (int i = 0; i < 4; i++) begin
            bit [3:0]        s  = u[i % 2];
            odve_spmi_kind_e k0 = rk[i % 3], k1 = rk[(i + 1) % 3], k2 = rk[(i + 2) % 3];
            inj(d.add(k0, s, 16'(i), nb(k0, 1 + i)), ODVE_SPMI_PARK_MISSING);
            bytes(1, b);
            inj(d.addw(ODVE_SPMI_REG_WR, s, 16'(24 + i), b), ODVE_SPMI_PARK_MISSING);
            inj(d.addw(ODVE_SPMI_REG_WR, s, 16'(4 + i), b), ODVE_SPMI_PARK_EARLY);
            inj(d.add(k1, s, 16'(8 + i), nb(k1, 2)), ODVE_SPMI_PARK_EARLY);
            void'(d.add(ODVE_SPMI_REG_RD, s, 16'(i), 1));                        // clean
            bytes(2, b);
            inj(d.addw(ODVE_SPMI_EXT_WR, s, 16'(12 + i), b), ODVE_SPMI_PARK_LATE);
            inj(d.add(k2, s, 16'(16 + i), nb(k2, 3)), ODVE_SPMI_PARK_LATE);
            inj(d.add(ODVE_SPMI_WAKEUP, s, 16'h0, 0), ODVE_SPMI_PARK_LATE);       // PM command
            inj(d.add(k0, 4'h3, 16'(i), nb(k0, 2)), ODVE_SPMI_PARK_WRONG_OWNER);  // no slave answers SID 3
            bytes(1, b);
            void'(d.addw(ODVE_SPMI_REG_WR, s, 16'(20 + i), b));                  // clean
        end
        run_seq(d);
        for (int k = 1; k < 5; k++) begin
            int unsigned     det = mon.n_park[k] - base[k];
            odve_spmi_park_e pk  = odve_spmi_park_e'(k);
            `uvm_info(get_name(), $sformatf("%-26s injected %0d, detected %0d", pk.name(), exp[k], det), UVM_LOW)
            if (det != exp[k] || exp[k] == 0) bad = 1;
        end
        if (bad) `uvm_error(get_name(), "bus park violations detected differ from the injected ones (see above)")
        env_o.cfg.chk_park = 1;
        run_seq(c);
        phase.drop_objection(this);
    endtask : run_phase
endclass : park_err_test
