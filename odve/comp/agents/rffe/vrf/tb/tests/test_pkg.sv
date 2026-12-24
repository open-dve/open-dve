`ifndef __TEST_PKG_SV
`define __TEST_PKG_SV

package test_pkg;
    `include "uvm_macros.svh"
    `include "odve_macro.sv"
    import uvm_pkg::*;
    import odve_rand_pkg::*;
    import odve_rffe_item_pkg::*;
    import odve_rffe_agent_pkg::*;
    import odve_rffe_seq_lib_pkg::*;
    import env_pkg::*;

    `include "base_test.sv"
    `include "reg_test.sv"
    `include "ext_test.sv"
    `include "extl_test.sv"
    `include "boundary_test.sv"
    `include "bcast_test.sv"
    `include "par_err_test.sv"
    `include "nrf_test.sv"
    `include "half_speed_test.sv"
    `include "hs_rate_test.sv"
    `include "park_err_test.sv"
    `include "rand_test.sv"
    `include "reset_test.sv"
    `include "x_test.sv"
endpackage

`endif
