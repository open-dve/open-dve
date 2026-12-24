// Clause 45 post-read-increment-address: fill the RW window, set the address
// once and read it back as a block with OP=10; the address register must
// end one past the window (a plain read there returns 0, unimplemented).
// Then the top of the address space (IEEE 802.3-2005 45.3: "For the case
// where the MMD's address register contains 65 535, the MMD shall not
// increment the address register"). The address register is not readable,
// so it is observed through what each read returns: register 0 (control) is
// first set to 00A5 and register 1 is the nonzero status, while FFFE/FFFF
// read 0. Expected, per port and MMD (written out here, not computed by the
// shared odve_mdio_phy_model the scoreboard uses):
//   address FFFE, read-increment -> reads FFFE (0000), address FFFF
//   address FFFF, read-increment -> reads FFFF (0000), address FFFF
//   address FFFF, read-increment -> reads FFFF (0000), address FFFF
//   address FFFF, ordinary read  -> reads FFFF (0000), address FFFF
//   address FFFF, read-increment -> reads FFFF (0000)  (still FFFF after the read)
//   address frame 0000, read     -> 00A5 (the marker a wrap would have hit)
// An address register that wraps to 0000 reads 00A5 at the third access.
class c45_rinc_test extends base_test;
    `uvm_component_utils(c45_rinc_test)

    function new(string name = "c45_rinc_test", uvm_component parent = null);
        super.new(name, parent);
    endfunction : new

    virtual task run_phase(uvm_phase phase);
        odve_mdio_base_seq s = odve_mdio_base_seq::type_id::create("s");
        bit [4:0]  devs[2] = '{ODVE_MDIO_MMD_PMA, ODVE_MDIO_MMD_PCS};
        bit [15:0] v[ODVE_MDIO_NRW45];
        odve_mdio_item blk[$], after[$], top[$];
        bit [15:0]     top_exp[$];
        super.run_phase(phase);
        phase.raise_objection(this);
        foreach (env_o.cc_o.addrs[k]) begin
            bit [4:0] a = env_o.cc_o.addrs[k];
            foreach (devs[d]) begin
                for (int i = 0; i < ODVE_MDIO_NRW45; i++) begin
                    v[i] = u16();
                    s.c45_addr(a, devs[d], 16'h8000 + 16'(i));
                    s.c45_wr(a, devs[d], v[i]);
                end
                s.c45_addr(a, devs[d], 16'h8000);
                for (int i = 0; i < ODVE_MDIO_NRW45; i++) begin
                    blk.push_back(s.push(ODVE_MDIO_C45_RINC, a, devs[d]));
                    blk[$].data = v[i];      // the expectation, overwritten by the read
                end
                after.push_back(s.push(ODVE_MDIO_C45_RD, a, devs[d]));
                // top of the address space: saturation at FFFF
                s.c45_addr(a, devs[d], 16'h0000);  s.c45_wr(a, devs[d], 16'h00A5);
                s.c45_addr(a, devs[d], 16'hFFFE);
                top.push_back(s.push(ODVE_MDIO_C45_RINC, a, devs[d]));  top_exp.push_back(16'h0000); // FFFE -> FFFF
                top.push_back(s.push(ODVE_MDIO_C45_RINC, a, devs[d]));  top_exp.push_back(16'h0000); // FFFF -> FFFF
                top.push_back(s.push(ODVE_MDIO_C45_RINC, a, devs[d]));  top_exp.push_back(16'h0000); // FFFF -> FFFF (wrap: 00A5)
                top.push_back(s.push(ODVE_MDIO_C45_RD,   a, devs[d]));  top_exp.push_back(16'h0000); // FFFF (wrap: status)
                top.push_back(s.push(ODVE_MDIO_C45_RINC, a, devs[d]));  top_exp.push_back(16'h0000); // still FFFF
                s.c45_addr(a, devs[d], 16'h0000);
                top.push_back(s.push(ODVE_MDIO_C45_RD,   a, devs[d]));  top_exp.push_back(16'h00A5); // the marker is there
            end
        end
        begin
            bit [15:0] e[$];
            foreach (blk[i]) e.push_back(blk[i].data);
            run_seq(s);
            foreach (blk[i])   expect_rd(blk[i], 1, e[i]);
            foreach (after[i]) expect_rd(after[i], 1, 16'h0);
            foreach (top[i])   expect_rd(top[i], 1, top_exp[i]);
        end
        phase.drop_objection(this);
    endtask : run_phase
endclass : c45_rinc_test
