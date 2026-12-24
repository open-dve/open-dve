class odve_jtag_cfg extends uvm_object;
    `uvm_object_utils(odve_jtag_cfg)

    odve_jtag_role_e     role     = ODVE_JTAG_MASTER;
    odve_jtag_slv_mode_e slv_mode = ODVE_JTAG_SLV_MEM;   // slave role only
    bit                  has_mon  = 1;                    // one monitor per bus
    virtual odve_jtag_if vif;

    // master: TCK = clk / (2 * tck_half)
    int unsigned tck_half = 1;
    int unsigned ir_len   = 4;      // total IR length of the chain the master talks to (random IR scans)

    // The chain description (TB configuration): the IR length of every TAP,
    // tap_ir_len[0] = the TAP nearest TDI. Empty = one TAP of ir_len bits.
    // The monitor decodes each TAP's instruction from it after Update-IR
    // (odve_jtag_item.tap_instr) and checks each TAP's Capture-IR 01; a
    // slave agent models TAP 0 with tap_ir_len[0] bits.
    int unsigned tap_ir_len [$];

    // monitor checks
    bit check_ir_capture = 1;       // the first two bits out of an IR scan must be 1, 0 (01 captured)
    bit check_tdo_oe     = 1;       // TDO driven exactly in Shift-IR/Shift-DR
    bit check_tdo_edge   = 1;       // TDO and its enable change only at the falling TCK (or TRST_n)

    // slave: the TAP it models (SLV_MEM; in SLV_SEQ the sequence owns the data registers)
    bit [31:0]   idcode         = 32'h1234_5679;
    bit [7:0]    pins           = 8'hA5;
    bit          err_ir_capture = 0;   // fault injection: Capture-IR loads 0000
    bit          err_tdo_oe     = 0;   // fault injection: TDO enabled outside the Shift states
    bit          err_tdo_edge   = 0;   // fault injection: TDO/enable driven at the rising TCK instead of the falling
    // master fault injection (X checks): TDI driven X instead of the bit
    // for scan bit err_x_tdi_at-1 of every DR scan (0 = off). 4-state
    // simulators only - Verilator turns the X into 0.
    int unsigned err_x_tdi_at   = 0;

    function new(string name = "odve_jtag_cfg");
        super.new(name);
    endfunction

    function int unsigned n_taps();
        return (tap_ir_len.size() == 0) ? 1 : tap_ir_len.size();
    endfunction

    // IR length of TAP k (k = 0 nearest TDI)
    function int unsigned tap_ir(int unsigned k);
        return (tap_ir_len.size() == 0) ? ir_len : tap_ir_len[k];
    endfunction

    // sum of the TAPs' IR lengths: one whole IR scan of the chain
    function int unsigned chain_ir_len();
        int unsigned n = 0;
        for (int unsigned k = 0; k < n_taps(); k++) n += tap_ir(k);
        return n;
    endfunction
endclass
