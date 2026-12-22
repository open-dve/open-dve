// Hot-Join (+i3c_target=both): the target agent starts offline, ENTDAA
// assigns the RTL target only. The agent then comes online and requests a
// Hot-Join (7'h02/W after a START request): first the controller NACKs it
// (the agent drops the request), then ACKs a second one, after which an
// ENTDAA (same address pool as the first) gives the agent its address.
// Checked here on top of the scoreboard: the RTL target keeps its address,
// the joiner gets a different one (the controller skips addresses in use),
// GETPID at each address returns that target's PID, and different data
// written to each target reads back unchanged from each - with a shared
// address both would take both writes and one read-back would differ.
class hotjoin_test extends base_test;
    `uvm_component_utils(hotjoin_test)

    function new(string name = "hotjoin_test", uvm_component parent = null);
        super.new(name, parent);
    endfunction : new

    virtual function void connect_phase(uvm_phase phase);
        super.connect_phase(phase);
        if (env_o.cfg_t == null) `uvm_fatal(get_name(), "hotjoin_test needs the target agent: +i3c_target=both|mem")
        env_o.cfg_t.offline = 1;
        env_o.scb_o.m_tgt.online = 0;
    endfunction

    task wait_hj(bit acked, string what);
        fork begin   // own process: the disable reaches only the threads forked here
            fork
                if (acked) wait (env_o.agt.drv.n_hj_ack >= 1);
                else       wait (env_o.agt.drv.n_hj_nack >= 1);
                begin wait_clks(20000); `uvm_error(get_name(), $sformatf("%s: no Hot-Join seen", what)) end
            join_any
            disable fork;
        end join
    endtask

    // GETPID at a, compared with the PID the target is built with
    task chk_pid(bit [6:0] a, bit [47:0] pid, string who);
        odve_i3c_item it;
        bit [47:0]    got = 0;
        ccc_dr(I3C_CCC_GETPID, a, it);
        foreach (it.data[i]) got = {got[39:0], it.data[i]};
        if (!it.ack || it.data.size() != 6 || got != pid)
            `uvm_error(get_name(), $sformatf("GETPID at 0x%02h (%s): ack=%0b, %0d byte(s), PID %012h, expected %012h",
                                             a, who, it.ack, it.data.size(), got, pid))
    endtask

    // registers 0..3 of the target at a: write v / read back and compare
    task wr4(bit [6:0] a, bit [7:0] v[4]);
        priv_wr(a, '{8'h00, v[0], v[1], v[2], v[3]});
    endtask
    task rd4(bit [6:0] a, bit [7:0] v[4], string who);
        odve_i3c_item it;
        priv_wr(a, '{8'h00});
        priv_rd(a, 4, it);
        if (it.data.size() != 4) `uvm_error(get_name(), $sformatf("read-back from 0x%02h (%s): %0d byte(s)", a, who, it.data.size()))
        else foreach (v[i]) if (it.data[i] != v[i])
            `uvm_error(get_name(), $sformatf("read-back from 0x%02h (%s): register %0d = 0x%02h, wrote 0x%02h", a, who, i, it.data[i], v[i]))
    endtask

    virtual task run_phase(uvm_phase phase);
        odve_i3c_item it;
        bit [6:0]     dut_da, tgt_da;
        i3c_tgt_model d = env_o.scb_o.m_dut, t = env_o.scb_o.m_tgt;
        super.run_phase(phase);
        phase.raise_objection(this);
        assign_all(pool);
        if (d != null) dut_da = d.da;
        env_o.cfg_t.offline = 0;
        env_o.scb_o.m_tgt.online = 1;

        env_o.cfg.hj_ack = 0;
        env_o.agt_t.slv_drv.request_hj();
        wait_hj(0, "NACKed Hot-Join");
        wait_clks(500);
        if (env_o.agt.drv.n_hj_nack != 1) `uvm_error(get_name(), "Hot-Join retried after a NACK")

        env_o.cfg.hj_ack = 1;
        env_o.agt_t.slv_drv.request_hj();
        wait_hj(1, "ACKed Hot-Join");

        entdaa(pool, it);
        if (it.daa_id.size() != 1 || !it.daa_ack[0]) begin
            `uvm_error(get_name(), $sformatf("ENTDAA after Hot-Join: %0d round(s), 1 ACKed expected", it.daa_id.size()))
            phase.drop_objection(this);
            return;
        end
        tgt_da = it.daa_da[0];
        if (it.daa_id[0] != {TGT_PID, TGT_BCR, TGT_DCR})
            `uvm_error(get_name(), $sformatf("ENTDAA after Hot-Join: ID %016h won, the joiner is %016h", it.daa_id[0], {TGT_PID, TGT_BCR, TGT_DCR}))
        if (!t.has_da || t.da != tgt_da)
            `uvm_error(get_name(), $sformatf("scoreboard: joiner at 0x%02h (has_da=%0b), ENTDAA gave 0x%02h", t.da, t.has_da, tgt_da))
        if (d != null) begin
            if (!d.has_da || d.da != dut_da)
                `uvm_error(get_name(), $sformatf("RTL target moved from 0x%02h to 0x%02h (has_da=%0b) across the Hot-Join ENTDAA", dut_da, d.da, d.has_da))
            if (tgt_da == dut_da)
                `uvm_error(get_name(), $sformatf("ENTDAA gave the joiner 0x%02h, the RTL target's address", tgt_da))
            chk_pid(dut_da, DUT_PID, "RTL target");
        end
        chk_pid(tgt_da, TGT_PID, "joiner");
        // different data to each, both written before either is read back
        if (d != null) wr4(dut_da, '{8'hA1, 8'hB2, 8'hC3, 8'hD4});
        wr4(tgt_da, '{8'h5E, 8'h4D, 8'h3C, 8'h2B});
        if (d != null) rd4(dut_da, '{8'hA1, 8'hB2, 8'hC3, 8'hD4}, "RTL target");
        rd4(tgt_da, '{8'h5E, 8'h4D, 8'h3C, 8'h2B}, "joiner");
        phase.drop_objection(this);
    endtask : run_phase
endclass : hotjoin_test
