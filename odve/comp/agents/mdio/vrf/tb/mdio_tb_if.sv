// Testbench-only side band: a test asks top for a bus reset in the middle
// of traffic by holding rst_req high (top: rst_n = power-on reset AND NOT
// rst_req). Synchronous to clk; set it with non-blocking assignments.
interface mdio_tb_if (
    input logic clk
);
    logic rst_req = 1'b0;
endinterface
