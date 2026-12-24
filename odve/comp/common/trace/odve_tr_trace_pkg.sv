// Transaction trace for cross-simulator comparison (G2).
//
// odve_tr_trace #(T) is a uvm_subscriber: connect a monitor's analysis port
// to it and, when the run has +ODVE_TR_TRACE, every item it receives is
// written as one line
//     <time> <item.convert2string()>
// to tr_trace.<stream>.log in the run directory (the simulator's cwd), where
// <stream> is the component's name. Without the plusarg it opens no file and
// costs one `if` per item. Two runs of the same test with the same +SEED on
// ModelSim and Verilator must give identical files (odve_rand streams draw
// the same values on both); script/rand/tr_trace_diff.py compares them and
// names the first differing transaction per stream.
//
// <time> is $realtime in ns (this package's timeunit), printed with %0.3f so
// that both simulators write the same text whatever their own precision.
//
// Wiring, one line each in an env (see comp/common/README):
//     odve_tr_trace #(my_item) trc;                       // property
//     trc = odve_tr_trace#(my_item)::type_id::create("trc_mst", this);   // build_phase
//     agt.mon.item_collected_port.connect(trc.analysis_export);           // connect_phase
// and ${ODVE}/comp/common/trace/odve_tr_trace_pkg.sv on the TB filelist
// after uvm_pkg and before the env package.
package odve_tr_trace_pkg;
    timeunit 1ns;
    timeprecision 1ps;
    `include "uvm_macros.svh"
    import uvm_pkg::*;

    class odve_tr_trace #(type T = uvm_sequence_item) extends uvm_subscriber #(T);
        `uvm_component_param_utils(odve_tr_trace #(T))

        string       fname = "";
        int          fd    = 0;
        int unsigned n     = 0;

        function new(string name = "odve_tr_trace", uvm_component parent = null);
            super.new(name, parent);
        endfunction

        virtual function void build_phase(uvm_phase phase);
            super.build_phase(phase);
            if ($test$plusargs("ODVE_TR_TRACE")) begin
                fname = $sformatf("tr_trace.%s.log", get_name());
                fd = $fopen(fname, "w");
                if (fd == 0)
                    `uvm_error("TR_TRACE", $sformatf("cannot open %s for writing", fname))
                else
                    `uvm_info("TR_TRACE", $sformatf("tracing %s transactions to %s", get_name(), fname), UVM_LOW)
            end
        endfunction

        virtual function void write(T t);
            if (fd == 0) return;
            $fwrite(fd, "%0.3f %s\n", $realtime, t.convert2string());
            n++;
        endfunction

        virtual function void report_phase(uvm_phase phase);
            super.report_phase(phase);
            if (fd != 0) begin
                $fwrite(fd, "# end %0d\n", n);
                $fclose(fd);
                fd = 0;
                `uvm_info("TR_TRACE", $sformatf("%0d transactions in %s", n, fname), UVM_LOW)
            end
        endfunction
    endclass
endpackage : odve_tr_trace_pkg
