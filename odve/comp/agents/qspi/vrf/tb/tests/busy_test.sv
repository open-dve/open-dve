// While a program / erase / status write runs: status 1 shows BUSY and WEL,
// status 2 stays readable, a read and a second program are ignored (the
// scoreboard requires every flash enable off during the ignored read), a
// long status read sees BUSY fall within the frame, and WEL is clear after.
// Operations also end without any status poll: after a program and an erase
// the test only waits past their duration, then the next commands must be
// taken. The scoreboard predicts BUSY from time (scb.sv); check_phase
// requires that it judged status bytes on both sides of an operation's end
// and operations that ended unpolled.
class busy_test extends base_test;
    `uvm_component_utils(busy_test)
    function new(string name = "busy_test", uvm_component parent = null);
        super.new(name, parent);
    endfunction : new

    task ignored_read(odve_qspi_base_seq s, bit [7:0] cmd);
        bit [7:0] d[$];
        s.read(cmd, 24'h000010, 4, d);
    endtask

    // let an operation of `d` cycles end with no status poll
    task wait_op(int unsigned d);
        repeat (d + env_o.scb_o.busy_late + 64) @(posedge env_o.cfg.vif.clk);
    endtask

    virtual task run_phase(uvm_phase phase);
        odve_qspi_base_seq s = fs("busy");
        odve_qspi_item     it;
        bit [7:0] d[$], w[$];
        bit [7:0] sr;
        super.run_phase(phase);
        phase.raise_objection(this);
        rnd(64, w); s.page_program(QSPI_PP, 24'h000000, w);
        // program, then poke it while busy
        s.op(QSPI_WREN);
        it = s.new_item(QSPI_PP); it.addr = 24'h000100; rnd(256, it.wdata); s.send(it);
        // all of these within tPP = 1500 cycles (the scoreboard predicts BUSY by time)
        s.rd_reg(QSPI_RDSR1, 2, d);
        s.rd_reg(QSPI_RDSR2, 1, d);
        s.op(QSPI_WRDI);                                                               // ignored: busy
        ignored_read(s, QSPI_READ);
        it = s.new_item(QSPI_PP); it.addr = 24'h000200; rnd(1, it.wdata); s.send(it);    // ignored: busy
        s.wait_ready(sr);
        s.read(QSPI_READ, 24'h000100, 300, d);
        // erase, one long status read that sees BUSY fall
        s.op(QSPI_WREN);
        it = s.new_item(QSPI_SE); it.addr = 24'h000000; s.send(it);
        ignored_read(s, QSPI_FREAD);
        s.rd_reg(QSPI_RDSR1, 700, d);
        s.rd_reg(QSPI_RDSR1, 1, d);
        s.read(QSPI_READ, 24'h000000, 300, d);
        // status write busy time
        s.op(QSPI_WREN);
        it = s.new_item(QSPI_WRSR2); it.wdata.push_back(8'h02); s.send(it);
        s.rd_reg(QSPI_RDSR1, 1, d);
        s.wait_ready(sr);
        s.rd_reg(QSPI_RDSR2, 1, d);
        // in QPI
        s.enter_qpi();
        s.op(QSPI_WREN);
        it = s.new_item(QSPI_PP); it.addr = 24'h000400; rnd(32, it.wdata); s.send(it);
        ignored_read(s, QSPI_QIOR);
        s.wait_ready(sr);
        s.read(QSPI_FREAD, 24'h000400, 32, d);
        s.exit_qpi();
        // no polling: the operation ends by itself, the next command is taken
        s.op(QSPI_WREN);
        it = s.new_item(QSPI_PP); it.addr = 24'h000500; rnd(8, it.wdata); s.send(it);
        wait_op(env_o.cfg.tpp);
        s.read(QSPI_READ, 24'h000500, 8, d);                                           // taken, programmed data
        s.rd_reg(QSPI_RDSR1, 1, d);                                                    // idle, WEL clear
        s.op(QSPI_WREN);
        it = s.new_item(QSPI_SE); it.addr = 24'h000000; s.send(it);
        wait_op(env_o.cfg.tse);
        s.op(QSPI_WREN);                                                               // taken: WEL set again
        it = s.new_item(QSPI_PP); it.addr = 24'h000010; rnd(4, it.wdata); s.send(it);
        s.wait_ready(sr);
        s.read(QSPI_READ, 24'h000000, 32, d);
        phase.drop_objection(this);
    endtask : run_phase

    virtual function void check_phase(uvm_phase phase);
        super.check_phase(phase);
        if (env_o.scb_o.n_st_busy == 0)  `uvm_error(get_name(), "no status byte was required to show BUSY")
        if (env_o.scb_o.n_st_done == 0)  `uvm_error(get_name(), "no status byte was required to show BUSY clear after an operation")
        if (env_o.scb_o.n_unpolled != 2) `uvm_error(get_name(), $sformatf("%0d operation(s) ended without a status poll, expected 2", env_o.scb_o.n_unpolled))
    endfunction
endclass : busy_test
