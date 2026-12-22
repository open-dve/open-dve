// Builds the env; with +i2c_slave=seq starts the responding sequence of the
// slave agent. Helpers for directed transfers on the master agent.
class base_test extends uvm_test;
    `uvm_component_utils(base_test)

    env       env_o;
    bit [7:0] none[$];      // an empty byte list
    odve_rand rng;

    function new(string name = "base_test", uvm_component parent = null);
        super.new(name, parent);
    endfunction : new

    virtual function void build_phase(uvm_phase phase);
        super.build_phase(phase);
        env_o = env::type_id::create("env_o", this);
        rng = new(get_full_name());
    endfunction : build_phase

    // The reactive slave needs its responder: started in the background, it
    // never ends and holds no objection.
    virtual task run_phase(uvm_phase phase);
        super.run_phase(phase);
        if (env_o.agt_s != null && env_o.agt_s.slv_sqr != null) begin
            odve_i2c_slv_model_seq responder = odve_i2c_slv_model_seq::type_id::create("responder");
            fork
                responder.start(env_o.agt_s.slv_sqr);
            join_none
        end
    endtask

    // One transfer on the master agent; the item comes back with the results.
    task xfer(odve_i2c_item it);
        odve_i2c_item_seq s = odve_i2c_item_seq::type_id::create("s");
        s.item = it;
        s.start(env_o.agt.sqr);
    endtask

    function odve_i2c_item mk(odve_i2c_kind_e kind, bit [9:0] addr, bit addr10 = 0);
        odve_i2c_item it = odve_i2c_item::type_id::create("it");
        it.kind   = kind;
        it.addr   = addr;
        it.addr10 = addr10;
        return it;
    endfunction

    function bit [9:0] tgt(bit a10);
        return a10 ? TGT_ADDR10 : 10'(TGT_ADDR7);
    endfunction

    // write `data` from register `ptr`
    task wr_regs(int unsigned ptr, bit [7:0] data[$], bit a10 = 0);
        odve_i2c_item it = mk(I2C_WRITE, tgt(a10), a10);
        it.wdata.push_back(8'(ptr));
        foreach (data[i]) it.wdata.push_back(data[i]);
        xfer(it);
    endtask

    // combined format: pointer, Sr, read n
    task rd_regs(int unsigned ptr, int unsigned n, bit a10 = 0);
        odve_i2c_item it = mk(I2C_WRITE_READ, tgt(a10), a10);
        it.wdata.push_back(8'(ptr));
        it.nrd = n;
        xfer(it);
    endtask

    // current-address read
    task rd_cur(int unsigned n, bit a10 = 0);
        odve_i2c_item it = mk(I2C_READ, tgt(a10), a10);
        it.nrd = n;
        xfer(it);
    endtask

    // I2C_RAW building blocks: one segment with raw address bytes, then
    // either written bytes or nrd bytes to read
    function odve_i2c_seg seg(bit [7:0] abytes[$], bit [7:0] wdata[$] = none, int unsigned nrd = 0);
        odve_i2c_seg sg = new();
        sg.abytes = abytes;
        sg.wdata  = wdata;
        sg.nrd    = nrd;
        return sg;
    endfunction

    // address bytes: 7-bit, 10-bit write (header + low byte), 10-bit read header
    function bit [7:0] a7(bit [6:0] a, bit rw);
        return {a, rw};
    endfunction

    function bit [7:0] hdr10(bit [9:0] a, bit rw);
        return {5'b11110, a[9:8], rw};
    endfunction

    // S seg (Sr seg)* P; the item comes back with every segment's results
    task raw(odve_i2c_seg segs[$], output odve_i2c_item it);
        it = mk(I2C_RAW, 10'h000);
        it.segs = segs;
        xfer(it);
    endtask

    function void rand_bytes(ref bit [7:0] q[$], input int unsigned n);
        q.delete();
        repeat (n) q.push_back(8'(rng.u16()));
    endfunction

    // ---- bus reset in the middle of traffic (reset_test) ----------------
    // Run `it` and assert the bus reset (top.sv, uvm_event "odve_bus_reset")
    // `dly` cycles after the nrise-th rising SCL edge since its START; the
    // transfer must come back dropped (rst_drop), and every party must have
    // released both lines while rst_n is low.
    task xfer_reset(odve_i2c_item it, int unsigned nrise, int unsigned dly, string what);
        virtual odve_i2c_if vif = env_o.cfg.vif;
        fork
            xfer(it);
            begin
                int unsigned n = 0;
                bit p;
                do @(posedge vif.clk); while (!(vif.scl === 1'b1 && vif.sda === 1'b0));   // START (the bus was idle)
                p = 1;
                while (n < nrise) begin
                    @(posedge vif.clk);
                    if (vif.scl === 1'b1 && !p) n++;
                    p = (vif.scl === 1'b1);
                end
                repeat (dly) @(posedge vif.clk);
                `uvm_info(get_name(), $sformatf("bus reset: %s (SCL rise %0d + %0d cycles, SCL=%b SDA=%b)", what, nrise, dly, vif.scl, vif.sda), UVM_LOW)
                uvm_event_pool::get_global("odve_bus_reset").trigger();
                wait (vif.rst_n !== 1'b1);
                repeat (2) @(posedge vif.clk);
                if (vif.scl !== 1'b1 || vif.sda !== 1'b1)
                    `uvm_error(get_name(), $sformatf("%s: bus not released during reset (SCL=%b SDA=%b)", what, vif.scl, vif.sda))
            end
        join
        if (!it.rst_drop) `uvm_error(get_name(), {what, ": the reset did not cut the transfer off: ", it.convert2string()})
    endtask

    // the scoreboard must have seen exactly what the master ran
    virtual function void check_phase(uvm_phase phase);
        super.check_phase(phase);
        if (env_o.agt.drv.n_items != env_o.agt.mon.n_seen)
            `uvm_error(get_name(), $sformatf("master ran %0d transfers, monitor reported %0d", env_o.agt.drv.n_items, env_o.agt.mon.n_seen))
    endfunction
endclass : base_test
