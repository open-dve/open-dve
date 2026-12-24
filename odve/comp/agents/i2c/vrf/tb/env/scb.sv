// Reference model of the targets on the bus (the DUT's behaviour, written
// independently of the agent's odve_i2c_mem_model): per target 16
// registers, a register pointer set by the first written byte (NACK when
// >= 16) that increments after every byte and wraps, general call 06h =
// software reset, other general-call bytes NACKed. One target normally;
// two with +i2c_slave=multi (env adds them).
//
// Every transfer the monitor reports is replayed segment by segment
// (item.segs), so each address byte has its own expected acknowledge:
//   * 7-bit address / general call: A
//   * 10-bit write: A1 by every target whose a9..a8 match the header, A2
//     by the one whose low byte matches; that target is now selected
//   * 10-bit read header: A3 only after Sr and only from the target still
//     selected (UM10204 3.1.11): any other address byte after an Sr, and
//     the STOP, end a selection - so an isolated header is NACKed
// then the acknowledge of every written byte (OR over the targets still
// listening: open drain) and every byte read (AND of what every target
// still transmitting drives: two transmitters corrupt the data).
`uvm_analysis_imp_decl(_i2c)

class i2c_tgt_ref;
    bit [6:0]    a7;
    bit [9:0]    a10;
    bit [7:0]    regs [16];
    int unsigned ptr = 0;
    bit          sel10;      // selected by a 10-bit write address (until P or Sr + another address)
    bit          active;     // addressed in the current segment and has not NACKed since
    bit          gc;         // ... by the general call
    int unsigned idx;        // bytes written since the address

    function new(bit [6:0] a7, bit [9:0] a10);
        this.a7  = a7;
        this.a10 = a10;
        reset();
    endfunction

    function void reset();
        foreach (regs[i]) regs[i] = 8'h00;
        ptr = 0; sel10 = 0; active = 0; gc = 0; idx = 0;
    endfunction

    function void address(bit g);
        active = 1;
        gc     = g;
        idx    = 0;
    endfunction

    // a written byte: the target's acknowledge, and its effect
    function bit write(bit [7:0] b);
        bit ack;
        if (gc) begin
            ack = (idx == 0 && b == 8'h06);
            if (ack) begin
                foreach (regs[r]) regs[r] = 8'h00;
                ptr = 0;
            end
        end else if (idx == 0) begin
            ack = b < 16;
            if (ack) ptr = b;
        end else begin
            ack = 1;
            regs[ptr] = b;
            ptr = (ptr + 1) % 16;
        end
        idx++;
        if (!ack) active = 0;
        return ack;
    endfunction

    function bit [7:0] read();
        bit [7:0] b = regs[ptr];
        ptr = (ptr + 1) % 16;
        return b;
    endfunction
endclass

class scb extends uvm_component;
    `uvm_component_utils(scb)

    uvm_analysis_imp_i2c #(odve_i2c_item, scb) i2c_imp;

    i2c_tgt_ref  tgts[$];
    virtual odve_i2c_if vif;     // set by env: the bus reset
    int unsigned n_xfer = 0, n_seg = 0, n_wr = 0, n_rd = 0, n_nack = 0, n_gc = 0, n_a10_rd = 0, n_err = 0, n_reset = 0;

    function new(string name = "scb", uvm_component parent = null);
        super.new(name, parent);
    endfunction

    virtual function void build_phase(uvm_phase phase);
        super.build_phase(phase);
        i2c_imp = new("i2c_imp", this);
    endfunction

    function void add_target(bit [6:0] a7, bit [9:0] a10);
        i2c_tgt_ref t = new(a7, a10);
        tgts.push_back(t);
    endfunction

    function void err(odve_i2c_item tr, string msg);
        n_err++;
        `uvm_error(get_name(), $sformatf("%s: %s", tr.convert2string(), msg))
    endfunction

    function void chk_ack(odve_i2c_item tr, int si, string what, bit got, bit exp);
        if (got != exp) err(tr, $sformatf("segment %0d: %s %s, expected %s", si, what, got ? "ACKed" : "NACKed", exp ? "ACK" : "NACK"));
    endfunction

    function void write_i2c(odve_i2c_item tr);
        n_xfer++;
        if (tr.segs.size() == 0) err(tr, "transfer without segments");
        foreach (tgts[t]) begin
            tgts[t].sel10  = 0;                 // START
            tgts[t].active = 0;
        end
        foreach (tr.segs[si]) begin
            odve_i2c_seg sg;
            bit [7:0]    b0, e;
            bit          exp, ok;
            sg = tr.segs[si];
            n_seg++;
            foreach (tgts[t]) tgts[t].active = 0;
            if (sg.abytes.size() == 0 || sg.aack.size() != sg.abytes.size()) begin
                err(tr, $sformatf("segment %0d: %0d address bytes, %0d acknowledges", si, sg.abytes.size(), sg.aack.size()));
                continue;
            end
            b0 = sg.abytes[0];
            ok = 1;
            if (b0[7:3] == 5'b11110 && !b0[0]) begin
                // 10-bit write: A1 from every target matching a9..a8, A2 from the one matching the low byte
                exp = 0;
                foreach (tgts[t]) begin
                    tgts[t].sel10 = 0;
                    if (b0[2:1] == tgts[t].a10[9:8]) exp = 1;
                end
                chk_ack(tr, si, "10-bit header (A1)", sg.aack[0], exp);
                ok = sg.aack[0];
                if (ok && sg.abytes.size() > 1) begin
                    exp = 0;
                    foreach (tgts[t]) begin
                        if ({b0[2:1], sg.abytes[1]} == tgts[t].a10) begin
                            exp = 1;
                            tgts[t].sel10 = 1;
                            tgts[t].address(0);
                        end
                    end
                    chk_ack(tr, si, $sformatf("10-bit low byte 0x%02h (A2)", sg.abytes[1]), sg.aack[1], exp);
                    ok = sg.aack[1];
                end else if (ok) begin
                    ok = 0;                     // header only: nobody selected
                end
            end else if (b0[7:3] == 5'b11110) begin
                // 10-bit read header: only after Sr, only the target still selected
                exp = 0;
                foreach (tgts[t]) begin
                    if (si > 0 && tgts[t].sel10 && b0[2:1] == tgts[t].a10[9:8]) begin
                        exp = 1;
                        tgts[t].address(0);
                    end else begin
                        tgts[t].sel10 = 0;
                    end
                end
                if (exp) n_a10_rd++;
                chk_ack(tr, si, $sformatf("10-bit read header 0x%02h (A3)%s", b0, (si == 0) ? " after START" : ""), sg.aack[0], exp);
                ok = sg.aack[0];
            end else begin
                // 7-bit address or general call; ends every 10-bit selection
                exp = 0;
                foreach (tgts[t]) begin
                    tgts[t].sel10 = 0;
                    if (b0 == 8'h00 || b0[7:1] == tgts[t].a7) begin
                        exp = 1;
                        tgts[t].address(b0 == 8'h00);
                    end
                end
                if (b0 == 8'h00) n_gc++;
                chk_ack(tr, si, $sformatf("address byte 0x%02h", b0), sg.aack[0], exp);
                ok = sg.aack[0];
            end
            if (!ok) begin
                n_nack++;
                foreach (tgts[t]) tgts[t].active = 0;
                continue;
            end
            if (!sg.is_read()) begin
                foreach (sg.wack[i]) begin
                    exp = 0;
                    foreach (tgts[t]) if (tgts[t].active && tgts[t].write(sg.wdata[i])) exp = 1;
                    chk_ack(tr, si, $sformatf("written byte %0d (0x%02h)", i, sg.wdata[i]), sg.wack[i], exp);
                    if (!sg.wack[i]) n_nack++;
                    else if (i > 0) n_wr++;
                end
            end else begin
                foreach (sg.rdata[i]) begin
                    e = 8'hFF;
                    foreach (tgts[t]) if (tgts[t].active) e &= tgts[t].read();
                    if (sg.rdata[i] !== e) err(tr, $sformatf("segment %0d: read byte %0d = 0x%02h, expected 0x%02h", si, i, sg.rdata[i], e));
                    n_rd++;
                end
            end
        end
    endfunction

    // every bus reset after power-up: the targets' expected state is flushed
    virtual task run_phase(uvm_phase phase);
        if (vif == null) return;
        wait (vif.rst_n === 1'b1);
        forever begin
            wait (vif.rst_n !== 1'b1);
            n_reset++;
            foreach (tgts[t]) tgts[t].reset();
            `uvm_info(get_name(), "bus reset: target models back to their reset state", UVM_MEDIUM)
            wait (vif.rst_n === 1'b1);
        end
    endtask

    virtual function void report_phase(uvm_phase phase);
        `uvm_info(get_name(), $sformatf("%0d transfers (%0d segments) checked against %0d target(s): %0d register writes, %0d reads, %0d NACKs, %0d general calls, %0d 10-bit read headers answered, %0d bus resets, %0d errors",
                                        n_xfer, n_seg, tgts.size(), n_wr, n_rd, n_nack, n_gc, n_a10_rd, n_reset, n_err), UVM_LOW)
        if (n_xfer == 0) `uvm_error(get_name(), "no I2C transfers observed")
        if (tgts.size() == 0) `uvm_error(get_name(), "no target to model (env did not call add_target)")
    endfunction
endclass : scb
