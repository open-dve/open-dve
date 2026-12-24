// APB3 master: SETUP cycle (psel, no penable), then ACCESS cycles (penable)
// until the slave raises pready. Signals are driven with non-blocking
// assignments at posedge; pready/prdata are read at negedge, when every
// registered value of the slave is stable.
//
// Reset (rst_n low at any time, also in the middle of a transfer): the bus
// goes idle at once (psel/penable low), the outstanding item is completed
// with item.aborted = 1 - the sequence is told through the item it gets back
// from finish_item - and the next item is not started before rst_n is high
// again and one clock has passed. An item fetched while in reset waits for
// the end of the reset the same way.
class odve_apb_mst_drv_base extends uvm_driver #(odve_apb_item);
    `uvm_component_utils(odve_apb_mst_drv_base)

    virtual odve_apb_if vif;
    int unsigned n_aborted = 0;

    function new(string name = "odve_apb_mst_drv_base", uvm_component parent = null);
        super.new(name, parent);
    endfunction

    function void idle();
        vif.psel    <= 1'b0;
        vif.penable <= 1'b0;
    endfunction

    // One transfer, from SETUP to the cycle after pready.
    task drive(odve_apb_item req);
        // SETUP
        vif.psel    <= 1'b1;
        vif.penable <= 1'b0;
        vif.pwrite  <= req.write;
        vif.paddr   <= req.addr;
        vif.pwdata  <= req.data;
        @(posedge vif.clk);
        // ACCESS, held until pready
        vif.penable <= 1'b1;
        @(negedge vif.clk);
        while (vif.pready !== 1'b1) @(negedge vif.clk);
        if (!req.write) req.data = vif.prdata;
        req.slverr = vif.pslverr;
        @(posedge vif.clk);
        idle();
    endtask

    virtual task run_phase(uvm_phase phase);
        vif.psel    <= 1'b0;
        vif.penable <= 1'b0;
        vif.pwrite  <= 1'b0;
        vif.paddr   <= '0;
        vif.pwdata  <= '0;
        wait (vif.rst_n === 1'b1);
        @(posedge vif.clk);
        forever begin
            bit cut = 0;
            seq_item_port.get_next_item(req);
            if (vif.rst_n !== 1'b1) begin
                wait (vif.rst_n === 1'b1);
                @(posedge vif.clk);
            end
            // Only this driver's own transfer thread is killed by the reset,
            // never a get_next_item in progress.
            fork begin   // own process: the disable reaches only the threads forked here
                fork
                    drive(req);
                    begin
                        @(negedge vif.rst_n);
                        cut = 1;
                    end
                join_any
                disable fork;
            end join
            if (cut) begin
                idle();
                req.aborted = 1;
                n_aborted++;
                `uvm_info(get_name(), $sformatf("reset during %s: transfer aborted", req.convert2string()), UVM_MEDIUM)
            end
            seq_item_port.item_done();
            if (cut) begin
                wait (vif.rst_n === 1'b1);
                @(posedge vif.clk);
            end
        end
    endtask
endclass
