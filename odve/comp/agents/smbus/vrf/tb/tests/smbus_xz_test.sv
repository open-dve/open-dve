// 4-state checks of the monitors: during messages an unknown is put for
// one clock on SMBDAT (spare driver pair of odve_i2c_if; the i2c monitor
// must flag it, I2C_XZ) and twice on SMBALERT# (spare pair of
// odve_smbus_if: X on the output, Z on the enable; the smbus monitor must
// flag each, SMB_XZ). Both ids are demoted to info here and counted:
// injected = detected. An unknown masked on the wired-AND line by another
// driver's pull is not counted (the test looks at the line in the same
// sample as the monitor) and is tried again. The messages complete and are
// checked by the scoreboard. ModelSim only: on Verilator (2-state) the
// injection is skipped and reported. REQ-SMB-023.
class smbus_xz_test extends base_test;
    `uvm_component_utils(smbus_xz_test)

    int unsigned n_sda = 0, n_alert = 0;

    function new(string name = "smbus_xz_test", uvm_component parent = null);
        super.new(name, parent);
    endfunction : new

    virtual function void end_of_elaboration_phase(uvm_phase phase);
        super.end_of_elaboration_phase(phase);
        env_o.agt.i2c.mon.set_report_severity_id_override(UVM_ERROR, "I2C_XZ", UVM_INFO);
        env_o.agt.mon.set_report_severity_id_override(UVM_ERROR, "SMB_XZ", UVM_INFO);
    endfunction

    // one clock of X on SMBDAT early in an SCL low phase (see i2c_xz_test)
    task poke_sda(int unsigned nrise);
        virtual odve_i2c_if b = env_o.cfg.i2c_vif;
        int unsigned n = 0, lowc = 0;
        bit p;
        do @(posedge b.clk); while (!(b.scl === 1'b1 && b.sda === 1'b0));
        p = 1;
        while (n < nrise) begin
            @(posedge b.clk);
            if (b.scl === 1'b1 && !p) n++;
            p = (b.scl === 1'b1);
        end
`ifndef VERILATOR
        repeat (2000) begin
            bit hit;
            @(posedge b.clk);
            if (b.scl === 1'b1) begin lowc = 0; continue; end
            lowc++;
            if (lowc != 2 || b.sda !== 1'b1) continue;
            b.x_sda_o <= 1'bx; b.x_sda_oe <= 1'b1;
            @(posedge b.clk);
            hit = $isunknown(b.sda) && b.scl === 1'b0;
            b.x_sda_oe <= 1'b0; b.x_sda_o <= 1'b1;
            if (hit) begin n_sda++; break; end
            lowc = 100;
        end
`endif
    endtask

    // one clock of an unknown on SMBALERT# (released at that time)
    task poke_alert(bit use_z);
        virtual odve_smbus_if v = env_o.cfg.vif;
`ifndef VERILATOR
        repeat (2000) begin
            bit hit;
            @(posedge v.clk);
            if (v.alert_n !== 1'b1) continue;
            if (use_z) begin v.x_alert_o <= 1'b0; v.x_alert_oe <= 1'bz; end
            else       begin v.x_alert_o <= 1'bx; v.x_alert_oe <= 1'b1; end
            @(posedge v.clk);
            hit = $isunknown(v.alert_n);
            v.x_alert_oe <= 1'b0; v.x_alert_o <= 1'b1;
            if (hit) begin n_alert++; break; end
        end
`endif
    endtask

    virtual task run_phase(uvm_phase phase);
        bit [7:0] d[$];
        super.run_phase(phase);
        phase.raise_objection(this);
`ifdef VERILATOR
        `uvm_info(get_name(), "SKIP: Verilator is 2-state, no X/Z can be injected - ordinary traffic only", UVM_LOW)
`endif
        rand_bytes(d, 8);
        foreach (d[i]) d[i][6] = 1'b1;
        fork
            msg(SMB_BLOCK_WRITE, 8'h30, d, 1);
            poke_sda(9 + 9 + 9 + 2);
        join
        fork
            msg(SMB_BLOCK_READ, 8'h30, none, 1);
            begin repeat (40) @(posedge env_o.cfg.vif.clk); poke_alert(0); end
        join
        fork
            msg(SMB_READ_WORD, 8'h12, none, 1);
            begin repeat (60) @(posedge env_o.cfg.vif.clk); poke_alert(1); end
        join
        rand_bytes(d, 2);
        msg(SMB_WRITE_WORD, 8'h12, d, 1);
        msg(SMB_READ_WORD, 8'h12, none, 1);
        phase.drop_objection(this);
    endtask : run_phase

    virtual function void check_phase(uvm_phase phase);
        super.check_phase(phase);
`ifndef VERILATOR
        if (n_sda != 1 || n_alert != 2) `uvm_error(get_name(), $sformatf("injected %0d SMBDAT / %0d SMBALERT# unknowns, expected 1 / 2", n_sda, n_alert))
`endif
        if (env_o.agt.i2c.mon.n_xz_err != n_sda)
            `uvm_error(get_name(), $sformatf("%0d unknowns on SMBDAT, i2c monitor flagged %0d", n_sda, env_o.agt.i2c.mon.n_xz_err))
        if (env_o.agt.mon.n_xz_err != n_alert)
            `uvm_error(get_name(), $sformatf("%0d unknowns on SMBALERT#, smbus monitor flagged %0d", n_alert, env_o.agt.mon.n_xz_err))
    endfunction
endclass : smbus_xz_test
