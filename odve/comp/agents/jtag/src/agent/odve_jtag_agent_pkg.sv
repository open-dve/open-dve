`ifndef ODVE_JTAG_AGENT_PKG
`define ODVE_JTAG_AGENT_PKG
package odve_jtag_agent_pkg;
    `include "uvm_macros.svh"
    `include "odve_macro.sv"
    import uvm_pkg::*;
    import odve_jtag_item_pkg::*;

    typedef enum { ODVE_JTAG_MASTER, ODVE_JTAG_SLAVE }     odve_jtag_role_e;
    typedef enum { ODVE_JTAG_SLV_MEM, ODVE_JTAG_SLV_SEQ }  odve_jtag_slv_mode_e;   // registers in the driver / in a sequence

    // Instruction set of the modelled TAP (4-bit IR). BYPASS is all ones as
    // the standard requires; every opcode not listed selects BYPASS too.
    localparam bit [3:0] ODVE_JTAG_EXTEST   = 4'h0;
    localparam bit [3:0] ODVE_JTAG_SAMPLE   = 4'h1;   // SAMPLE/PRELOAD
    localparam bit [3:0] ODVE_JTAG_IDCODE   = 4'h2;
    localparam bit [3:0] ODVE_JTAG_USERDATA = 4'h8;
    localparam bit [3:0] ODVE_JTAG_BYPASS   = 4'hF;
    localparam bit [3:0] ODVE_JTAG_IR_CAPTURE = 4'b0001;   // Capture-IR: two LSBs 01

    // Functional coverage (doc/fcov-plan.md 4.1), sampled by the monitor.
    // odve_jtag_cg: one sample per completed operation (reset or scan);
    //   kind 0 reset / 1 IR scan / 2 DR scan, len = scan length, instr = the
    //   instruction of the TAP nearest TDI (tap 0) after the operation, as
    //   decoded with the chain description (cfg.tap_ir_len) - BYPASS (all
    //   ones in that TAP's IR length) is 15, other codes >= 15 are 14,
    //   npause = pauses in the scan, idle = Run-Test/Idle cycles before it,
    //   trst = reset through TRST_n.
    // odve_jtag_fsm_cg: one sample per rising TCK (and per TRST_n), state =
    //   the state entered, arc = the transition taken, encoded
    //   from*1000 + TMS*100 + to (-1 for a TRST_n reset). cp_arc lists all 32
    //   (state, TMS) arcs of the TAP controller, transcribed from the IEEE
    //   1149.1 state diagram (Figure 6-1) - not from odve_jtag_next(): an arc
    //   the agent computed wrongly lands outside every bin and shows as a hole.
    // odve_jtag_instr_cg: after every IR scan, one sample per TAP of the
    //   chain: tap = its index (0 nearest TDI), instr = its new instruction
    //   (coded as in odve_jtag_cg); the cross says which TAP got which
    //   instruction, so a chain's second TAP is covered on its own.
`ifdef ODVE_COV_NATIVE
    covergroup odve_jtag_instr_cg with function sample(int tap, int instr);
        cp_tap:   coverpoint tap   { bins tap0 = {0}; bins tap1 = {1}; }   // the TB's longest chain has two TAPs
        cp_instr: coverpoint instr { bins extest = {0}; bins sample = {1}; bins idcode = {2}; bins user = {8};
                                     bins bypass = {15}; bins unassigned = {[3:7], [9:14]}; }
        x_tap_instr: cross cp_tap, cp_instr;
    endgroup

    covergroup odve_jtag_cg with function sample(int kind, int len, int instr, int npause, int idle, int trst);
        cp_kind:  coverpoint kind  { bins reset = {0}; bins ir = {1}; bins dr = {2}; }
        cp_len:   coverpoint len   { bins zero = {0}; bins one = {1}; bins short_ = {2, 3, [5:7]}; bins ir4 = {4};
                                     bins mid = {[8:31]}; bins w32 = {32}; bins w33_64 = {[33:64]}; bins long_ = {[65:$]}; }
        cp_instr: coverpoint instr { bins extest = {0}; bins sample = {1}; bins idcode = {2}; bins user = {8};
                                     bins bypass = {15}; bins unassigned = {[3:7], [9:14]}; }
        cp_pause: coverpoint npause { bins none = {0}; bins paused = {[1:$]}; }   // the master pauses at most once per scan
        cp_idle:  coverpoint idle  { bins b2b = {0}; bins some = {[1:4]}; bins many = {[5:$]}; }
        cp_trst:  coverpoint trst  { bins tms = {0}; bins trst = {1}; }
        x_kind_pause: cross cp_kind, cp_pause { ignore_bins rst = binsof(cp_kind.reset); }
    endgroup

    covergroup odve_jtag_fsm_cg with function sample(int state, int arc);
        cp_state: coverpoint state { bins st[] = {[0:15]}; }
        //                                 TMS = 0                     TMS = 1
        cp_arc:   coverpoint arc {
            bins tlr_0_rti      = {1};     bins tlr_1_tlr      = {100};     // Test-Logic-Reset
            bins rti_0_rti      = {1001};  bins rti_1_seldr    = {1102};    // Run-Test/Idle
            bins seldr_0_capdr  = {2003};  bins seldr_1_selir  = {2109};    // Select-DR-Scan
            bins capdr_0_shdr   = {3004};  bins capdr_1_ex1dr  = {3105};    // Capture-DR
            bins shdr_0_shdr    = {4004};  bins shdr_1_ex1dr   = {4105};    // Shift-DR
            bins ex1dr_0_padr   = {5006};  bins ex1dr_1_upddr  = {5108};    // Exit1-DR
            bins padr_0_padr    = {6006};  bins padr_1_ex2dr   = {6107};    // Pause-DR
            bins ex2dr_0_shdr   = {7004};  bins ex2dr_1_upddr  = {7108};    // Exit2-DR
            bins upddr_0_rti    = {8001};  bins upddr_1_seldr  = {8102};    // Update-DR
            bins selir_0_capir  = {9010};  bins selir_1_tlr    = {9100};    // Select-IR-Scan
            bins capir_0_shir   = {10011}; bins capir_1_ex1ir  = {10112};   // Capture-IR
            bins shir_0_shir    = {11011}; bins shir_1_ex1ir   = {11112};   // Shift-IR
            bins ex1ir_0_pair   = {12013}; bins ex1ir_1_updir  = {12115};   // Exit1-IR
            bins pair_0_pair    = {13013}; bins pair_1_ex2ir   = {13114};   // Pause-IR
            bins ex2ir_0_shir   = {14011}; bins ex2ir_1_updir  = {14115};   // Exit2-IR
            bins updir_0_rti    = {15001}; bins updir_1_seldr  = {15102};   // Update-IR
        }
    endgroup
`endif

    `include "odve_jtag_tap_model.sv"
    `include "odve_jtag_cfg.sv"
    `include "mon/odve_jtag_mon.sv"
    `include "mst/odve_jtag_mst_drv_base.sv"
    `include "odve_jtag_sqr.sv"
    `include "odve_jtag_slv_sqr.sv"
    `include "slv/odve_jtag_slv_drv.sv"
    `include "odve_jtag_agent.sv"
endpackage
`endif
