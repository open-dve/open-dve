// EXTEST and SAMPLE/PRELOAD: both select the 8-bit boundary register,
// which captures the TAP's pins (8'hA5 + TAP index) and latches the shifted
// value at Update-DR. The boundary-controlled output pins (pins_o of the
// RTL, jtag_pins_if) carry that latched value only while the instruction is
// EXTEST, and the core's own (changing) value otherwise:
//   SAMPLE/PRELOAD   pins follow the core; PRELOAD loads the latch unseen
//   EXTEST           right after Update-IR the pins show the PRELOADed value,
//                    after every Update-DR the value just shifted in
//   BYPASS, IDCODE   pins follow the core again; the latch is kept, so the
//                    next EXTEST drives the last value
//   TRST_n           clears the latch and selects IDCODE: core, then EXTEST
//                    drives 00
// The scoreboard checks the pins against its model at every TCK (SCB_PINS);
// this test checks them at the points above itself as well. Every TAP of a
// chain gets the same instruction; the scan is 8 bits per TAP.
class bsr_test extends base_test;
    `uvm_component_utils(bsr_test)

    int unsigned n_pin_ok = 0;

    function new(string name = "bsr_test", uvm_component parent = null);
        super.new(name, parent);
    endfunction : new

    // the 8 bits a boundary DR scan of the chain leaves in TAP k's register
    // (the TAP nearest TDO holds the first bits shifted)
    function bit [7:0] bsr_part(odve_jtag_vec_t v, int unsigned k);
        return 8'(v >> (8 * (n_taps - 1 - k)));
    endfunction

    // the pins at the next falling clk: TAP k drives exp[k] (ext) or its core
    task check_pins(string what, bit ext, bit [7:0] exp [$]);
        virtual jtag_pins_if p = env_o.scb_o.pins_vif;
        @(negedge env_o.cfg.vif.clk);
        for (int unsigned k = 0; k < n_taps; k++) begin
            bit [7:0] got  = p.pins[k*8 +: 8];
            bit [7:0] want = ext ? exp[k] : p.core[k*8 +: 8];
            string    src  = "core";
            if (ext) src = "boundary register";
            if (got == want) n_pin_ok++;
            expect_ok(!$isunknown(p.pins[k*8 +: 8]) && got == want,
                      $sformatf("%s: TAP %0d pins 0x%02h, expected 0x%02h (%s)", what, k, got, want, src));
        end
    endtask

    virtual task run_phase(uvm_phase phase);
        odve_jtag_vec_t tdo, v, pre;
        bit [7:0]       exp [$];
        int unsigned    len = 8 * n_taps;
        super.run_phase(phase);
        phase.raise_objection(this);
        check_pins("after power-on (IDCODE)", 0, exp);
        ir_all(ODVE_JTAG_SAMPLE, 1);
        check_pins("SAMPLE/PRELOAD selected", 0, exp);
        dr(rng.bits(len), len, tdo);                       // SAMPLE captures the pins, PRELOAD the shifted value
        for (int unsigned k = 0; k < n_taps; k++) begin
            bit [7:0] got = 8'(tdo >> (8 * (n_taps - 1 - k)));
            expect_ok(got == env_o.cc_o.pins(k), $sformatf("SAMPLE TAP %0d captured 0x%02h, expected pins 0x%02h", k, got, env_o.cc_o.pins(k)));
        end
        pre = rng.bits(len);
        dr(pre, len, tdo, 3, 2);                           // PRELOAD (paused once)
        check_pins("after PRELOAD: still the core", 0, exp);
        idle(5);
        check_pins("SAMPLE/PRELOAD, idle", 0, exp);
        ir_all(ODVE_JTAG_EXTEST, 2);
        exp.delete();
        for (int unsigned k = 0; k < n_taps; k++) exp.push_back(bsr_part(pre, k));
        check_pins("EXTEST after PRELOAD", 1, exp);
        repeat (4) begin
            int unsigned n_idle;
            v      = rng.bits(len);                     // one odve_rand draw per statement
            n_idle = rng.urand(0, 3);
            dr(v, len, tdo, 0, 1, n_idle);
            exp.delete();
            for (int unsigned k = 0; k < n_taps; k++) exp.push_back(bsr_part(v, k));
            check_pins("EXTEST after Update-DR", 1, exp);
        end
        for (int unsigned k = 0; k < n_taps; k++) begin
            bit [7:0] got = 8'(tdo >> (8 * (n_taps - 1 - k)));
            expect_ok(got == env_o.cc_o.pins(k), $sformatf("EXTEST TAP %0d captured 0x%02h, expected pins 0x%02h", k, got, env_o.cc_o.pins(k)));
        end
        ir_all(ODVE_JTAG_BYPASS);
        check_pins("BYPASS: back to the core", 0, exp);
        idle(3);
        check_pins("BYPASS, idle", 0, exp);
        ir_all(ODVE_JTAG_IDCODE);
        check_pins("IDCODE", 0, exp);
        ir_all(ODVE_JTAG_EXTEST);
        check_pins("EXTEST again: the latch kept its value", 1, exp);
        reset(0);
        check_pins("TMS reset (IDCODE): core", 0, exp);
        ir_all(ODVE_JTAG_EXTEST);
        check_pins("EXTEST after a TMS reset: latch kept", 1, exp);
        reset(1);
        check_pins("TRST_n (IDCODE): core", 0, exp);
        ir_all(ODVE_JTAG_EXTEST);
        exp.delete();
        for (int unsigned k = 0; k < n_taps; k++) exp.push_back(8'h00);
        check_pins("EXTEST after TRST_n: latch cleared", 1, exp);
        phase.drop_objection(this);
    endtask : run_phase

    virtual function void check_phase(uvm_phase phase);
        super.check_phase(phase);
        if (env_o.scb_o.n_pins_ext == 0 || n_pin_ok == 0)
            `uvm_error(get_name(), $sformatf("boundary pins: %0d scoreboard checks under EXTEST, %0d test checks passed",
                                             env_o.scb_o.n_pins_ext, n_pin_ok))
    endfunction
endclass : bsr_test
