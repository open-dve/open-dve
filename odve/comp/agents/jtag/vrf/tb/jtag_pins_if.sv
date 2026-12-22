// Testbench view of the RTL TAPs' boundary-controlled output pins (G8):
// core = what each TAP's core logic would put on its pins (driven by top,
// changing every clk), pins = what the TAP actually drives (the RTL's
// pins_o), 8 bits per TAP, TAP k at [k*8 +: 8]. The scoreboard checks
// pins against core and its model of the boundary register / instruction.
interface jtag_pins_if;
    logic [15:0] core;
    logic [15:0] pins;
endinterface
