// X/Z on the bus (ModelSim/Questa only: Verilator is 2-state and cannot
// carry an X, so there the test only reports that it skipped the
// injection, and passes). Three write frames to an address no PHY has; in
// each the STA's MDIO value is overwritten with X for one MDC period in
// the data field (from one clock after the falling edge to the next
// falling edge), so exactly one MDC rising edge samples X. The monitor must
// flag each with MDIO_XZ - counted through a report catcher, expected =
// injected - and nothing else may complain (no PHY acts on the frame).
// Normal traffic before and after shows the bus is unaffected.
class xz_test extends base_test;
    `uvm_component_utils(xz_test)

    err_catcher  ctch;
    int unsigned n_inj = 0;

    function new(string name = "xz_test", uvm_component parent = null);
        super.new(name, parent);
    endfunction : new

    virtual function void build_phase(uvm_phase phase);
        super.build_phase(phase);
        ctch = new("ctch");
        ctch.ids.push_back("MDIO_XZ");
        uvm_report_cb::add(null, ctch);
    endfunction

    task traffic(bit [4:0] a);
        odve_mdio_base_seq s = odve_mdio_base_seq::type_id::create("s");
        odve_mdio_item     rd;
        bit [15:0]         v = u16();
        s.c22_wr(a, 5'd9, v);
        rd = s.push(ODVE_MDIO_C22_RD, a, 5'd9);
        run_seq(s);
        expect_rd(rd, 1, v);
    endtask

    virtual task run_phase(uvm_phase phase);
        virtual odve_mdio_if vif = env_o.cfg.vif;
        bit [4:0] a    = env_o.cc_o.addrs[0];
        bit [4:0] miss = env_o.cc_o.miss_addr(0);
        super.run_phase(phase);
        phase.raise_objection(this);
        traffic(a);
`ifdef VERILATOR
        `uvm_info(get_name(), "SKIPPED: X injection needs a 4-state simulator (Verilator is 2-state); MDIO_XZ cannot fire here", UVM_LOW)
`else
        for (int i = 0; i < 3; i++) begin
            odve_mdio_base_seq s = odve_mdio_base_seq::type_id::create("sx");
            int unsigned start = env_o.agt.drv.n_started;
            s.c22_wr(miss, 5'd9, 16'h5A5A);
            fork
                run_seq(s);
                begin
                    wait (env_o.agt.drv.n_started == start + 1);
                    repeat (50 + 3 * i) @(posedge vif.mdc);     // data bits 2, 5, 8
                    @(negedge vif.mdc);
                    @(posedge vif.clk);
                    vif.sta_o <= 1'bx;                           // until the driver's next falling edge
                    n_inj++;
                end
            join
        end
`endif
        traffic(a);
        phase.drop_objection(this);
    endtask : run_phase

    virtual function void check_phase(uvm_phase phase);
        super.check_phase(phase);
        if (ctch.count("MDIO_XZ") != n_inj)
            `uvm_error(get_name(), $sformatf("monitor flagged %0d X/Z samples, %0d injected", ctch.count("MDIO_XZ"), n_inj))
        else
            `uvm_info(get_name(), $sformatf("X/Z injected %0d, detected %0d (MDIO_XZ)", n_inj, ctch.count("MDIO_XZ")), UVM_LOW)
    endfunction
endclass : xz_test
