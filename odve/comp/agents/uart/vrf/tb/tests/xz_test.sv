// X/Z on the lines (ModelSim/Questa only: Verilator is 2-state and cannot
// carry an X, so there the test only reports that it skipped the injection,
// and passes). Between characters, with flow control off (the peer ignores
// cts_n), rts_n is X for one clock three times and the idle txd is X for one
// clock twice; the monitor must flag each with UART_XZ - counted through a
// report catcher, expected = injected - and the peer must neither receive
// nor send anything because of it. Traffic before and after is checked as
// usual.
class uart_xz_catcher extends uvm_report_catcher;
    int unsigned n = 0;
    function new(string name = "uart_xz_catcher");
        super.new(name);
    endfunction
    virtual function action_e catch();
        if (get_severity() == UVM_ERROR && get_id() == "UART_XZ") begin
            n++;
            set_severity(UVM_INFO);
            set_message({"expected: ", get_message()});
        end
        return THROW;
    endfunction
endclass

class xz_test extends base_test;
    `uvm_component_utils(xz_test)

    uart_xz_catcher ctch;
    int unsigned    n_inj = 0;

    function new(string name = "xz_test", uvm_component parent = null);
        super.new(name, parent);
    endfunction : new

    virtual function void build_phase(uvm_phase phase);
        super.build_phase(phase);
        ctch = new("ctch");
        uvm_report_cb::add(null, ctch);
    endfunction

    virtual task run_phase(uvm_phase phase);
        virtual odve_uart_if vif = env_o.cfg.vif;
        int unsigned bc = env_o.cfg.bit_clks;
        super.run_phase(phase);
        phase.raise_objection(this);
        set_format(8, ODVE_UART_PAR_EVEN, ODVE_UART_STOP1);
        send(8);
        wait_drain();
`ifdef VERILATOR
        `uvm_info(get_name(), "SKIPPED: X injection needs a 4-state simulator (Verilator is 2-state); UART_XZ cannot fire here", UVM_LOW)
`else
        for (int i = 0; i < 3; i++) begin
            @(posedge vif.clk);
            vif.rts_n <= 1'bx;
            @(posedge vif.clk);
            vif.rts_n <= 1'b0;
            n_inj++;
            repeat (bc) @(posedge vif.clk);
        end
        for (int i = 0; i < 2; i++) begin
            @(posedge vif.clk);
            vif.txd <= 1'bx;
            @(posedge vif.clk);
            vif.txd <= 1'b1;
            n_inj++;
            repeat (2 * bc) @(posedge vif.clk);
        end
`endif
        send(8);
        wait_drain();
        phase.drop_objection(this);
    endtask : run_phase

    virtual function void check_phase(uvm_phase phase);
        super.check_phase(phase);
        if (ctch.n != n_inj)
            `uvm_error(get_name(), $sformatf("monitor flagged %0d X/Z episodes, %0d injected", ctch.n, n_inj))
        else
            `uvm_info(get_name(), $sformatf("X/Z injected %0d, detected %0d (UART_XZ)", n_inj, ctch.n), UVM_LOW)
        if (env_o.scb_o.n_tx != 16 || env_o.agt.mon.n_glitch[0] != 0)
            `uvm_error(get_name(), $sformatf("%0d characters / %0d false starts seen on txd, 16 / 0 expected", env_o.scb_o.n_tx, env_o.agt.mon.n_glitch[0]))
    endfunction
endclass : xz_test
