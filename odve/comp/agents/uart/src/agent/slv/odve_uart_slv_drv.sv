// Slave driver: a peer UART device on the link, in place of the RTL. It
// receives on txd (odve_uart_phy::recv, 16x-style, nominal cfg.bit_clks),
// keeps every good character in a receive FIFO of cfg.fifo_depth entries
// and answers on s_rxd (top routes it onto rxd). Characters with a parity
// or framing error and breaks are dropped (n_err), a good character that
// finds the FIFO full is lost (n_oe, overrun). With cfg.flow_ctrl it drives
// s_cts_n high (not ready) once the FIFO holds fifo_depth-1 characters
// (auto-RTS) and waits for rts_n low before each character it sends
// (auto-CTS). Two modes (cfg.slv_mode):
//
//   ODVE_UART_SLV_MEM  autonomous: the answer is the received character
//                      complemented (~data, within the data bits) - the
//                      same transformation as the RTL echo device.
//   ODVE_UART_SLV_SEQ  reactive: each good character is published on
//                      req_port (the slave sequencer's req_fifo) and the
//                      answer comes back as an item from the responding
//                      sequence (seq/odve_uart_slv_echo_seq.sv, or your own;
//                      kind NONE sends nothing). A response is taken from
//                      the sequence as soon as it is offered (item_done at
//                      once) and queued until the transmitter is free.
//
// Receive FIFO timing, fixed so that a model outside can predict it exactly
// (the testbench scoreboard does): a character is stored or lost at its
// stop-bit sample (the clock edge odve_uart_phy::recv returns at); an entry
// is freed at the clock edge the answer's start bit is driven. Both happen
// on clock edges; when they fall on the same edge the free does NOT count
// for the arriving character (the FIFO level is the one before that edge,
// like a register read in RTL) - whatever order the simulator runs the two
// threads in.
//
// Reset (rst_n low): reception and transmission stop at once (s_rxd back at
// mark), the FIFO is emptied, s_cts_n goes low (ready), and every answer
// still owed by the sequence for a character received before the reset is
// thrown away: requests it has not taken yet are flushed from the slave
// sequencer's req_fifo, answers it still sends for the ones it had taken
// are dropped. A character on txd cut by the reset is not received.
class odve_uart_slv_drv extends uvm_driver #(odve_uart_item);
    `uvm_component_utils(odve_uart_slv_drv)

    virtual odve_uart_if vif;
    odve_uart_cfg        cfg;
    odve_uart_slv_sqr    slv_sqr;    // SEQ mode (set by the agent): its req_fifo is flushed on reset
    uvm_analysis_port #(odve_uart_item) req_port;

    bit [7:0]      fifo[$];          // MEM mode
    odve_uart_item rsp_q[$];         // SEQ mode: answers waiting for the transmitter
    time           avail_t[$];       // time each fifo / rsp_q entry was queued (one per entry)
    int unsigned   pending = 0;      // accepted characters not yet answered (the FIFO level)
    int unsigned   n_rx = 0, n_err = 0, n_oe = 0, n_tx = 0, n_reset = 0, n_stale = 0;
    protected int unsigned owed   = 0;   // SEQ: requests published, answer not received yet
    protected int unsigned drop_n = 0;   // SEQ: answers still to come for pre-reset requests
    protected time         t_pop;        // clock edge of the last free (answer start)
    protected bit          popped = 0;

    function new(string name = "odve_uart_slv_drv", uvm_component parent = null);
        super.new(name, parent);
    endfunction

    virtual function void build_phase(uvm_phase phase);
        super.build_phase(phase);
        req_port = new("req_port", this);
    endfunction

    function void update_rts();
        vif.s_cts_n <= cfg.flow_ctrl && (pending >= cfg.fifo_depth - 1);
    endfunction

    // the FIFO level as of before the current clock edge: a free made at
    // this very edge (the transmitter thread may have run first) is undone
    function int unsigned level_before_edge();
        return pending + ((popped && t_pop == $time) ? 1 : 0);
    endfunction

    virtual task run_phase(uvm_phase phase);
        vif.s_rxd   <= 1'b1;
        vif.s_cts_n <= 1'b0;
        if (cfg.slv_mode == ODVE_UART_SLV_SEQ)
            fork
                fetch_loop();    // never killed: the sequencer handshake stays whole
            join_none
        // its own process, so that `disable fork` reaches rx/tx only
        fork
            forever begin
                wait (vif.rst_n === 1'b1);
                fork
                    rx_loop();
                    tx_loop();
                    wait (vif.rst_n !== 1'b1);
                join_any
                disable fork;
                reset_state();
            end
        join
    endtask

    function void reset_state();
        int unsigned removed = 0;
        n_reset++;
        vif.s_rxd <= 1'b1;
        fifo.delete();
        rsp_q.delete();
        avail_t.delete();
        pending = 0;
        popped  = 0;
        update_rts();
        if (slv_sqr != null) begin
            removed = slv_sqr.req_fifo.used();
            slv_sqr.req_fifo.flush();
        end
        owed   = owed - removed;
        drop_n = owed;           // the sequence holds these: drop their answers
        `uvm_info(get_name(), $sformatf("reset: FIFO emptied, %0d request(s) flushed, %0d answer(s) to drop", removed, drop_n), UVM_MEDIUM)
    endfunction

    // SEQ mode: take each answer from the sequence at once
    task fetch_loop();
        odve_uart_item rsp;
        forever begin
            seq_item_port.get_next_item(rsp);
            seq_item_port.item_done();
            if (owed > 0) owed--;
            if (drop_n > 0) begin
                drop_n--;
                n_stale++;
                `uvm_info(get_name(), $sformatf("answer to a request from before the reset dropped: %s", rsp.convert2string()), UVM_MEDIUM)
            end else begin
                rsp_q.push_back(rsp);
                avail_t.push_back($time);
            end
        end
    endtask

    task rx_loop();
        odve_uart_item tr;
        time           t_start;
        int unsigned   clks;
        forever begin
            odve_uart_phy::recv(vif, ODVE_UART_TX, cfg, tr, t_start);
            if (tr.kind == ODVE_UART_GLITCH) continue;
            if (tr.brk) odve_uart_phy::wait_mark(vif, ODVE_UART_TX, clks);
            n_rx++;
            if (tr.pe || tr.fe || tr.brk) begin
                n_err++;
                `uvm_info(get_name(), $sformatf("dropped (error): %s", tr.convert2string()), UVM_MEDIUM)
                continue;
            end
            if (level_before_edge() >= cfg.fifo_depth) begin
                n_oe++;
                `uvm_info(get_name(), $sformatf("overrun, lost: %s", tr.convert2string()), UVM_MEDIUM)
                continue;
            end
            pending++;
            update_rts();
            if (cfg.slv_mode == ODVE_UART_SLV_MEM) begin
                fifo.push_back(tr.data);
                avail_t.push_back($time);
            end else begin
                owed++;
                req_port.write(tr);
            end
        end
    endtask

    task tx_loop();
        odve_uart_item rsp;
        forever begin
            // An entry counts from the first clock edge after it was queued:
            // a character stored at an edge would otherwise be seen at that
            // same edge or one later, depending on whether rx_loop or this
            // loop runs first there (ModelSim and Verilator differ).
            while (avail_t.size() == 0 || avail_t[0] == $time) @(posedge vif.clk);
            void'(avail_t.pop_front());
            if (cfg.slv_mode == ODVE_UART_SLV_MEM) begin
                rsp = odve_uart_item::type_id::create("rsp");
                rsp.data = ~fifo.pop_front() & odve_uart_mask(cfg.data_bits);
            end else begin
                rsp = rsp_q.pop_front();
            end
            if (rsp.kind == ODVE_UART_DATA) begin
                // start on a clock edge, after the auto-CTS check
                @(posedge vif.clk);
                if (cfg.flow_ctrl) while (vif.rts_n !== 1'b0) @(posedge vif.clk);
                pending--;
                t_pop  = $time;
                popped = 1;
                update_rts();
                odve_uart_phy::send(vif, 1, cfg, rsp, cfg.tx_bit());
                n_tx++;
            end else begin
                pending--;
                update_rts();
            end
        end
    endtask

    virtual function void report_phase(uvm_phase phase);
        `uvm_info(get_name(), $sformatf("received %0d (%0d with errors dropped, %0d overrun), sent %0d; %0d reset(s), %0d stale answer(s) dropped",
                                        n_rx, n_err, n_oe, n_tx, n_reset, n_stale), UVM_LOW)
    endfunction
endclass
