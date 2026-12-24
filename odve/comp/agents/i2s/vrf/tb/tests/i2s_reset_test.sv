// Bus reset in the middle of traffic (rst_n: the DUT and both I2S buses).
// tc.frames frames go out from the port A transmitter; meanwhile the test
// resets three times, each at a different point of a port A frame:
//   1  at the frame start - one SCK period after the WS edge into the first
//      slot (I2S/TDM: the period before the first data bit; TDM: the frame
//      sync pulse)
//   2  in the middle of the first slot's data bits
//   3  in the last SCK periods of the frame (last slot, its last bits)
// each held for rst_ns (2.5 to 4 SCK periods), with at least 6 frames
// checked by both ports between two resets. What a reset does (README):
// the frame in progress is dropped by the transmitter (item.aborted) and
// discarded by the monitors without an error; the scoreboard flushes its
// expectations and its DUT model goes back to the reset state, checked
// against the DUT counters (0) one clk after rst_n rises. The test then
// requires: three resets seen by the scoreboard, frames matched on port A
// (and through the DUT on port B) after the last one, every check of the
// scoreboard clean, and the transmitter's sent + aborted items adding up.
class i2s_reset_test extends base_test;
    `uvm_component_utils(i2s_reset_test)

    virtual odve_i2s_if a_vif;
    virtual dut_cfg_if  dcfg;
    odve_rand           rng;
    int unsigned        n_rst = 3;

    function new(string name = "i2s_reset_test", uvm_component parent = null);
        super.new(name, parent);
    endfunction

    virtual function void configure();
        tc.frames = 40;
    endfunction

    virtual function void build_phase(uvm_phase phase);
        super.build_phase(phase);
        rng = new(get_full_name());
        if (!uvm_config_db#(virtual odve_i2s_if)::get(this, "", "a_vif", a_vif))
            `uvm_fatal(get_name(), "no a_vif")
        if (!uvm_config_db#(virtual dut_cfg_if)::get(this, "", "dcfg", dcfg))
            `uvm_fatal(get_name(), "no dcfg")
    endfunction

    // the rising SCK edge of port A at which the monitor sees the WS edge
    // into the first slot (frame start), then `after` more rising edges
    task wait_frame_pos(int unsigned after);
        logic prev;
        bit   have  = 0;          // prev valid (no X sentinel: Verilator is 2-state)
        bit   first = env_o.cfg_tx.ws_first();
        forever begin
            @(posedge a_vif.sck);
            if (a_vif.rst_n === 1'b1 && have && prev === !first && a_vif.ws === first) break;
            prev = a_vif.ws;
            have = 1;
        end
        repeat (after) @(posedge a_vif.sck);
        #(tc.sck_half_ns / 2);
    endtask

    task bus_reset(string where);
        dcfg.rst_ns = rng.urand(5, 8) * tc.sck_half_ns;
        `uvm_info("TEST", $sformatf("bus reset %s for %0d ns", where, dcfg.rst_ns), UVM_LOW)
        dcfg.rst_req = 1'b1;
        wait (a_vif.rst_n === 1'b0);
        dcfg.rst_req = 1'b0;
        wait (a_vif.rst_n === 1'b1);
    endtask

    // wait until both ports have checked n frames since the last reset
    task wait_checked(int unsigned n);
        while (env_o.scb_o.match_a_ep < n || (tc.has_dut() && env_o.scb_o.match_b_ep < n))
            #(tc.frame_ns());
    endtask

    virtual task run_phase(uvm_phase phase);
        odve_i2s_base_seq seq;
        int unsigned      n = tc.nslots * tc.slen;     // SCK periods per frame
        phase.raise_objection(this);
        fork
            begin
                seq = make_seq();
                seq.n = tc.frames;
                seq.start(env_o.agt_tx.sqr);
            end
            begin
                wait_checked(6);
                wait_frame_pos(1);
                bus_reset("at the frame start");
                wait_checked(6);
                wait_frame_pos(tc.slen / 2);
                bus_reset("in the middle of the first slot");
                wait_checked(6);
                wait_frame_pos(n - 3);
                bus_reset("in the last bits of the frame");
            end
        join
        #(4 * tc.frame_ns());
        phase.drop_objection(this);
    endtask

    virtual function void check_phase(uvm_phase phase);
        odve_i2s_drv_base d = env_o.agt_tx.drv;
        super.check_phase(phase);
        if (env_o.scb_o.n_resets != n_rst)
            `uvm_error(get_name(), $sformatf("scoreboard saw %0d bus resets, the test made %0d", env_o.scb_o.n_resets, n_rst))
        if (env_o.scb_o.match_a_ep == 0)
            `uvm_error(get_name(), "port A: no frame checked after the last reset")
        if (tc.has_dut() && env_o.scb_o.match_b_ep == 0)
            `uvm_error(get_name(), "port B: no frame through the DUT checked after the last reset")
        if (d.n_sent != tc.frames)
            `uvm_error(get_name(), $sformatf("transmitter took %0d items, the sequence sent %0d", d.n_sent, tc.frames))
        `uvm_info(get_name(), $sformatf("%0d resets; transmitter: %0d frames sent, %0d dropped mid-frame by a reset; monitor A dropped %0d partial frames; %0d port A / %0d port B frames checked after the last reset",
                                        env_o.scb_o.n_resets, d.n_sent, d.n_abort, env_o.mon_a.n_rst_drop, env_o.scb_o.match_a_ep, env_o.scb_o.match_b_ep), UVM_LOW)
    endfunction
endclass

// The monitors' X/Z checks (I2S_X): with the DUT transmitting on port B,
// top turns its SD into X for one SCK period (dcfg.x_sd, from a falling
// edge to the next) in n_inj frames; the port B monitor must report each
// one (demoted to info by the catcher and counted) and resynchronise. The
// scoreboard only counts (checks off, like the other negative tests).
// On Verilator (2-state) an X cannot be put on the bus: the injection is
// skipped with a message and only the clean traffic runs.
class i2s_x_test extends base_test;
    `uvm_component_utils(i2s_x_test)

    i2s_err_catcher     catcher;
    virtual odve_i2s_if b_vif;
    virtual dut_cfg_if  dcfg;
    int unsigned        n_inj = 3, expected = 0;

    function new(string name = "i2s_x_test", uvm_component parent = null);
        super.new(name, parent);
    endfunction

    virtual function void configure();
        tc.frames    = 20;
        tc.scb_check = 0;
    endfunction

    virtual function odve_i2s_base_seq make_seq();
        odve_i2s_base_seq seq = odve_i2s_frame_seq::type_id::create("frames");
        seq.w_val = '{70, 0, 10, 10, 10};   // non-zero frames: port B counts what it can resynchronise on
        return seq;
    endfunction

    virtual function void build_phase(uvm_phase phase);
        super.build_phase(phase);
        if (!tc.has_dut()) `uvm_fatal(get_name(), "needs the DUT (+i2s_slave=dut)")
        if (!uvm_config_db#(virtual odve_i2s_if)::get(this, "", "b_vif", b_vif))
            `uvm_fatal(get_name(), "no b_vif")
        if (!uvm_config_db#(virtual dut_cfg_if)::get(this, "", "dcfg", dcfg))
            `uvm_fatal(get_name(), "no dcfg")
        catcher = new("catcher");
        catcher.ids = '{"I2S_X"};
        uvm_report_cb::add(null, catcher);
    endfunction

    virtual task run_phase(uvm_phase phase);
        phase.raise_objection(this);
        fork
            super.run_phase(phase);
            begin
`ifdef VERILATOR
                `uvm_info("TEST", "i2s_x_test: Verilator is 2-state, no X can reach the bus - injection skipped", UVM_LOW)
`else
                for (int unsigned i = 0; i < n_inj; i++) begin
                    #(3 * tc.frame_ns());
                    @(negedge b_vif.sck);
                    dcfg.x_sd = 1'b1;
                    @(negedge b_vif.sck);
                    dcfg.x_sd = 1'b0;
                    expected++;
                end
`endif
            end
        join
        phase.drop_objection(this);
    endtask

    virtual function void check_phase(uvm_phase phase);
        super.check_phase(phase);
        if (env_o.mon_b.n_x_err != expected || catcher.n != expected)
            `uvm_error(get_name(), $sformatf("I2S_X: %0d injected, port B monitor reported %0d, catcher demoted %0d", expected, env_o.mon_b.n_x_err, catcher.n))
        else
            `uvm_info(get_name(), $sformatf("I2S_X: %0d injected, %0d detected", expected, env_o.mon_b.n_x_err), UVM_LOW)
        if (env_o.scb_o.match_b + 2 * n_inj + 3 < tc.frames)
            `uvm_error(get_name(), $sformatf("port B: only %0d of %0d frames intact around the injections", env_o.scb_o.match_b, tc.frames))
    endfunction
endclass
