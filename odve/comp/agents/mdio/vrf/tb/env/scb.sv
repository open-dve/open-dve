// Checks every frame the monitor sees against mdio_ref (mdio_ref.sv), an
// expectation model of every PHY on the bus (the addresses cc reports)
// written independently of the agent's odve_mdio_phy_model - which the
// slave agent runs and which this scoreboard therefore checks like the RTL
// PHY. For each frame it predicts whether a PHY answers (reads) or acts on
// it (write-type frames), checks that a read was answered or not as
// predicted, the read TA seen on the line (10 answered / 11 not), the data
// of an answered read, and that an unanswered read returns the pull-up
// (FFFF).
//
// Bus reset (rst_n low): the expectation model goes back to its reset state
// (every register at its reset value, every address register 0). The
// monitor publishes nothing for a frame the reset cut, so no expectation
// is left over from it.
`uvm_analysis_imp_decl(_mdio)

class scb extends uvm_component;
    `uvm_component_utils(scb)

    uvm_analysis_imp_mdio #(odve_mdio_item, scb) mdio_imp;

    mdio_ref             ref_m;
    virtual odve_mdio_if vif;
    int unsigned n_frames = 0, n_rd = 0, n_wr = 0, n_miss = 0, n_ign = 0, n_reset = 0;
    int unsigned n_kind[7];

    function new(string name = "scb", uvm_component parent = null);
        super.new(name, parent);
    endfunction

    virtual function void build_phase(uvm_phase phase);
        super.build_phase(phase);
        mdio_imp = new("mdio_imp", this);
        ref_m = new();
    endfunction

    virtual task run_phase(uvm_phase phase);
        forever begin
            wait (vif.rst_n === 1'b1);
            wait (vif.rst_n !== 1'b1);
            ref_m.reset();
            n_reset++;
            `uvm_info(get_name(), "bus reset: expectation model back to reset values", UVM_MEDIUM)
        end
    endtask

    function void write_mdio(odve_mdio_item tr);
        bit [15:0] exp;
        bit        hit = ref_m.frame(tr, exp);
        n_frames++;
        n_kind[int'(tr.kind)]++;
        if (tr.is_read()) begin
            n_rd++;
            // the TA the monitor observed: Z (pull-up 1) then the PHY's 0, or
            // 11 when nobody answers (REQ-MDIO-005, -011, -022)
            if (tr.ta !== {1'b1, !hit})
                `uvm_error(get_name(), $sformatf("%s: read TA=%02b observed, %02b expected", tr.convert2string(), tr.ta, {1'b1, !hit}))
            if (tr.resp != hit) begin
                `uvm_error(get_name(), $sformatf("%s: %s expected", tr.convert2string(), hit ? "an answer" : "no answer"))
            end else if (hit) begin
                if (tr.data !== exp)
                    `uvm_error(get_name(), $sformatf("%s: read data 0x%04h, expected 0x%04h", tr.convert2string(), tr.data, exp))
            end else begin
                n_miss++;
                if (tr.data !== 16'hFFFF)
                    `uvm_error(get_name(), $sformatf("%s: unanswered read must see the pull-up (FFFF)", tr.convert2string()))
            end
        end else begin
            if (hit) begin
                n_wr++;
            end else begin
                n_ign++;
            end
        end
    endfunction

    virtual function void report_phase(uvm_phase phase);
        `uvm_info(get_name(), $sformatf("%0d frames checked: %0d reads (%0d unanswered), %0d write-type applied, %0d write-type ignored; per kind C22_WR %0d C22_RD %0d C45_ADDR %0d C45_WR %0d C45_RD %0d C45_RINC %0d C22_BADOP %0d; %0d bus resets",
            n_frames, n_rd, n_miss, n_wr, n_ign, n_kind[0], n_kind[1], n_kind[2], n_kind[3], n_kind[4], n_kind[5], n_kind[6], n_reset), UVM_LOW)
        if (n_frames == 0)
            `uvm_error(get_name(), "no MDIO frames observed")
    endfunction
endclass : scb
