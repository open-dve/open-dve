// Reference model of the echo peer (the RTL device or the slave agent):
// every character the master sends on txd without an error must come back
// on rxd, in order, complemented within the data bits; a character with a
// parity or framing error, or a break, is not echoed; nothing arrives on rxd
// that was not expected, and nothing on rxd carries an error.
//
// Receive FIFO occupancy model (overrun, PC16550D LSR bit 1): the peer
// stores each good character at its stop-bit sample E and frees an entry
// at the clock edge P it drives the start bit of an echo. A good character
// that arrives while fifo_depth characters are stored is predicted lost: it
// is not expected back, and with the RTL device an overrun report (st_oe)
// must come for it. The prediction uses only the monitor's items (t_start
// of the character on txd, t_start of each echo on rxd) and the peer's
// sampling rules - never the DUT's reports, so there is no window in which
// the device decides:
//   - an echo frees the entry for the character iff P < E: on the same
//     edge the level read is the one before the free (RTL: the stop-bit
//     sample reads `count` as registered; slave agent: the same rule, see
//     odve_uart_slv_drv). The monitor sees a line change one clock after
//     the edge that drove it, so P = echo t_start - 1 clock and the master
//     drove the start bit at k = t_start - 1 clock.
//   - RTL device: rxd passes 2 synchroniser flops, the start bit is seen at
//     the first 16x tick T at or after k + 3 clocks, the stop bit is sampled
//     K = 8 + 16 * (data bits + parity + 1) ticks later (8 to the middle of
//     the start bit, then 16 per bit), so E is in [Emin, Emin + div - 1]
//     clocks, Emin = t_start + 2 + K * div clocks (div = clocks per tick).
//     The tick phase is not visible, but it does not matter: an echo start
//     P is itself a tick edge (the transmitter starts only on a tick), so a
//     P in [Emin, Emin + div - 1] is the one tick edge there, i.e. P = E. So
//     the free counts iff P < Emin, i.e. echo t_start <= Emin (t_pop).
//   - slave agent: it samples the stop bit at the same edge as the monitor
//     (the same odve_uart_phy::recv), E = t_end; the free counts iff
//     echo t_start <= t_end (t_pop).
// A character is decided once every echo that started up to its t_pop is
// known: an echo started later has been seen, or 14 bit times have passed.
// With the RTL device the predicted overrun must also be reported at the
// right time: st_valid/st_oe one clock after E, so within [Emin + 1,
// Emin + div] clocks. Boundary cases are counted: n_edge_lost (an echo
// started on the very edge of the stop-bit sample, the character lost) and
// n_edge_kept (an echo started one tick before it, the character kept).
//
// With the RTL device (check_status) its status pins are checked too: each
// errored character must be reported once with the same flags (pe / fe / bi
// as the monitor classified it), each predicted overrun exactly once, and
// an overrun is only allowed when the test expects it (expect_oe).
// Status reports and monitor items are paired by time (the classification
// of the character, within `tol`), whichever arrives first.
`uvm_analysis_imp_decl(_uart)

class scb_rec;
    bit [7:0] data;      // TX: expected echo
    time      t;
    bit       pe, fe, bi, oe;
    time      t_pop;     // FIFO model: an echo started (monitor time) at or before this freed an entry in time
    bit       decided;   // FIFO model: stored or lost decided
    bit       dropped;   // lost (overrun): not expected back
endclass

class scb extends uvm_component;
    `uvm_component_utils(scb)

    uvm_analysis_imp_uart #(odve_uart_item, scb) uart_imp;
    odve_uart_cfg      cfg;
    virtual uart_tb_if vtb;
    bit                check_status = 0;
    bit                expect_oe    = 0;
    int unsigned       fifo_depth   = 8;    // the peer's receive FIFO (env: DUT DEPTH or cfg_s.fifo_depth)

    scb_rec      exp_q[$];      // good txd characters waiting for their echo
    scb_rec      err_q[$];      // errored txd characters waiting for the DUT's report
    scb_rec      st_q[$];       // DUT reports not paired yet
    scb_rec      ovr_q[$];      // predicted overruns waiting for the DUT's st_oe
    time         rx_start[$];   // start edges of the echoes on rxd (= FIFO pops), in order
    int unsigned n_acc = 0;     // characters the FIFO model has stored
    time         tol = 0, clk_per = 0;

    int unsigned n_tx = 0, n_tx_ok = 0, n_pe = 0, n_fe = 0, n_brk = 0;
    int unsigned n_rx = 0, n_echo = 0, n_oe = 0, n_st = 0;
    int unsigned n_st_pe = 0, n_st_fe = 0, n_st_bi = 0;   // DUT reports per flag
    int unsigned n_ovr = 0;                               // overruns the FIFO model predicted
    int unsigned n_edge_lost = 0, n_edge_kept = 0;        // FIFO model boundary cases (see above)
    int unsigned n_reset = 0, n_flushed = 0;              // resets, expectations flushed by them

    function new(string name = "scb", uvm_component parent = null);
        super.new(name, parent);
    endfunction

    virtual function void build_phase(uvm_phase phase);
        super.build_phase(phase);
        uart_imp = new("uart_imp", this);
    endfunction

    // characters still owed by the peer
    function int unsigned pending();
        int unsigned n = 0;
        foreach (exp_q[i]) if (!exp_q[i].dropped) n++;
        return n;
    endfunction

    function void write_uart(odve_uart_item tr);
        scb_rec r = new();
        r.t = tr.t_end;
        if (tr.dir == ODVE_UART_TX) begin
            n_tx++;
            if (tr.pe)  n_pe++;
            if (tr.fe)  n_fe++;
            if (tr.brk) n_brk++;
            if (tr.pe || tr.fe || tr.brk) begin
                r.pe = tr.pe;
                r.fe = tr.fe;
                r.bi = tr.brk;
                if (check_status) err_q.push_back(r);
            end else begin
                n_tx_ok++;
                r.data = ~tr.data & odve_uart_mask(tr.data_bits);
                if (check_status)
                    r.t_pop = tr.t_start + (2 + (8 + 16 * (tr.data_bits + ((tr.parity != ODVE_UART_PAR_NONE) ? 1 : 0) + 1)) * vtb.div) * clk_per;
                else
                    r.t_pop = tr.t_end;
                exp_q.push_back(r);
            end
            pair_status();
        end else begin
            n_rx++;
            if (tr.pe || tr.fe || tr.brk)
                `uvm_error(get_name(), $sformatf("errored character from the peer: %s", tr.convert2string()))
            rx_start.push_back(tr.t_start);
            decide(0);
            while (exp_q.size() > 0 && exp_q[0].dropped) void'(exp_q.pop_front());
            if (exp_q.size() > 0 && !exp_q[0].decided) begin
                // an echo that started before the oldest waiting character
                // was even stored cannot be its echo
                `uvm_error(get_name(), $sformatf("character from the peer before any stored character to echo (oldest waiting one: t_pop %0t): %s",
                                                 exp_q[0].t_pop, tr.convert2string()))
            end else if (exp_q.size() == 0) begin
                `uvm_error(get_name(), $sformatf("unexpected character from the peer: %s", tr.convert2string()))
            end else begin
                scb_rec e = exp_q.pop_front();
                if (tr.data !== e.data)
                    `uvm_error(get_name(), $sformatf("echo 0x%02h, expected 0x%02h (~ of 0x%02h): %s", tr.data, e.data,
                                                     ~e.data & odve_uart_mask(tr.data_bits), tr.convert2string()))
                else
                    n_echo++;
            end
        end
    endfunction

    function bit near(time a, time b);
        return (a > b) ? (a - b <= tol) : (b - a <= tol);
    endfunction

    // echo start edges at or before time t (monitor time)
    function int unsigned pops_upto(time t);
        int unsigned n = 0;
        foreach (rx_start[i]) if (rx_start[i] <= t) n++;
        return n;
    endfunction

    function bit pop_in(time lo, time hi);   // an echo start in (lo, hi]
        foreach (rx_start[i]) if (rx_start[i] > lo && rx_start[i] <= hi) return 1;
        return 0;
    endfunction

    // clocks per receiver sample step of the peer: a 16x tick (RTL) or a clock (agent)
    function time tick();
        return (check_status ? time'(vtb.div) : 1) * clk_per;
    endfunction

    // FIFO model: decide, oldest first, whether each good txd character was
    // stored or lost. now: decide now (end of test).
    function void decide(bit now);
        time wait_t = 14 * cfg.bit_clks * clk_per;
        foreach (exp_q[i]) begin
            scb_rec r = exp_q[i];
            int     occ;
            bit     ovr;
            if (r.decided) continue;
            if (!now && !(rx_start.size() > 0 && rx_start[$] > r.t_pop) && !($time > r.t_pop + wait_t))
                break;                                    // an echo up to t_pop may still be unknown
            occ = int'(n_acc) - int'(pops_upto(r.t_pop));
            ovr = occ >= int'(fifo_depth);
            if (ovr && pop_in(r.t_pop, r.t_pop + tick()))                                       n_edge_lost++;
            if (!ovr && occ == int'(fifo_depth) - 1 && pop_in(r.t_pop - tick(), r.t_pop))         n_edge_kept++;
            r.decided = 1;
            if (ovr) begin
                r.dropped = 1;
                n_ovr++;
                `uvm_info(get_name(), $sformatf("FIFO model: character (t_pop %0t) finds the %0d-entry FIFO full: lost", r.t_pop, fifo_depth), UVM_MEDIUM)
                if (!expect_oe)
                    `uvm_error(get_name(), $sformatf("FIFO model: character (t_pop %0t) finds the %0d-entry FIFO full (overrun) in a test that expects none", r.t_pop, fifo_depth))
                if (check_status) ovr_q.push_back(r);
            end else begin
                n_acc++;
            end
        end
        pair_status();
    endfunction

    // the clocks a DUT overrun report for r can come at: one clock after
    // its stop-bit sample E, E in [t_pop, t_pop + div - 1]
    function bit oe_time_ok(scb_rec r, time t);
        return t >= r.t_pop + clk_per && t <= r.t_pop + tick();
    endfunction

    // Reset: the peer's FIFO is empty, its receiver idle; nothing sent
    // before is owed any more.
    function void flush();
        n_flushed += exp_q.size() + err_q.size() + st_q.size() + ovr_q.size();
        exp_q.delete();
        err_q.delete();
        st_q.delete();
        ovr_q.delete();
        rx_start.delete();
        n_acc = 0;
        n_reset++;
    endfunction

    // Pair DUT status reports with the txd characters they belong to.
    function void pair_status();
        int i = 0;
        while (i < st_q.size()) begin
            scb_rec s = st_q[i];
            bit done = 0;
            if (s.oe) begin
                // a lost character the FIFO model predicted, reported at its stop-bit sample
                for (int j = 0; j < ovr_q.size() && !done; j++)
                    if (oe_time_ok(ovr_q[j], s.t)) begin
                        ovr_q.delete(j);
                        done = 1;
                    end
                if (!done) begin
                    bit undecided = 0;
                    foreach (exp_q[j]) if (!exp_q[j].decided && oe_time_ok(exp_q[j], s.t)) undecided = 1;
                    if (!undecided) begin
                        `uvm_error(get_name(), $sformatf("DUT reported an overrun at %0t that the FIFO model does not predict (at that time)", s.t))
                        done = 1;
                    end
                end
            end else begin
                for (int j = 0; j < err_q.size() && !done; j++)
                    if (near(err_q[j].t, s.t)) begin
                        if (err_q[j].pe != s.pe || err_q[j].fe != s.fe || err_q[j].bi != s.bi)
                            `uvm_error(get_name(), $sformatf("DUT status pe=%0b fe=%0b bi=%0b at %0t, monitor saw pe=%0b fe=%0b brk=%0b",
                                                             s.pe, s.fe, s.bi, s.t, err_q[j].pe, err_q[j].fe, err_q[j].bi))
                        err_q.delete(j);
                        done = 1;
                    end
                // the monitor saw a good character at that time: the DUT is wrong
                for (int j = 0; j < exp_q.size() && !done; j++)
                    if (!exp_q[j].dropped && near(exp_q[j].t, s.t)) begin
                        `uvm_error(get_name(), $sformatf("DUT status pe=%0b fe=%0b bi=%0b at %0t for a character the monitor received without error (echo 0x%02h expected)",
                                                         s.pe, s.fe, s.bi, s.t, exp_q[j].data))
                        exp_q[j].dropped = 1;
                        done = 1;
                    end
            end
            if (done) st_q.delete(i);
            else      i++;
        end
    endfunction

    virtual task run_phase(uvm_phase phase);
        time t0;
        wait (vtb.rst_n === 1'b1);
        @(posedge vtb.clk);
        t0 = $time;
        @(posedge vtb.clk);
        clk_per = $time - t0;
        forever begin
            @(posedge vtb.clk);
            if (vtb.rst_n !== 1'b1) begin
                flush();
                `uvm_info(get_name(), "reset: every expectation flushed (the peer's FIFO is empty)", UVM_MEDIUM)
                wait (vtb.rst_n === 1'b1);
                continue;
            end
            // four bit times either side of the stop-bit sample: far more
            // than the receivers differ by, far less than a frame (pairs
            // parity/framing/break reports with characters)
            tol = 4 * cfg.bit_clks * clk_per;
            decide(0);
            if (!check_status) continue;
            if (vtb.st_valid === 1'b1) begin
                scb_rec s = new();
                s.t  = $time;
                s.oe = vtb.st_oe;
                s.pe = vtb.st_pe;
                s.fe = vtb.st_fe;
                s.bi = vtb.st_bi;
                n_st++;
                if (s.pe) n_st_pe++;
                if (s.fe) n_st_fe++;
                if (s.bi) n_st_bi++;
                if (s.oe) begin
                    n_oe++;
                    if (!expect_oe)
                        `uvm_error(get_name(), $sformatf("DUT reported an overrun at %0t", s.t))
                end
                st_q.push_back(s);
                pair_status();
            end
        end
    endtask

    virtual function void check_phase(uvm_phase phase);
        super.check_phase(phase);
        decide(1);
        if (ovr_q.size() != 0)
            `uvm_error(get_name(), $sformatf("%0d overrun(s) predicted by the FIFO model not reported by the DUT, first at %0t", ovr_q.size(), ovr_q[0].t))
        if (pending() != 0)
            `uvm_error(get_name(), $sformatf("%0d character(s) sent on txd never came back, first expected 0x%02h", pending(), exp_q[0].data))
        if (err_q.size() != 0)
            `uvm_error(get_name(), $sformatf("%0d errored character(s) not reported by the DUT, first at %0t", err_q.size(), err_q[0].t))
        if (st_q.size() != 0)
            `uvm_error(get_name(), $sformatf("%0d DUT status report(s) with no matching character, first at %0t", st_q.size(), st_q[0].t))
        if (n_tx == 0)
            `uvm_error(get_name(), "no characters observed on txd")
    endfunction

    virtual function void report_phase(uvm_phase phase);
        `uvm_info(get_name(), $sformatf("txd: %0d characters (%0d good, %0d parity err, %0d framing err, %0d breaks); rxd: %0d characters, %0d echoes checked; DUT status reports %0d (%0d overrun, %0d pe, %0d fe, %0d bi); FIFO model: %0d overrun(s) predicted, boundary cases %0d lost / %0d kept; %0d reset(s) flushed %0d expectation(s)",
                                        n_tx, n_tx_ok, n_pe, n_fe, n_brk, n_rx, n_echo, n_st, n_oe, n_st_pe, n_st_fe, n_st_bi, n_ovr, n_edge_lost, n_edge_kept, n_reset, n_flushed), UVM_LOW)
    endfunction
endclass : scb
