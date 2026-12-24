// The monitor's X/Z checks (JTAG_X): the host drives TDI unknown for one
// bit of each of n_inj BYPASS DR scans (cfg.err_x_tdi_at, scan bit 5). The
// monitor must flag the TDI bit, and - with the RTL target, whose bypass
// register shifts the X on - the TDO bit n_taps TCKs later: 2 * n_inj
// JTAG_X with +jtag_slave=dut|chain, n_inj with the slave agent (it samples
// TDI into a 2-state bit, so no X comes back). Expected errors are demoted
// by the catcher; the test compares expected, reported and demoted counts.
// TDI is 0 in every scan, so the 2-state value the monitor keeps (0) is the
// right one and the scoreboard stays clean.
// On Verilator (2-state) the X becomes 0 and nothing can be detected; the
// test then reports a skip and only runs the clean traffic.
class x_test extends base_test;
    `uvm_component_utils(x_test)

    int unsigned n_inj    = 3;
    int unsigned expected = 0;

    function new(string name = "x_test", uvm_component parent = null);
        super.new(name, parent);
    endfunction : new

    virtual function void end_of_elaboration_phase(uvm_phase phase);
        super.end_of_elaboration_phase(phase);
        expect_errors("JTAG_X");
    endfunction

    virtual task run_phase(uvm_phase phase);
        odve_jtag_vec_t tdo;
        super.run_phase(phase);
        phase.raise_objection(this);
        ir_all(ODVE_JTAG_BYPASS);
`ifdef VERILATOR
        `uvm_info("TEST", "x_test: Verilator is 2-state, an X on TDI cannot be driven - injection skipped", UVM_LOW)
`else
        env_o.cfg.err_x_tdi_at = 5;
        repeat (n_inj) dr('0, 16, tdo);
        env_o.cfg.err_x_tdi_at = 0;
        expected = n_inj * (env_o.cc_o.slave_is_agent() ? 1 : 2);
`endif
        repeat (2) begin
            dr('0, 16, tdo);
            expect_ok(tdo == '0, $sformatf("clean BYPASS scan after the injections: tdo 0x%0h", tdo));
        end
        phase.drop_objection(this);
    endtask : run_phase

    virtual function void report_phase(uvm_phase phase);
        int unsigned n = env_o.agt.mon.n_err_x;
        int unsigned c = (catcher == null) ? 0 : catcher.n_caught;
        super.report_phase(phase);
        if (n != expected || c != expected)
            `uvm_error(get_name(), $sformatf("JTAG_X: expected %0d, monitor reported %0d, catcher demoted %0d", expected, n, c))
        else
            `uvm_info(get_name(), $sformatf("JTAG_X: expected %0d, detected %0d", expected, n), UVM_LOW)
    endfunction
endclass : x_test
