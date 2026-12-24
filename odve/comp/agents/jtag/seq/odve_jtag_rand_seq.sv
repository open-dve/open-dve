// n random operations: resets (TMS or TRST_n), IR scans loading a known
// instruction (or an unassigned one, which must act as BYPASS) into every
// TAP of the chain, DR scans of random length and data, pauses, idle
// cycles, and now and then a detour to a random state. Values come from the
// odve_rand stream rng (spawned by the caller, or made from the sequence's
// name).
class odve_jtag_rand_seq extends uvm_sequence #(odve_jtag_item);
    `uvm_object_utils(odve_jtag_rand_seq)

    int unsigned n          = 40;
    int unsigned ir_lens [$] = '{4}; // the chain: IR length of each TAP, [0] nearest TDI
    int unsigned max_dr_len = 80;
    odve_rand    rng;

    function new(string name = "odve_jtag_rand_seq");
        super.new(name);
    endfunction

    // an instruction for a TAP with an IR of l bits
    function bit [31:0] pick_instr(int unsigned l);
        int unsigned k = rng.urand(0, 5);
        case (k)
            0: return ODVE_JTAG_EXTEST;
            1: return ODVE_JTAG_SAMPLE;
            2: return ODVE_JTAG_IDCODE;
            3: return ODVE_JTAG_USERDATA;
            4: return (32'h1 << l) - 1;            // BYPASS: all ones
            default: return rng.urand(3, 7);       // unassigned -> BYPASS
        endcase
    endfunction

    virtual task body();
        odve_jtag_item item;
        int unsigned   ir_total = 0;
        foreach (ir_lens[t]) ir_total += ir_lens[t];
        if (rng == null) rng = new(get_full_name());
        repeat (n) begin
            if (rng.chance(5)) begin
                item = odve_jtag_item::type_id::create("item");
                item.kind   = JTAG_GOTO;
                item.target = odve_jtag_state_e'(rng.urand(0, 15));
                start_item(item);
                finish_item(item);
            end
            item = odve_jtag_item::type_id::create("item");
            item.rng        = rng;
            item.ir_len     = ir_total;
            item.max_dr_len = max_dr_len;
            `odve_rand(item)
            if (item.kind == JTAG_IR && rng.chance(85)) begin
                // the TAP nearest TDO (the last) is shifted first: low bits
                int unsigned off = 0;
                item.tdi = '0;
                for (int t = ir_lens.size() - 1; t >= 0; t--) begin
                    bit [31:0] op = pick_instr(ir_lens[t]);
                    item.tdi |= odve_jtag_vec_t'(op) << off;
                    off += ir_lens[t];
                end
            end
            start_item(item);
            finish_item(item);
        end
    endtask
endclass
