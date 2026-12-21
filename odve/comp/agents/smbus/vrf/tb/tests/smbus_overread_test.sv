// Reading past the PEC (PMBus 1.3.1 Part II 10.8.6, which the shared
// SMBus target engine implements): when the host ACKs the PEC and keeps
// clocking, the device returns FFh for every further byte, however many -
// its byte counters must not wrap back into the response (256 bytes past
// the start of the response is where an 8-bit counter would). Over-reads of
// 3, 255, 256, 257 and 512 bytes after Read Byte, and long ones after Read
// Word, Block Read, Process Call and Receive Byte; every excess byte must
// be FFh (checked here and by the scoreboard), the response and its PEC
// must be right, the SMBus device reports nothing (its STATUS has no bit
// for it: still 80h, SMBALERT# released) and the next messages are
// answered normally. REQ-SMB-021.
class smbus_overread_test extends base_test;
    `uvm_component_utils(smbus_overread_test)

    function new(string name = "smbus_overread_test", uvm_component parent = null);
        super.new(name, parent);
    endfunction : new

    task over(odve_smbus_proto_e p, bit [7:0] cmd, int unsigned n, bit pec, bit [7:0] w[$] = none);
        odve_smbus_item m = mk(p, cmd, pec);
        bit [7:0] st;
        int unsigned nbad = 0;
        m.wdata    = w;
        m.extra_rd = n;
        send(m);
        if (!m.ack || !m.pec_present || !m.pec_ok)
            `uvm_error(get_name(), {"over-read: response not ACKed or PEC wrong: ", m.convert2string()})
        if (m.rd_excess.size() != (pec ? n : n - 1))
            `uvm_error(get_name(), $sformatf("over-read of %0d: %0d bytes past the PEC, expected %0d", n, m.rd_excess.size(), pec ? n : n - 1))
        foreach (m.rd_excess[i]) begin
            if (m.rd_excess[i] !== 8'hFF) begin
                if (nbad < 4) `uvm_error(get_name(), $sformatf("%s after cmd %02h: byte %0d past the PEC = 0x%02h, expected FFh", odve_smbus_proto_str(p), cmd, i, m.rd_excess[i]))
                nbad++;
            end
        end
        if (nbad > 4) `uvm_error(get_name(), $sformatf("%0d bytes past the PEC were not FFh", nbad))
        // nothing reported, nothing alerted, the device answers normally
        get_status(st);
        if (st !== 8'h80) `uvm_error(get_name(), $sformatf("STATUS 0x%02h after an over-read, expected 80h", st))
        settle();
        if (alert_line()) `uvm_error(get_name(), "SMBALERT# asserted after an over-read")
    endtask

    virtual task run_phase(uvm_phase phase);
        bit [7:0] d[$];
        int unsigned lens[$];
        super.run_phase(phase);
        phase.raise_objection(this);
        rand_bytes(d, 1); msg(SMB_WRITE_BYTE, 8'h03, d, 1);
        rand_bytes(d, 2); msg(SMB_WRITE_WORD, 8'h11, d, 1);
        rand_bytes(d, 7); msg(SMB_BLOCK_WRITE, 8'h30, d, 1);

        lens = '{3, 255, 256, 257, 512};
        foreach (lens[i]) over(SMB_READ_BYTE, 8'h03, lens[i], 1);
        over(SMB_READ_BYTE, 8'h03, 300, 0);           // without PEC: the first extra byte is the PEC
        over(SMB_READ_WORD, 8'h11, 257, 1);
        over(SMB_BLOCK_READ, 8'h30, 256, 1);
        rand_bytes(d, 2); over(SMB_PROC_CALL, 8'h20, 258, 1, d);
        over(SMB_RECV_BYTE, 8'h00, 256, 1);

        // recovery: ordinary traffic, checked by the scoreboard
        msg(SMB_READ_BYTE, 8'h03, none, 1);
        msg(SMB_READ_WORD, 8'h11, none, 1);
        msg(SMB_BLOCK_READ, 8'h30, none, 0);
        phase.drop_objection(this);
    endtask : run_phase

    virtual function void check_phase(uvm_phase phase);
        super.check_phase(phase);
        if (env_o.agt.mon.n_over != 10)
            `uvm_error(get_name(), $sformatf("monitor saw %0d over-reads, expected 10", env_o.agt.mon.n_over))
    endfunction
endclass : smbus_overread_test
