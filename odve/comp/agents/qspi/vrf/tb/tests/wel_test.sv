// WEL on its own (REQ-QSPI-035): status 1 read idle, after an array read,
// after WREN, during a page program (BUSY), when it ends and after it,
// around WRDI. The scoreboard judges WEL in every status byte separately
// from BUSY (QSPI_SCB_WEL vs QSPI_SCB_BUSY).
// With +qspi_wel_fault=early|stuck|spurious the slave agent's flash model
// gets WEL wrong on purpose (cc.sv; mem or seq slave only): the test then
// demotes and counts QSPI_SCB_WEL and requires that the scoreboard reported
// that fault and only that one - its own class counter, no other WEL class,
// and no QSPI_SCB_BUSY (any other error stays an error). Without a fault
// no WEL report may happen and WEL must have been judged.
class wel_test extends base_test;
    `uvm_component_utils(wel_test)
    expect_catcher ec;

    function new(string name = "wel_test", uvm_component parent = null);
        super.new(name, parent);
    endfunction : new

    virtual function void connect_phase(uvm_phase phase);
        super.connect_phase(phase);
        ec = new("ec");
        if (env_o.cc_o.wel_fault != ODVE_QSPI_WEL_NONE) ec.expect_id("QSPI_SCB_WEL");
        uvm_report_cb::add(null, ec);
    endfunction

    virtual task run_phase(uvm_phase phase);
        odve_qspi_base_seq s = fs("wel");
        odve_qspi_item     it;
        bit [7:0] d[$];
        bit [7:0] sr;
        super.run_phase(phase);
        phase.raise_objection(this);
        s.rd_reg(QSPI_RDSR1, 1, d);                                   // idle: WEL 0
        s.read(QSPI_READ, 24'h000000, 4, d);
        s.rd_reg(QSPI_RDSR1, 1, d);                                   // spurious: WEL set by the read
        s.op(QSPI_WRDI);
        s.rd_reg(QSPI_RDSR1, 1, d);
        s.op(QSPI_WREN);
        s.rd_reg(QSPI_RDSR1, 1, d);                                   // WEL 1
        it = s.new_item(QSPI_PP); it.addr = 24'h000100; rnd(16, it.wdata); s.send(it);
        s.rd_reg(QSPI_RDSR1, 2, d);                                   // BUSY: WEL must be 1 (early: 0)
        s.wait_ready(sr);                                             // stuck: WEL 1 when BUSY falls
        s.rd_reg(QSPI_RDSR1, 1, d);                                   // stuck: still 1
        s.op(QSPI_WRDI);                                              // every variant agrees again
        s.rd_reg(QSPI_RDSR1, 1, d);
        s.read(QSPI_READ, 24'h000100, 16, d);
        s.op(QSPI_WRDI);
        phase.drop_objection(this);
    endtask : run_phase

    // class c of WEL fault counted n times by the scoreboard
    function void check_cls(odve_qspi_wel_fault_e c, int unsigned n);
        odve_qspi_wel_fault_e f = env_o.cc_o.wel_fault;
        if (c == f && n == 0)
            `uvm_error(get_name(), $sformatf("injected WEL fault %s was not reported by the scoreboard", f.name()))
        if (c != f && n != 0)
            `uvm_error(get_name(), $sformatf("injected %s, but the scoreboard reported %0d %s fault(s)", f.name(), n, c.name()))
    endfunction

    virtual function void check_phase(uvm_phase phase);
        scb sb = env_o.scb_o;
        odve_qspi_wel_fault_e f = env_o.cc_o.wel_fault;
        int unsigned n_f;
        super.check_phase(phase);
        if (sb.n_wel_chk < 8) `uvm_error(get_name(), $sformatf("only %0d status bytes judged on WEL", sb.n_wel_chk))
        if (f == ODVE_QSPI_WEL_NONE) begin
            `uvm_info(get_name(), $sformatf("no WEL fault injected, %0d status bytes judged on WEL", sb.n_wel_chk), UVM_LOW)
            return;
        end
        check_cls(ODVE_QSPI_WEL_EARLY,    sb.n_wel_early);
        check_cls(ODVE_QSPI_WEL_STUCK,    sb.n_wel_stuck);
        check_cls(ODVE_QSPI_WEL_SPURIOUS, sb.n_wel_spur);
        if (sb.n_wel_lost != 0) `uvm_error(get_name(), $sformatf("%0d unexpected 'WEL lost' report(s)", sb.n_wel_lost))
        n_f = (f == ODVE_QSPI_WEL_EARLY) ? sb.n_wel_early : (f == ODVE_QSPI_WEL_STUCK) ? sb.n_wel_stuck : sb.n_wel_spur;
        if (ec.seen["QSPI_SCB_WEL"] != n_f)
            `uvm_error(get_name(), $sformatf("%0d QSPI_SCB_WEL reports, %0d counted for %s", ec.seen["QSPI_SCB_WEL"], n_f, f.name()))
        `uvm_info(get_name(), $sformatf("injected %s: detected %0d time(s) as QSPI_SCB_WEL (that class only, no QSPI_SCB_BUSY)",
                                        f.name(), ec.seen["QSPI_SCB_WEL"]), UVM_LOW)
    endfunction
endclass : wel_test
