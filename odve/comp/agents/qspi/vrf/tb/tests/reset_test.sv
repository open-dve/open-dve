// Bus reset (rst_n) in the middle of traffic (REQ-QSPI-037), six times:
//   1  inside the instruction of a QPI 9Fh (QE set, QPI mode before it)
//   2  inside the address of an SPI 03h
//   3  inside the write data of a page program (WEL set)
//   4  inside the read data of a quad output read 6Bh (QE set)
//   5  while a page program runs (BUSY, no frame on the bus)
//   6  while a sector erase runs (the RTL flash has erased part of it)
// What each side does (README "Bus reset"): the master drops its frame
// (item rst_cut = 1, checked here), the monitor discards the partial frame
// and sends the scoreboard a reset marker, the flash (RTL or slave agent)
// returns to its reset state: BUSY = WEL = QE = 0, SPI mode, array kept; a
// cut frame is not executed; the bytes of an operation cut while BUSY are
// undefined and the scoreboard does not compare them until erased.
// After every reset the test reads status 1 / 2 and the JEDEC ID in SPI
// mode (reset values, checked here and by the scoreboard), then normal
// traffic - reads of kept data, program and erase - checked by the scoreboard.
class reset_test extends base_test;
    `uvm_component_utils(reset_test)
    int unsigned n_cut = 0, n_state = 0;

    function new(string name = "reset_test", uvm_component parent = null);
        super.new(name, parent);
    endfunction : new

    // send `it`, pulse the bus reset after `clks` rising sclk edges of its frame
    task cut(odve_qspi_base_seq s, odve_qspi_item it, int unsigned clks);
        virtual odve_qspi_if vif = env_o.cfg.vif;
        fork
            s.send(it);
            begin
                wait (vif.cs_n === 1'b0);
                repeat (clks) @(posedge vif.sclk);
                @(posedge vif.clk);
                pulse_reset();
            end
        join
        if (!it.rst_cut) `uvm_error(get_name(), $sformatf("%s: the reset hit it, but the master did not report it cut", it.convert2string()))
        else n_cut++;
    endtask

    // the flash's reset state, seen from the bus
    task check_state(odve_qspi_base_seq s);
        bit [7:0] d[$];
        if (env_o.cfg.bus.qpi) `uvm_error(get_name(), "the bus is still in QPI mode after the reset")
        s.rd_reg(QSPI_RDSR1, 1, d);
        if (d[0] !== 8'h00) `uvm_error(get_name(), $sformatf("status 1 = %02h after reset, expected 00h (BUSY, WEL clear)", d[0]))
        s.rd_reg(QSPI_RDSR2, 1, d);
        if (d[0] !== 8'h00) `uvm_error(get_name(), $sformatf("status 2 = %02h after reset, expected 00h (QE clear)", d[0]))
        s.rd_reg(QSPI_RDID, 3, d);
        if (d[1] !== 8'h40) `uvm_error(get_name(), $sformatf("JEDEC type %02h after reset, expected 40h (SPI mode)", d[1]))
        n_state++;
    endtask

    task wait_cycles(int unsigned n);
        repeat (n) @(posedge env_o.cfg.vif.clk);
    endtask

    virtual task run_phase(uvm_phase phase);
        odve_qspi_base_seq s = fs("rst");
        odve_qspi_item     it;
        bit [7:0] d[$], w[$];
        super.run_phase(phase);
        phase.raise_objection(this);
        rnd(64, w); s.page_program(QSPI_PP, 24'h000000, w);
        s.write_sr2(8'h02);
        s.enter_qpi();
        // 1: instruction phase, QPI
        it = s.new_item(QSPI_RDID); it.nrd = 3; cut(s, it, 1);
        check_state(s);
        s.read(QSPI_READ, 24'h000000, 64, d);                         // array kept
        // 2: address phase
        it = s.new_item(QSPI_READ); it.addr = 24'h000020; it.nrd = 8; cut(s, it, 8 + 10);
        check_state(s);
        s.read(QSPI_FREAD, 24'h000010, 32, d);
        // 3: write data of a page program: not executed
        s.op(QSPI_WREN);
        it = s.new_item(QSPI_PP); it.addr = 24'h000200; rnd(16, it.wdata); cut(s, it, 8 + 24 + 8 * 5 + 3);
        check_state(s);
        s.read(QSPI_READ, 24'h000200, 16, d);                         // still erased
        // 4: read data of 6Bh
        s.write_sr2(8'h02);
        it = s.new_item(QSPI_QOR); it.addr = 24'h000000; it.nrd = 32; cut(s, it, 8 + 24 + 8 + 2 * 10 + 1);
        check_state(s);
        s.read(QSPI_QOR, 24'h000000, 4, d);                           // ignored: QE cleared by the reset
        s.read(QSPI_DOR, 24'h000000, 64, d);
        // 5: page program running
        s.op(QSPI_WREN);
        it = s.new_item(QSPI_PP); it.addr = 24'h000300; rnd(256, it.wdata); s.send(it);
        wait_cycles(100);                                             // the RTL flash has programmed ~100 of the 256 bytes
        pulse_reset();
        check_state(s);
        s.read(QSPI_READ, 24'h000300, 256, d);                        // undefined: not compared
        s.erase(24'h000000);                                          // known again
        s.read(QSPI_READ, 24'h000000, 1024, d);
        rnd(32, w); s.page_program(QSPI_PP, 24'h000300, w);
        s.read(QSPI_READ, 24'h000300, 32, d);
        // 6: sector erase running; the RTL flash erases a byte per cycle, so
        // data near the sector's end survives the cut there (not in the model)
        rnd(16, w); s.page_program(QSPI_PP, 24'h001F00, w);
        s.op(QSPI_WREN);
        it = s.new_item(QSPI_SE); it.addr = 24'h001000; s.send(it);
        wait_cycles(1000);
        pulse_reset();
        check_state(s);
        s.read(QSPI_READ, 24'h001000, 64, d);                         // undefined: not compared
        s.read(QSPI_READ, 24'h001F00, 16, d);
        s.erase(24'h001000);
        s.read(QSPI_READ, 24'h001000, 64, d);
        s.read(QSPI_READ, 24'h001F00, 16, d);
        rnd(16, w); s.page_program(QSPI_PP, 24'h001100, w);
        s.read(QSPI_READ, 24'h001100, 16, d);
        phase.drop_objection(this);
    endtask : run_phase

    virtual function void check_phase(uvm_phase phase);
        scb sb = env_o.scb_o;
        super.check_phase(phase);
        if (n_cut != 4)   `uvm_error(get_name(), $sformatf("%0d frames reported cut by the master, expected 4", n_cut))
        if (n_state != 6) `uvm_error(get_name(), $sformatf("reset state checked %0d times, expected 6", n_state))
        if (env_o.agt.mon.n_resets != 6 || env_o.agt.mon.n_rst_cut != 4)
            `uvm_error(get_name(), $sformatf("monitor saw %0d resets, %0d inside a frame; expected 6 and 4", env_o.agt.mon.n_resets, env_o.agt.mon.n_rst_cut))
        if (sb.n_resets != 6) `uvm_error(get_name(), $sformatf("scoreboard flushed %0d times, expected 6", sb.n_resets))
        if (sb.n_undef_set == 0 || sb.n_undef == 0)
            `uvm_error(get_name(), $sformatf("no bytes left undefined by a cut operation (%0d) or none read (%0d)", sb.n_undef_set, sb.n_undef))
        if (env_o.agt_s != null && env_o.agt_s.slv_drv.n_resets != 6)
            `uvm_error(get_name(), $sformatf("slave agent saw %0d resets, expected 6", env_o.agt_s.slv_drv.n_resets))
        `uvm_info(get_name(), $sformatf("6 resets (4 inside frames, 2 during BUSY), %0d undefined bytes skipped", sb.n_undef), UVM_LOW)
    endfunction
endclass : reset_test
