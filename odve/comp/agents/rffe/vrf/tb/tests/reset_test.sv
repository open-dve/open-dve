// Bus reset in the middle of traffic (REQ-RFFE-060..063, doc/spec.md "Bus
// reset"). Each round writes every register of both slaves (so they differ
// from the reset value 0), starts one command sequence and asserts rst_n
// once the monitor has reached a given phase of it: command frame (also of
// a broadcast write), address frames, write data, the master's bus park
// (end of a write, read turnaround), the slave's read data (full and half
// speed), the slave's bus park - on the primary and the secondary slave in
// turn. After each reset:
//   - the master driver handed the item back with bus_reset set (and did
//     not return it on done_port),
//   - the monitor discarded exactly that sequence (n_rst_discard; no
//     protocol error) and reported the reset in the targeted phase,
//   - the scoreboard went back to the reset values and dropped unpaired
//     reads (n_rst),
//   - every register of both slaves reads 0, checked here and by the
//     scoreboard,
// and the next round's writes and reads prove normal traffic again. A last
// reset between sequences, the same checks, then random traffic of every
// kind. Run with each primary slave (+rffe_slave=dut|mem|seq).
class reset_test extends base_test;
    `uvm_component_utils(reset_test)

    function new(string name = "reset_test", uvm_component parent = null);
        super.new(name, parent);
    endfunction : new

    // both slaves away from their reset values
    task dirty();
        odve_rffe_dir_seq d = dir_seq("dirty");
        bit [7:0]         b[];
        bit [3:0]         u[2] = '{env_o.cc_o.usid_prim, env_o.cc_o.usid_sec};
        foreach (u[k])
            for (int a = 0; a < int'(env_o.cc_o.nregs); a += 16) begin
                bytes(16, b);
                b[0] = 8'h80 | b[0];     // at least one non-zero byte per burst
                void'(d.addw(ODVE_RFFE_EXT_WR, u[k], 16'(a), b));
            end
        run_seq(d);
    endtask

    // every register of both slaves 0
    task check_reset_values(string after);
        odve_rffe_dir_seq d = dir_seq("chk");
        odve_rffe_item    its[$];
        bit [3:0]         u[2] = '{env_o.cc_o.usid_prim, env_o.cc_o.usid_sec};
        int unsigned      bad = 0;
        foreach (u[k])
            for (int a = 0; a < int'(env_o.cc_o.nregs); a += 16) its.push_back(d.add(ODVE_RFFE_EXT_RD, u[k], 16'(a), 16));
        run_seq(d);
        foreach (its[i])
            foreach (its[i].data[j])
                if (its[i].data[j] != 8'h00 || its[i].nrf_mask[j] || its[i].bus_reset) begin
                    if (bad++ < 4) `uvm_error(get_name(), $sformatf("after %s: %s frame %0d is not the reset value 0", after, its[i].convert2string(), j))
                end
        `uvm_info(get_name(), $sformatf("after %s: %0d registers read, %0d not at the reset value", after, 2 * env_o.cc_o.nregs, bad), UVM_LOW)
    endtask

    // drives `it` and resets the bus once the monitor has reached phase p of it
    task reset_in(odve_rffe_ph_e p, odve_rffe_item it);
        odve_rffe_dir_seq    d    = dir_seq("tgt");
        odve_rffe_mon        mon  = env_o.agt.mon;
        virtual odve_rffe_if vif  = env_o.cfg.vif;
        int unsigned         disc = mon.n_rst_discard, nr = mon.n_rst, sr = env_o.scb_o.n_rst;
        int unsigned         ncmp = env_o.scb_o.n_cmp;
        bit                  done = 0, hit = 0;
        d.items.push_back(it);
        fork begin                                 // isolates the disable / wait fork below
            fork
                begin run_seq(d); done = 1; end
                begin
                    // mon.ph is read at falling edges: the monitor updates it
                    // at rising ones, and reading it at the same edge races the
                    // monitor (the reset then hit one clock apart on ModelSim
                    // and Verilator); rst_req follows at that falling edge
                    do @(negedge vif.clk); while (mon.ph != p);
                    repeat (rng.urange(1)) @(negedge vif.clk);
                    hit = 1;
                    bus_reset(2 + rng.urange(4));
                end
            join_none
            wait (done);
            if (!hit) disable fork;
            wait fork;
        end join
        if (!hit) begin
            `uvm_error(get_name(), $sformatf("%s completed without reaching phase %s", it.convert2string(), p.name()))
            return;
        end
        if (!it.bus_reset)                    `uvm_error(get_name(), $sformatf("the master driver did not flag %s as cut short by the reset", it.convert2string()))
        if (mon.n_rst != nr + 1)              `uvm_error(get_name(), $sformatf("monitor: %0d bus resets seen, 1 asserted", mon.n_rst - nr))
        if (mon.n_rst_discard != disc + 1)    `uvm_error(get_name(), $sformatf("monitor: %0d sequences discarded, expected 1", mon.n_rst_discard - disc))
        if (mon.rst_ph != p)                  `uvm_error(get_name(), $sformatf("the reset hit phase %s, aimed at %s", mon.rst_ph.name(), p.name()))
        if (env_o.scb_o.n_rst != sr + 1)      `uvm_error(get_name(), $sformatf("scoreboard: %0d resets, expected 1", env_o.scb_o.n_rst - sr))
        if (env_o.scb_o.n_cmp != ncmp)        `uvm_error(get_name(), "the scoreboard paired the read the reset cut short")
        if (env_o.scb_o.mon_rd.size() + env_o.scb_o.mst_rd.size() != 0)
            `uvm_error(get_name(), "the scoreboard kept unpaired reads across the reset")
        `uvm_info(get_name(), $sformatf("bus reset in %s of %s", p.name(), it.convert2string()), UVM_LOW)
    endtask

    virtual task run_phase(uvm_phase phase);
        odve_rffe_dir_seq  mk = dir_seq("mk");     // only builds the target items
        odve_rffe_base_seq r  = rand_seq("r", 40, 7'h7F);
        odve_rffe_ph_e     ph[$];
        odve_rffe_item     tgt[$];
        bit                hs[$];
        bit [7:0]          b[];
        bit [3:0]          u[2];
        super.run_phase(phase);
        phase.raise_objection(this);
        u = '{env_o.cc_o.usid_prim, env_o.cc_o.usid_sec};
        bytes(4, b);  ph.push_back(ODVE_RFFE_PH_CMD);   hs.push_back(0); tgt.push_back(mk.addw(ODVE_RFFE_EXT_WR,  u[0], 16'h04, b));
        bytes(3, b);  ph.push_back(ODVE_RFFE_PH_CMD);   hs.push_back(0); tgt.push_back(mk.addw(ODVE_RFFE_EXT_WR,  4'h0, 16'h0C, b));   // broadcast
        bytes(8, b);  ph.push_back(ODVE_RFFE_PH_ADDR);  hs.push_back(0); tgt.push_back(mk.addw(ODVE_RFFE_EXTL_WR, u[1], 16'h0010, b));
        bytes(16, b); ph.push_back(ODVE_RFFE_PH_WDATA); hs.push_back(0); tgt.push_back(mk.addw(ODVE_RFFE_EXT_WR,  u[0], 16'h20, b));
        bytes(1, b);  ph.push_back(ODVE_RFFE_PH_MPARK); hs.push_back(0); tgt.push_back(mk.addw(ODVE_RFFE_REG_WR,  u[1], 16'h03, b));
        ph.push_back(ODVE_RFFE_PH_MPARK); hs.push_back(0); tgt.push_back(mk.add(ODVE_RFFE_REG_RD,  u[0], 16'h05, 1));
        ph.push_back(ODVE_RFFE_PH_RDATA); hs.push_back(0); tgt.push_back(mk.add(ODVE_RFFE_EXT_RD,  u[1], 16'h08, 16));
        ph.push_back(ODVE_RFFE_PH_RDATA); hs.push_back(1); tgt.push_back(mk.add(ODVE_RFFE_EXT_RD,  u[0], 16'h28, 8));
        ph.push_back(ODVE_RFFE_PH_SPARK); hs.push_back(0); tgt.push_back(mk.add(ODVE_RFFE_EXTL_RD, u[1], 16'h0018, 8));
        foreach (tgt[i]) begin
            dirty();
            env_o.cfg.half_speed_read = hs[i];
            reset_in(ph[i], tgt[i]);
            env_o.cfg.half_speed_read = 0;
            check_reset_values($sformatf("the reset in %s%s", ph[i].name(), hs[i] ? " (half speed)" : ""));
        end
        dirty();
        bus_reset(3);                              // between sequences: nothing to discard
        check_reset_values("the reset between sequences");
        if (env_o.agt.mon.n_rst != tgt.size() + 1 || env_o.agt.mon.n_rst_discard != tgt.size())
            `uvm_error(get_name(), $sformatf("monitor: %0d resets, %0d discarded sequences; asserted %0d, %0d inside a sequence",
                                             env_o.agt.mon.n_rst, env_o.agt.mon.n_rst_discard, tgt.size() + 1, tgt.size()))
        run_seq(r);
        phase.drop_objection(this);
    endtask : run_phase
endclass : reset_test
