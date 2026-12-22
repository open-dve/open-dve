// Passive SPMI observer. Oversamples SCLK/SDATA at every TB clock (the same
// way the RTL slave does), finds each Sequence Start Condition, decodes the
// command frame and follows the sequence it announces: address frames, write
// data frames or the read turnaround + slave data frames, the ACK/NACK cycle
// of every non-read command, bus park. One item per complete sequence on
// item_collected_port, sampled into odve_spmi_cg.
//
// Every bit is recorded with: the value at the falling edge, the time of its
// rising edge, the drivers enabled at any time while SCLK was high (`any`)
// and the drivers enabled for the whole high phase after the turn-on
// allowance cfg.drv_lat (`all`). Ownership is checked per bit, not per frame.
//
// Protocol checks (UVM_ERROR):
//   - more than one SDATA driver enabled at once (contention)
//   - SDATA changing at the SCLK falling edge it is sampled at (setup)
//   - per bit: a master frame bit not driven by the master alone for the
//     whole SCLK-high phase; the master driving during the slave's read data
//     frames or the ACK/NACK bit; a slave bit driven by another driver than
//     the slave's first bit (an undriven first bit = no slave answers: every
//     slave bit must then be undriven)
//   - bus park cycles (cfg.chk_park; always counted in n_park[]): the
//     expected owner (the master after its last frame; after the read data
//     or the ACK/NACK bit the driver of the slave's bits, nobody when no
//     slave answered) must drive it for the whole high phase - MISSING when
//     nobody drives it (a 0 held by the bus keeper does not count),
//     WRONG_OWNER when another driver is enabled, EARLY when the owner drops
//     out before the falling edge, LATE when a driver of the park cycle is
//     still enabled cfg.drv_lat TB clocks after the falling edge; an
//     actively driven park cycle must be 0
//   - a parity error in a master frame, a NACK (both cfg.chk_parity), a
//     parity error in read data (an NRF - all nine bits 0 - is not one)
//   - an unsupported command code, an SSC inside a sequence
//   - X/Z (4-state simulators only): SCLK, SDATA and oe_all are checked with
//     $isunknown at every TB clock out of reset, before they are turned into
//     2-state bits (id SPMI_X; cfg.chk_x cleared: only counted in n_x)
//
// Bus reset (rst_n low, doc/spec.md "Bus reset"): the sequence being
// collected is discarded - not published, not sampled into coverage, no
// protocol error - and counted in n_rst_discard; the reset itself goes out
// on rst_port (an item with bus_reset set, the discarded part if there was
// one) after any sequence that completed before it, so a scoreboard returns
// its model to the reset values in the right order. A pending bus park
// release check is dropped. `ph` tells where in a sequence the monitor is.
class odve_spmi_mon extends uvm_monitor;
    `uvm_component_utils(odve_spmi_mon)

    // one observed bit
    typedef struct packed {
        bit          b;        // at the falling edge
        bit          b_rise;   // at the rising edge that started the bit (the previous bit's end)
        bit [3:0]    any;      // drivers enabled at any sample while SCLK was high
        bit [3:0]    all;      // drivers enabled at every high sample after cfg.drv_lat
        int unsigned t_rise;   // TB clock count of the rising edge
    } bit_s;

    uvm_analysis_port #(odve_spmi_item) item_collected_port;
    uvm_analysis_port #(odve_spmi_item) rst_port;   // one item (bus_reset = 1) per bus reset
    virtual odve_spmi_if vif;
    odve_spmi_cfg        cfg;
    int unsigned n_seen = 0;
    int unsigned n_park[5];          // bus park violations by odve_spmi_park_e (index 0 unused)
    int unsigned n_x = 0;            // TB clocks with an X/Z on SCLK, SDATA or oe_all (out of reset)
    int unsigned n_rst = 0;          // bus resets seen (after the power-on reset)
    int unsigned n_rst_discard = 0;  // sequences a bus reset cut short (discarded)
    odve_spmi_ph_e ph = ODVE_SPMI_PH_IDLE;
    odve_spmi_ph_e rst_ph = ODVE_SPMI_PH_IDLE;   // the phase the last bus reset hit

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
    // reset
    bit          in_rst = 1;         // rst_n low at the last sample (the power-on reset is not counted)
    bit          rst_seen = 0;       // a bus reset began, not handled yet
    odve_spmi_item cur;              // the sequence being collected

    `odve_cov_create(odve_spmi_cg)

    function new(string name = "odve_spmi_mon", uvm_component parent = null);
        super.new(name, parent);
    endfunction

    virtual function void build_phase(uvm_phase phase);
        super.build_phase(phase);
        item_collected_port = new("item_collected_port", this);
        rst_port            = new("rst_port", this);
        foreach (n_park[i]) n_park[i] = 0;
    endfunction

    function int unsigned lat();
        return (cfg != null) ? cfg.drv_lat : 1;
    endfunction

    function void park_err(odve_spmi_park_e k, string msg);
        n_park[int'(k)]++;
        if (cfg == null || cfg.chk_park) `uvm_error(get_name(), {k.name(), ": ", msg})
        else                             `uvm_info(get_name(), {"(counted) ", k.name(), ": ", msg}, UVM_MEDIUM)
    endfunction

    // the drivers of a bus park cycle must be off cfg.drv_lat clocks after its falling edge
    function void rel_check();
        if ((oe & rel_drv) != 0)
            park_err(ODVE_SPMI_PARK_LATE, $sformatf("%s bus park cycle: driver(s) %b still enabled %0d TB clock(s) after the falling edge",
                                                    rel_who, oe & rel_drv, lat()));
        rel_drv = '0;
    endfunction

    // X/Z on the bus, checked on the 4-state values before sample() turns them into bits
    function void x_check();
        if (!$isunknown({vif.sclk, vif.sdata, vif.oe_all})) return;
        n_x++;
        if (cfg == null || cfg.chk_x)
            `uvm_error("SPMI_X", $sformatf("%s: X/Z on the bus: SCLK=%b SDATA=%b oe_all=%b", get_full_name(), vif.sclk, vif.sdata, vif.oe_all))
        else
            `uvm_info("SPMI_X", $sformatf("(counted) X/Z on the bus: SCLK=%b SDATA=%b oe_all=%b", vif.sclk, vif.sdata, vif.oe_all), UVM_MEDIUM)
    endfunction

    // one TB clock: update the edge / SSC detection and the high-phase driver record
    task sample();
        @(posedge vif.clk);
        sc_q = sc;
        sd_q = sd;
        oe_q = oe;
        if ($isunknown(vif.rst_n))
            `uvm_error("SPMI_X", $sformatf("%s: rst_n is %b", get_full_name(), vif.rst_n))
        if (vif.rst_n === 1'b1) x_check();
        sc   = (vif.sclk === 1'b1);
        sd   = (vif.sdata === 1'b1);
        oe   = vif.oe_all;
        t++;
        if (vif.rst_n !== 1'b1) begin
            if (!in_rst) rst_seen = 1;
            in_rst = 1;
            armed = 0; rise = 0; fall = 0; ssc_now = 0; rel_drv = '0;
            return;
        end
        in_rst = 0;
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

    // next bit (sampled at the SCLK falling edge); abort = an SSC or a bus reset came first
    task get_bit(output bit_s r, output bit abort);
        abort = 0;
        forever begin
            sample();
            if (ssc_now || in_rst) begin abort = 1; return; end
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
            park_err(ODVE_SPMI_PARK_WRONG_OWNER, $sformatf("%s bus park cycle driven by %b, expected %s", who, r.any, exp_s));
        else if (own != 0 && (r.any & own) == 0)
            park_err(ODVE_SPMI_PARK_MISSING, $sformatf("%s bus park cycle not driven by %b (SDATA=%0b only held by the bus keeper)", who, own, r.b));
        else if (own != 0 && (r.all & own) != own)
            park_err(ODVE_SPMI_PARK_EARLY, $sformatf("%s bus park cycle: %b released SDATA before the falling edge", who, own));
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

    // the slave's bits after the master's park cycle: n bits, then the slave's park cycle
    task get_slave(odve_spmi_item tr, int unsigned n, string what, output bit [143:0] bits, output bit abort);
        bit_s     r, bp;
        bit [3:0] sown = '0;
        bits = '0;
        for (int k = 0; k < int'(n); k++) begin
            string w = $sformatf("%s bit %0d", what, k);
            get_bit(r, abort);
            if (abort) return;
            if (k == 0) begin
                sown       = r.all & 4'b1110;
                tr.slv_drv = sown;
            end
            if (r.any[0])
                `uvm_error(get_name(), $sformatf("the master drives SDATA during the slave's %s", w))
            else
                chk_owner(w, r, sown);
            bits = {bits[142:0], r.b};
        end
        ph = ODVE_SPMI_PH_SPARK;
        get_bpc("slave", sown, bp, abort);
    endtask

    // follows one sequence after its SSC; abort = another SSC started inside it
    task collect(output bit abort);
        odve_spmi_item tr = odve_spmi_item::type_id::create("tr");
        bit [12:0]   v;
        bit [143:0]  sb;
        bit_s        bp;
        int unsigned t0, t1;
        bit [7:0]    c;
        bit          perr, nrf;
        int          addr_cls;

        cur = tr;
        ph  = ODVE_SPMI_PH_CMD;
        get_mframe("command frame", 13, v, t0, t1, abort);
        if (abort) return;
        tr.sid         = v[12:9];
        c              = v[8:1];
        tr.cmd_par_err = !(^v);
        if (!tr.decode(c)) begin
            `uvm_error(get_name(), $sformatf("unsupported command 0x%02h (sid %0h)", c, tr.sid))
            return;
        end
        if (tr.naddr() != 0) ph = ODVE_SPMI_PH_ADDR;
        for (int i = 0; i < int'(tr.naddr()); i++) begin
            get_mframe("address frame", 9, v, t0, t1, abort);
            if (abort) return;
            tr.addr = {tr.addr[7:0], v[8:1]};
            if (!(^v[8:0])) tr.addr_par_err = 1;
        end
        if (!tr.is_read()) begin
            if (tr.has_wdata()) begin
                ph      = ODVE_SPMI_PH_WDATA;
                tr.data = new[tr.nbytes];
                for (int i = 0; i < int'(tr.nbytes); i++) begin
                    get_mframe($sformatf("write data frame %0d", i), 9, v, t0, t1, abort);
                    if (abort) return;
                    tr.data[i] = v[8:1];
                    if (!(^v[8:0]) && tr.data_par_err_idx < 0) tr.data_par_err_idx = i;
                end
            end
            ph = ODVE_SPMI_PH_MPARK;
            get_bpc("master", 4'b0001, bp, abort);
            if (abort) return;
            ph = ODVE_SPMI_PH_ACK;
            get_slave(tr, 1, "ACK/NACK", sb, abort);
            if (abort) return;
            tr.ack = sb[0];
        end else begin
            ph = ODVE_SPMI_PH_MPARK;
            get_bpc("master (read turnaround)", 4'b0001, bp, abort);
            if (abort) return;
            ph = ODVE_SPMI_PH_RDATA;
            get_slave(tr, 9 * tr.nbytes, "read data", sb, abort);
            if (abort) return;
            tr.data = new[tr.nbytes];
            for (int i = 0; i < int'(tr.nbytes); i++) begin
                bit [8:0] f = sb[9 * (int'(tr.nbytes) - 1 - i) +: 9];
                tr.data[i] = f[8:1];
                if (f == 9'h0)  tr.nrf_mask[i] = 1'b1;
                else if (!(^f)) `uvm_error(get_name(), $sformatf("read data frame %0d: parity error (0x%03h)", i, f))
            end
        end
        settle();
        ph  = ODVE_SPMI_PH_IDLE;
        cur = null;

        perr = tr.cmd_par_err || tr.addr_par_err || tr.data_par_err_idx >= 0;
        if (cfg != null && cfg.chk_parity) begin
            if (perr)                          `uvm_error(get_name(), {"parity error in a master frame: ", tr.convert2string()})
            else if (!tr.is_read() && !tr.ack) `uvm_error(get_name(), {"NACK: ", tr.convert2string()})
        end
        n_seen++;
        `uvm_info(get_name(), tr.convert2string(), UVM_HIGH)
        nrf      = tr.nrf_mask != 0;
        addr_cls = (tr.addr < 16'h20) ? 0 : (tr.addr < 16'h40) ? 1 : (tr.addr == 16'h40) ? 2 : 3;
        `odve_cov_sample(odve_spmi_cg, int'(tr.kind), int'(tr.nbytes), addr_cls, perr, tr.ack, !tr.is_read(), nrf, tr.is_read())
        item_collected_port.write(tr);
    endtask

    // a bus reset began: drop the sequence it cut short (if any) and tell the subscribers
    function void on_reset();
        odve_spmi_item r = cur;
        n_rst++;
        if (r != null) begin
            n_rst_discard++;
            `uvm_info(get_name(), $sformatf("bus reset in phase %s: sequence discarded (%s)", ph.name(), r.convert2string()), UVM_MEDIUM)
        end else begin
            `uvm_info(get_name(), "bus reset between sequences", UVM_MEDIUM)
            r = odve_spmi_item::type_id::create("rst");
        end
        r.bus_reset = 1;
        rst_ph      = ph;
        rst_port.write(r);
        cur      = null;
        ph       = ODVE_SPMI_PH_IDLE;
        rst_seen = 0;
    endfunction

    virtual task run_phase(uvm_phase phase);
        bit abort;
        forever begin
            sample();
            if (rst_seen) on_reset();
            if (!ssc_now) continue;
            do begin
                collect(abort);
                if (rst_seen) begin
                    on_reset();      // after the sequence, if it completed before the reset
                    abort = 0;
                end else if (abort) begin
                    `uvm_error(get_name(), "SSC inside a command sequence: the sequence was aborted")
                end
            end while (abort);
            cur = null;
            ph  = ODVE_SPMI_PH_IDLE;
        end
    endtask

    virtual function void report_phase(uvm_phase phase);
        if (n_park[1] + n_park[2] + n_park[3] + n_park[4] != 0)
            `uvm_info(get_name(), $sformatf("bus park violations: %0d missing, %0d wrong owner, %0d early release, %0d late release",
                                            n_park[1], n_park[2], n_park[3], n_park[4]), UVM_LOW)
        if (n_rst + n_x != 0)
            `uvm_info(get_name(), $sformatf("%0d bus resets (%0d sequences discarded), %0d X/Z samples", n_rst, n_rst_discard, n_x), UVM_LOW)
    endfunction
endclass
