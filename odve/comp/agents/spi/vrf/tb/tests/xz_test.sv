// X/Z checks of the monitor (SPI_XZ, REQ-SPI-029). On a 4-state simulator
// the test makes MOSI X for one bit of a data word of two cs0 reads (the
// slave ignores MOSI there; the master restores the line at its next shift
// edge); the monitor must report it once per frame: expected = detected = 2.
// SPI_XZ marks the frame (proto_err), so the scoreboard does not check its
// MISO. Verilator is 2-state - an X cannot exist on the bus - so there the
// test runs the same reads and says it skipped the injection.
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
        ec.expect_id("SPI_XZ");
        uvm_report_cb::add(null, ec);
    endfunction

    virtual task run_phase(uvm_phase phase);
        odve_spi_reg_seq s = reg_seq("xz");
        virtual odve_spi_if vif = env_o.cfg.vif;
        bit [31:0] rd[$];
        super.run_phase(phase);
        phase.raise_objection(this);
        wr_rd(s, 0, 0, 8);
        for (int k = 0; k < 2; k++) begin
            fork
                s.read(0, 0, 4, rd);
                begin
                    wait (vif.cs_n[0] === 1'b0);                     // cs0: mode 0, 8-bit
                    repeat (8 + 3 + 9 * k) @(posedge vif.sclk);     // into a data word
                    @(negedge vif.sclk);
                    @(posedge vif.clk);
`ifndef VERILATOR
                    vif.mosi <= 1'bx;
                    n_inj++;
`endif
                end
            join
            wr_rd(s, 0, 8, 4);                                       // clean again: no report
        end
        phase.drop_objection(this);
    endtask : run_phase

    virtual function void check_phase(uvm_phase phase);
        super.check_phase(phase);
`ifdef VERILATOR
        `uvm_info(get_name(), "Verilator is 2-state: X injection skipped (SPI_XZ is a 4-state check)", UVM_LOW)
        if (ec.seen["SPI_XZ"] != 0) `uvm_error(get_name(), $sformatf("SPI_XZ reported %0d time(s) on a 2-state simulator", ec.seen["SPI_XZ"]))
`else
        if (ec.seen["SPI_XZ"] != n_inj)
            `uvm_error(get_name(), $sformatf("X injected in %0d frames, SPI_XZ reported %0d time(s)", n_inj, ec.seen["SPI_XZ"]))
        else `uvm_info(get_name(), $sformatf("X injected in %0d frames, SPI_XZ reported %0d time(s)", n_inj, ec.seen["SPI_XZ"]), UVM_LOW)
`endif
    endfunction
endclass : xz_test
