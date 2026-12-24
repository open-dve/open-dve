// Frame-indexed checks. All-zero frames are ordinary audio (digital
// silence): nothing is skipped because it is zero, every frame window is
// accounted for by its time on the bus.
//
//   A  transmitter agent -> port A monitor (agent TX vs monitor / receiver
//      agent). The driver publishes every frame window it fills - data or
//      idle (item.idle) - at the falling SCK edge that starts the window's
//      first data bit, t_load (sent_imp). The monitor publishes a frame at
//      the rising edge of its last data bit, so the frame it rebuilt was
//      loaded at exactly now - (n - 1/2) T (n SCK periods per frame, T the
//      SCK period). Each monitor frame is paired with the driver frame of
//      that t_load (+-T/4) and must equal it, zero or not; a driver frame
//      whose window passed without a monitor frame is a lost frame; a
//      monitor frame with no driver frame is only allowed before the
//      driver's first window (a target transmitter drives 0 until it has
//      synchronised) and must then be zero.
//
//   B  DUT reference model -> port B monitor. A cycle-level model of the
//      DUT's one-frame buffer, on the DUT clock (dcfg.clk, measured):
//        ready R  - a port A frame is in the buffer from the R-th clk edge
//                   after the rising SCK edge of its last bit: 5 when the
//                   DUT is a clock target on port A (3 synchroniser stages,
//                   rx_done, buffer write), 2 when it is the controller
//        load  L  - the port B window takes the buffer at the falling SCK
//                   edge that starts it (DUT controller of port B), or the
//                   3rd clk edge after it (target: synchroniser)
//      The DUT may receive frames before the port A monitor synchronises:
//      as port A controller it frames from reset, while the monitor needs
//      one WS edge first. Every whole port A window between reset and the
//      first monitor frame is therefore taken as received, all-zero (no
//      transmitter has loaded anything yet).
//      A window loaded at L sends the newest frame that became ready before
//      L and was not sent yet (a frame ready at the same edge goes in the
//      next window); none -> an idle window (all-zero). A frame replaced
//      in the buffer before any window took it is an overrun. Every port B
//      frame is compared with the model's frame for its window, idle ones
//      included; windows must follow each other every n T (a missing one is
//      an error). The model also counts frames received / sent / overrun
//      and, at every port B frame and at the end, compares them with the
//      DUT's own counters (cnt_rx, cnt_tx, cnt_overrun) - that is what
//      tells a processed all-zero frame from an idle window, which look the
//      same on the pins.
//
// Bus reset (rst_n low mid-traffic, i2s_reset_test): everything in flight
// is flushed when rst_n falls - port A driver frames not yet seen (their
// window cannot complete; counted in rst_drop_a), port B frames still
// waiting for the port A timing (rst_drop_b), the DUT model's ready queue,
// buffer and counters (back to their reset values 0, like the DUT's) and
// the port B window timing. Driver frames loaded while rst_n is low are
// dropped too. When rst_n rises a new epoch starts exactly like the start
// of the run (first-frame alignment on both ports, frames the DUT receives
// before the port A monitor synchronises), and one clk later the DUT's
// counters must read 0 (SCB_CNT): the DUT is back in its reset state.
// match_a_ep / match_b_ep count the frames checked since the last reset.
//
// With check = 0 (negative tests) nothing is reported: port A frames are
// still paired by time and counted when equal; on port B the non-zero
// frames are matched against the predictions in order, resynchronising on
// the next one that matches, so the test can count what got through.
`uvm_analysis_imp_decl(_sent)
`uvm_analysis_imp_decl(_a)
`uvm_analysis_imp_decl(_b)

class scb extends uvm_component;
    `uvm_component_utils(scb)

    uvm_analysis_imp_sent #(odve_i2s_item, scb) sent_imp;
    uvm_analysis_imp_a    #(odve_i2s_item, scb) a_imp;
    uvm_analysis_imp_b    #(odve_i2s_item, scb) b_imp;

    bit                check   = 1;    // 0: count only (negative tests)
    bit                has_dut = 1;
    // set by env
    virtual dut_cfg_if dcfg;
    realtime           t_sck   = 160;  // SCK period
    int unsigned       n_per   = 64;   // SCK periods per frame
    bit                rx_master = 0;  // the DUT controls port A
    bit                tx_master = 1;  // the DUT controls port B
    virtual odve_i2s_if a_vif;         // for rst_n (set by env)

    // DUT clock, measured in run_phase
    realtime           clk_t0 = -1, clk_per = 10, t_rst = 0;

    // port A: frames the driver loaded (data and idle) and when
    odve_i2s_item      q_a[$];
    realtime           q_a_t[$];
    realtime           t_first_load = -1;
    // port B model
    odve_i2s_item      rdy_q[$];       // predicted outputs of received frames, in order
    realtime           rdy_t[$];       // ... and the clk edge each is in the buffer
    odve_i2s_item      obuf;
    bit                obuf_valid = 0;
    int unsigned       m_rx = 0, m_tx = 0, m_ovr = 0;
    realtime           l_next = -1;    // load time of the next port B window
    odve_i2s_item      q_b[$];         // check = 0 only: predictions for the resync match

    int unsigned n_sent = 0, n_sent_idle = 0, n_a = 0, n_b = 0;
    int unsigned match_a = 0, idle_a = 0, pre_a = 0, lost_a = 0;
    int unsigned match_b = 0, idle_b = 0, n_err_b = 0, n_cnt_err = 0, pre_dut = 0;
    // bus resets
    bit          in_reset = 0;
    int unsigned n_resets = 0, epoch = 0, n_a_ep = 0, match_a_ep = 0, match_b_ep = 0;
    int unsigned rst_drop_a = 0, rst_drop_b = 0, rst_drop_sent = 0;

    function new(string name = "scb", uvm_component parent = null);
        super.new(name, parent);
    endfunction

    virtual function void build_phase(uvm_phase phase);
        super.build_phase(phase);
        sent_imp = new("sent_imp", this);
        a_imp    = new("a_imp", this);
        b_imp    = new("b_imp", this);
    endfunction

    virtual task run_phase(uvm_phase phase);
        realtime t;
        if (a_vif != null) begin
            wait (a_vif.rst_n === 1'b1);
            fork
                watch_reset();
            join_none
        end
        if (dcfg == null) return;
        wait (dcfg.rst_n === 1'b1);
        t_rst = $realtime;
        @(posedge dcfg.clk);
        t = $realtime;
        @(posedge dcfg.clk);
        clk_per = $realtime - t;
        clk_t0  = t;
    endtask

    task watch_reset();
        forever begin
            @(negedge a_vif.rst_n);
            reset_assert();
            wait (a_vif.rst_n === 1'b1);
            reset_release();
            if (dcfg != null && check) begin
                @(posedge dcfg.clk);
                #1;
                check_counters($sformatf("1 clk after the reset released at %0t", t_rst), dcfg.cnt_rx, dcfg.cnt_tx, dcfg.cnt_overrun);
            end
        end
    endtask

    function void reset_assert();
        n_resets++;
        in_reset = 1;
        rst_drop_a += q_a.size();
        q_a.delete();
        q_a_t.delete();
        if (has_dut) begin
            if (check && n_a_ep > 0) flush_b();     // frames seen before the reset, with the model as it was
            rst_drop_b += pend_b.size();
            pend_b.delete();
            pend_b_t.delete();
            pend_b_cnt.delete();
            rdy_q.delete();
            rdy_t.delete();
            q_b.delete();
            obuf_valid = 0;
            m_rx = 0; m_tx = 0; m_ovr = 0;
            l_next = -1;
        end
        `uvm_info(get_name(), $sformatf("bus reset %0d at %0t: expectations flushed, DUT model back to its reset state", n_resets, $realtime), UVM_MEDIUM)
    endfunction

    function void reset_release();
        in_reset     = 0;
        t_rst        = $realtime;
        t_first_load = -1;
        epoch++;
        n_a_ep     = 0;
        match_a_ep = 0;
        match_b_ep = 0;
    endfunction

    static function bit [31:0] negsat(bit [31:0] v, int unsigned w);
        bit [31:0] m   = (w >= 32) ? 32'hFFFF_FFFF : ((32'h1 << w) - 1);
        bit [31:0] min = (m >> 1) + 1;
        v &= m;
        if (v == min) return m >> 1;
        return (~v + 1) & m;
    endfunction

    function odve_i2s_item predict(odve_i2s_item in);
        odve_i2s_item p = odve_i2s_item::type_id::create("pred");
        p.fmt = in.fmt; p.word_len = in.word_len; p.slot_len = in.slot_len; p.n_slots = in.n_slots;
        for (int unsigned k = 0; k < in.n_slots; k++) p.data[k] = negsat(in.data[k ^ 1], in.word_len);
        return p;
    endfunction

    // the k-th rising edge of the DUT clock strictly after t
    function realtime clk_edge_after(realtime t, int unsigned k);
        real m = $floor((t - clk_t0) / clk_per);
        return clk_t0 + (m + k) * clk_per;
    endfunction

    function bit near(realtime a, realtime b);
        return (a > b ? a - b : b - a) <= t_sck / 4;
    endfunction

    // ------------------------------------------------------------- port A
    function void write_sent(odve_i2s_item tr);
        if (in_reset) begin
            rst_drop_sent++;
            return;
        end
        if (tr.idle) n_sent_idle++; else n_sent++;
        if (t_first_load < 0) t_first_load = $realtime;
        q_a.push_back(tr);
        q_a_t.push_back($realtime);
    endfunction

    function void write_a(odve_i2s_item tr);
        realtime t_load = $realtime - (n_per - 0.5) * t_sck;   // when the driver loaded this window
        n_a++;
        n_a_ep++;
        // driver frames whose window has passed unseen
        while (q_a_t.size() > 0 && q_a_t[0] < t_load && !near(q_a_t[0], t_load)) begin
            odve_i2s_item e = q_a.pop_front();
            realtime      t = q_a_t.pop_front();
            lost_a++;
            if (check) `uvm_error(get_name(), $sformatf("port A: %s frame %s loaded at %0t never seen on the bus (lost)",
                                                        e.idle ? "idle" : "data", e.convert2string(), t))
        end
        if (q_a_t.size() > 0 && near(q_a_t[0], t_load)) begin
            odve_i2s_item e = q_a.pop_front();
            void'(q_a_t.pop_front());
            if (!tr.same_data(e)) begin
                if (check) `uvm_error(get_name(), $sformatf("port A: frame %s, expected %s frame %s (loaded at %0t)",
                                                            tr.convert2string(), e.idle ? "idle" : "data", e.convert2string(), t_load))
            end else if (e.idle) idle_a++;
            else begin
                match_a++;
                match_a_ep++;
                `uvm_info(get_name(), $sformatf("port A: frame %s ok", tr.convert2string()), UVM_HIGH)
            end
        end else if ((t_first_load < 0 || t_load < t_first_load) && tr.is_zero()) begin
            pre_a++;                 // before the driver's first window: it drove 0
        end else if (check) begin
            `uvm_error(get_name(), $sformatf("port A: frame %s in a window the driver never loaded (at %0t)", tr.convert2string(), t_load))
        end
        if (!has_dut) return;
        if (check) begin
            if (n_a_ep == 1) begin
                // whole windows before this one, after reset: received by the DUT, unseen by the monitor
                for (int k = int'($floor(($realtime - t_rst) / (n_per * t_sck))); k >= 1; k--) begin
                    realtime tv = $realtime - k * n_per * t_sck;
                    if (tv - (n_per - 0.5) * t_sck > t_rst) begin
                        odve_i2s_item z = odve_i2s_item::type_id::create("pre");
                        z.fmt = tr.fmt; z.word_len = tr.word_len; z.slot_len = tr.slot_len; z.n_slots = tr.n_slots;
                        pre_dut++;
                        rdy_q.push_back(predict(z));
                        rdy_t.push_back(clk_edge_after(tv, rx_master ? 2 : 5));
                    end
                end
            end
            rdy_q.push_back(predict(tr));
            rdy_t.push_back(clk_edge_after($realtime, rx_master ? 2 : 5));
            flush_b();
        end else begin
            q_b.push_back(predict(tr));
        end
    endfunction

    // ------------------------------------------------------------- port B
    // a frame becomes ready: into the buffer, overwriting an unsent one
    function void ready_one();
        if (obuf_valid) m_ovr++;
        obuf = rdy_q.pop_front();
        void'(rdy_t.pop_front());
        obuf_valid = 1;
        m_rx++;
    endfunction

    // a port B window loads at l: what it sends (null = idle window)
    function odve_i2s_item load_at(realtime l);
        odve_i2s_item s = null;
        while (rdy_t.size() > 0 && rdy_t[0] < l) ready_one();
        if (obuf_valid) begin
            s = obuf;
            obuf_valid = 0;
            m_tx++;
        end
        return s;
    endfunction

    function void ready_upto(realtime t);
        while (rdy_t.size() > 0 && rdy_t[0] <= t) ready_one();
    endfunction

    // the DUT's counters as sampled at some time, against the model at that time
    function void check_counters(string when, bit [15:0] rx, bit [15:0] tx, bit [15:0] ovr);
        if (rx !== 16'(m_rx) || tx !== 16'(m_tx) || ovr !== 16'(m_ovr)) begin
            n_cnt_err++;
            `uvm_error("SCB_CNT", $sformatf("%s: DUT counters rx/tx/overrun = %0d/%0d/%0d, model %0d/%0d/%0d",
                                            when, rx, tx, ovr, m_rx, m_tx, m_ovr))
        end
    endfunction

    function realtime load_of_window(realtime t_pub);
        realtime t_fall = t_pub - (n_per - 0.5) * t_sck;      // falling SCK edge before the first bit
        return tx_master ? t_fall : clk_edge_after(t_fall, 3);
    endfunction

    // Port B frames wait here, with the time they were published and the
    // DUT counters at that time, until the first port A monitor frame has
    // fixed the port A frame timing (the model needs it for the frames the
    // DUT received before the monitor synchronised).
    odve_i2s_item pend_b[$];
    realtime      pend_b_t[$];
    bit [47:0]    pend_b_cnt[$];

    function void write_b(odve_i2s_item tr);
        n_b++;
        if (!check) begin
            match_resync(tr);
            return;
        end
        pend_b.push_back(tr);
        pend_b_t.push_back($realtime);
        pend_b_cnt.push_back({dcfg.cnt_rx, dcfg.cnt_tx, dcfg.cnt_overrun});
        if (n_a_ep > 0) flush_b();
    endfunction

    function void flush_b();
        while (pend_b.size() > 0) begin
            bit [47:0] c = pend_b_cnt.pop_front();
            check_b(pend_b.pop_front(), pend_b_t.pop_front(), c[47:32], c[31:16], c[15:0]);
        end
    endfunction

    function void check_b(odve_i2s_item tr, realtime t_pub, bit [15:0] c_rx, bit [15:0] c_tx, bit [15:0] c_ovr);
        realtime      l = load_of_window(t_pub);
        odve_i2s_item s;
        if (l_next < 0) begin
            // windows before the first one the monitor saw (it was not synchronised yet)
            // (since time 0 in the first epoch, as before; since the reset release after a bus reset)
            realtime t_base = (epoch == 0) ? 0 : t_rst;
            for (int k = int'($floor((l - t_base) / (n_per * t_sck))); k >= 1; k--) void'(load_at(l - k * n_per * t_sck));
        end else begin
            while (l > l_next && !near(l, l_next)) begin
                n_err_b++;
                `uvm_error(get_name(), $sformatf("port B: window loaded at %0t never seen by the monitor", l_next))
                void'(load_at(l_next));
                l_next += n_per * t_sck;
            end
        end
        s = load_at(l);
        l_next = l + n_per * t_sck;
        if (s == null) begin
            if (!tr.is_zero()) begin
                n_err_b++;
                `uvm_error(get_name(), $sformatf("port B: frame %s in a window the DUT model says is idle (no frame ready at %0t)", tr.convert2string(), l))
            end else idle_b++;
        end else if (!tr.same_data(s)) begin
            n_err_b++;
            `uvm_error(get_name(), $sformatf("port B: frame %s, expected %s", tr.convert2string(), s.convert2string()))
        end else begin
            match_b++;
            match_b_ep++;
            `uvm_info(get_name(), $sformatf("port B: frame %s ok", tr.convert2string()), UVM_HIGH)
        end
        ready_upto(t_pub);
        check_counters($sformatf("port B frame at %0t", t_pub), c_rx, c_tx, c_ovr);
    endfunction

    // check = 0: in-order match of non-zero frames, resynchronising on the next match
    function void match_resync(odve_i2s_item tr);
        int idx[$];
        if (tr.is_zero()) return;
        idx = q_b.find_first_index(x) with (x.same_data(tr));
        if (idx.size() == 0) return;
        repeat (idx[0] + 1) void'(q_b.pop_front());
        match_b++;
        match_b_ep++;
    endfunction

    // frames the driver loaded whose window ended before now and never came
    // back from the monitor - data and idle (zero) frames alike
    function int unsigned unseen_a();
        int unsigned n = 0;
        foreach (q_a_t[i])
            if (q_a_t[i] + (n_per - 0.5) * t_sck + t_sck / 4 < $realtime) n++;
        return n;
    endfunction

    virtual function void check_phase(uvm_phase phase);
        if (!check) return;
        if (unseen_a() != 0)
            `uvm_error(get_name(), $sformatf("port A: %0d frame(s) the driver loaded never seen on the bus", unseen_a()))
        if (match_a == 0)
            `uvm_error(get_name(), "port A: no data frame checked")
        if (!has_dut) return;
        flush_b();
        // windows that ran to their end after the last port B frame
        if (l_next >= 0)
            while (l_next + (n_per - 0.5) * t_sck + t_sck / 4 < $realtime) begin
                `uvm_error(get_name(), $sformatf("port B: window loaded at %0t never seen by the monitor", l_next))
                void'(load_at(l_next));
                l_next += n_per * t_sck;
            end
        // loads that happened after the last port B frame (window still open)
        if (l_next >= 0 && l_next <= $realtime) void'(load_at(l_next));
        ready_upto($realtime);
        check_counters("end of test", dcfg.cnt_rx, dcfg.cnt_tx, dcfg.cnt_overrun);
        if (match_b == 0)
            `uvm_error(get_name(), "port B: no data frame checked")
    endfunction

    virtual function void report_phase(uvm_phase phase);
        `uvm_info(get_name(), $sformatf("port A: %0d data + %0d idle frames sent, %0d observed: %0d data and %0d idle frames matched, %0d before the first window, %0d lost%s",
                  n_sent, n_sent_idle, n_a, match_a, idle_a, pre_a, lost_a, check ? "" : " (checks off)"), UVM_LOW)
        if (has_dut)
            `uvm_info(get_name(), $sformatf("port B: %0d observed, %0d frames and %0d idle windows matched; DUT model rx/tx/overrun %0d/%0d/%0d (%0d received before the port A monitor synchronised)%s",
                      n_b, match_b, idle_b, m_rx, m_tx, m_ovr, pre_dut, check ? "" : " (checks off)"), UVM_LOW)
        if (n_resets > 0)
            `uvm_info(get_name(), $sformatf("%0d bus reset(s): flushed %0d port A driver frames in flight, %0d loaded during reset, %0d port B frames; since the last reset %0d port A and %0d port B frames matched",
                      n_resets, rst_drop_a, rst_drop_sent, rst_drop_b, match_a_ep, match_b_ep), UVM_LOW)
    endfunction
endclass : scb
