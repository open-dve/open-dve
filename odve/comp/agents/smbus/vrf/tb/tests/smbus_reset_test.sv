// Bus reset (rst_n) in the middle of SMBus messages, seven times, at
// different phases: inside the address byte, the command code, a written
// data byte and the host's PEC; at the device's acknowledge of the command
// code; inside a data byte and inside the PEC the device sends on a read.
// Before each reset the device is loaded: every byte and word register
// non-zero, a block of 5 bytes, SET_ALERT (STATUS.ALERT_REQ, SMBALERT#).
// Defined behaviour (README "Bus reset"): the host drops the message in
// flight (item.rst_drop, n_dropped) and releases the bus; the monitors
// report nothing of it (no error, no coverage sample); the device - RTL, or
// the slave agent's model via bus_reset()/dev_reset() - and the
// scoreboard's model return to the reset state. After each reset the test
// proves it: SMBALERT# released, STATUS = 80h, every register 00h/0000h,
// the block empty (checked here and by the scoreboard), then ordinary
// traffic. REQ-SMB-022.
class smbus_reset_test extends base_test;
    `uvm_component_utils(smbus_reset_test)

    int unsigned n_rst = 0;

    function new(string name = "smbus_reset_test", uvm_component parent = null);
        super.new(name, parent);
    endfunction : new

    task load();
        bit [7:0] d[$];
        for (int r = 0; r < 8; r++) begin
            rand_bytes(d, 1);
            d[0][0] = 1'b1;
            msg(SMB_WRITE_BYTE, 8'(r), d, 1);
        end
        for (int r = 0; r < 4; r++) begin
            rand_bytes(d, 2);
            d[1][7] = 1'b1;
            msg(SMB_WRITE_WORD, 8'h10 + 8'(r), d, 1);
        end
        rand_bytes(d, 5);
        msg(SMB_BLOCK_WRITE, 8'h30, d, 1);
        msg(SMB_SEND_BYTE, 8'h41, none, 1);          // SET_ALERT
        settle();
        if (!alert_line()) `uvm_error(get_name(), "SMBALERT# not asserted before the reset")
    endtask

    task after_reset(string what);
        odve_smbus_item m;
        bit [7:0] st, d[$];
        settle();
        if (alert_line()) `uvm_error(get_name(), {what, ": SMBALERT# still asserted after the reset"})
        get_status(st);
        if (st !== 8'h80) `uvm_error(get_name(), $sformatf("%s: STATUS 0x%02h after the reset, expected 80h", what, st))
        for (int r = 0; r < 8; r++) begin
            m = mk(SMB_READ_BYTE, 8'(r), 1);
            send(m);
            if (m.rdata.size() != 1 || m.rdata[0] !== 8'h00)
                `uvm_error(get_name(), $sformatf("%s: byte register %0d not 00h after the reset: %s", what, r, m.convert2string()))
        end
        for (int r = 0; r < 4; r++) begin
            m = mk(SMB_READ_WORD, 8'h10 + 8'(r), 1);
            send(m);
            if (m.rdata.size() != 2 || m.rdata[0] !== 8'h00 || m.rdata[1] !== 8'h00)
                `uvm_error(get_name(), $sformatf("%s: word register %0d not 0000h after the reset: %s", what, r, m.convert2string()))
        end
        m = mk(SMB_BLOCK_READ, 8'h30, 1);
        send(m);
        if (m.count != 0 || m.rdata.size() != 0)
            `uvm_error(get_name(), {what, ": block register not empty after the reset: ", m.convert2string()})
        // ordinary traffic again
        rand_bytes(d, 1); msg(SMB_WRITE_BYTE, 8'h02, d, 1);
        msg(SMB_READ_BYTE, 8'h02, none, 1);
        rand_bytes(d, 3); msg(SMB_BLOCK_PROC_CALL, 8'h31, d, 1);
    endtask

    task one(odve_smbus_proto_e p, bit [7:0] cmd, int unsigned nw, int unsigned nrise, int unsigned dly, string what);
        odve_smbus_item m = mk(p, cmd, 1);
        load();
        rand_bytes(m.wdata, nw);
        send_reset(m, nrise, dly, what);
        n_rst++;
        after_reset(what);
    endtask

    virtual task run_phase(uvm_phase phase);
        super.run_phase(phase);
        phase.raise_objection(this);
        one(SMB_WRITE_WORD, 8'h11, 2, 4,                 3, "address byte");
        one(SMB_WRITE_WORD, 8'h11, 2, 9 + 4,             3, "command code");
        one(SMB_WRITE_WORD, 8'h11, 2, 9 + 9 + 9 + 3,     3, "second data byte (host)");
        one(SMB_WRITE_WORD, 8'h11, 2, 9 + 9 + 9 + 9 + 4, 3, "PEC byte (host)");
        one(SMB_WRITE_BYTE, 8'h03, 1, 9 + 9,             2, "acknowledge of the command code (device)");
        one(SMB_READ_WORD,  8'h11, 0, 9 + 9 + 1 + 9 + 3, 3, "first data byte read (device)");
        one(SMB_READ_BYTE,  8'h03, 0, 9 + 9 + 1 + 9 + 9 + 4, 3, "PEC byte read (device)");
        phase.drop_objection(this);
    endtask : run_phase

    virtual function void check_phase(uvm_phase phase);
        super.check_phase(phase);
        if (env_o.agt.drv.n_dropped != n_rst)
            `uvm_error(get_name(), $sformatf("%0d resets inside messages, host dropped %0d", n_rst, env_o.agt.drv.n_dropped))
        if (env_o.agt.i2c.mon.n_rst_discard != n_rst)
            `uvm_error(get_name(), $sformatf("%0d resets inside messages, i2c monitor discarded %0d", n_rst, env_o.agt.i2c.mon.n_rst_discard))
        if (env_o.scb_o.n_reset != n_rst)
            `uvm_error(get_name(), $sformatf("%0d resets, scoreboard saw %0d", n_rst, env_o.scb_o.n_reset))
        if (env_o.agt.i2c.mon.n_bus_err != 0 || env_o.agt.mon.n_pec_err != 0)
            `uvm_error(get_name(), "a reset is no protocol or PEC error")
    endfunction
endclass : smbus_reset_test
