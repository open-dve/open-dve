// Directed: one transfer to every register 0 .. nregs-1 in order - all
// writes (data from the sequence's odve_rand stream, never 0 so that a reset
// is visible afterwards) or all reads (data kept in rd_data[]). Used by
// reset_test and xz_test.
class odve_apb_regs_seq extends odve_apb_base_seq;
    `uvm_object_utils(odve_apb_regs_seq)

    bit          do_write = 0;
    int unsigned nregs    = 16;
    bit [31:0]   rd_data[];

    function new(string name = "odve_apb_regs_seq");
        super.new(name);
    endfunction

    virtual task body();
        odve_apb_item item;
        if (rng == null) rng = new(get_full_name());
        rd_data = new[nregs];
        for (int unsigned i = 0; i < nregs; i++) begin
            item = odve_apb_item::type_id::create("item");
            item.addr  = i << 2;
            item.write = do_write;
            item.data  = do_write ? (rng.u32() | 32'h1) : 32'h0;
            start_item(item);
            finish_item(item);
            if (item.aborted) n_aborted++;
            rd_data[i] = item.data;
        end
    endtask
endclass
