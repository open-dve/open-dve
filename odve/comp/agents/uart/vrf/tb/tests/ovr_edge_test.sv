// Overrun at the boundary: the free that the peer's transmitter makes when
// it starts an echo lands on clock edges around the stop-bit sample of the
// character that would overflow the receive FIFO, one clock apart, so that
// the scoreboard's FIFO model must decide cases one 16x tick (RTL) or one
// clock (slave agent) apart - including the free on the very edge of the
// sample (the character is lost: the level is read before the free) and
// the free one tick before it (the character is kept).
//
// Each of 13 rounds: the master is not ready (rts_n high), so the peer
// (auto flow control on, the master ignores its RTS) stores fifo_depth
// characters and sends nothing; then one more character is sent, and the
// master becomes ready N clocks after its start edge, N = C - 6 .. C + 6
// with C = the stop-bit sample of an 8O1 character (16 + 10 * 32 clocks).
// The RTL starts its echo at the first 16x tick 3 clocks later (rts_n
// passes 2 synchroniser flops), the slave agent at the next clock edge.
// Nothing here tells the scoreboard which way a round went: it predicts
// from the monitor's items alone, then checks the prediction against the
// echoes (a kept character must come back, a lost one must not) and, with
// the RTL, against the device's overrun report and its time. check_phase
// asserts that both outcomes and both boundary cases occurred.
class ovr_edge_test extends base_test;
    `uvm_component_utils(ovr_edge_test)

    int unsigned n_rounds = 0;

    function new(string name = "ovr_edge_test", uvm_component parent = null);
        super.new(name, parent);
    endfunction : new

    virtual function void end_of_elaboration_phase(uvm_phase phase);
        super.end_of_elaboration_phase(phase);
        env_o.scb_o.expect_oe = 1;
    endfunction

    virtual task run_phase(uvm_phase phase);
        virtual odve_uart_if vif = env_o.cfg.vif;
        int unsigned depth, bc, c;
        super.run_phase(phase);
        phase.raise_objection(this);
        set_format(8, ODVE_UART_PAR_ODD, ODVE_UART_STOP1, 1);
        env_o.cfg.flow_ctrl = 0;               // the master ignores the peer's RTS
        depth = env_o.scb_o.fifo_depth;
        bc    = env_o.cfg.bit_clks;
        c     = bc / 2 + (8 + 1 + 1) * bc;     // start edge -> stop-bit sample, 8O1
        for (int off = -6; off <= 6; off++) begin
            env_o.agt.drv.set_rx_ready(0);
            send(depth, 0);
            fork
                send(1, 0);
                begin
                    @(negedge vif.txd);
                    repeat (int'(c) + off) @(posedge vif.clk);
                    env_o.agt.drv.set_rx_ready(1);
                end
            join
            wait_drain();
            n_rounds++;
        end
        send(8);                               // and it works normally afterwards
        wait_drain();
        phase.drop_objection(this);
    endtask : run_phase

    virtual function void check_phase(uvm_phase phase);
        scb s = env_o.scb_o;
        super.check_phase(phase);
        `uvm_info(get_name(), $sformatf("%0d rounds: %0d overruns predicted (%0d on the sample edge), %0d kept by a free one tick before; DUT reported %0d; %0d echoes",
                                        n_rounds, s.n_ovr, s.n_edge_lost, s.n_edge_kept, s.n_oe, s.n_echo), UVM_LOW)
        if (s.n_ovr == 0 || s.n_ovr >= n_rounds)
            `uvm_error(get_name(), $sformatf("%0d overruns in %0d rounds: the sweep did not cross the boundary", s.n_ovr, n_rounds))
        if (s.n_edge_lost == 0 || s.n_edge_kept == 0)
            `uvm_error(get_name(), $sformatf("boundary cases not hit: %0d lost on the sample edge, %0d kept one tick before (>= 1 each expected)", s.n_edge_lost, s.n_edge_kept))
        if (!env_o.cc_o.slave_is_agent() && s.n_oe != s.n_ovr)
            `uvm_error(get_name(), $sformatf("DUT reported %0d overruns, the FIFO model predicted %0d", s.n_oe, s.n_ovr))
        if (s.n_echo != s.n_tx_ok - s.n_ovr)
            `uvm_error(get_name(), $sformatf("%0d echoes, %0d expected (%0d good characters - %0d lost)", s.n_echo, s.n_tx_ok - s.n_ovr, s.n_tx_ok, s.n_ovr))
    endfunction
endclass : ovr_edge_test
