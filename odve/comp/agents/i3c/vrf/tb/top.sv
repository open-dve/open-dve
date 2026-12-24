module top;
    import uvm_pkg::*;
    import test_pkg::*;

    logic clk   = 1'b0;
    logic rst_n = 1'b0;
    always #5 clk = ~clk;
    initial begin
        repeat (3) @(posedge clk);
        // non-blocking: the flops clocked by this same edge still see reset (a
        // blocking release races them - ModelSim and Verilator order it differently)
        rst_n <= 1'b1;
    end

    odve_i3c_if i3c_if (.clk(clk), .rst_n(rst_n));

    // Reset in the middle of traffic (reset_test): on i3c_if.rst_req, rst_n
    // goes low for 5 clks, wherever the bus is; then rst_req is cleared.
    // Changed at negedge clk: the controller driver works at posedge (and
    // talks to its sequencer there), so a reset never lands in the middle of
    // a sequencer handshake.
    always @(negedge clk)
        if (i3c_if.rst_req === 1'b1 && rst_n === 1'b1) begin
            rst_n <= 1'b0;
            repeat (5) @(negedge clk);
            rst_n <= 1'b1;
            @(negedge clk);
            i3c_if.rst_req <= 1'b0;
        end

`ifndef VERILATOR
    // X/Z injection (xz_test): one clk of X on SDA (xz_req 1) or Z on SCL
    // (xz_req 2) in the middle of an SCL low phase, where no driver or
    // target samples SDA and SCL stays low, so only the monitor's X/Z check
    // can notice it. 4-state simulators only.
    always @(posedge clk)
        if (i3c_if.xz_req != 2'd0) begin
            @(negedge i3c_if.scl);
            @(posedge clk);
            #1;
            if (i3c_if.xz_req == 2'd1) force i3c_if.sda = 1'bx;
            else                       force i3c_if.scl = 1'bz;
            @(posedge clk);
            #1;
            release i3c_if.sda;
            release i3c_if.scl;
            i3c_if.xz_req = 2'd0;
        end
`endif

    // The RTL target is on the bus for +i3c_target=dut|both (default dut).
    // Its SDA enable is gated here, so with the target agent alone the DUT
    // sees the bus but never drives it. Bus resolution (pull-up, open-drain
    // lows, push-pull highs) is plain logic inside the interface - no inout.
    bit    dut_en = 1'b1;
    string tsel;
    initial if ($value$plusargs("i3c_target=%s", tsel)) dut_en = (tsel == "dut" || tsel == "both");

    logic       dut_sda_o, dut_sda_oe, dut_sda_pp, dut_ibi_pending, dut_has_da;
    logic [6:0] dut_da;
    assign i3c_if.d_sda_oe = dut_en & dut_sda_oe;
    assign i3c_if.d_sda_o  = dut_sda_o;
    assign i3c_if.d_sda_pp = dut_en & dut_sda_pp;

    dut #(
        .PID         (env_pkg::DUT_PID),
        .BCR         (env_pkg::DUT_BCR),
        .DCR         (env_pkg::DUT_DCR),
        .STATIC_ADDR (env_pkg::DUT_SA),
        .NREG        (env_pkg::NREGS)
    ) dut_i (
        .clk         (clk),
        .rst_n       (rst_n),
        .scl_i       (i3c_if.scl),
        .sda_i       (i3c_if.sda),
        .sda_o       (dut_sda_o),
        .sda_oe      (dut_sda_oe),
        .sda_pp      (dut_sda_pp),
        .ibi_req     (i3c_if.d_ibi_req),
        .ibi_mdb     (i3c_if.d_ibi_mdb),
        .ibi_pending (dut_ibi_pending),
        .has_da      (dut_has_da),
        .da          (dut_da)
    );

`ifdef ODVE_FCOV
    odve_cov_final cov_final ();    // writes the functional-coverage dump at `final (FCOV=1 only)
`endif

    initial repeat (1) $display ("Hello From TB");
    initial begin
        uvm_config_db #(virtual odve_i3c_if)::set(null, "*", "vif", i3c_if);
        uvm_config_db #(uvm_object_wrapper)::set(null, "*", "uvm_test_top", daa_test::type_id::get());
        run_test("daa_test");
    end
endmodule
