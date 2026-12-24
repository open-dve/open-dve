// Passive observer of the bus: one item per completed transfer (psel &&
// penable && pready, sampled at negedge so every registered value is
// stable), published on item_collected_port and fed to the coverage below.
//
// X/Z check (4-state simulators): every sample out of reset first checks the
// 4-state bus lines with $isunknown, before anything is copied into the
// item's 2-state fields (which would turn an X into a silent 0): psel always,
// penable/pwrite/paddr while psel is high, pready during ACCESS, and on the
// completing cycle pslverr plus pwdata (write) or prdata (read). An unknown
// value is a uvm_error with id APB_XZ (counted in n_xz) and that transfer is
// not published. Verilator is 2-state, so there the check never fires.
//
// Reset: when rst_n falls after the bus has been out of reset, the monitor
// writes an item on reset_port (the scoreboard flushes its model) and drops
// whatever transfer was in progress - it never completed, so it is neither
// published, sampled for coverage nor reported as an error (n_discarded).
class odve_apb_mon extends uvm_monitor;
    `uvm_component_utils(odve_apb_mon)

    uvm_analysis_port #(odve_apb_item) item_collected_port;
    uvm_analysis_port #(odve_apb_item) reset_port;
    virtual odve_apb_if vif;
    int unsigned n_seen = 0;
    int unsigned n_xz = 0;          // samples with an X/Z on a checked line
    int unsigned n_resets = 0;      // resets seen after the first time out of reset
    int unsigned n_discarded = 0;   // transfers cut short by a reset

    // Functional coverage of what actually went over the bus. The covergroup
    // itself is declared in odve_apb_agent_pkg (package scope, standard
    // syntax, `ifdef ODVE_COV_NATIVE); with FCOV=1 the build generates
    // odve_cov_pkg::odve_cov_odve_apb_cg from it and these two macros are the
    // whole hook. Without FCOV=1 both expand to nothing.
    `odve_cov_create(odve_apb_cg)

    function new(string name = "odve_apb_mon", uvm_component parent = null);
        super.new(name, parent);
    endfunction

    virtual function void build_phase(uvm_phase phase);
        super.build_phase(phase);
        item_collected_port = new("item_collected_port", this);
        reset_port          = new("reset_port", this);
    endfunction

    // The 4-state check of one sample; returns 1 when a checked line is X/Z.
    function bit xz(string what, logic [31:0] v, int w);
        logic [31:0] m = (w >= 32) ? 32'hFFFF_FFFF : ((32'h1 << w) - 1);
        if (!$isunknown(v & m)) return 0;
        n_xz++;
        `uvm_error("APB_XZ", $sformatf("%s is unknown (0x%08h) at %0t with psel=%b penable=%b pready=%b",
                                       what, v & m, $time, vif.psel, vif.penable, vif.pready))
        return 1;
    endfunction

    function bit check_xz();
        bit bad;
        if (xz("psel", {31'b0, vif.psel}, 1)) return 1;
        if (vif.psel !== 1'b1) return 0;
        bad  = xz("penable", {31'b0, vif.penable}, 1);
        bad |= xz("pwrite", {31'b0, vif.pwrite}, 1);
        bad |= xz("paddr", vif.paddr, 32);
        if (bad || vif.penable !== 1'b1) return bad;
        if (xz("pready", {31'b0, vif.pready}, 1)) return 1;
        if (vif.pready !== 1'b1) return 0;
        bad  = xz("pslverr", {31'b0, vif.pslverr}, 1);
        bad |= vif.pwrite ? xz("pwdata", vif.pwdata, 32) : xz("prdata", vif.prdata, 32);
        return bad;
    endfunction

    task watch_reset();
        wait (vif.rst_n === 1'b1);
        forever begin
            @(negedge vif.rst_n);
            n_resets++;
            if (vif.psel === 1'b1) begin
                n_discarded++;
                `uvm_info(get_name(), $sformatf("reset #%0d during a transfer (paddr=0x%08h penable=%b): discarded",
                                                n_resets, vif.paddr, vif.penable), UVM_MEDIUM)
            end else
                `uvm_info(get_name(), $sformatf("reset #%0d", n_resets), UVM_MEDIUM)
            begin
                odve_apb_item note = odve_apb_item::type_id::create("reset");
                note.is_reset = 1;
                reset_port.write(note);
            end
        end
    endtask

    virtual task run_phase(uvm_phase phase);
        odve_apb_item tr;
        fork
            watch_reset();
        join_none
        forever begin
            @(negedge vif.clk);
            if (vif.rst_n !== 1'b1) continue;
            if (check_xz()) continue;
            if (vif.psel === 1'b1 && vif.penable === 1'b1 && vif.pready === 1'b1) begin
                tr = odve_apb_item::type_id::create("tr");
                tr.addr   = vif.paddr;
                tr.write  = vif.pwrite;
                tr.data   = vif.pwrite ? vif.pwdata : vif.prdata;
                tr.slverr = vif.pslverr;
                n_seen++;
                `uvm_info(get_name(), tr.convert2string(), UVM_HIGH)
                `odve_cov_sample(odve_apb_cg, int'(tr.addr >> 2), tr.write, tr.slverr)
                item_collected_port.write(tr);
            end
        end
    endtask

    virtual function void report_phase(uvm_phase phase);
        super.report_phase(phase);
        if (n_resets != 0 || n_xz != 0)
            `uvm_info(get_name(), $sformatf("%0d transfers, %0d resets (%0d transfers discarded), %0d X/Z samples",
                                            n_seen, n_resets, n_discarded, n_xz), UVM_LOW)
    endfunction
endclass
