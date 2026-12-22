// 4-state check of the monitor (I2C_XZ): during transfers, while SCL is
// low (so no START/STOP can be faked), the spare driver pair of
// odve_i2c_if puts an unknown on SDA for one clock - once an X on x_sda_o
// with the enable on, once a Z on the enable x_sda_oe - and the monitor
// must flag each exactly once (demoted to info here and counted: injected
// = detected); the transfers themselves complete and are checked by the
// scoreboard. ModelSim only: Verilator is 2-state (an X would be a real 0
// on the bus), so there the injection is skipped and reported. REQ-I2C-021.
class i2c_xz_test extends base_test;
    `uvm_component_utils(i2c_xz_test)

    int unsigned n_inj = 0;

    function new(string name = "i2c_xz_test", uvm_component parent = null);
        super.new(name, parent);
    endfunction : new

    virtual function void end_of_elaboration_phase(uvm_phase phase);
        super.end_of_elaboration_phase(phase);
        env_o.agt.mon.set_report_severity_id_override(UVM_ERROR, "I2C_XZ", UVM_INFO);
    endfunction

    // One clock of an unknown on SDA, after the nrise-th SCL rise of the
    // next transfer, early in an SCL low phase (2nd low sample) while SDA is
    // released - SCL stays low for the sample, so no START/STOP can appear.
    // A pull by somebody else masks the unknown on the wired-AND line, so the
    // test looks at the line itself in the sample the monitor takes and
    // counts only an injection that really put X there (else it tries again
    // in a later low phase of the same transfer).
    task poke(int unsigned nrise, bit use_z);
        virtual odve_i2c_if vif = env_o.cfg.vif;
        int unsigned n = 0, lowc = 0;
        bit p;
        do @(posedge vif.clk); while (!(vif.scl === 1'b1 && vif.sda === 1'b0));
        p = 1;
        while (n < nrise) begin
            @(posedge vif.clk);
            if (vif.scl === 1'b1 && !p) n++;
            p = (vif.scl === 1'b1);
        end
`ifndef VERILATOR
        repeat (2000) begin
            bit hit;
            @(posedge vif.clk);
            if (vif.scl === 1'b1) begin lowc = 0; continue; end
            lowc++;
            if (lowc != 2 || vif.sda !== 1'b1) continue;
            if (use_z) begin vif.x_sda_o <= 1'b0; vif.x_sda_oe <= 1'bz; end
            else       begin vif.x_sda_o <= 1'bx; vif.x_sda_oe <= 1'b1; end
            @(posedge vif.clk);
            hit = $isunknown(vif.sda) && vif.scl === 1'b0;
            vif.x_sda_oe <= 1'b0;
            vif.x_sda_o  <= 1'b1;
            if (hit) begin
                n_inj++;
                `uvm_info(get_name(), $sformatf("X/Z on SDA for one sample (%s)", use_z ? "Z on the enable" : "X on the output"), UVM_LOW)
                break;
            end
            lowc = 100;      // masked: the next low phase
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
        rand_bytes(d, 16);
        foreach (d[i]) d[i][6] = 1'b1;       // plenty of 1 bits: SDA released by the controller
        d[15] = 8'h40;                       // CTRL: no clock stretching
        fork
            wr_regs(0, d);
            poke(12, 0);            // inside the data bytes
        join
        rd_regs(0, 8);
        fork
            rd_regs(0, 8);
            poke(9 + 9 + 1 + 9 + 1, 1);   // inside the bytes read
        join
        rand_bytes(d, 4);
        wr_regs(4, d);
        rd_regs(0, 16);
        phase.drop_objection(this);
    endtask : run_phase

    virtual function void check_phase(uvm_phase phase);
        super.check_phase(phase);
`ifndef VERILATOR
        if (n_inj != 2) `uvm_error(get_name(), $sformatf("%0d unknowns injected, expected 2", n_inj))
`endif
        if (env_o.agt.mon.n_xz_err != n_inj)
            `uvm_error(get_name(), $sformatf("%0d unknowns injected, monitor flagged %0d", n_inj, env_o.agt.mon.n_xz_err))
    endfunction
endclass : i2c_xz_test
