// Bus reset (rst_n) in the middle of PMBus commands, six times, at
// different phases: inside the address byte, the command code, a data byte
// and the host's PEC of a write; at the device's acknowledge of the command
// code; inside a data byte the device sends. Before each reset the device
// is moved away from its reset state on both pages: PAGE 1, OPERATION and
// ON_OFF_CONFIG of page 1 changed, VOUT_COMMAND of both pages changed, and a
// fault (a write to the read-only VOUT_MODE: STATUS_CML bit 6, SMBALERT#).
// Defined behaviour (README "Bus reset", doc/spec.md "Device profile"): the
// host drops the command in flight (item.rst_drop); the monitors report
// nothing of it; the device - RTL, or the slave agent's model via
// dev_reset() - the scoreboard's model and the PMBus monitor's tracked PAGE
// return to the reset values. After each reset the test proves it:
// SMBALERT# released, STATUS_CML 00h, STATUS_BYTE 40h (OFF only), PAGE 0, then per
// page OPERATION 00h, ON_OFF_CONFIG 18h, VOUT_COMMAND 0200h / 0333h (all
// also checked by the scoreboard), and ordinary traffic. REQ-PMB-020.
class pmbus_reset_test extends base_test;
    `uvm_component_utils(pmbus_reset_test)

    int unsigned n_rst = 0;

    function new(string name = "pmbus_reset_test", uvm_component parent = null);
        super.new(name, parent);
    endfunction : new

    task load();
        wr_byte(PMB_PAGE, 8'h00, 1);
        wr_word(PMB_VOUT_COMMAND, 16'(rng.urand(16'h0100, 16'h01FF)), 1);
        wr_byte(PMB_PAGE, 8'h01, 1);
        wr_word(PMB_VOUT_COMMAND, 16'(rng.urand(16'h0400, 16'h04FF)), 1);
        wr_byte(PMB_OPERATION, 8'h80, 1);
        wr_byte(PMB_ON_OFF_CONFIG, 8'h1E, 1);
        wr_byte(PMB_VOUT_MODE, 8'h17, 1);            // read-only here: invalid data, CML bit 6
        settle();
        if (!alert_line()) `uvm_error(get_name(), "SMBALERT# not asserted before the reset")
        if (env_o.agt.mon.page != 1) `uvm_error(get_name(), "the monitor does not track PAGE 1 before the reset")
    endtask

    task after_reset(string what);
        settle();
        if (alert_line()) `uvm_error(get_name(), {what, ": SMBALERT# still asserted after the reset"})
        if (env_o.agt.mon.page != 0) `uvm_error(get_name(), $sformatf("%s: the monitor tracks PAGE %0d after the reset", what, env_o.agt.mon.page))
        expect_val(PMB_STATUS_CML, 16'h0000, 1);
        expect_val(PMB_STATUS_BYTE, 16'h0040, 1);           // OFF (page 0 at its defaults), no CML
        expect_val(PMB_PAGE, 16'h0000, 1);
        expect_val(PMB_OPERATION, 16'h0000, 1);
        expect_val(PMB_ON_OFF_CONFIG, 16'h0018, 1);
        expect_val(PMB_VOUT_COMMAND, 16'h0200, 1);
        wr_byte(PMB_PAGE, 8'h01, 1);
        expect_val(PMB_OPERATION, 16'h0000, 1);
        expect_val(PMB_ON_OFF_CONFIG, 16'h0018, 1);
        expect_val(PMB_VOUT_COMMAND, 16'h0333, 1);
        // ordinary traffic again
        wr_word(PMB_VOUT_COMMAND, 16'h0300, 1);
        wr_byte(PMB_OPERATION, 8'h80, 1);
        expect_val(PMB_READ_VOUT, 16'h0300, 1);
        wr_byte(PMB_PAGE, 8'h00, 1);
        expect_val(PMB_READ_VOUT, 16'h0000, 1);             // page 0 still off
    endtask

    task one(odve_pmbus_item p, int unsigned nrise, int unsigned dly, string what);
        load();
        send_reset(p, nrise, dly, what);
        n_rst++;
        after_reset(what);
    endtask

    virtual task run_phase(uvm_phase phase);
        odve_pmbus_item p;
        super.run_phase(phase);
        phase.raise_objection(this);
        p = mk(PMB_WRITE, PMB_VOUT_COMMAND, 1); p.wdata = '{8'h55, 8'h02};  one(p, 4, 3, "address byte");
        p = mk(PMB_WRITE, PMB_VOUT_COMMAND, 1); p.wdata = '{8'h55, 8'h02};  one(p, 9 + 4, 3, "command code");
        p = mk(PMB_WRITE, PMB_VOUT_COMMAND, 1); p.wdata = '{8'h55, 8'h02};  one(p, 9 + 9 + 9 + 3, 3, "second data byte (host)");
        p = mk(PMB_WRITE, PMB_VOUT_COMMAND, 1); p.wdata = '{8'h55, 8'h02};  one(p, 9 + 9 + 9 + 9 + 4, 3, "PEC byte (host)");
        p = mk(PMB_WRITE, PMB_PAGE, 1);         p.wdata = '{8'h00};          one(p, 9 + 9, 2, "acknowledge of the command code (device)");
        p = mk(PMB_READ,  PMB_VOUT_COMMAND, 1);                              one(p, 9 + 9 + 1 + 9 + 3, 3, "first data byte read (device)");
        phase.drop_objection(this);
    endtask : run_phase

    virtual function void check_phase(uvm_phase phase);
        super.check_phase(phase);
        if (env_o.agt.drv.n_dropped != n_rst)
            `uvm_error(get_name(), $sformatf("%0d resets inside commands, host dropped %0d", n_rst, env_o.agt.drv.n_dropped))
        if (env_o.agt.smb.i2c.mon.n_rst_discard != n_rst)
            `uvm_error(get_name(), $sformatf("%0d resets inside commands, i2c monitor discarded %0d", n_rst, env_o.agt.smb.i2c.mon.n_rst_discard))
        if (env_o.scb_o.n_reset != n_rst)
            `uvm_error(get_name(), $sformatf("%0d resets, scoreboard saw %0d", n_rst, env_o.scb_o.n_reset))
        if (env_o.agt.smb.i2c.mon.n_bus_err != 0 || env_o.agt.smb.mon.n_pec_err != 0 || env_o.agt.mon.n_proto_err != 0)
            `uvm_error(get_name(), "a reset is no protocol or PEC error")
    endfunction
endclass : pmbus_reset_test
