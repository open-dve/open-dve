`ifndef ODVE_RFFE_ITEM_PKG
`define ODVE_RFFE_ITEM_PKG
package odve_rffe_item_pkg;
    `include "uvm_macros.svh"
    import uvm_pkg::*;
    import odve_rand_pkg::*;

    // The RFFE command sequences the agent knows (doc/spec.md, "Command
    // sequences"). The numeric values are the coverage encoding of `kind`.
    typedef enum int {
        ODVE_RFFE_REG0_WR = 0,   // 1DDD_DDDD             Register 0 Write (7-bit data in the command frame)
        ODVE_RFFE_REG_WR  = 1,   // 010A_AAAA + 1 data     Register Write (5-bit address)
        ODVE_RFFE_REG_RD  = 2,   // 011A_AAAA + 1 data     Register Read
        ODVE_RFFE_EXT_WR  = 3,   // 0000_BBBB + addr + 1..16 data   Extended Register Write
        ODVE_RFFE_EXT_RD  = 4,   // 0010_BBBB + addr + 1..16 data   Extended Register Read
        ODVE_RFFE_EXTL_WR = 5,   // 0011_0BBB + 2 addr + 1..8 data  Extended Register Write Long
        ODVE_RFFE_EXTL_RD = 6    // 0011_1BBB + 2 addr + 1..8 data  Extended Register Read Long
    } odve_rffe_kind_e;

    // Bus park / SDATA ownership violations (doc/spec.md, "Bus park and
    // ownership"): what the master driver injects (item.inj_park) and what
    // the monitor counts (odve_rffe_mon::n_park, indexed by the value).
    typedef enum int {
        ODVE_RFFE_PARK_OK          = 0,
        ODVE_RFFE_PARK_MISSING     = 1,   // the park cycle is not actively driven (only the bus keeper holds the line)
        ODVE_RFFE_PARK_WRONG_OWNER = 2,   // a driver other than the expected owner drives the park cycle
        ODVE_RFFE_PARK_EARLY       = 3,   // the owner releases SDATA before the falling edge
        ODVE_RFFE_PARK_LATE        = 4    // the owner still drives SDATA after the permitted release latency
    } odve_rffe_park_e;

    `include "odve_rffe_item.sv"
endpackage
`endif
