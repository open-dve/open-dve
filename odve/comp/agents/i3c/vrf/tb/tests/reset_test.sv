// Bus reset (rst_n: controller, target agent and RTL target together) in the
// middle of traffic, five times, each at a different protocol phase:
//
//   1. the 7E/W header after START (open-drain, bit 4)
//   2. the ACK of the private header after Sr (a target holds SDA low)
//   3. the data of a private write (byte 1, bit 4; controller push-pull)
//   4. the data of a private read (byte 0, bit 5; target push-pull)
//   5. the ID phase of an ENTDAA round (open-drain arbitration, bit 20)
//
// Before each reset the targets are put far from their reset state:
// registers written, SETMWL 0x1234, events disabled (DISEC), an IBI pending
// in the RTL target (expected MDB queued in the scoreboard: the reset must
// flush it), an IBI and a Hot-Join request pending in the target agent.
//
// What a reset must do (spec.md 4.5), checked after each one:
//   - the controller's item comes back with rst_drop = 1; the monitor
//     discarded the partial transfer (n_rst_drop), no protocol error
//   - the controller's allocation table is empty (da_used, da_bcr)
//   - every target lost its dynamic address: a read at the old address is
//     NACKed (scoreboard: models reset too)
//   - no IBI and no Hot-Join comes out (pending requests were dropped), also
//     not once the targets have addresses again and events are enabled
//   - ENTDAA works again and, with the table cleared, offers the pool from
//     its first address: round r gets pool[r]
//   - registers read back 0 (all 16, the read ends with T=0 on the last),
//     GETMWL = 0x0010, GETSTATUS = 0x0000, the target agent's state too
//   - random traffic afterwards passes the scoreboard
class reset_test extends base_test;
    `uvm_component_utils(reset_test)

    int unsigned n_resets;

    function new(string name = "reset_test", uvm_component parent = null);
        super.new(name, parent);
    endfunction : new

    // returns once segment `seg` (0 = from START, 1 = after the first Sr...)
    // of the next transfer has had `nbits` SCL rising edges; the bus must be
    // idle when it is called
    task wait_bus(int seg, int nbits);
        int s = -1, b = 0;
        bit pc = 1, pd = 1, c, d;
        forever begin
            @(negedge env_o.vif.clk);
            c = env_o.vif.scl;
            d = env_o.vif.sda;
            if (c && pc && pd && !d) begin s++; b = 0; end
            else if (c && !pc && s >= 0) begin
                b++;
                if (s == seg && b == nbits) return;
            end
            pc = c;
            pd = d;
        end
    endtask

    task pulse_reset();
        env_o.vif.rst_req <= 1'b1;
        wait (env_o.vif.rst_n === 1'b0);
        wait (env_o.vif.rst_n === 1'b1);
        wait (env_o.vif.rst_req === 1'b0);
        wait_clks(10);
    endtask

    // run `it` and reset the bus at bit `nbits` of its segment `seg`; if the
    // transfer ends before that bit (e.g. NACKed early), no reset: error
    task hit(odve_i3c_item it, int seg, int nbits, string phase);
        bit fired = 0, done = 0;
        `uvm_info(get_name(), $sformatf("reset %0d: %s (%s)", n_resets + 1, phase, it.kind.name()), UVM_LOW)
        fork begin                       // isolates the disable fork below (the responder of seq mode lives in run_phase)
            fork
                begin wait_bus(seg, nbits); fired = 1; pulse_reset(); done = 1; end
            join_none
            xfer(it);
            if (!fired) disable fork;
        end join
        if (!fired) begin
            `uvm_error(get_name(), $sformatf("reset at the %s: the transfer ended before that phase (%s)", phase, it.convert2string()))
            return;
        end
        wait (done);
        n_resets++;
        if (!it.rst_drop) `uvm_error(get_name(), $sformatf("reset at the %s: the item was not cut short (%s)", phase, it.convert2string()))
    endtask

    // the targets' addresses; false (and an error) when none has one
    function bit addrs(output bit [6:0] q[$]);
        das(q);
        if (q.size() == 0) `uvm_error(get_name(), "no target has a dynamic address: cannot go on")
        return q.size() > 0;
    endfunction

    // far from reset: registers, MWL, events off, pending IBI / Hot-Join
    task dirty(bit [6:0] q[$]);
        bit [7:0]     none[$];
        odve_i3c_item it;
        foreach (q[i]) rand_wr(q[i], 0, NREGS);
        ccc_bc(I3C_CCC_SETMWL_B, '{8'h12, 8'h34});
        ccc_bc(I3C_CCC_DISEC_B, '{I3C_EVT_ENINT | I3C_EVT_ENHJ});
        if (env_o.scb_o.m_dut != null) begin
            env_o.vif.d_ibi_mdb <= 8'hE1;
            env_o.vif.d_ibi_req <= 1'b1;
            @(posedge env_o.vif.clk);
            env_o.vif.d_ibi_req <= 1'b0;
            env_o.scb_o.m_dut.exp_mdb.push_back(8'hE1);   // never delivered: the reset must flush it
            ccc_dr(I3C_CCC_GETSTATUS, env_o.scb_o.m_dut.da, it);
            if (it.data.size() != 2 || !it.data[1][0]) `uvm_error(get_name(), "RTL target: no IBI pending before the reset")
        end
        if (env_o.agt_t != null) begin
            env_o.agt_t.slv_drv.request_ibi(8'h00);
            env_o.agt_t.slv_drv.request_hj();
        end
    endtask

    // the checks after a reset; q = the addresses the targets had before it
    task recover(bit [6:0] q[$], string phase);
        odve_i3c_item  it;
        odve_i3c_mst_drv_base drv = env_o.agt.drv;
        int unsigned   n_ibi = env_o.scb_o.n_ibi, n_hj = env_o.scb_o.n_hj;
        string         p = {"after the reset at the ", phase};
        bit [6:0]      nq[$];

        if (env_o.agt.mon.n_rst_drop != n_resets)
            `uvm_error(get_name(), $sformatf("%s: monitor discarded %0d transfer(s), %0d resets", p, env_o.agt.mon.n_rst_drop, n_resets))
        if (drv.n_rst_drop != n_resets)
            `uvm_error(get_name(), $sformatf("%s: controller dropped %0d item(s), %0d resets", p, drv.n_rst_drop, n_resets))
        if (drv.da_used.num() != 0 || drv.da_bcr.num() != 0)
            `uvm_error(get_name(), $sformatf("%s: controller allocation table not cleared (%0d in use)", p, drv.da_used.num()))
        if (env_o.agt_t != null) begin
            odve_i3c_slv_drv t = env_o.agt_t.slv_drv;
            if (t.has_da || t.ibi_pending || t.hj_pending || t.perr || !t.enint || !t.enhj || t.mwl != 16'h0010)
                `uvm_error(get_name(), $sformatf("%s: target agent not in reset state: has_da=%0b ibi_pending=%0b hj_pending=%0b perr=%0b enint=%0b enhj=%0b mwl=%04h",
                                                 p, t.has_da, t.ibi_pending, t.hj_pending, t.perr, t.enint, t.enhj, t.mwl))
            foreach (t.regs[i]) if (t.regs[i] != 0) begin
                `uvm_error(get_name(), $sformatf("%s: target agent register %0d = 0x%02h", p, i, t.regs[i]))
                break;
            end
        end
        // the old addresses are gone (the scoreboard expects the NACK too)
        foreach (q[i]) begin
            priv_rd(q[i], 1, it);
            if (it.ack) `uvm_error(get_name(), $sformatf("%s: old dynamic address 0x%02h still ACKed", p, q[i]))
        end
        wait_clks(300);                                   // a surviving Hot-Join request would show here
        // ENTDAA again, from the first pool address
        entdaa(pool, it);
        if (it.daa_id.size() != env_o.scb_o.n_online())
            `uvm_error(get_name(), $sformatf("%s: ENTDAA assigned %0d address(es), %0d target(s)", p, it.daa_id.size(), env_o.scb_o.n_online()))
        foreach (it.daa_da[r])
            if (it.daa_da[r] != pool[r] || !it.daa_ack[r])
                `uvm_error(get_name(), $sformatf("%s: ENTDAA round %0d offered 0x%02h (ack %0b), pool[%0d] = 0x%02h expected (table cleared)",
                                                 p, r, it.daa_da[r], it.daa_ack[r], r, pool[r]))
        das(nq);
        wait_clks(300);                                   // events enabled again: a surviving IBI would show here
        if (env_o.scb_o.n_ibi != n_ibi || env_o.scb_o.n_hj != n_hj)
            `uvm_error(get_name(), $sformatf("%s: %0d IBI(s), %0d Hot-Join(s) after the reset; the requests should have been dropped",
                                             p, env_o.scb_o.n_ibi - n_ibi, env_o.scb_o.n_hj - n_hj))
        // reset values over the bus (the scoreboard compares with its models as well)
        foreach (nq[i]) begin
            priv_wr(nq[i], '{8'h00});
            priv_rd(nq[i], NREGS + 2, it);
            if (it.data.size() != NREGS || !it.t_end)
                `uvm_error(get_name(), $sformatf("%s: read of 0x%02h: %0d byte(s), t_end=%0b", p, nq[i], it.data.size(), it.t_end))
            foreach (it.data[k]) if (it.data[k] != 8'h00) begin
                `uvm_error(get_name(), $sformatf("%s: 0x%02h register %0d = 0x%02h, reset value 0", p, nq[i], k, it.data[k]))
                break;
            end
            ccc_dr(I3C_CCC_GETMWL, nq[i], it);
            if (it.data.size() != 2 || {it.data[0], it.data[1]} != 16'h0010)
                `uvm_error(get_name(), $sformatf("%s: GETMWL of 0x%02h not 0x0010", p, nq[i]))
            ccc_dr(I3C_CCC_GETSTATUS, nq[i], it);
            if (it.data.size() != 2 || {it.data[0], it.data[1]} != 16'h0000)
                `uvm_error(get_name(), $sformatf("%s: GETSTATUS of 0x%02h not 0x0000 (pending IBI / protocol error survived)", p, nq[i]))
        end
        // and normal traffic
        begin
            odve_i3c_priv_rand_seq rs = odve_i3c_priv_rand_seq::type_id::create("rs");
            rs.rng       = rng.spawn($sformatf("rs%0d", n_resets));
            rs.tgt_addrs = nq;
            rs.n         = 12;
            rs.max_len   = 6;
            rs.start(env_o.agt.sqr);
        end
    endtask

    virtual task run_phase(uvm_phase phase);
        odve_i3c_item it;
        bit [6:0]     q[$];
        bit [7:0]     none[$];
        super.run_phase(phase);
        phase.raise_objection(this);
        assign_all(pool);
        if (!addrs(q)) begin phase.drop_objection(this); return; end

        // 1. 7E/W header after START
        dirty(q);
        it = mk(I3C_PRIV_WR, q[0]); it.data = '{8'h03, 8'h11, 8'h22};
        hit(it, 0, 4, "7E/W header");
        recover(q, "7E/W header");
        if (!addrs(q)) begin phase.drop_objection(this); return; end

        // 2. ACK of the private header after Sr
        dirty(q);
        it = mk(I3C_PRIV_WR, q[q.size() - 1]); it.data = '{8'h03, 8'h11, 8'h22};
        hit(it, 1, 9, "ACK of the private header");
        recover(q, "ACK of the private header");
        if (!addrs(q)) begin phase.drop_objection(this); return; end

        // 3. private write data
        dirty(q);
        it = mk(I3C_PRIV_WR, q[0]); it.data = '{8'h02, 8'hA5, 8'h5A, 8'hC3, 8'h3C, 8'h99};
        hit(it, 1, 9 + 9 + 4, "private write data");
        recover(q, "private write data");
        if (!addrs(q)) begin phase.drop_objection(this); return; end

        // 4. private read data (the target drives SDA push-pull)
        dirty(q);
        priv_wr(q[q.size() - 1], '{8'h00});
        it = mk(I3C_PRIV_RD, q[q.size() - 1]); it.len = 8;
        hit(it, 1, 9 + 5, "private read data");
        recover(q, "private read data");
        if (!addrs(q)) begin phase.drop_objection(this); return; end

        // 5. ENTDAA ID arbitration
        dirty(q);
        ccc_bc(I3C_CCC_RSTDAA, none);
        it = mk(I3C_ENTDAA, I3C_BCAST, I3C_CCC_ENTDAA); it.da_pool = pool;
        hit(it, 1, 9 + 20, "ENTDAA ID phase");
        q.delete();                                       // RSTDAA: nobody had an address
        recover(q, "ENTDAA ID phase");

        `uvm_info(get_name(), $sformatf("%0d resets in traffic, each recovered", n_resets), UVM_LOW)
        phase.drop_objection(this);
    endtask : run_phase
endclass : reset_test
