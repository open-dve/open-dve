// X/Z checks of the monitor (QSPI_XZ, REQ-QSPI-036). On a 4-state simulator
// the test makes the master's io0 X for one address clock of two 03h reads
// (the master restores the line at its next falling edge); the monitor must
// report it once per frame, so expected = detected = 2. QSPI_XZ marks the
// frame (proto_err), so the scoreboard does not compare its read data (the
// RTL flash reads from an X address). Verilator is 2-state - an X cannot
// exist on the bus - so there the test only runs the same reads and says it
// skipped the injection.
class xz_test extends base_test;
    `uvm_component_utils(xz_test)
    expect_catcher ec;
    int unsigned   n_inj = 0;

    function new(string name = "xz_test", uvm_component parent = null);
        super.new(name, parent);
    endfunction : new

    virtual function void build_phase(uvm_phase phase);
        super.build_phase(phase);
        ec = new("ec");
        ec.expect_id("QSPI_XZ");
        uvm_report_cb::add(null, ec);
    endfunction

    virtual task run_phase(uvm_phase phase);
        odve_qspi_base_seq s = fs("xz");
        virtual odve_qspi_if vif = env_o.cfg.vif;
        bit [7:0] d[$], w[$];
        super.run_phase(phase);
        phase.raise_objection(this);
        rnd(32, w); s.page_program(QSPI_PP, 24'h000000, w);
        for (int k = 0; k < 2; k++) begin
            fork
                s.read(QSPI_READ, 24'h000000 + 8 * k, 8, d);
                begin
                    wait (vif.cs_n === 1'b0);
                    repeat (8 + 5 + 7 * k) @(posedge vif.sclk);       // into the address
                    @(negedge vif.sclk);
                    @(posedge vif.clk);
`ifndef VERILATOR
                    vif.m_io[0] <= 1'bx;
                    n_inj++;
`endif
                end
            join
            s.read(QSPI_READ, 24'h000000, 32, d);                     // clean again: no report
        end
        phase.drop_objection(this);
    endtask : run_phase

    virtual function void check_phase(uvm_phase phase);
        super.check_phase(phase);
`ifdef VERILATOR
        `uvm_info(get_name(), "Verilator is 2-state: X injection skipped (QSPI_XZ is a 4-state check)", UVM_LOW)
        if (ec.seen["QSPI_XZ"] != 0) `uvm_error(get_name(), $sformatf("QSPI_XZ reported %0d time(s) on a 2-state simulator", ec.seen["QSPI_XZ"]))
`else
        if (ec.seen["QSPI_XZ"] != n_inj)
            `uvm_error(get_name(), $sformatf("X injected in %0d frames, QSPI_XZ reported %0d time(s)", n_inj, ec.seen["QSPI_XZ"]))
        else `uvm_info(get_name(), $sformatf("X injected in %0d frames, QSPI_XZ reported %0d time(s)", n_inj, ec.seen["QSPI_XZ"]), UVM_LOW)
`endif
    endfunction
endclass : xz_test
