// Passive RFFE observer. Oversamples SCLK/SDATA at every TB clock (the same
// way the RTL slave does), finds each Sequence Start Condition, decodes the
// command frame and follows the sequence it announces: address frames, write
// data frames or the read turnaround + slave data frames, bus park. One item
// per complete sequence on item_collected_port, sampled into odve_rffe_cg.
//
// Every bit is recorded with: the value at the falling edge, the value at
// the rising edge that ends it, the time of its rising edge, the drivers
// enabled at any time while SCLK was high (`any`) and the drivers enabled
// for the whole high phase after the turn-on allowance cfg.drv_lat (`all`).
// Ownership is checked per bit, not per frame.
//
// Protocol checks (UVM_ERROR):
//   - more than one SDATA driver enabled at once (contention)
//   - SDATA changing at the SCLK falling edge it is sampled at (setup)
//   - per bit: a master frame bit not driven by the master alone for the
//     whole SCLK-high phase; a read data bit driven by the master or by
//     another driver than the first bit of the slave's frames (an undriven
//     first bit = no slave answers: every slave bit must then be undriven)
//   - bus park cycles (cfg.chk_park; always counted in n_park[]): the
//     expected owner (the master after its last frame; after read data the
//     driver of the slave's frames, nobody when no slave answered) must
//     drive it for the whole high phase - MISSING when nobody drives it
//     (a 0 held by the bus keeper does not count), WRONG_OWNER when another
//     driver is enabled, EARLY when the owner drops out before the falling
//     edge, LATE when a driver of the park cycle is still enabled
//     cfg.drv_lat TB clocks after the falling edge; an actively driven park
//     cycle must be 0
//   - read data clock (cfg.chk_rate; always counted in n_rate_err): each
//     data bit period (rising edge to the next rising edge; the turnaround
//     before the first data bit and the slave's park cycle run at the
//     command rate and are not data bit periods) must be the command period
//     P (full speed) or 2*P (half speed) within cfg.rate_tol_pct, and the
//     same for every bit of the read; a half-speed bit must not change
//     between its falling edge and the next rising edge, where a half-speed
//     receiver samples it (the item then carries the rising-edge values)
//   - a parity error in a master frame (cfg.chk_parity) or in read data
//     (an NRF - all nine bits 0 - is not a parity error)
//   - a read command addressed to the broadcast USID 0
//   - an unsupported command code, an SSC inside a sequence
class odve_rffe_mon extends uvm_monitor;
    `uvm_component_utils(odve_rffe_mon)

    // one observed bit
    typedef struct packed {
        bit          b;        // at the falling edge
        bit          b_rise;   // at the rising edge that started the bit (the previous bit's end)
        bit [3:0]    any;      // drivers enabled at any sample while SCLK was high
        bit [3:0]    all;      // drivers enabled at every high sample after cfg.drv_lat
        int unsigned t_rise;   // TB clock count of the rising edge
    } bit_s;

    uvm_analysis_port #(odve_rffe_item) item_collected_port;
    virtual odve_rffe_if vif;
    odve_rffe_cfg        cfg;
    int unsigned n_seen = 0;
    int unsigned n_park[5];          // bus park violations by odve_rffe_park_e (index 0 unused)
    int unsigned n_rate_err = 0;     // reads with an irregular data clock

    // sampler state
    bit          sc, sc_q, sd, sd_q, armed, rise, fall, ssc_now;
    bit [3:0]    oe, oe_q;
    int unsigned t = 0, t_rise = 0;
    int unsigned hi_n = 0;           // samples of the current SCLK-high phase
    bit [3:0]    hi_any, hi_all;
    bit          sd_rise;
    // release watch of the last bus park cycle
    bit [3:0]    rel_drv = '0;
    int unsigned rel_t;
    string       rel_who;

    `odve_cov_create(odve_rffe_cg)

    function new(string name = "odve_rffe_mon", uvm_component parent = null);
        super.new(name, parent);
    endfunction

    virtual function void build_phase(uvm_phase phase);
        super.build_phase(phase);
        item_collected_port = new("item_collected_port", this);
        foreach (n_park[i]) n_park[i] = 0;
    endfunction

    function int unsigned lat();
        return (cfg != null) ? cfg.drv_lat : 1;
    endfunction

    function void park_err(odve_rffe_park_e k, string msg);
        n_park[int'(k)]++;
        if (cfg == null || cfg.chk_park) `uvm_error(get_name(), {k.name(), ": ", msg})
        else                             `uvm_info(get_name(), {"(counted) ", k.name(), ": ", msg}, UVM_MEDIUM)
    endfunction

    // the drivers of a bus park cycle must be off cfg.drv_lat clocks after its falling edge
    function void rel_check();
        if ((oe & rel_drv) != 0)
            park_err(ODVE_RFFE_PARK_LATE, $sformatf("%s bus park cycle: driver(s) %b still enabled %0d TB clock(s) after the falling edge",
                                                    rel_who, oe & rel_drv, lat()));
        rel_drv = '0;
    endfunction

    // one TB clock: update the edge / SSC detection and the high-phase driver record
    task sample();
        @(posedge vif.clk);
        sc_q = sc;
        sd_q = sd;
        oe_q = oe;
        sc   = (vif.sclk === 1'b1);
        sd   = (vif.sdata === 1'b1);
        oe   = vif.oe_all;
        t++;
        if (vif.rst_n !== 1'b1) begin
            armed = 0; rise = 0; fall = 0; ssc_now = 0; rel_drv = '0;
            return;
        end
        if ($countones(oe) > 1)
            `uvm_error(get_name(), $sformatf("SDATA contention: drivers %b enabled at once", oe))
        rise    = sc && !sc_q;
        fall    = !sc && sc_q;
        ssc_now = 0;
        if (rise) begin
            t_rise  = t;
            armed   = 0;
            hi_n    = 1;
            hi_any  = oe;
            hi_all  = (lat() == 0) ? oe : 4'hF;
            sd_rise = sd;
        end else if (sc) begin
            hi_n++;
            hi_any |= oe;
            if (hi_n > lat()) hi_all &= oe;
        end else if (!sc && !sc_q && sd && !sd_q) begin
            armed = 1;
        end else if (!sc && !sc_q && !sd && sd_q && armed) begin
            armed   = 0;
            ssc_now = 1;
        end
        if (rel_drv != 0 && t >= rel_t) rel_check();
    endtask

    // next bit (sampled at the SCLK falling edge); abort = an SSC came first
    task get_bit(output bit_s r, output bit abort);
        abort = 0;
        forever begin
            sample();
            if (ssc_now) begin abort = 1; return; end
            if (fall) break;
        end
        if (sd != sd_q)
            `uvm_error(get_name(), "SDATA changed at the SCLK falling edge it is sampled at")
        r.b      = sd;
        r.b_rise = sd_rise;
        r.any    = hi_any;
        r.all    = hi_all & oe_q;   // the last high sample always counts
        r.t_rise = t_rise;
    endtask

    // own = the driver(s) expected for the whole high phase, nobody else
    function void chk_owner(string what, bit_s r, bit [3:0] own);
        if ((r.any & ~own) != 0)
            `uvm_error(get_name(), $sformatf("%s driven by %b, expected %b only", what, r.any, own))
        else if ((r.all & own) != own)
            `uvm_error(get_name(), $sformatf("%s not driven by %b for the whole SCLK-high phase (held: %b)", what, own, r.all))
    endfunction

    // n master bits MSB first, each checked for the master alone; t0/t1 = rising edges of the first two bits
    task get_mframe(string what, int n, output bit [12:0] v, output int unsigned t0, output int unsigned t1, output bit abort);
        bit_s r;
        v = '0; t0 = 0; t1 = 0;
        for (int i = 0; i < n; i++) begin
            get_bit(r, abort);
            if (abort) return;
            chk_owner($sformatf("%s bit %0d", what, n - 1 - i), r, 4'b0001);
            v = {v[11:0], r.b};
            if (i == 0) t0 = r.t_rise;
            if (i == 1) t1 = r.t_rise;
        end
    endtask

    // a bus park cycle owned by `own` (0: nobody may drive it)
    task get_bpc(string who, bit [3:0] own, output bit_s r, output bit abort);
        string exp_s = "nobody (no slave answered)";
        if (own != 0) exp_s = $sformatf("%b", own);
        get_bit(r, abort);
        if (abort) return;
        if ((r.any & ~own) != 0)
            park_err(ODVE_RFFE_PARK_WRONG_OWNER, $sformatf("%s bus park cycle driven by %b, expected %s", who, r.any, exp_s));
        else if (own != 0 && (r.any & own) == 0)
            park_err(ODVE_RFFE_PARK_MISSING, $sformatf("%s bus park cycle not driven by %b (SDATA=%0b only held by the bus keeper)", who, own, r.b));
        else if (own != 0 && (r.all & own) != own)
            park_err(ODVE_RFFE_PARK_EARLY, $sformatf("%s bus park cycle: %b released SDATA before the falling edge", who, own));
        else if (own != 0 && r.b !== 1'b0)
            `uvm_error(get_name(), $sformatf("%s bus park cycle is not 0", who))
        if (r.any != 0) begin
            rel_drv = r.any;
            rel_t   = t + lat();
            rel_who = who;
            if (t >= rel_t) rel_check();
        end
    endtask

    // after the sequence's last bus park: wait for its release check
    task settle();
        while (rel_drv != 0) begin
            sample();
            if (ssc_now) rel_drv = '0;
        end
    endtask

    function bit near(int unsigned p, int unsigned nom);
        int unsigned d = (p > nom) ? p - nom : nom - p;
        int unsigned tol = (cfg != null) ? cfg.rate_tol_pct : 10;
        return d * 100 <= tol * nom;
    endfunction

    // follows one sequence after its SSC; abort = another SSC started inside it
    task collect(output bit abort);
        odve_rffe_item tr = odve_rffe_item::type_id::create("tr");
        bit [12:0]   v;
        bit_s        r, bp;
        int unsigned per_cmd, t0, t1, tx;
        bit [7:0]    c;
        bit          perr, nrf;
        int          addr_cls;

        get_mframe("command frame", 13, v, t0, t1, abort);
        if (abort) return;
        per_cmd        = t1 - t0;
        tr.usid        = v[12:9];
        c              = v[8:1];
        tr.cmd_par_err = !(^v);
        if (!tr.decode(c)) begin
            `uvm_error(get_name(), $sformatf("unsupported command 0x%02h (usid %0h)", c, tr.usid))
            return;
        end
        if (tr.is_read() && tr.usid == 4'h0)
            `uvm_error(get_name(), $sformatf("%s addressed to the broadcast USID 0", tr.kind.name()))
        for (int i = 0; i < int'(tr.naddr()); i++) begin
            get_mframe("address frame", 9, v, t0, tx, abort);
            if (abort) return;
            tr.addr = {tr.addr[7:0], v[8:1]};
            if (!(^v[8:0])) tr.addr_par_err = 1;
        end
        if (!tr.is_read()) begin
            if (tr.kind != ODVE_RFFE_REG0_WR) begin
                tr.data = new[tr.nbytes];
                for (int i = 0; i < int'(tr.nbytes); i++) begin
                    get_mframe($sformatf("write data frame %0d", i), 9, v, t0, tx, abort);
                    if (abort) return;
                    tr.data[i] = v[8:1];
                    if (!(^v[8:0]) && tr.data_par_err_idx < 0) tr.data_par_err_idx = i;
                end
            end
            get_bpc("master", 4'b0001, bp, abort);
            if (abort) return;
        end else begin
            bit_s        rb[$];
            bit [3:0]    sown;
            int unsigned nb = 9 * tr.nbytes;
            int unsigned p, n_full = 0, n_half = 0;
            string       pers = "";
            bit          hs;
            get_bpc("master (read turnaround)", 4'b0001, bp, abort);
            if (abort) return;
            for (int k = 0; k < int'(nb); k++) begin
                string what = $sformatf("read data frame %0d bit %0d", k / 9, 8 - k % 9);
                get_bit(r, abort);
                if (abort) return;
                if (k == 0) begin
                    sown       = r.all & 4'b1110;
                    tr.slv_drv = sown;
                end
                if (r.any[0])
                    `uvm_error(get_name(), $sformatf("the master drives SDATA during a read data frame (%s)", what))
                else
                    chk_owner(what, r, sown);
                rb.push_back(r);
            end
            get_bpc("slave", sown, bp, abort);
            if (abort) return;
            // data bit periods: from each data bit's rising edge to the next one (the slave's park cycle ends the last)
            foreach (rb[k]) begin
                p = ((k + 1 < rb.size()) ? rb[k + 1].t_rise : bp.t_rise) - rb[k].t_rise;
                if (near(p, per_cmd))          n_full++;
                else if (near(p, 2 * per_cmd)) n_half++;
                if (k < 24) pers = {pers, $sformatf(" %0d", p)};
            end
            hs = (n_half == nb);
            tr.half_speed = hs;
            if (n_full != nb && !hs) begin
                n_rate_err++;
                if (cfg == null || cfg.chk_rate)
                    `uvm_error(get_name(), $sformatf("read data clock: %0d of %0d bit periods at the command period %0d, %0d at twice it, %0d at neither (periods:%s%s)",
                                                     n_full, nb, per_cmd, n_half, nb - n_full - n_half, pers, (nb > 24) ? " ..." : ""))
                else
                    `uvm_info(get_name(), $sformatf("(counted) irregular read data clock: periods%s%s, command period %0d",
                                                    pers, (nb > 24) ? " ..." : "", per_cmd), UVM_MEDIUM)
            end
            // a half-speed receiver samples each bit at the rising edge that ends it
            if (hs)
                foreach (rb[k]) begin
                    bit b_re = (k + 1 < rb.size()) ? rb[k + 1].b_rise : bp.b_rise;
                    if (b_re != rb[k].b)
                        `uvm_error(get_name(), $sformatf("half-speed read data frame %0d bit %0d: %0b at the falling edge, %0b at the next rising edge (its sampling edge)",
                                                         k / 9, 8 - k % 9, rb[k].b, b_re))
                    rb[k].b = b_re;
                end
            tr.data = new[tr.nbytes];
            for (int i = 0; i < int'(tr.nbytes); i++) begin
                bit [8:0] f;
                for (int j = 0; j < 9; j++) f = {f[7:0], rb[9 * i + j].b};
                tr.data[i] = f[8:1];
                if (f == 9'h0)    tr.nrf_mask[i] = 1'b1;
                else if (!(^f))   `uvm_error(get_name(), $sformatf("read data frame %0d: parity error (0x%03h)", i, f))
            end
        end
        settle();

        perr = tr.cmd_par_err || tr.addr_par_err || tr.data_par_err_idx >= 0;
        if (perr && cfg != null && cfg.chk_parity)
            `uvm_error(get_name(), {"parity error in a master frame: ", tr.convert2string()})
        n_seen++;
        `uvm_info(get_name(), tr.convert2string(), UVM_HIGH)
        nrf      = tr.nrf_mask != 0;
        addr_cls = (tr.addr < 16'h20) ? 0 : (tr.addr < 16'h40) ? 1 : 2;
        `odve_cov_sample(odve_rffe_cg, int'(tr.kind), int'(tr.nbytes), addr_cls, tr.usid == 4'h0, perr, nrf, tr.half_speed, tr.is_read())
        item_collected_port.write(tr);
    endtask

    virtual task run_phase(uvm_phase phase);
        bit abort;
        forever begin
            while (!ssc_now) sample();
            do begin
                collect(abort);
                if (abort) `uvm_error(get_name(), "SSC inside a command sequence: the sequence was aborted")
            end while (abort);
        end
    endtask

    virtual function void report_phase(uvm_phase phase);
        if (n_park[1] + n_park[2] + n_park[3] + n_park[4] + n_rate_err != 0)
            `uvm_info(get_name(), $sformatf("bus park violations: %0d missing, %0d wrong owner, %0d early release, %0d late release; %0d irregular read data clocks",
                                            n_park[1], n_park[2], n_park[3], n_park[4], n_rate_err), UVM_LOW)
    endfunction
endclass
