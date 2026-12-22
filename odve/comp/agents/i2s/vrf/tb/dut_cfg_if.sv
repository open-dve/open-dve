// Static configuration pins of the DUT, written once by the env at build
// time (tb/env/env.sv) from the test's configuration, and the DUT's status
// outputs, read by the scoreboard (frame counters) together with the
// system clock its latency model is counted in.
interface dut_cfg_if;
    logic [1:0] fmt;
    logic [5:0] wlen;
    logic       slot32;
    logic [3:0] nslots;
    logic       rx_master;
    logic       tx_master;
    logic [7:0] half;
    // status (DUT outputs, wired in top)
    logic        clk;
    logic        rst_n;
    logic [15:0] cnt_rx;        // frames received on port A
    logic [15:0] cnt_tx;        // processed frames sent on port B (idle windows not counted)
    logic [15:0] cnt_overrun;   // received frames overwritten before port B took them
    // test controls, acted on by top
    logic        rst_req = 1'b0;   // a rising edge: top pulls rst_n low for rst_ns (bus + DUT reset mid-traffic)
    int unsigned rst_ns  = 500;
    logic        x_sd    = 1'b0;   // 1: the DUT's port B SD reaches the bus as X (monitor X check)
endinterface
