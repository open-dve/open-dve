// Read data clock injection (REQ-RFFE-024): the master clocks read data bits
// at 1.25x, 1.5x and 3x the command period, alternates twice the command
// period and the command period within a frame, or slows down only the last
// bit (the case a "slower than the command" rule took for half speed). With
// cfg.chk_rate cleared the monitor counts each such read; the count must
// equal the number injected, and only the clean half-speed reads may be
// reported as half speed. Clean reads at both rates run in between; the
// scoreboard checks every read's data against the model and against the
// master's own (rising-edge sampled at half speed) data.
class hs_rate_test extends base_test;
    `uvm_component_utils(hs_rate_test)

    int unsigned n_inj = 0;

    function new(string name = "hs_rate_test", uvm_component parent = null);
        super.new(name, parent);
    endfunction : new

    function int unsigned nb(odve_rffe_kind_e k, int unsigned n);
        return (k == ODVE_RFFE_REG_RD) ? 1 : n;
    endfunction

    function void rd(odve_rffe_dir_seq d, int unsigned i, int unsigned per, int unsigned mix);
        odve_rffe_kind_e rk[3] = '{ODVE_RFFE_REG_RD, ODVE_RFFE_EXT_RD, ODVE_RFFE_EXTL_RD};
        odve_rffe_kind_e k     = rk[i % 3];
        bit [3:0]        s     = (i % 2) ? env_o.cc_o.usid_sec : env_o.cc_o.usid_prim;
        odve_rffe_item   it    = d.add(k, s, 16'(i % 32), nb(k, 1 + i % 4));
        it.inj_rd_per = per;
        it.inj_rd_mix = mix;
        if (per != 0 || mix != 0) n_inj++;
    endfunction

    virtual task run_phase(uvm_phase phase);
        odve_rffe_base_seq w  = rand_seq("w", 16, 7'b0101011);   // writes: data to read back
        odve_rffe_dir_seq  dh = dir_seq("dh");
        odve_rffe_dir_seq  df = dir_seq("df");
        odve_rffe_mon      mon = env_o.agt.mon;
        int unsigned       pc  = 2 * env_o.cfg.sclk_half;        // command period in TB clocks
        int unsigned       per[3];
        int unsigned       n_hs = 0, i = 0, e0, h0, det, half;
        super.run_phase(phase);
        phase.raise_objection(this);
        per = '{pc * 5 / 4, pc * 3 / 2, 3 * pc};
        run_seq(w);
        env_o.cfg.chk_rate = 0;
        e0 = mon.n_rate_err;
        h0 = env_o.scb_o.n_half;
        // half-speed mode
        foreach (per[p]) begin
            rd(dh, i++, per[p], 0);
            rd(dh, i++, per[p], 0);
            rd(dh, i++, 0, 0); n_hs++;
        end
        rd(dh, i++, 0, 1);
        rd(dh, i++, 0, 1);
        rd(dh, i++, 0, 2);
        rd(dh, i++, 0, 0); n_hs++;
        env_o.cfg.half_speed_read = 1;
        run_seq(dh);
        // full-speed mode
        rd(df, i++, 0, 2);
        rd(df, i++, 0, 2);
        rd(df, i++, 0, 0);
        rd(df, i++, 0, 1);
        rd(df, i++, 2 * pc, 0);   // a whole read at half speed in full-speed mode: legal, reported as half speed
        n_inj--; n_hs++;
        rd(df, i++, 0, 0);
        env_o.cfg.half_speed_read = 0;
        run_seq(df);
        det  = mon.n_rate_err - e0;
        half = env_o.scb_o.n_half - h0;
        `uvm_info(get_name(), $sformatf("irregular read data clocks: injected %0d, detected %0d; half-speed reads: expected %0d, reported %0d",
                                        n_inj, det, n_hs, half), UVM_LOW)
        if (det != n_inj || half != n_hs)
            `uvm_error(get_name(), "the monitor's read data clock verdicts differ from the injected ones")
        env_o.cfg.chk_rate = 1;
        phase.drop_objection(this);
    endtask : run_phase
endclass : hs_rate_test
