// Bus reset in the middle of traffic, three times, each in another phase
// of a frame (counted in MDC rising edges from the start of its preamble:
// 32 preamble, ST 33-34, OP 35-36, PHYAD 37-41, REGAD 42-46, TA 47-48,
// data 49-64); rst_n falls 4 clocks (half an MDC period) after that edge:
//   0  header      C22 write, after edge 39 (inside PHYAD)
//   1  turnaround  C45 read-increment, after edge 47 (TA[1] sampled: the
//                  PHY is driving TA[0] - checked - and must let go)
//   2  data        C22 write, after edge 56 (half the data in)
// Before each reset every PHY/port gets non-reset state: C22 register 0 and
// 4..6, both MMDs' control, a RW-window register and an address register
// left at 1 (status). After it the same sequence goes on (the cut frame is
// handed back with aborted = 1) and reads everything back: reset values
// everywhere (C22 0 = BMCR_RST, the rest 0; a C45 read without an address
// frame reads register 0, which proves the address register is 0), then
// normal writes and reads. The scoreboard checks every frame against its
// model, which it resets on the reset edge; the test checks the reads
// directly as well, and that the cut frame was neither completed nor
// applied (its register reads the reset value).
class reset_test extends base_test;
    `uvm_component_utils(reset_test)

    function new(string name = "reset_test", uvm_component parent = null);
        super.new(name, parent);
    endfunction : new

    virtual task run_phase(uvm_phase phase);
        string    ph_name[3] = '{"header", "turnaround", "data"};
        int       ph_edge[3] = '{39, 47, 56};
        bit [4:0] devs[2]    = '{ODVE_MDIO_MMD_PMA, ODVE_MDIO_MMD_PCS};
        int unsigned n_abort0 = env_o.agt.drv.n_abort;
        super.run_phase(phase);
        phase.raise_objection(this);
        for (int p = 0; p < 3; p++) begin
            odve_mdio_base_seq s = odve_mdio_base_seq::type_id::create($sformatf("s%0d", p));
            odve_mdio_item     cut, chk[$], nrm[$];
            bit [15:0]         chk_exp[$], nrm_exp[$];
            bit [4:0]          ta    = env_o.cc_o.addrs[p % env_o.cc_o.addrs.size()];
            int unsigned       start = env_o.agt.drv.n_started;
            int                cut_i;
            // non-reset state everywhere
            foreach (env_o.cc_o.addrs[k]) begin
                bit [4:0] a = env_o.cc_o.addrs[k];
                s.c22_wr(a, 5'd0, 16'h0100 | 16'(p));
                for (int r = 4; r <= 6; r++) s.c22_wr(a, 5'(r), u16());
                foreach (devs[d]) begin
                    s.c45_addr(a, devs[d], 16'h0000);  s.c45_wr(a, devs[d], 16'h00A0 | 16'(d));
                    s.c45_addr(a, devs[d], 16'h8003);  s.c45_wr(a, devs[d], u16());
                    s.c45_addr(a, devs[d], 16'h0001);  // address register left at status
                end
            end
            // the frame the reset cuts
            cut_i = s.q.size();
            case (p)
                0: cut = s.push(ODVE_MDIO_C22_WR, ta, 5'd4, 16'hC0DE);
                1: cut = s.push(ODVE_MDIO_C45_RINC, ta, ODVE_MDIO_MMD_PCS);
                default: cut = s.push(ODVE_MDIO_C22_WR, ta, 5'd5, 16'hC0DE);
            endcase
            // after the reset: reset values
            foreach (env_o.cc_o.addrs[k]) begin
                bit [4:0] a = env_o.cc_o.addrs[k];
                chk.push_back(s.push(ODVE_MDIO_C22_RD, a, 5'd0));  chk_exp.push_back(ODVE_MDIO_BMCR_RST);
                for (int r = 4; r <= 6; r++) begin
                    chk.push_back(s.push(ODVE_MDIO_C22_RD, a, 5'(r)));  chk_exp.push_back(16'h0000);
                end
                foreach (devs[d]) begin
                    chk.push_back(s.push(ODVE_MDIO_C45_RD, a, devs[d]));  chk_exp.push_back(16'h0000);   // address 0: control
                    s.c45_addr(a, devs[d], 16'h8003);
                    chk.push_back(s.push(ODVE_MDIO_C45_RD, a, devs[d]));  chk_exp.push_back(16'h0000);
                end
            end
            // and normal traffic again
            foreach (env_o.cc_o.addrs[k]) begin
                bit [4:0]  a = env_o.cc_o.addrs[k];
                bit [15:0] v = u16();
                s.c22_wr(a, 5'd4, v);
                nrm.push_back(s.push(ODVE_MDIO_C22_RD, a, 5'd4));  nrm_exp.push_back(v);
                foreach (devs[d]) begin
                    v = u16();
                    s.c45_addr(a, devs[d], 16'h8000);  s.c45_wr(a, devs[d], v);
                    nrm.push_back(s.push(ODVE_MDIO_C45_RINC, a, devs[d]));  nrm_exp.push_back(v);
                    nrm.push_back(s.push(ODVE_MDIO_C45_RD, a, devs[d]));    nrm_exp.push_back(16'h0000);   // 8001, never written
                end
            end
            fork
                run_seq(s);
                begin
                    wait (env_o.agt.drv.n_started == start + cut_i + 1);
                    repeat (ph_edge[p]) @(posedge env_o.cfg.vif.mdc);
                    repeat (4) @(posedge env_o.cfg.vif.clk);
                    if (p == 1 && (env_o.cfg.vif.dut_oe | env_o.cfg.vif.phy_oe) !== 1'b1)
                        `uvm_error(get_name(), "turnaround reset: the PHY is not driving TA[0] when the reset comes")
                    `uvm_info(get_name(), $sformatf("bus reset in the %s of %s", ph_name[p], cut.convert2string()), UVM_LOW)
                    pulse_reset();
                    if (env_o.cfg.vif.mdio !== 1'b1 || env_o.cfg.vif.dut_oe !== 1'b0 || env_o.cfg.vif.phy_oe !== 1'b0)
                        `uvm_error(get_name(), $sformatf("after the reset MDIO is not released: mdio=%b dut_oe=%b phy_oe=%b",
                                                         env_o.cfg.vif.mdio, env_o.cfg.vif.dut_oe, env_o.cfg.vif.phy_oe))
                end
            join
            if (!cut.aborted)
                `uvm_error(get_name(), $sformatf("the frame cut by the reset was not reported aborted: %s", cut.convert2string()))
            foreach (chk[i]) expect_rd(chk[i], 1, chk_exp[i]);
            foreach (nrm[i]) expect_rd(nrm[i], 1, nrm_exp[i]);
        end
        if (env_o.agt.drv.n_abort - n_abort0 != 3)
            `uvm_error(get_name(), $sformatf("%0d frames aborted by the resets, 3 expected", env_o.agt.drv.n_abort - n_abort0))
        phase.drop_objection(this);
    endtask : run_phase

    virtual function void check_phase(uvm_phase phase);
        super.check_phase(phase);
        if (env_o.scb_o.n_reset != 3 || env_o.agt.mon.n_abort != 3)
            `uvm_error(get_name(), $sformatf("scoreboard saw %0d resets, monitor discarded %0d partial frames; 3 / 3 expected",
                                             env_o.scb_o.n_reset, env_o.agt.mon.n_abort))
    endfunction
endclass : reset_test
