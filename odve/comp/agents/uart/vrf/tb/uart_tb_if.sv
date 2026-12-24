// Testbench-only side band of the RTL echo device (vrf/dut/dut.sv): its
// configuration pins, written by the env (env.set_format), and its error
// status pulses, watched by the scoreboard. rst_req: a test asks top for a
// reset in the middle of traffic (top: rst_n = power-on AND NOT rst_req);
// set it with non-blocking assignments at clock edges.
interface uart_tb_if (
    input logic clk,
    input logic rst_n
);
    logic [5:0]  lcr;       // 16550 LCR[5:0]
    logic [15:0] div;       // clocks per 16x tick
    logic        afe;       // auto flow control
    logic        st_valid;
    logic        st_oe;
    logic        st_pe;
    logic        st_fe;
    logic        st_bi;
    logic [3:0]  rx_level;
    logic        rst_req = 1'b0;
endinterface
