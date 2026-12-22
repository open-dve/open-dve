// I2C controller (master role). Generates SCL and the START / repeated
// START / STOP conditions, transmits address and data bytes MSB first,
// samples the target's acknowledge, reads bytes and acknowledges them (NACK
// on the last one). Everything happens at posedge vif.clk with non-blocking
// writes of the m_* pulls; SDA is changed half way through SCL low and
// sampled at the end of SCL high. After releasing SCL it waits until the
// line is really high, so a target may stretch the clock (UM10204 3.1.9).
//
// The item's results are written back into it: aack[] (every address byte,
// A1/A2/A3 kept apart), addr_ack (all of them ACKed), wack[], wr_nack,
// rdata[]. A NACK ends the transfer with a STOP. I2C_RAW runs item.segs
// instead: each segment's raw address bytes, its data or reads, results
// into the segment; a NACK ends only that segment, the next one follows
// after a repeated START (UM10204 3.1.6: after a NACK the controller sends
// P or Sr), the last one is followed by STOP. Error injection:
// abort_byte/abort_bit (STOP inside a written byte) and tmo_byte/tmo_cycles
// (hold SCL low after a byte, then STOP - an SMBus clock-low timeout) and
// nack_clocks (after a target's NACK, clock SCL on before the STOP / Sr -
// illegal per UM10204 3.1.6, for the monitor's check).
//
// Bus reset (vif.rst_n low, at any point of a transfer): the transfer in
// flight is abandoned at once - SCL and SDA released, no STOP - and the item
// is completed with rst_drop = 1 (its results are partial), so the
// sequence that sent it is notified through the item; n_items counts only
// the transfers that ran to their end, n_dropped the others. The driver then
// waits for rst_n to be released before it takes the next item.
class odve_i2c_mst_drv_base extends uvm_driver #(odve_i2c_item);
    `uvm_component_utils(odve_i2c_mst_drv_base)

    virtual odve_i2c_if vif;
    odve_i2c_cfg        cfg;

    int unsigned n_items = 0, n_dropped = 0, n_nack_clk = 0;
    protected int  bidx;       // byte index in the transfer (address bytes included)
    protected bit  stopped;    // the transfer was ended early (abort / timeout injection)
    protected odve_i2c_item it;

    function new(string name = "odve_i2c_mst_drv_base", uvm_component parent = null);
        super.new(name, parent);
    endfunction

    task cyc(int unsigned n);
        repeat (n) @(posedge vif.clk);
    endtask

    // 1 = release (the pull-up makes it high), 0 = pull low
    task scl_drv(bit v);
        vif.m_scl_oe <= !v;
        vif.m_scl_o  <= 1'b0;
    endtask

    task sda_drv(bit v);
        vif.m_sda_oe <= !v;
        vif.m_sda_o  <= 1'b0;
    endtask

    task wait_scl_high();
        cyc(1);
        while (vif.scl !== 1'b1) cyc(1);
    endtask

    // SCL was pulled low at the last edge. One clock: b on SDA in the middle
    // of the low phase, SCL released (and waited for), SDA sampled at the end
    // of the high phase into smp, SCL pulled low. chk: b is ours, a 1 that
    // reads back 0 means someone else drives SDA (lost arbitration).
    task clock_bit(bit b, bit chk, output bit smp);
        cyc(cfg.t_low / 2);
        sda_drv(b);
        cyc(cfg.t_low - cfg.t_low / 2);
        scl_drv(1);
        wait_scl_high();
        if (cfg.t_high > 1) cyc(cfg.t_high - 1);
        smp = (vif.sda === 1'b1);
        if (chk && b && !smp)
            `uvm_error("I2C_ARB", $sformatf("SDA low while transmitting a 1 (byte %0d): another device drives SDA - lost arbitration", bidx))
        scl_drv(0);
    endtask

    task do_start();
        int unsigned n = 0;
        while (n < cfg.t_buf) begin       // bus free: both lines high for tBUF
            cyc(1);
            n = (vif.scl === 1'b1 && vif.sda === 1'b1) ? n + 1 : 0;
        end
        sda_drv(0);
        cyc(cfg.t_hd_sta);
        scl_drv(0);
    endtask

    task do_rstart();
        cyc(cfg.t_low / 2);
        sda_drv(1);
        cyc(cfg.t_low - cfg.t_low / 2);
        scl_drv(1);
        wait_scl_high();
        if (cfg.t_su_sta > 1) cyc(cfg.t_su_sta - 1);
        if (vif.sda !== 1'b1) `uvm_error("I2C_BUS", "repeated START: SDA is held low by another device")
        sda_drv(0);
        cyc(cfg.t_hd_sta);
        scl_drv(0);
    endtask

    task do_stop();
        cyc(cfg.t_low / 2);
        sda_drv(0);
        cyc(cfg.t_low - cfg.t_low / 2);
        scl_drv(1);
        wait_scl_high();
        if (cfg.t_su_sto > 1) cyc(cfg.t_su_sto - 1);
        sda_drv(1);
        cyc(1);
        if (vif.sda !== 1'b1) begin
            `uvm_error("I2C_BUS", "STOP: SDA is held low by another device (a target still transmitting?)")
            while (vif.sda !== 1'b1) cyc(1);
        end
        stopped = 1;
    endtask

    // After a target's NACK: the nack_clocks injection (SDA released, SCL
    // clocked on instead of the STOP / repeated START the controller owes).
    task after_nack();
        bit s;
        if (it.nack_clocks == 0) return;
        `uvm_info(get_name(), $sformatf("%0d SCL clock(s) after a NACK", it.nack_clocks), UVM_MEDIUM)
        n_nack_clk++;
        repeat (it.nack_clocks) clock_bit(1'b1, 0, s);
    endtask

    // After a byte's acknowledge: the clock-low timeout injection.
    task after_byte();
        if (it.tmo_byte >= 0 && bidx == it.tmo_byte) begin
            `uvm_info(get_name(), $sformatf("holding SCL low %0d cycles after byte %0d", it.tmo_cycles, bidx), UVM_MEDIUM)
            cyc(it.tmo_cycles);
            do_stop();
        end
        bidx++;
    endtask

    task wr_byte(bit [7:0] b, output bit ack);
        bit s;
        ack = 0;
        for (int i = 7; i >= 0; i--) begin
            if (it.abort_byte >= 0 && bidx == it.abort_byte && 7 - i == int'(it.abort_bit)) begin
                `uvm_info(get_name(), $sformatf("STOP after %0d bits of byte %0d", it.abort_bit, bidx), UVM_MEDIUM)
                do_stop();
                return;
            end
            clock_bit(b[i], 1, s);
        end
        clock_bit(1'b1, 0, s);
        ack = !s;
        after_byte();
    endtask

    // Address phase: 7-bit {addr, rw}; 10-bit header 11110 a[9:8] rw, and
    // for a write the low address byte. NACK -> STOP, returns 0.
    task send_addr(bit rw, bit hdr_only, output bit ok);
        bit ack;
        ok = 0;
        if (!it.addr10) begin
            wr_byte({it.addr[6:0], rw}, ack);
            if (!stopped) it.aack.push_back(ack);
        end else begin
            wr_byte({5'b11110, it.addr[9:8], rw}, ack);
            if (!stopped) it.aack.push_back(ack);
            if (!stopped && ack && !hdr_only) begin
                wr_byte(it.addr[7:0], ack);
                if (!stopped) it.aack.push_back(ack);
            end
        end
        if (stopped) return;
        it.addr_ack = 1;
        foreach (it.aack[i]) if (!it.aack[i]) it.addr_ack = 0;
        if (!ack) begin
            after_nack();
            do_stop();
            return;
        end
        ok = 1;
    endtask

    // n bytes read, every one ACKed but the last (UM10204 3.1.6 #5: the
    // controller-receiver NACKs the last byte before P or Sr)
    task rd_bytes(int unsigned n, odve_i2c_seg sg);
        bit [7:0] b;
        bit s;
        for (int unsigned i = 0; i < n; i++) begin
            for (int k = 7; k >= 0; k--) begin
                clock_bit(1'b1, 0, s);
                b[k] = s;
            end
            sg.rdata.push_back(b);
            it.rdata.push_back(b);
            clock_bit(!(i + 1 < n), 0, s);
            sg.mack.push_back(i + 1 < n);
            after_byte();
            if (stopped) return;
        end
    endtask

    task drive_raw();
        bit ack, ok;
        do_start();
        foreach (it.segs[si]) begin
            odve_i2c_seg sg;
            sg = it.segs[si];
            sg.aack.delete(); sg.wack.delete(); sg.rdata.delete(); sg.mack.delete();
            if (sg.abytes.size() == 0) `uvm_fatal(get_name(), $sformatf("I2C_RAW segment %0d without an address byte", si))
            if (si > 0) do_rstart();
            ok = 1;
            foreach (sg.abytes[k]) begin
                wr_byte(sg.abytes[k], ack);
                if (stopped) return;
                sg.aack.push_back(ack);
                it.aack.push_back(ack);
                if (!ack) begin ok = 0; break; end
            end
            if (!ok) begin after_nack(); continue; end
            if (!sg.is_read()) begin
                foreach (sg.wdata[k]) begin
                    wr_byte(sg.wdata[k], ack);
                    if (stopped) return;
                    sg.wack.push_back(ack);
                    it.wack.push_back(ack);
                    if (!ack) begin it.wr_nack = 1; after_nack(); break; end
                end
            end else begin
                rd_bytes(sg.nrd, sg);
                if (stopped) return;
            end
        end
        it.addr_ack = it.aack.size() > 0;
        foreach (it.aack[i]) if (!it.aack[i]) it.addr_ack = 0;
        do_stop();
    endtask

    task drive(odve_i2c_item t);
        bit ok, ack, need_w;
        bit [7:0] b;
        int unsigned n, i;
        it = t;
        bidx = 0;
        stopped = 0;
        it.addr_ack = 0;
        it.wr_nack = 0;
        it.aack.delete();
        it.wack.delete();
        it.rdata.delete();
        if (it.kind == I2C_RAW) begin
            drive_raw();
            return;
        end
        need_w = (it.kind != I2C_READ) || it.addr10;

        do_start();
        if (need_w) begin
            send_addr(0, 0, ok);
            if (!ok) return;
            if (it.kind != I2C_READ) begin
                foreach (it.wdata[k]) begin
                    wr_byte(it.wdata[k], ack);
                    if (stopped) return;
                    it.wack.push_back(ack);
                    if (!ack) begin
                        it.wr_nack = 1;
                        after_nack();
                        do_stop();
                        return;
                    end
                end
            end
            if (it.kind == I2C_WRITE) begin
                do_stop();
                return;
            end
            do_rstart();
            send_addr(1, 1, ok);
            if (!ok) return;
        end else begin
            send_addr(1, 0, ok);
            if (!ok) return;
        end
        // read phase: ACK every byte but the last
        n = it.rd_count_hdr ? 1 : it.nrd;
        i = 0;
        while (i < n) begin
            for (int k = 7; k >= 0; k--) begin
                bit s;
                clock_bit(1'b1, 0, s);
                b[k] = s;
            end
            it.rdata.push_back(b);
            if (i == 0 && it.rd_count_hdr) n = 1 + b + it.rd_extra;
            i++;
            begin
                bit s;
                clock_bit(!(i < n), 0, s);
            end
            after_byte();
            if (stopped) return;
        end
        do_stop();
    endtask

    // drive(t), abandoned when the bus reset asserts; 1 = it was
    task drive_or_reset(odve_i2c_item t, output bit dropped);
        dropped = 0;
        fork begin
            fork
                drive(t);
                wait (vif.rst_n !== 1'b1);
            join_any
            disable fork;
        end join
        if (vif.rst_n !== 1'b1) begin
            dropped = 1;
            scl_drv(1);
            sda_drv(1);
        end
    endtask

    virtual task run_phase(uvm_phase phase);
        bit dropped;
        scl_drv(1);
        sda_drv(1);
        forever begin
            seq_item_port.get_next_item(req);
            wait (vif.rst_n === 1'b1);
            `uvm_info(get_name(), {"start ", req.convert2string()}, UVM_HIGH)
            req.rst_drop = 0;
            drive_or_reset(req, dropped);
            if (dropped) begin
                req.rst_drop = 1;
                n_dropped++;
                `uvm_info(get_name(), {"bus reset: dropped ", req.convert2string()}, UVM_MEDIUM)
                wait (vif.rst_n === 1'b1);
            end else begin
                n_items++;
                `uvm_info(get_name(), {"done  ", req.convert2string()}, UVM_HIGH)
            end
            seq_item_port.item_done();
        end
    endtask
endclass
