// X/Z check of the monitor (G3), with X injected by top.sv: run with
// +apb_inject_x=<n>. Every second read then has prdata = X at the sample
// that completes it, n times; the monitor must flag each one (APB_XZ) and
// publish none of them. The test demotes APB_XZ to info and compares
// detected with injected in check_phase. A 2-state simulator (Verilator)
// cannot represent X: top injects nothing there, and the test says the check
// was skipped and only requires that nothing was flagged.
class xz_test extends base_test;
    `uvm_component_utils(xz_test)

    virtual odve_apb_if vif;
    int unsigned want = 0;

    function new(string name = "xz_test", uvm_component parent = null);
        super.new(name, parent);
    endfunction : new

    virtual function void build_phase(uvm_phase phase);
        super.build_phase(phase);
        if (!uvm_config_db#(virtual odve_apb_if)::get(this, "", "vif", vif))
            `uvm_fatal(get_name(), "no virtual odve_apb_if 'vif' in uvm_config_db")
        if (!$value$plusargs("apb_inject_x=%d", want))
            `uvm_fatal(get_name(), "xz_test needs +apb_inject_x=<n>")
    endfunction

    virtual function void end_of_elaboration_phase(uvm_phase phase);
        super.end_of_elaboration_phase(phase);
        env_o.agt.mon.set_report_severity_id_override(UVM_ERROR, "APB_XZ", UVM_INFO);
    endfunction

    virtual task run_phase(uvm_phase phase);
        odve_apb_regs_seq wr = odve_apb_regs_seq::type_id::create("wr");
        super.run_phase(phase);
        phase.raise_objection(this);
        wr.do_write = 1;
        run_seq(wr);
        for (int i = 0; i < 2 * want + 2; i++) begin
            odve_apb_regs_seq rd = odve_apb_regs_seq::type_id::create($sformatf("rd%0d", i));
            run_seq(rd);
            if (vif.x_injected >= want) break;
        end
        phase.drop_objection(this);
    endtask : run_phase

    virtual function void check_phase(uvm_phase phase);
        logic probe = 1'bx;
        super.check_phase(phase);
        if ($isunknown(probe)) begin
            `uvm_info(get_name(), $sformatf("X/Z check: %0d injected, %0d detected (wanted %0d)",
                                            vif.x_injected, env_o.agt.mon.n_xz, want), UVM_NONE)
            if (vif.x_injected != want || env_o.agt.mon.n_xz != want)
                `uvm_error(get_name(), $sformatf("X/Z check: %0d injected, %0d detected by the monitor, expected %0d of each",
                                                 vif.x_injected, env_o.agt.mon.n_xz, want))
        end else begin
            `uvm_info(get_name(), "X/Z check skipped: 2-state simulator, no X can be injected", UVM_NONE)
            if (vif.x_injected != 0 || env_o.agt.mon.n_xz != 0)
                `uvm_error(get_name(), $sformatf("2-state simulator, yet %0d injected / %0d detected",
                                                 vif.x_injected, env_o.agt.mon.n_xz))
        end
    endfunction
endclass : xz_test
