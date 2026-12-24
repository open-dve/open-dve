// Test-Logic-Reset from every one of the 16 states: through five TCKs with
// TMS=1 (each state in turn, then random ones) and through TRST_n. After
// each, the instruction must be IDCODE again (the DR read returns the
// IDCODE); USERDATA must survive a TMS reset and be cleared by TRST_n.
//
// Resets in the middle of a scan (G4), with bits already shifted:
//   TRST_n in Shift-IR    the scan is dropped (no Update-IR): IDCODE
//   TMS x5 in Shift-IR    TMS=1 leaves Shift-IR through Exit1-IR and
//                         Update-IR - the partly shifted IR is latched -
//                         and then Test-Logic-Reset selects IDCODE anyway
//   TRST_n in Shift-DR    the scan is dropped, USERDATA cleared
//   TMS x5 in Shift-DR    passes Update-DR: USERDATA takes the partly
//                         shifted value (n bits from TDI, one 0 shifted by
//                         the first TMS=1 TCK, the rest the captured value
//                         moved down), and IDCODE is selected
// There is no outstanding host operation to lose: the host itself issues
// the reset. The monitor drops a scan cut by TRST_n without an error and
// reports a TMS-cut scan as the (shorter) scan it was; the scoreboard
// applies both to its model, so every following TDO bit, the per-TAP
// instruction and the boundary pins are checked against the reset state;
// the test reads IDCODE / USERDATA itself after each one.
class reset_test extends base_test;
    `uvm_component_utils(reset_test)

    function new(string name = "reset_test", uvm_component parent = null);
        super.new(name, parent);
    endfunction : new

    task expect_idcode(string after);
        odve_jtag_vec_t tdo;
        dr('0, 32 * n_taps, tdo);
        expect_ok(idcode_in(tdo, 0) == env_o.cc_o.idcode(0), $sformatf("IDCODE selected after %s (read 0x%08h)", after, idcode_in(tdo, 0)));
    endtask

    task write_user(bit [31:0] v);
        odve_jtag_vec_t tdo, tdi = '0;
        ir_all(ODVE_JTAG_USERDATA);
        for (int unsigned t = 0; t < n_taps; t++) tdi |= odve_jtag_vec_t'(v) << (32 * t);
        dr(tdi, 32 * n_taps, tdo);
    endtask

    task read_user(output bit [31:0] v);
        odve_jtag_vec_t tdo;
        ir_all(ODVE_JTAG_USERDATA);
        dr('0, 32 * n_taps, tdo);
        v = 32'(tdo);
    endtask

    task expect_all_idcode(string after);
        settle();
        for (int unsigned k = 0; k < n_taps; k++)
            expect_ok(env_o.scb_o.ir_of(k) == ODVE_JTAG_IDCODE, $sformatf("TAP %0d instruction IDCODE after %s", k, after));
        expect_idcode(after);
    endtask

    task mid_scan_resets();
        bit [31:0] u, w;
        int unsigned n;
        odve_jtag_vec_t v;
        // TRST_n with bits in the IR shift register
        n = rng.urand(1, ir_total - 1);
        v = rng.bits(n);
        partial_scan(1, n, v);
        reset(1, rng.urand(0, 2));
        expect_all_idcode($sformatf("TRST_n in Shift-IR after %0d bits", n));
        // TMS x5 in Shift-IR: Update-IR on the way, then Test-Logic-Reset
        n = rng.urand(1, ir_total - 1);
        v = rng.bits(n);
        partial_scan(1, n, v);
        reset(0, rng.urand(0, 2));
        expect_all_idcode($sformatf("TMS reset in Shift-IR after %0d bits", n));
        // TRST_n in Shift-DR, USERDATA selected, bits shifted
        write_user(32'h1149_0A0A);
        ir_all(ODVE_JTAG_USERDATA);
        n = rng.urand(1, 30);
        partial_scan(0, n, rng.bits(n));
        reset(1, 1);
        expect_all_idcode($sformatf("TRST_n in Shift-DR after %0d bits", n));
        read_user(u);
        expect_ok(u == 32'h0, $sformatf("USERDATA 0x%08h cleared by TRST_n in Shift-DR after %0d bits", u, n));
        // TMS x5 in Shift-DR: Update-DR latches the partly shifted USERDATA
        write_user(32'hA5C3_0FF0);
        ir_all(ODVE_JTAG_USERDATA);
        n = rng.urand(1, 30);
        v = rng.bits(n);
        partial_scan(0, n, v);
        reset(0, 0);
        expect_all_idcode($sformatf("TMS reset in Shift-DR after %0d bits", n));
        read_user(u);
        if (n_taps == 1) begin
            // n bits from TDI, then the 0 shifted by the first TMS=1 TCK
            w = (32'hA5C3_0FF0 >> (n + 1)) | (32'(v) << (31 - n));
            expect_ok(u == w, $sformatf("USERDATA 0x%08h after a TMS reset %0d bits into Shift-DR, expected 0x%08h", u, n, w));
        end else
            `uvm_info("TEST", "chain: the partly shifted USERDATA is checked bit by bit by the scoreboard", UVM_MEDIUM)
        // and normal traffic again: USERDATA round trip
        write_user(32'h0BAD_F00D);
        read_user(u);
        expect_ok(u == 32'h0BAD_F00D, $sformatf("USERDATA round trip after the mid-scan resets: 0x%08h", u));
    endtask

    virtual task run_phase(uvm_phase phase);
        bit [31:0] u;
        super.run_phase(phase);
        phase.raise_objection(this);
        for (int s = 0; s < 16; s++) begin
            ir_all(ODVE_JTAG_BYPASS);
            goto_state(odve_jtag_state_e'(s));
            reset(0, s % 3);
            expect_idcode($sformatf("TMS reset from %s", odve_jtag_state_e'(s)));
        end
        repeat (4) begin
            goto_state(odve_jtag_state_e'(rng.urand(0, 15)));
            reset(1, 1);
            expect_idcode("TRST_n reset");
        end
        // USERDATA: kept by a TMS reset, cleared by TRST_n
        write_user(32'hC0DE_1149);
        reset(0);
        read_user(u);
        expect_ok(u == 32'hC0DE_1149, $sformatf("USERDATA 0x%08h kept over a TMS reset", u));
        write_user(32'h5A5A_A5A5);
        ir_all(ODVE_JTAG_USERDATA);
        goto_state(SH_DR);                     // in the middle of a DR scan ...
        reset(1);                              // ... TRST_n
        read_user(u);
        expect_ok(u == 32'h0, $sformatf("USERDATA 0x%08h cleared by TRST_n during Shift-DR", u));
        mid_scan_resets();
        phase.drop_objection(this);
    endtask : run_phase
endclass : reset_test
