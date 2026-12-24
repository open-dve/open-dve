// Master (DTE) driver: transmits the sequence's items on txd at
// cfg.tx_bit() clocks per bit, after item.idle_bits bit times of mark.
//   DATA    one character in cfg's format (+ injected parity / stop errors);
//           with cfg.flow_ctrl it first waits for cts_n low (auto-CTS:
//           checked before each start bit, a character once started is sent
//           whole)
//   BREAK   space for brk_bits bit times, then one bit of mark; with
//           brk_seg set instead: space brk_seg[0] clocks, mark brk_seg[1],
//           space brk_seg[2], ... then one bit of mark (shaped spacing
//           intervals around the break threshold, marks inside a long space)
//   GLITCH  space for glitch_clks clocks (a false start bit), then one bit of mark
// The receive side of the master is its monitor; rts_n ("I can receive")
// is driven low after reset and changed by set_rx_ready() from the test.
//
// Reset (rst_n low) during an item: the transmission stops at once (txd
// back to mark), the item gets aborted = 1 and is completed (item_done)
// once rst_n is high again and one bit time of mark has passed, so every
// receiver sees the line idle first; the sequence goes on with its next
// item. rts_n is left as the test set it. An item that arrives while rst_n
// is low waits for the end of the reset.
class odve_uart_mst_drv_base extends uvm_driver #(odve_uart_item);
    `uvm_component_utils(odve_uart_mst_drv_base)

    virtual odve_uart_if vif;
    odve_uart_cfg        cfg;
    int unsigned         n_sent      = 0;
    int unsigned         n_cts_stall = 0;   // characters that had to wait for cts_n
    int unsigned         n_started   = 0;   // items begun (a test can time an event to one)
    int unsigned         n_abort     = 0;   // items cut short by a reset

    function new(string name = "odve_uart_mst_drv_base", uvm_component parent = null);
        super.new(name, parent);
    endfunction

    // rts_n low = ready to receive (the peer's auto-CTS)
    function void set_rx_ready(bit rdy);
        vif.rts_n <= !rdy;
    endfunction

    // Line levels before anything runs, so a test's set_rx_ready() at the
    // start of run_phase is not overwritten.
    virtual function void start_of_simulation_phase(uvm_phase phase);
        super.start_of_simulation_phase(phase);
        vif.txd   <= 1'b1;
        vif.rts_n <= 1'b0;
    endfunction

    // one bit of mark after reset: receivers see the line idle first
    protected task wait_out_of_reset();
        wait (vif.rst_n === 1'b1);
        repeat (cfg.tx_bit()) @(posedge vif.clk);
    endtask

    // The sequencer handshake is never interrupted: only drive_item() is
    // killed by a reset, so get_next_item/item_done always pair up. It is
    // killed only when the reset comes first: drive_item() may end in the
    // same time step the reset watcher wakes (a bad stop bit with no stop
    // time left ends on `txd <= 1`), and killing it then could cut that last
    // update - which thread runs first is simulator order, so it showed up
    // on Verilator only.
    virtual task run_phase(uvm_phase phase);
        bit done;
        wait_out_of_reset();
        forever begin
            seq_item_port.get_next_item(req);
            if (vif.rst_n !== 1'b1) wait_out_of_reset();
            req.aborted = 0;
            done = 0;
            fork begin   // own process: the disable reaches the drive thread only
                fork
                    begin drive_item(req); done = 1; end
                join_none
                wait (done || vif.rst_n !== 1'b1);
                if (!done) disable fork;
            end join
            if (!done) begin
                req.aborted = 1;
                n_abort++;
                vif.txd <= 1'b1;
                `uvm_info(get_name(), $sformatf("reset: transmission abandoned: %s", req.convert2string()), UVM_MEDIUM)
                wait_out_of_reset();
            end
            seq_item_port.item_done();
        end
    endtask

    task drive_item(odve_uart_item it);
        int unsigned bc = cfg.tx_bit();
        repeat (it.idle_bits * bc) @(posedge vif.clk);
        case (it.kind)
            ODVE_UART_DATA: begin
                if (cfg.flow_ctrl && vif.cts_n !== 1'b0) begin
                    n_cts_stall++;
                    while (vif.cts_n !== 1'b0) @(posedge vif.clk);
                end
                n_started++;
                odve_uart_phy::send(vif, 0, cfg, it, bc);
                n_sent++;
            end
            ODVE_UART_BREAK: begin
                if (it.brk_seg.size() == 0) begin
                    vif.txd <= 1'b0;
                    repeat (it.brk_bits * bc) @(posedge vif.clk);
                end else begin
                    foreach (it.brk_seg[i]) begin
                        vif.txd <= (i % 2 == 0) ? 1'b0 : 1'b1;
                        repeat (it.brk_seg[i]) @(posedge vif.clk);
                    end
                end
                vif.txd <= 1'b1;
                repeat (bc) @(posedge vif.clk);
            end
            ODVE_UART_GLITCH: begin
                vif.txd <= 1'b0;
                repeat (it.glitch_clks) @(posedge vif.clk);
                vif.txd <= 1'b1;
                repeat (bc) @(posedge vif.clk);
            end
            default: ;
        endcase
        `uvm_info(get_name(), $sformatf("sent %s", it.convert2string()), UVM_HIGH)
    endtask
endclass
