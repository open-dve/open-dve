// Negative test of the monitor's X/Z check (id I3C_XZ). While private
// traffic runs, top.sv injects one clk of X on SDA and, later, one clk of Z
// on SCL, each in the middle of an SCL low phase (i3c_if.xz_req), where no
// target or driver samples the line - only the monitor's check can see it.
// A report catcher turns exactly those errors into infos and counts them;
// the test passes when expected == detected (2) and the monitor's n_xz
// agrees, with the scoreboard clean.
//
// With Verilator, a 2-state simulator (no X/Z; top.sv compiles the injection out),
// the test reports the skip, runs the same traffic and expects 0.
class odve_i3c_xz_catcher extends uvm_report_catcher;
    int unsigned n;
    function new(string name = "odve_i3c_xz_catcher");
        super.new(name);
    endfunction
    function action_e catch();
        if (get_id() == "I3C_XZ" && get_severity() == UVM_ERROR) begin
            n++;
            set_severity(UVM_INFO);
            set_action(UVM_DISPLAY);
            set_message({"(expected, injected) ", get_message()});
        end
        return THROW;
    endfunction
endclass

class xz_test extends base_test;
    `uvm_component_utils(xz_test)

    odve_i3c_xz_catcher catcher;
    bit                 inj_done;

    function new(string name = "xz_test", uvm_component parent = null);
        super.new(name, parent);
    endfunction : new

    virtual function void connect_phase(uvm_phase phase);
        super.connect_phase(phase);
        catcher = new("xz_catcher");
        uvm_report_cb::add(null, catcher);
    endfunction

    virtual task run_phase(uvm_phase phase);
        odve_i3c_item it;
        bit [6:0]     q[$];
        int unsigned  expected = 0;
        super.run_phase(phase);
        phase.raise_objection(this);
        assign_all(pool);
        das(q);
`ifdef VERILATOR
        `uvm_info(get_name(), "Verilator is 2-state: no X/Z can be injected, X/Z check skipped (expected 0)", UVM_LOW)
        inj_done = 1;
`else
        fork
            begin
                wait_clks(50);
                env_o.vif.xz_req = 2'd1;                 // X on SDA
                wait (env_o.vif.xz_req == 2'd0);
                wait_clks(200);
                env_o.vif.xz_req = 2'd2;                 // Z on SCL
                wait (env_o.vif.xz_req == 2'd0);
                inj_done = 1;
            end
        join_none
        expected = 2;
`endif
        do begin
            foreach (q[i]) begin
                rand_wr(q[i], 2, 4);
                priv_wr(q[i], '{8'h02});
                priv_rd(q[i], 4, it);
            end
        end while (!inj_done);
        if (catcher.n != expected || env_o.agt.mon.n_xz != expected)
            `uvm_error(get_name(), $sformatf("X/Z injections: expected %0d, detected %0d (monitor n_xz %0d)", expected, catcher.n, env_o.agt.mon.n_xz))
        else
            `uvm_info(get_name(), $sformatf("X/Z injections: expected %0d, detected %0d", expected, catcher.n), UVM_LOW)
        phase.drop_objection(this);
    endtask : run_phase
endclass : xz_test
