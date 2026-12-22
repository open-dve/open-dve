// Bus reset in the middle of traffic (G4). Four resets, each pulled while a
// transfer is on the bus, at a different protocol phase:
//   SETUP of a write, SETUP of a read      (address phase: psel, !penable)
//   ACCESS wait state of a write / a read  (data phase: penable, !pready)
// Each round: fill every register with non-zero data; run mixed traffic
// (stop_on_reset) until the wanted phase shows up at a negedge; pull rst_n
// low just after it for 3 clocks. Then it checks that
//   - the master driver gave the outstanding item back aborted (the traffic
//     sequence saw it and stopped), and the monitor discarded the transfer
//     instead of publishing it;
//   - the slave is back in its reset state: every register reads 0 (checked
//     here directly, and by the scoreboard, whose model the reset flushed);
//   - normal traffic works again (20 mixed transfers, scoreboard-checked).
// Runs with every register-file slave: +apb_slave=dut|mem|seq.
class reset_test extends base_test;
    `uvm_component_utils(reset_test)

    virtual odve_apb_if vif;
    int unsigned nregs = 16;

    function new(string name = "reset_test", uvm_component parent = null);
        super.new(name, parent);
    endfunction : new

    virtual function void build_phase(uvm_phase phase);
        super.build_phase(phase);
        if (!uvm_config_db#(virtual odve_apb_if)::get(this, "", "vif", vif))
            `uvm_fatal(get_name(), "no virtual odve_apb_if 'vif' in uvm_config_db")
    endfunction

    // phase 0 = SETUP, 1 = ACCESS with pready low; wr = direction wanted
    function bit at_phase(int ph, bit wr);
        if (vif.rst_n !== 1'b1 || vif.psel !== 1'b1 || vif.pwrite !== wr) return 0;
        return ph == 0 ? (vif.penable === 1'b0) : (vif.penable === 1'b1 && vif.pready === 1'b0);
    endfunction

    task reset_at(int ph, bit wr);
        do @(negedge vif.clk); while (!at_phase(ph, wr));
        #1;
        `uvm_info(get_name(), $sformatf("reset during %s of a %s to paddr=0x%08h", ph == 0 ? "SETUP" : "ACCESS (wait state)",
                                        wr ? "write" : "read", vif.paddr), UVM_LOW)
        vif.rst_req <= 1'b1;
        repeat (3) @(posedge vif.clk);
        @(negedge vif.clk);
        vif.rst_req <= 1'b0;
    endtask

    virtual task run_phase(uvm_phase phase);
        super.run_phase(phase);
        phase.raise_objection(this);
        for (int k = 0; k < 4; k++) begin
            int ph = k / 2;
            bit wr = (k % 2) == 0;
            odve_apb_regs_seq fill  = odve_apb_regs_seq::type_id::create($sformatf("fill%0d", k));
            odve_apb_rw_seq   traf  = odve_apb_rw_seq::type_id::create($sformatf("traf%0d", k));
            odve_apb_regs_seq rd    = odve_apb_regs_seq::type_id::create($sformatf("rd%0d", k));
            odve_apb_rw_seq   after = odve_apb_rw_seq::type_id::create($sformatf("after%0d", k));
            bit done;
            fill.do_write = 1;
            fill.nregs    = nregs;
            run_seq(fill);
            traf.n = 400;
            traf.allow_oor = 1;
            traf.stop_on_reset = 1;
            done = 0;
            fork
                begin
                    run_seq(traf);
                    done = 1;
                end
                reset_at(ph, wr);
            join_any
            // the traffic ends at the aborted item; the reset pulse (3 clocks) may still be on
            wait (done == 1);
            wait (vif.rst_n === 1'b1);
            if (traf.n_aborted != 1)
                `uvm_error(get_name(), $sformatf("round %0d: %0d items came back aborted, expected exactly 1", k, traf.n_aborted))
            rd.nregs = nregs;
            run_seq(rd);
            foreach (rd.rd_data[i])
                if (rd.rd_data[i] !== 32'h0)
                    `uvm_error(get_name(), $sformatf("round %0d: register %0d reads 0x%08h after reset, expected the reset value 0", k, i, rd.rd_data[i]))
            after.n = 20;
            after.allow_oor = 1;
            run_seq(after);
            if (after.n_aborted != 0)
                `uvm_error(get_name(), $sformatf("round %0d: %0d items aborted without a reset", k, after.n_aborted))
        end
        phase.drop_objection(this);
    endtask : run_phase

    virtual function void check_phase(uvm_phase phase);
        super.check_phase(phase);
        if (env_o.agt.drv.n_aborted != 4)
            `uvm_error(get_name(), $sformatf("master driver aborted %0d transfers, expected 4", env_o.agt.drv.n_aborted))
        if (env_o.agt.mon.n_resets != 4 || env_o.agt.mon.n_discarded != 4)
            `uvm_error(get_name(), $sformatf("monitor saw %0d resets / discarded %0d transfers, expected 4 / 4",
                                             env_o.agt.mon.n_resets, env_o.agt.mon.n_discarded))
        if (env_o.scb_o.n_rst != 4)
            `uvm_error(get_name(), $sformatf("scoreboard flushed %0d times, expected 4", env_o.scb_o.n_rst))
        if (env_o.scb_o.n_rd_after_rst < 4 * nregs)
            `uvm_error(get_name(), $sformatf("only %0d reads were checked against the reset value, expected >= %0d",
                                             env_o.scb_o.n_rd_after_rst, 4 * nregs))
        if (env_o.agt_s != null && env_o.agt_s.slv_drv.n_resets != 4)
            `uvm_error(get_name(), $sformatf("slave agent saw %0d resets, expected 4", env_o.agt_s.slv_drv.n_resets))
    endfunction
endclass : reset_test
