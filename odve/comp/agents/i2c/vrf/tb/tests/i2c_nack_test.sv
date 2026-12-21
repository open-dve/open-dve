// NACK cases (UM10204 3.1.6): absent 7-bit address (write and read), absent
// 10-bit address (header mismatch: A1 NACK; low byte mismatch: A1 ACK then
// A2 NACK - the acknowledge of every address byte is checked, not one flag),
// a 10-bit read with an absent low byte, a raw 10-bit read header right
// after START (I2C_RAW: nothing precedes it, so nobody may answer, 3.1.11),
// register pointers out of range (data NACK), and normal traffic in between
// to show the target recovered. REQ-I2C-003, 007, 008.
class i2c_nack_test extends base_test;
    `uvm_component_utils(i2c_nack_test)

    function new(string name = "i2c_nack_test", uvm_component parent = null);
        super.new(name, parent);
    endfunction : new

    // the acknowledge of every address byte (A, or A1 A2 [A3] for 10-bit),
    // then whether a written byte was NACKed
    task expect_ack(odve_i2c_item it, bit aack[$], bit wr_nack);
        string g = "", e = "";
        foreach (it.aack[i]) g = {g, it.aack[i] ? "A" : "N"};
        foreach (aack[i]) e = {e, aack[i] ? "A" : "N"};
        if (g != e || it.wr_nack != wr_nack)
            `uvm_error(get_name(), $sformatf("%s: address acknowledges %s, expected %s%s", it.convert2string(), g, e, wr_nack ? " and a data NACK" : ""))
    endtask

    virtual task run_phase(uvm_phase phase);
        odve_i2c_item it;
        bit [7:0] d[$];
        super.run_phase(phase);
        phase.raise_objection(this);
        rand_bytes(d, 2);
        wr_regs(0, d);

        it = mk(I2C_WRITE, 10'h051);           it.wdata = '{8'h00, 8'h11};  xfer(it); expect_ack(it, '{0}, 0);
        it = mk(I2C_READ, 10'h033);            it.nrd = 2;                   xfer(it); expect_ack(it, '{0}, 0);
        it = mk(I2C_WRITE_READ, 10'h05F);      it.wdata = '{8'h00}; it.nrd = 1; xfer(it); expect_ack(it, '{0}, 0);
        it = mk(I2C_WRITE, 10'h1A5, 1);        it.wdata = '{8'h00};          xfer(it); expect_ack(it, '{0}, 0);     // header 11110_01: A1 NACK
        it = mk(I2C_WRITE, 10'h2A6, 1);        it.wdata = '{8'h00};          xfer(it); expect_ack(it, '{1, 0}, 0);  // low byte: A1 ACK, A2 NACK
        it = mk(I2C_READ, 10'h2A6, 1);         it.nrd = 1;                   xfer(it); expect_ack(it, '{1, 0}, 0);  // 10-bit read: stops at A2
        it = mk(I2C_WRITE_READ, TGT_ADDR10, 1); it.wdata = '{8'h00}; it.nrd = 1; xfer(it); expect_ack(it, '{1, 1, 1}, 0);
        it = mk(I2C_RAW, 10'h000);             it.segs = '{seg('{hdr10(TGT_ADDR10, 1)}, none, 1)};
                                                                             xfer(it); expect_ack(it, '{0}, 0);     // isolated read header: no A3
        it = mk(I2C_WRITE, 10'(TGT_ADDR7));    it.wdata = '{8'h10, 8'h55};   xfer(it); expect_ack(it, '{1}, 1);     // pointer 16
        it = mk(I2C_WRITE_READ, 10'(TGT_ADDR7)); it.wdata = '{8'hFF}; it.nrd = 1; xfer(it); expect_ack(it, '{1}, 1);
        it = mk(I2C_WRITE, TGT_ADDR10, 1);     it.wdata = '{8'h80};          xfer(it); expect_ack(it, '{1, 1}, 1);
        rd_regs(0, 2);
        rd_regs(0, 2, 1);
        phase.drop_objection(this);
    endtask : run_phase
endclass : i2c_nack_test
