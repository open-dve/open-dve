package env_pkg;
    `include "uvm_macros.svh"
    import uvm_pkg::*;
    import odve_tr_trace_pkg::*;
    import odve_i2c_item_pkg::*;
    import odve_i2c_agent_pkg::*;

    // the target's addresses: DUT parameters, slave agent cfg, scoreboard
    parameter bit [6:0] TGT_ADDR7  = 7'h50;
    parameter bit [9:0] TGT_ADDR10 = 10'h2A5;
    // the second target of +i2c_slave=multi (slave agent next to the DUT):
    // its 10-bit address shares a9..a8 with TGT_ADDR10, so both answer A1
    parameter bit [6:0] TGT2_ADDR7  = 7'h51;
    parameter bit [9:0] TGT2_ADDR10 = 10'h2A6;

    `include "cc.sv"
    `include "scb.sv"
    `include "env.sv"
endpackage : env_pkg
