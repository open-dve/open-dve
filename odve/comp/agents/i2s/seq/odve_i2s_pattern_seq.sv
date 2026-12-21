// Deterministic zero/non-zero patterns, back-to-back data frames (no idle
// frames in between: every zero here is digital silence sent as data):
//   ODVE_I2S_PAT_ZERO     every frame all-zero
//   ODVE_I2S_PAT_ALT      even frames all-zero, odd frames random non-zero
//   ODVE_I2S_PAT_SILENCE  4 random frames, n - 8 all-zero frames, 4 random
//   ODVE_I2S_PAT_IMPULSE  all-zero except frame n/2: +full scale in slot 0
// The random frames use no zero samples (w_val), so a frame is zero
// exactly where the pattern says.
class odve_i2s_pattern_seq extends odve_i2s_base_seq;
    `uvm_object_utils(odve_i2s_pattern_seq)

    odve_i2s_pat_e pattern = ODVE_I2S_PAT_ZERO;

    function new(string name = "odve_i2s_pattern_seq");
        super.new(name);
        w_val = '{60, 0, 10, 10, 10};
    endfunction

    function void zero(odve_i2s_item item);
        foreach (item.data[i]) item.data[i] = '0;
    endfunction

    virtual function void shape(odve_i2s_item item, int unsigned k);
        case (pattern)
            ODVE_I2S_PAT_ZERO:    zero(item);
            ODVE_I2S_PAT_ALT:     if (k % 2 == 0) zero(item);
            ODVE_I2S_PAT_SILENCE: if (k >= 4 && k + 4 < n) zero(item);
            default: begin        // ODVE_I2S_PAT_IMPULSE
                zero(item);
                if (k == n / 2) item.data[0] = item.mask() >> 1;
            end
        endcase
    endfunction
endclass
