// X/Z check of the monitor (REQ-SPMI-084): with cfg.chk_x cleared (count
// only), the test puts an X on SDATA (the master's driver enabled with an X)
// and on SCLK for one TB clock each, while the bus is idle between
// sequences, so the protocol is not disturbed. The monitor must count
// exactly as many X samples as were injected; then clean traffic with the
// check on. 4-state simulators only: Verilator is 2-state (an X becomes 0
// or 1), so there the injection is still done but the count is not checked
// - the test reports the skip and passes on the clean traffic alone.
class x_test extends base_test;
    `uvm_component_utils(x_test)

    function new(string name = "x_test", uvm_component parent = null);
        super.new(name, parent);
    endfunction : new

    virtual task run_phase(uvm_phase phase);
        odve_spmi_base_seq   w   = rand_seq("w", 10, 11'h07F);
        odve_spmi_base_seq   c   = rand_seq("c", 20, 11'h7FF);
        virtual odve_spmi_if vif = env_o.cfg.vif;
        odve_spmi_mon        mon = env_o.agt.mon;
        int unsigned         base, exp = 0, det;
        super.run_phase(phase);
        phase.raise_objection(this);
        run_seq(w);
        env_o.cfg.chk_x = 0;
        base = mon.n_x;
        for (int i = 0; i < 4; i++) begin
            @(posedge vif.clk);
            vif.m_sdata_oe <= 1'b1;
            vif.m_sdata_o  <= 1'bx;
            @(posedge vif.clk);
            vif.m_sdata_oe <= 1'b0;
            vif.m_sdata_o  <= 1'b0;
            exp++;
            repeat (3) @(posedge vif.clk);
            vif.sclk <= 1'bx;
            @(posedge vif.clk);
            vif.sclk <= 1'b0;
            exp++;
            repeat (3) @(posedge vif.clk);
        end
        repeat (2) @(posedge vif.clk);
        det = mon.n_x - base;
`ifdef VERILATOR
        `uvm_info(get_name(), $sformatf("SKIP: Verilator is 2-state, no X reaches the monitor (injected %0d, detected %0d)", exp, det), UVM_LOW)
`else
        `uvm_info(get_name(), $sformatf("X/Z samples injected %0d, detected %0d", exp, det), UVM_LOW)
        if (det != exp) `uvm_error(get_name(), $sformatf("the monitor detected %0d X/Z samples, %0d injected", det, exp))
`endif
        env_o.cfg.chk_x = 1;
        run_seq(c);
        phase.drop_objection(this);
    endtask : run_phase
endclass : x_test
