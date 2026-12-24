// Zero samples are audio, not idle: deterministic patterns of all-zero and
// non-zero data frames (seq/odve_i2s_pattern_seq.sv), checked frame by frame
// on port A and through the DUT on port B (tb/env/scb.sv), where a
// processed all-zero frame and an idle window look the same on the pins and
// only the DUT counters tell them apart.
//   i2s_zero_test     every frame all-zero
//   i2s_alt_test      zero / random non-zero frames alternating
//   i2s_silence_test  4 frames, 24 frames of silence, 4 frames
//   i2s_impulse_test  one +full-scale sample in the middle of silence
class i2s_pattern_test extends base_test;
    `uvm_component_utils(i2s_pattern_test)
    odve_i2s_pat_e pattern = ODVE_I2S_PAT_ZERO;
    function new(string name = "i2s_pattern_test", uvm_component parent = null);
        super.new(name, parent);
    endfunction
    virtual function odve_i2s_base_seq make_seq();
        odve_i2s_pattern_seq s = odve_i2s_pattern_seq::type_id::create("pattern");
        s.pattern = pattern;
        return s;
    endfunction
endclass

class i2s_zero_test extends i2s_pattern_test;
    `uvm_component_utils(i2s_zero_test)
    function new(string name = "i2s_zero_test", uvm_component parent = null);
        super.new(name, parent);
        pattern = ODVE_I2S_PAT_ZERO;
    endfunction
    virtual function void configure();
        tc.frames = 16;
    endfunction
endclass

class i2s_alt_test extends i2s_pattern_test;
    `uvm_component_utils(i2s_alt_test)
    function new(string name = "i2s_alt_test", uvm_component parent = null);
        super.new(name, parent);
        pattern = ODVE_I2S_PAT_ALT;
    endfunction
endclass

class i2s_silence_test extends i2s_pattern_test;
    `uvm_component_utils(i2s_silence_test)
    function new(string name = "i2s_silence_test", uvm_component parent = null);
        super.new(name, parent);
        pattern = ODVE_I2S_PAT_SILENCE;
    endfunction
    virtual function void configure();
        tc.frames = 32;
    endfunction
endclass

class i2s_impulse_test extends i2s_pattern_test;
    `uvm_component_utils(i2s_impulse_test)
    function new(string name = "i2s_impulse_test", uvm_component parent = null);
        super.new(name, parent);
        pattern = ODVE_I2S_PAT_IMPULSE;
    endfunction
    virtual function void configure();
        tc.frames = 17;
    endfunction
endclass
