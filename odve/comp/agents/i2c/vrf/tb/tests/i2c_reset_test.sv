// Bus reset (rst_n) in the middle of traffic, five times, at different
// phases of a transfer: inside an address byte (controller transmitting),
// at the address acknowledge (target pulling SDA), inside a written data
// byte, at a data acknowledge, and inside a read byte (target transmitting
// zeros, i.e. pulling SDA). Before each reset every register is loaded with
// non-zero data (CTRL = register 15 with a 2-cycle clock stretch).
// Defined behaviour (README "Bus reset"): the master drops the transfer in
// flight (item.rst_drop, n_dropped) and releases the bus at once; the
// monitor discards the partial transfer without an error or a coverage
// sample (n_rst_discard); the target - RTL, or the slave agent's model via
// odve_i2c_slv_model::bus_reset() - and the scoreboard's model return to
// the reset state. After each reset the test reads all 16 registers back
// (all 00h, and no clock stretching: CTRL is 0 again), checked here and by
// the scoreboard, then runs normal traffic. REQ-I2C-020.
class i2c_reset_test extends base_test;
    `uvm_component_utils(i2c_reset_test)

    int unsigned n_rst = 0;

    function new(string name = "i2c_reset_test", uvm_component parent = null);
        super.new(name, parent);
    endfunction : new

    task load();
        bit [7:0] d[$];
        rand_bytes(d, 15);
        foreach (d[i]) if (d[i] == 8'h00) d[i] = 8'hA5;
        d.push_back(8'h02);                  // CTRL: stretch 2 cycles
        wr_regs(0, d);
    endtask

    // all registers back at 00h, no stretching, then ordinary traffic
    task after_reset(string what);
        odve_i2c_item it = mk(I2C_WRITE_READ, 10'(TGT_ADDR7));
        bit [7:0] d[$];
        int unsigned nstr = env_o.agt.mon.n_stretched;
        it.wdata.push_back(8'h00);
        it.nrd = 16;
        xfer(it);
        repeat (4) @(posedge env_o.cfg.vif.clk);     // the monitor has reported the STOP
        if (it.rdata.size() != 16) `uvm_error(get_name(), {what, ": read-back after reset incomplete: ", it.convert2string()})
        foreach (it.rdata[i])
            if (it.rdata[i] !== 8'h00) `uvm_error(get_name(), $sformatf("%s: register %0d = 0x%02h after reset, expected 00h", what, i, it.rdata[i]))
        if (env_o.agt.mon.n_stretched != nstr) `uvm_error(get_name(), {what, ": the target still stretches SCL after reset (CTRL not reset)"})
        rand_bytes(d, 4);
        wr_regs(4, d);
        rd_regs(4, 4);
        rd_cur(2);
    endtask

    task one(odve_i2c_item it, int unsigned nrise, int unsigned dly, string what);
        load();
        xfer_reset(it, nrise, dly, what);
        n_rst++;
        after_reset(what);
    endtask

    virtual task run_phase(uvm_phase phase);
        odve_i2c_item it;
        bit [7:0] d[$];
        super.run_phase(phase);
        phase.raise_objection(this);
        // inside the address byte: 4 bits sent
        it = mk(I2C_WRITE, 10'(TGT_ADDR7)); it.wdata = '{8'h03, 8'h11, 8'h22};
        one(it, 4, 3, "address byte, bit 4");
        // the address acknowledge: target pulls SDA, SCL high
        it = mk(I2C_WRITE, 10'(TGT_ADDR7)); it.wdata = '{8'h03, 8'h11, 8'h22};
        one(it, 9, 2, "address acknowledge");
        // inside a written data byte (pointer 9, then 4 bits of the first data byte)
        rand_bytes(d, 4);
        it = mk(I2C_WRITE, 10'(TGT_ADDR7)); it.wdata = '{8'h09}; foreach (d[i]) it.wdata.push_back(d[i]);
        one(it, 22, 3, "write data byte, bit 4");
        // the acknowledge of the pointer byte
        it = mk(I2C_WRITE, 10'(TGT_ADDR7)); it.wdata = '{8'h05, 8'h5A};
        one(it, 18, 2, "data acknowledge");
        // inside a read byte: register 8 holds 00h after the pointer write
        // below, so the target pulls SDA for every bit
        load();
        d = '{8'h00};
        wr_regs(8, d);                       // register 8 = 00h, read below in combined format
        it = mk(I2C_WRITE_READ, 10'(TGT_ADDR7)); it.wdata = '{8'h08}; it.nrd = 4;
        xfer_reset(it, 9 + 9 + 1 + 9 + 3, 3, "read data byte, target transmitting");
        n_rst++;
        after_reset("read data byte");
        phase.drop_objection(this);
    endtask : run_phase

    virtual function void check_phase(uvm_phase phase);
        super.check_phase(phase);
        if (env_o.agt.drv.n_dropped != n_rst)
            `uvm_error(get_name(), $sformatf("%0d resets inside transfers, master dropped %0d", n_rst, env_o.agt.drv.n_dropped))
        if (env_o.agt.mon.n_rst_discard != n_rst)
            `uvm_error(get_name(), $sformatf("%0d resets inside transfers, monitor discarded %0d", n_rst, env_o.agt.mon.n_rst_discard))
        if (env_o.scb_o.n_reset != n_rst)
            `uvm_error(get_name(), $sformatf("%0d resets, scoreboard saw %0d", n_rst, env_o.scb_o.n_reset))
        if (env_o.agt.mon.n_bus_err != 0)
            `uvm_error(get_name(), $sformatf("a reset is no protocol error, the monitor flagged %0d", env_o.agt.mon.n_bus_err))
        if (env_o.agt_s != null && env_o.agt_s.slv_drv.n_resets != n_rst)
            `uvm_error(get_name(), $sformatf("%0d resets, slave agent saw %0d", n_rst, env_o.agt_s.slv_drv.n_resets))
    endfunction
endclass : i2c_reset_test
