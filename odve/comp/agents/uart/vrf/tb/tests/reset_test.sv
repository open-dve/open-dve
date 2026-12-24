// Reset in the middle of traffic, eight times: at four points of a
// character the master is sending (8N1, 32 clk/bit, counted from the start
// edge of the 6th character of a back-to-back burst)
//   start bit                        +8 clocks
//   data bits                        +144 (middle of data bit 3)
//   stop bit, before the peer's sample   +292 (the monitor samples at +305)
//   stop bit, after the peer stored it   +316
// each twice:
//   echoing  the peer echoes as it receives (12-character burst): an echo
//            is in progress on rxd, the FIFO nearly empty
//   held     the master is not ready (rts_n high, auto flow control on in
//            the peer, ignored by the master), so the peer holds the burst
//            (7 characters) in its FIFO: 5 or 6 stored characters at the
//            reset, which must be gone - after it the master becomes ready
//            and only the 7th character may come back
// What must happen (README "Reset"): the master's character is abandoned
// (item aborted, txd back at mark), the monitor discards the partial
// characters on both lines (on txd in the first three cases; in the fourth
// it had already published the character), the peer's FIFO is empty and
// its receiver idle (RTL: rx_level = 0, rxd at mark; slave agent: no
// character held), the scoreboard flushes every expectation - and the rest
// of the burst, sent after the reset, is echoed and checked as usual, with
// no stale echo of a character from before the reset (it would be
// unexpected or mismatch).
class reset_test extends base_test;
    `uvm_component_utils(reset_test)

    function new(string name = "reset_test", uvm_component parent = null);
        super.new(name, parent);
    endfunction : new

    task check_reset_state();
        virtual odve_uart_if vif = env_o.cfg.vif;
        if (vif.rxd !== 1'b1)
            `uvm_error(get_name(), "after the reset rxd is not at mark")
        if (!env_o.cc_o.slave_is_agent()) begin
            if (env_o.vtb.rx_level !== '0)
                `uvm_error(get_name(), $sformatf("after the reset the device's FIFO holds %0d characters", env_o.vtb.rx_level))
        end else begin
            odve_uart_slv_drv d = env_o.agt_s.slv_drv;
            if (d.pending != 0 || d.fifo.size() != 0 || d.rsp_q.size() != 0)
                `uvm_error(get_name(), $sformatf("after the reset the slave agent still holds %0d characters (fifo %0d, answers %0d)", d.pending, d.fifo.size(), d.rsp_q.size()))
        end
    endtask

    virtual task run_phase(uvm_phase phase);
        string       ph_name[4] = '{"start bit", "data bits", "stop bit before the sample", "stop bit after the sample"};
        int unsigned ph_off[4]  = '{8, 144, 292, 316};
        int unsigned abort0     = env_o.agt.drv.n_abort;
        super.run_phase(phase);
        phase.raise_objection(this);
        set_format(8, ODVE_UART_PAR_NONE, ODVE_UART_STOP1);
        send(8);
        wait_drain();
        for (int held = 0; held < 2; held++) begin
            foreach (ph_off[p]) begin
                int unsigned n0 = env_o.agt.drv.n_started;
                set_format(8, ODVE_UART_PAR_NONE, ODVE_UART_STOP1, held);
                env_o.cfg.flow_ctrl = 0;           // the master ignores the peer's RTS
                env_o.agt.drv.set_rx_ready(!held);
                fork
                    send(held ? 7 : 12, 0);
                    begin
                        wait (env_o.agt.drv.n_started == n0 + 6);
                        repeat (ph_off[p]) @(posedge env_o.vtb.clk);
                        `uvm_info(get_name(), $sformatf("reset in the %s of character 6, %s (monitor: txd %s, rxd %s; peer holds %0d)",
                                                        ph_name[p], held ? "peer held" : "peer echoing",
                                                        env_o.agt.mon.in_char(0) ? "in a character" : "idle",
                                                        env_o.agt.mon.in_char(1) ? "in a character" : "idle", held_count()), UVM_LOW)
                        pulse_reset();
                        check_reset_state();
                    end
                join
                env_o.agt.drv.set_rx_ready(1);
                wait_drain();
            end
        end
        set_format(8, ODVE_UART_PAR_NONE, ODVE_UART_STOP1);
        send(16);
        wait_drain();
        if (env_o.agt.drv.n_abort - abort0 != 8)
            `uvm_error(get_name(), $sformatf("%0d characters abandoned by the master, 8 expected", env_o.agt.drv.n_abort - abort0))
        phase.drop_objection(this);
    endtask : run_phase

    // characters the peer holds in its FIFO right now
    function int unsigned held_count();
        if (!env_o.cc_o.slave_is_agent()) return env_o.vtb.rx_level;
        return env_o.agt_s.slv_drv.pending;
    endfunction

    virtual function void check_phase(uvm_phase phase);
        super.check_phase(phase);
        if (env_o.scb_o.n_reset != 8 || env_o.agt.mon.n_abort[0] != 6)
            `uvm_error(get_name(), $sformatf("scoreboard flushed on %0d resets, monitor discarded %0d partial characters on txd; 8 / 6 expected",
                                             env_o.scb_o.n_reset, env_o.agt.mon.n_abort[0]))
        `uvm_info(get_name(), $sformatf("%0d resets; partial characters discarded: %0d on txd, %0d on rxd", env_o.scb_o.n_reset,
                                        env_o.agt.mon.n_abort[0], env_o.agt.mon.n_abort[1]), UVM_LOW)
    endfunction
endclass : reset_test
