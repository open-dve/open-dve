// A list of prepared items on the master sequencer, in order.
class uart_item_list_seq extends uvm_sequence #(odve_uart_item);
    `uvm_object_utils(uart_item_list_seq)

    odve_uart_item items[$];

    function new(string name = "uart_item_list_seq");
        super.new(name);
    endfunction

    virtual task body();
        foreach (items[i]) begin
            start_item(items[i]);
            finish_item(items[i]);
        end
    endtask
endclass

// Break vs framing error at the boundary (PC16550D LSR bit 4: a break is the
// input "held in the Spacing (logic 0) state for longer than a full word
// transmission time (that is, the total time of Start bit + data bits +
// Parity + Stop bits)"; bit 3: a framing error is a stop bit sampled as
// space). In 8N1 (word = 10 bit times) and 8N2 (11), each event below is
// followed by three good characters, which must be echoed (recovery); the
// expected classification of every event is written out here, and checked
// on the monitor (scoreboard counters), on the RTL's status pins (exactly
// one report of the expected kind) or on the slave agent (exactly one
// character dropped). Space intervals are whole 16x ticks (bit/16), the
// resolution of a 16x receiver:
//   below   space of a word - 1 tick                        -> framing error
//   at      space of exactly a word                         -> framing error
//   above   space of a word + 1 tick                        -> break
//   long    space of 3 words                                -> one break
//   glitch  space 4 bits, mark 1 tick, space a word - 1 tick
//           (more than a word in total, never continuously) -> framing error
//   glitch+ space 4 bits, mark 1 tick, space 2 words        -> one break
//   zero    character 0x00 with its first stop bit at space -> framing error
//   zero ok character 0x00, good stop bit                   -> a character (echoed)
// Against the old rule (break = data, parity and first stop bit all space)
// below, at, glitch and zero are reported as breaks.
class break_test extends base_test;
    `uvm_component_utils(break_test)

    int unsigned n_events = 0;

    function new(string name = "break_test", uvm_component parent = null);
        super.new(name, parent);
    endfunction : new

    virtual function void end_of_elaboration_phase(uvm_phase phase);
        super.end_of_elaboration_phase(phase);
        env_o.cfg.allow_tx_err = 1;
    endfunction

    function odve_uart_item good(bit [7:0] d, int unsigned idle);
        odve_uart_item it = odve_uart_item::type_id::create("good");
        it.kind      = ODVE_UART_DATA;
        it.data      = d;
        it.idle_bits = idle;
        return it;
    endfunction

    // One event: a BREAK item shaped s0 (space), s1 (mark), s2 (space) clocks
    // (zeros left out), or with s0 = 0 the character 0x00 (zero_bad: first
    // stop bit at space); fe / brk: the expected classification.
    task run_event(string fmt, string name, int unsigned s0, int unsigned s1, int unsigned s2, bit zero_bad, bit fe, bit brk);
        uart_item_list_seq s = uart_item_list_seq::type_id::create("s");
        odve_uart_item     it;
        scb                sb = env_o.scb_o;
        bit                dut = !env_o.cc_o.slave_is_agent();
        int unsigned       fe0 = sb.n_fe, brk0 = sb.n_brk, pe0 = sb.n_pe, echo0 = sb.n_echo, ok0 = sb.n_tx_ok;
        int unsigned       st0 = sb.n_st, sfe0 = sb.n_st_fe, sbi0 = sb.n_st_bi;
        int unsigned       serr0 = dut ? 0 : env_o.agt_s.slv_drv.n_err;
        int unsigned       nerr = (fe || brk) ? 1 : 0;
        int unsigned       nbad = 0;
        it = odve_uart_item::type_id::create("ev");
        it.idle_bits = 2;
        if (s0 != 0) begin
            it.kind    = ODVE_UART_BREAK;
            it.brk_seg = new[(s1 == 0) ? 1 : 3];
            it.brk_seg[0] = s0;
            if (s1 != 0) begin
                it.brk_seg[1] = s1;
                it.brk_seg[2] = s2;
            end
        end else begin
            it.kind     = ODVE_UART_DATA;
            it.data     = 8'h00;
            it.bad_stop = zero_bad;
        end
        s.items.push_back(it);
        // recovery: three good characters after two bit times of mark
        s.items.push_back(good(8'h5A, 2));
        s.items.push_back(good(8'h00, 0));
        s.items.push_back(good(8'hFF, 0));
        s.start(env_o.agt.sqr);
        wait_drain();
        n_events++;
        nbad = (sb.n_fe - fe0 != int'(fe) || sb.n_brk - brk0 != int'(brk) || sb.n_pe != pe0) ? 1 : 0;
        if (nbad)
            `uvm_error(get_name(), $sformatf("%s %s: monitor saw %0d framing error(s), %0d break(s), %0d parity error(s); expected %0d, %0d, 0",
                                             fmt, name, sb.n_fe - fe0, sb.n_brk - brk0, sb.n_pe - pe0, fe, brk))
        if (sb.n_tx_ok - ok0 != 3 + ((fe || brk) ? 0 : 1) || sb.n_echo - echo0 != sb.n_tx_ok - ok0) begin
            nbad++;
            `uvm_error(get_name(), $sformatf("%s %s: %0d good character(s), %0d echoed; expected %0d, all echoed",
                                             fmt, name, sb.n_tx_ok - ok0, sb.n_echo - echo0, 3 + ((fe || brk) ? 0 : 1)))
        end
        if (dut) begin
            if (sb.n_st - st0 != nerr || sb.n_st_fe - sfe0 != int'(fe) || sb.n_st_bi - sbi0 != int'(brk)) begin
                nbad++;
                `uvm_error(get_name(), $sformatf("%s %s: DUT made %0d status report(s) (%0d fe, %0d bi); expected exactly %0d (%0d fe, %0d bi)",
                                                 fmt, name, sb.n_st - st0, sb.n_st_fe - sfe0, sb.n_st_bi - sbi0, nerr, fe, brk))
            end
        end else if (env_o.agt_s.slv_drv.n_err - serr0 != nerr) begin
            nbad++;
            `uvm_error(get_name(), $sformatf("%s %s: slave agent dropped %0d errored character(s), expected %0d",
                                             fmt, name, env_o.agt_s.slv_drv.n_err - serr0, nerr))
        end
        if (nbad == 0)
            `uvm_info(get_name(), $sformatf("%s %s: fe=%0d brk=%0d as expected", fmt, name, fe, brk), UVM_LOW)
    endtask

    virtual task run_phase(uvm_phase phase);
        odve_uart_stop_e stops[2] = '{ODVE_UART_STOP1, ODVE_UART_STOP2};
        int unsigned     wbits[2] = '{10, 11};        // full word in bit times: 8N1, 8N2
        string           fmts[2]  = '{"8N1", "8N2"};
        super.run_phase(phase);
        phase.raise_objection(this);
        foreach (stops[f]) begin
            int unsigned bc, tk, w;
            set_format(8, ODVE_UART_PAR_NONE, stops[f]);
            wait_drain();
            bc = env_o.cfg.bit_clks;
            tk = bc / 16;
            w  = wbits[f] * bc;
            if (env_o.cfg.word_clks(bc) != w)
                `uvm_error(get_name(), $sformatf("%s: cfg.word_clks = %0d clocks, %0d expected", fmts[f], env_o.cfg.word_clks(bc), w))
            //        fmt      event      space   mark  space   zero_bad fe brk
            run_event(fmts[f], "below",   w - tk, 0,    0,      0,       1, 0);
            run_event(fmts[f], "at",      w,      0,    0,      0,       1, 0);
            run_event(fmts[f], "above",   w + tk, 0,    0,      0,       0, 1);
            run_event(fmts[f], "long",    3 * w,  0,    0,      0,       0, 1);
            run_event(fmts[f], "glitch",  4 * bc, tk,   w - tk, 0,       1, 0);
            run_event(fmts[f], "glitch+", 4 * bc, tk,   2 * w,  0,       0, 1);
            run_event(fmts[f], "zero",    0,      0,    0,      1,       1, 0);
            run_event(fmts[f], "zero ok", 0,      0,    0,      0,       0, 0);
        end
        phase.drop_objection(this);
    endtask : run_phase

    virtual function void check_phase(uvm_phase phase);
        super.check_phase(phase);
        if (n_events != 16)
            `uvm_error(get_name(), $sformatf("%0d events run, 16 expected", n_events))
    endfunction
endclass : break_test
