// Passive observer of both lines of the link: one thread per direction
// rebuilds every character from the pins (odve_uart_phy::recv, nominal bit
// period cfg.bit_clks, 16x-style mid-bit sampling) and publishes it on
// item_collected_port with its direction, format, error flags and the idle
// gap before it. Protocol checks (uvm_error):
//   - parity error, framing error or break on rxd (the peer never sends one),
//     and on txd unless cfg.allow_tx_err (the test injects them there);
//   - a stop bit shorter than cfg.stop (the 2nd stop bit, or the second half
//     of 1.5, sampled as space) on either line;
//   - a false start bit (space shorter than half a bit) on rxd.
// Framing error vs break (odve_uart_phy::recv): a space held continuously
// for longer than a full word (start + data + parity + stop) is a break,
// published once after the line returns to mark; a first stop bit at space
// with a shorter spacing interval is a framing error.
// False start bits on txd are counted (n_glitch) and dropped like a 16550 does.
//
// Publication order: the two directions finish characters independently, at
// times on the same clock edge. Their items are queued and published by one
// thread after the time step's active events (uvm_wait_for_nba_region), txd
// before rxd, so subscribers (scoreboard, transaction trace) get the same
// order on every simulator - not the order the simulator ran the threads in.
//
// X/Z (UART_XZ): every line (txd, rxd, rts_n, cts_n) is checked at every
// clock edge - the edges the character threads sample at - before a value
// is turned into a bit; one error per line each time it goes to X/Z. Only a
// 4-state simulator can show one (Verilator is 2-state).
//
// Reset (rst_n low): a character in progress on either line is discarded -
// no item, no coverage sample, no protocol error for its missing rest
// (n_abort) - and both lines are followed afresh once rst_n is high.
class odve_uart_mon extends uvm_monitor;
    `uvm_component_utils(odve_uart_mon)

    uvm_analysis_port #(odve_uart_item) item_collected_port;
    virtual odve_uart_if vif;
    odve_uart_cfg        cfg;

    int unsigned n_seen[2]   = '{0, 0};   // per direction (TX, RX)
    int unsigned n_glitch[2] = '{0, 0};
    int unsigned n_abort[2]  = '{0, 0};   // per direction: characters cut by a reset, discarded
    int unsigned n_xz        = 0;         // X/Z episodes on any line
    time         clk_per     = 0;
    protected bit busy[2]    = '{0, 0};   // a character is being received, per direction
    protected bit was_xz[4]  = '{0, 0, 0, 0};
    protected odve_uart_item pub_tx[$], pub_rx[$];   // finished, not yet published

    // Functional coverage: the covergroup is declared in odve_uart_agent_pkg
    // (package scope, `ifdef ODVE_COV_NATIVE); with FCOV=1 the build generates
    // odve_cov_pkg::odve_cov_odve_uart_cg from it and these two macros are
    // the whole hook. Without FCOV=1 both expand to nothing.
    `odve_cov_create(odve_uart_cg)

    function new(string name = "odve_uart_mon", uvm_component parent = null);
        super.new(name, parent);
    endfunction

    virtual function void build_phase(uvm_phase phase);
        super.build_phase(phase);
        item_collected_port = new("item_collected_port", this);
    endfunction

    virtual task run_phase(uvm_phase phase);
        time t0;
        wait (vif.rst_n === 1'b1);
        @(posedge vif.clk);
        t0 = $time;
        @(posedge vif.clk);
        clk_per = $time - t0;             // for gap / break lengths in bit times
        fork
            publish_loop();               // not killed by a reset: finished characters still go out
        join_none
        forever begin
            wait (vif.rst_n === 1'b1);
            fork begin   // own process: the disable reaches only the threads forked here
                fork
                    watch(ODVE_UART_TX);
                    watch(ODVE_UART_RX);
                    check_xz();
                    wait (vif.rst_n !== 1'b1);
                join_any
                disable fork;
            end join
            if (busy[0] || busy[1]) begin
                if (busy[0]) n_abort[0]++;
                if (busy[1]) n_abort[1]++;
                `uvm_info(get_name(), $sformatf("reset: partial character discarded on%s%s", busy[0] ? " txd" : "", busy[1] ? " rxd" : ""), UVM_MEDIUM)
            end
            busy   = '{0, 0};
            was_xz = '{0, 0, 0, 0};
        end
    endtask

    // a character is being received on that direction (0 txd, 1 rxd)
    function bit in_char(int d);
        return busy[d];
    endfunction

    protected function void xz(int i, string name, logic v);
        if ($isunknown(v)) begin
            if (!was_xz[i]) begin
                n_xz++;
                `uvm_error("UART_XZ", $sformatf("%s is %b (X/Z) at %0t", name, v, $time))
            end
            was_xz[i] = 1;
        end else begin
            was_xz[i] = 0;
        end
    endfunction

    // every line at every clock edge, in the same time step the character
    // threads sample it
    task check_xz();
        forever begin
            @(posedge vif.clk);
            xz(0, "txd", vif.txd);
            xz(1, "rxd", vif.rxd);
            xz(2, "rts_n", vif.rts_n);
            xz(3, "cts_n", vif.cts_n);
        end
    endtask

    function int err_code(odve_uart_item tr);
        if (tr.brk) return 4;
        return (tr.pe ? 1 : 0) + (tr.fe ? 2 : 0);
    endfunction

    task watch(odve_uart_dir_e dir);
        odve_uart_item tr;
        time           t_start, prev_end = 0;
        bit            have_prev = 0;
        int unsigned   bc, clks, dcls;
        int            d = (dir == ODVE_UART_TX) ? 0 : 1;
        string         line_name = (dir == ODVE_UART_TX) ? "txd" : "rxd";
        forever begin
            busy[d] = 0;
            odve_uart_phy::wait_start(vif, dir);
            busy[d] = 1;
            odve_uart_phy::recv_char(vif, dir, cfg, tr, t_start);
            bc = cfg.bit_clks;
            if (tr.kind == ODVE_UART_GLITCH) begin
                n_glitch[d]++;
                if (dir == ODVE_UART_RX)
                    `uvm_error(get_name(), $sformatf("%s: false start bit (space shorter than half a bit) at %0t", line_name, t_start))
                else
                    `uvm_info(get_name(), $sformatf("%s: false start bit at %0t ignored", line_name, t_start), UVM_MEDIUM)
                continue;
            end
            tr.gap_bits = have_prev ? ((t_start > prev_end) ? int'((t_start - prev_end) / (bc * clk_per)) : 0) : 99;
            if (tr.brk) begin
                // classified the moment the space exceeded a word: report
                // the whole break once the line is back at mark
                odve_uart_phy::wait_mark(vif, dir, clks);
                tr.brk_bits = int'(($time - t_start) / (bc * clk_per));
                prev_end    = $time;
            end else if (tr.fe) begin
                prev_end = tr.t_end;      // recv returned when the line went back to mark
            end else begin
                if (!tr.fe && tr.stop != ODVE_UART_STOP1) begin
                    // first stop bit sampled at its middle: the second half
                    // of 1.5 stop bits / the middle of the second is ahead
                    repeat ((tr.stop == ODVE_UART_STOP2) ? bc : bc / 2) @(posedge vif.clk);
                    if (odve_uart_phy::line(vif, dir) !== 1'b1)
                        `uvm_error(get_name(), $sformatf("%s: stop bit shorter than %s: %s", line_name, tr.fmt2string(), tr.convert2string()))
                end
                prev_end = tr.t_end + (cfg.stop_clks(bc) - bc / 2) * clk_per;
            end
            have_prev = 1;
            n_seen[d]++;
            if ((tr.pe || tr.fe || tr.brk) && !(dir == ODVE_UART_TX && cfg.allow_tx_err))
                `uvm_error(get_name(), $sformatf("%s: protocol error: %s", line_name, tr.convert2string()))
            `uvm_info(get_name(), tr.convert2string(), UVM_HIGH)
            dcls = (tr.data == 0) ? 0 : (tr.data == odve_uart_mask(tr.data_bits)) ? 1 : 2;
            `odve_cov_sample(odve_uart_cg, d, int'(tr.data_bits), int'(tr.parity), int'(tr.stop), err_code(tr), int'(dcls), int'(tr.gap_bits))
            if (dir == ODVE_UART_TX) pub_tx.push_back(tr);
            else                     pub_rx.push_back(tr);
        end
    endtask

    // every character finished in a time step, txd first, at the end of the
    // step's active events (same time stamp)
    task publish_loop();
        forever begin
            wait (pub_tx.size() + pub_rx.size() > 0);
            uvm_wait_for_nba_region();
            while (pub_tx.size() > 0) item_collected_port.write(pub_tx.pop_front());
            while (pub_rx.size() > 0) item_collected_port.write(pub_rx.pop_front());
        end
    endtask
endclass
