// 10-bit selection across repeated STARTs (UM10204 3.1.11): a target
// addressed with its 10-bit write address stays selected - and answers the
// read header 1111 0XX 1 after Sr with A3 - only until STOP or until an Sr
// is followed by a different target address. Multi-segment I2C_RAW
// transfers, each address byte's acknowledge checked here (item.aack) and,
// independently, by the scoreboard's per-segment replay:
//   1  same target: W, Sr R, Sr R                           A3 A3
//   2  Sr + another 7-bit target, the own 7-bit address,
//      the general call, then Sr + read header              NACK
//   3  Sr + another 10-bit target sharing a9..a8 (A1 from
//      both), then Sr + read header: only the last one      A3 from the other
//      (and the mirror case)
//   4  Sr + 10-bit write header with a low byte nobody has   A1, A2 NACK, A3 NACK
//   5  STOP, then START + read header (isolated)            NACK
//   6  Sr + 10-bit header with other a9..a8                 NACK, A3 NACK
//   7  Sr + read header with other a9..a8, Sr + own header  NACK, NACK
//   8  Sr + 7-bit read of the same device, Sr + header R    NACK
// With +i2c_slave=multi the second target (slave agent at TGT2_ADDR7 /
// TGT2_ADDR10, registers loaded with the complement of the DUT's) is on the
// bus: a wrong A3 there makes both transmit and corrupts the data read.
// Alone (dut, seq) the other addresses are simply absent. REQ-I2C-007, 019.
class i2c_sel10_test extends base_test;
    `uvm_component_utils(i2c_sel10_test)

    bit multi;

    function new(string name = "i2c_sel10_test", uvm_component parent = null);
        super.new(name, parent);
    endfunction : new

    function void expect_aack(string what, odve_i2c_item it, bit exp[$]);
        string g = "", e = "";
        foreach (it.aack[i]) g = {g, it.aack[i] ? "A" : "N"};
        foreach (exp[i]) e = {e, exp[i] ? "A" : "N"};
        if (g != e) `uvm_error(get_name(), $sformatf("case %s: address acknowledges %s, expected %s: %s", what, g, e, it.convert2string()))
    endfunction

    virtual task run_phase(uvm_phase phase);
        odve_i2c_item it;
        odve_i2c_seg  q[$];
        bit [7:0]     d[$], d2[$];
        bit [9:0]     t1, t2;
        bit           m;
        super.run_phase(phase);
        phase.raise_objection(this);
        multi = env_o.cc_o.slave == "multi";
        m  = multi;
        t1 = TGT_ADDR10;
        t2 = TGT2_ADDR10;

        // registers 0..14 (15 is CTRL); the second target gets the complement
        rand_bytes(d, 15);
        wr_regs(0, d);
        foreach (d[i]) d2.push_back(~d[i]);
        it = mk(I2C_WRITE, 10'(TGT2_ADDR7));
        it.wdata.push_back(8'h00);
        foreach (d2[i]) it.wdata.push_back(d2[i]);
        xfer(it);

        // 1: same target, legal read headers after Sr
        q = '{seg('{hdr10(t1, 0), t1[7:0]}, '{8'h04}), seg('{hdr10(t1, 1)}, none, 3), seg('{hdr10(t1, 1)}, none, 2)};
        raw(q, it); expect_aack("1", it, '{1, 1, 1, 1});
        // 2: another 7-bit address in between
        q = '{seg('{hdr10(t1, 0), t1[7:0]}, '{8'h00}), seg('{a7(TGT2_ADDR7, 0)}, '{8'h01}), seg('{hdr10(t1, 1)}, none, 2)};
        raw(q, it); expect_aack("2a", it, '{1, 1, m, 0});
        q = '{seg('{hdr10(t1, 0), t1[7:0]}), seg('{a7(TGT_ADDR7, 0)}, '{8'h02}), seg('{hdr10(t1, 1)}, none, 2)};
        raw(q, it); expect_aack("2b", it, '{1, 1, 1, 0});
        q = '{seg('{hdr10(t1, 0), t1[7:0]}), seg('{8'h00}), seg('{hdr10(t1, 1)}, none, 1)};
        raw(q, it); expect_aack("2c", it, '{1, 1, 1, 0});
        // 3: another 10-bit target with the same a9..a8
        q = '{seg('{hdr10(t1, 0), t1[7:0]}, '{8'h02}), seg('{hdr10(t2, 0), t2[7:0]}, '{8'h03}), seg('{hdr10(t2, 1)}, none, 4)};
        raw(q, it); expect_aack("3a", it, '{1, 1, 1, m, m});
        q = '{seg('{hdr10(t2, 0), t2[7:0]}, '{8'h05}), seg('{hdr10(t1, 0), t1[7:0]}, '{8'h06}), seg('{hdr10(t1, 1)}, none, 4)};
        raw(q, it);
        if (m) expect_aack("3b", it, '{1, 1, 1, 1, 1});
        else   expect_aack("3b", it, '{1, 0, 1, 1, 1});
        // 4: a 10-bit write header whose low byte nobody has
        q = '{seg('{hdr10(t1, 0), t1[7:0]}, '{8'h07}), seg('{hdr10(t1, 0), 8'hA7}), seg('{hdr10(t1, 1)}, none, 1)};
        raw(q, it); expect_aack("4", it, '{1, 1, 1, 0, 0});
        // 5: STOP ends the selection; a read header right after START addresses nobody
        q = '{seg('{hdr10(t1, 0), t1[7:0]}, '{8'h08})};
        raw(q, it); expect_aack("5a", it, '{1, 1});
        q = '{seg('{hdr10(t1, 1)}, none, 1)};
        raw(q, it); expect_aack("5b", it, '{0});
        // 6: a 10-bit write header with other a9..a8
        q = '{seg('{hdr10(t1, 0), t1[7:0]}), seg('{hdr10(10'h1A5, 0), 8'hA5}), seg('{hdr10(t1, 1)}, none, 1)};
        raw(q, it); expect_aack("6", it, '{1, 1, 0, 0});
        // 7: a read header with other a9..a8, then the own one
        q = '{seg('{hdr10(t1, 0), t1[7:0]}), seg('{hdr10(10'h3A5, 1)}, none, 1), seg('{hdr10(t1, 1)}, none, 1)};
        raw(q, it); expect_aack("7", it, '{1, 1, 0, 0});
        // 8: the same device over its 7-bit address in between
        q = '{seg('{hdr10(t1, 0), t1[7:0]}, '{8'h09}), seg('{hdr10(t1, 1)}, none, 2), seg('{a7(TGT_ADDR7, 1)}, none, 2), seg('{hdr10(t1, 1)}, none, 1)};
        raw(q, it); expect_aack("8", it, '{1, 1, 1, 1, 0});

        // every register of both targets still as the scoreboard expects
        rd_regs(0, 16, 1);
        it = mk(I2C_WRITE_READ, TGT2_ADDR10, 1);
        it.wdata.push_back(8'h00);
        it.nrd = 16;
        xfer(it);
        phase.drop_objection(this);
    endtask : run_phase
endclass : i2c_sel10_test
