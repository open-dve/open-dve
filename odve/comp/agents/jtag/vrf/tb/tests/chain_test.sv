// Daisy chain of two TAPs (+jtag_slave=chain) with different IR lengths
// (tap[0] 4 bits, tap[1] 5): a 9-bit IR scan sets both instructions (the
// first 5 bits shifted reach tap[1], nearest TDO), DR lengths are the sum
// of the selected registers:
//   IDCODE + IDCODE    64 bits, both IDs
//   BYPASS + BYPASS    2-bit delay
//   USERDATA + BYPASS  33 bits, read/write tap[0]'s register through tap[1]'s bypass
//   BYPASS + USERDATA  33 bits, the other way round
// Runs on a single target too (then only the first TAP's half is meaningful
// and the scoreboard still checks every bit).
class chain_test extends base_test;
    `uvm_component_utils(chain_test)

    function new(string name = "chain_test", uvm_component parent = null);
        super.new(name, parent);
    endfunction : new

    virtual task run_phase(uvm_phase phase);
        odve_jtag_vec_t tdo, irtdo;
        super.run_phase(phase);
        phase.raise_objection(this);
        if (n_taps != 2) `uvm_fatal(get_name(), "chain_test needs +jtag_slave=chain")
        // IR capture of the chain: 0...01 from each TAP in its own length
        ir_rd(ir_vec('{ODVE_JTAG_IDCODE, ODVE_JTAG_IDCODE}), irtdo);
        expect_ok(irtdo == ir_capture_vec(), $sformatf("chain IR capture 0x%0h, expected 0x%0h", irtdo, ir_capture_vec()));
        settle();
        expect_ok(env_o.scb_o.ir_of(0) == ODVE_JTAG_IDCODE && env_o.scb_o.ir_of(1) == ODVE_JTAG_IDCODE, "both TAPs in IDCODE");
        dr('0, 64, tdo);
        expect_ok(idcode_in(tdo, 0) == env_o.cc_o.idcode(0) && idcode_in(tdo, 1) == env_o.cc_o.idcode(1),
              $sformatf("chain IDCODEs 0x%08h 0x%08h", idcode_in(tdo, 0), idcode_in(tdo, 1)));
        ir_ops('{ODVE_JTAG_BYPASS, ODVE_JTAG_BYPASS});
        dr(odve_jtag_vec_t'(16'hBEEF), 18, tdo);
        expect_ok(18'(tdo) == 18'(32'hBEEF << 2), $sformatf("2-bit bypass delay: 0x%0h", 18'(tdo)));
        // tap[0] USERDATA, tap[1] BYPASS
        ir_ops('{ODVE_JTAG_USERDATA, ODVE_JTAG_BYPASS});
        settle();
        expect_ok(env_o.scb_o.ir_of(0) == ODVE_JTAG_USERDATA && env_o.scb_o.ir_of(1) == 5'h1F,
                  $sformatf("tap[0] USERDATA, tap[1] BYPASS (5-bit 11111): 0x%0h 0x%0h", env_o.scb_o.ir_of(0), env_o.scb_o.ir_of(1)));
        dr(odve_jtag_vec_t'(32'hCAFE_F00D) << 1, 33, tdo);
        dr(odve_jtag_vec_t'(32'h1234_ABCD) << 1, 33, tdo, 17, 2);
        expect_ok(32'(tdo >> 1) == 32'hCAFE_F00D, $sformatf("tap[0] USERDATA 0x%08h", 32'(tdo >> 1)));
        // tap[0] BYPASS, tap[1] USERDATA: tap[1]'s 32 bits are shifted first
        ir_ops('{ODVE_JTAG_BYPASS, ODVE_JTAG_USERDATA});
        dr(odve_jtag_vec_t'(32'h0BAD_BEEF), 33, tdo);
        dr('0, 33, tdo);
        expect_ok(32'(tdo) == 32'h0BAD_BEEF, $sformatf("tap[1] USERDATA 0x%08h", 32'(tdo)));
        // and tap[0] still holds its value
        ir_ops('{ODVE_JTAG_USERDATA, ODVE_JTAG_BYPASS});
        dr('0, 33, tdo);
        expect_ok(32'(tdo >> 1) == 32'h1234_ABCD, $sformatf("tap[0] USERDATA kept 0x%08h", 32'(tdo >> 1)));
        // a 4-bit opcode that is BYPASS for tap[0] (1111) is unassigned for
        // tap[1]'s 5-bit IR (01111): still a 1-bit bypass register there
        ir(ir_vec('{32'hF, 32'hF}));
        settle();
        expect_ok(env_o.scb_o.ir_of(1) == 32'hF, $sformatf("tap[1] instruction 01111 (unassigned): 0x%0h", env_o.scb_o.ir_of(1)));
        dr(odve_jtag_vec_t'(16'h1234), 18, tdo);
        expect_ok(18'(tdo) == 18'(32'h1234 << 2), $sformatf("unassigned 01111 acts as BYPASS: 0x%0h", 18'(tdo)));
        phase.drop_objection(this);
    endtask : run_phase
endclass : chain_test
