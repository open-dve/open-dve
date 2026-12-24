// Passive observer of the I2C bus. Samples SCL/SDA at every posedge of
// vif.clk (oversampling, like a hardware target), reconstructs each
// transfer from START to STOP - segments separated by repeated STARTs,
// 7-bit, 10-bit and general-call addressing, ACK/NACK of every byte - and
// publishes one odve_i2c_item per transfer on item_collected_port, with
// every segment in item.segs and the acknowledge of every address byte in
// item.aack. A transfer that is not WRITE, READ or WRITE_READ (more than
// two segments, a NACKed segment followed by Sr, ...) is reported as I2C_RAW.
//
// 10-bit addressing context (UM10204 3.1.11): a 10-bit write address
// selects a target until STOP or until an Sr is followed by another
// address; a read header after Sr names that target only while it is
// still selected (seg.a10_ctx). An isolated read header (after START, or
// after Sr once another address intervened) is legal on the bus but
// addresses nobody; the scoreboard checks that nobody answers it.
//
// Protocol checks (uvm_error, id I2C_BUS_ERR; a test that provokes them on
// purpose demotes the id and checks n_bus_err):
//   * START/STOP inside a byte (UM10204 3.1.3/3.1.5: SDA changes only while
//     SCL is LOW, every byte has 8 bits + acknowledge)
//   * SDA ownership: during a bit only its transmitter may pull SDA, during
//     the acknowledge only the receiver (per-party pulls of the interface)
//   * the controller-receiver must NACK the last byte it reads before Sr or
//     STOP (3.1.6 #5) - checked for every read segment
//   * after a NACK the controller must send Sr or STOP (3.1.6): a further
//     SCL clock instead is flagged
// Timing checks (id I2C_TIMING) against cfg.min_*: tLOW, tHIGH, tHD;STA,
// tSU;STO, tBUF, in clk cycles.
// 4-state check (id I2C_XZ, counted in n_xz_err): every sample taken out of
// reset, before SCL/SDA are turned into bits - SCL or SDA X/Z, and an
// RTL target's enable (d_*_oe) X, or its output X/Z while enabled (the bus
// resolution in odve_i2c_if compares those with ===, so an X there would
// otherwise vanish). One error per episode (the sample the X appears in).
// On Verilator (2-state) the check never fires.
// Bus reset (rst_n low): a transfer in flight is discarded without a report
// and without a protocol error (n_rst_discard counts them), and nothing is
// sampled for coverage; the reconstruction restarts at the next START.
class odve_i2c_mon extends uvm_monitor;
    `uvm_component_utils(odve_i2c_mon)

    uvm_analysis_port #(odve_i2c_item) item_collected_port;
    virtual odve_i2c_if vif;
    odve_i2c_cfg        cfg;

    int unsigned n_seen = 0, n_bus_err = 0, n_timing_err = 0, n_aborted = 0, n_stretched = 0;
    int unsigned n_xz_err = 0, n_rst_discard = 0;

    `odve_cov_create(odve_i2c_cg)

    // reconstruction state
    local bit          busy, ign, seen_stop, aborted, stretched, pend_own;
    local int unsigned bitcnt, nfall, hd_cnt, max_low, ign_falls;
    local bit [7:0]    sh;
    local odve_i2c_seg segs[$];
    local odve_i2c_seg seg;
    local bit [9:0]    last_a10;   // the 10-bit address selected by the last 10-bit write address ...
    local bit          a10_sel;    // ... while that selection holds (until STOP or Sr + another address)

    function new(string name = "odve_i2c_mon", uvm_component parent = null);
        super.new(name, parent);
    endfunction

    virtual function void build_phase(uvm_phase phase);
        super.build_phase(phase);
        item_collected_port = new("item_collected_port", this);
    endfunction

    function void bus_err(string msg);
        n_bus_err++;
        `uvm_error("I2C_BUS_ERR", msg)
    endfunction

    function void timing_err(string msg);
        n_timing_err++;
        `uvm_error("I2C_TIMING", msg)
    endfunction

    function void xz_err(string msg);
        n_xz_err++;
        `uvm_error("I2C_XZ", msg)
    endfunction

    // X/Z on the lines, or on an RTL target's pair (z on its enable = not connected)
    function bit xz_seen();
        return $isunknown({vif.scl, vif.sda})
            || vif.d_scl_oe === 1'bx || vif.d_sda_oe === 1'bx
            || (vif.d_scl_oe === 1'b1 && $isunknown(vif.d_scl_o))
            || (vif.d_sda_oe === 1'b1 && $isunknown(vif.d_sda_o));
    endfunction

    function void new_segment();
        seg = new();
        segs.push_back(seg);
        bitcnt = 0;
        nfall  = 0;
        ign    = 0;
        ign_falls = 0;
    endfunction

    // Is the byte in flight sent by the controller? Address bytes always,
    // data bytes when the segment writes.
    function bit mst_tx();
        if (seg == null) return 1;
        if (seg.nb() == 0) return 1;
        if (seg.addr10 && !seg.rw && seg.nb() == 1) return 1;
        return !seg.rw;
    endfunction

    // A complete byte (8 bits) and its acknowledge (ack = SDA low at the 9th clock).
    function void byte_done(bit [7:0] b, bit ack);
        if (seg.nb() == 0) begin
            seg.abytes.push_back(b);
            seg.aack.push_back(ack);
            if (b[7:3] == 5'b11110) begin
                seg.addr10 = 1;
                seg.rw     = b[0];
                seg.addr   = {b[2:1], 8'h00};
                if (b[0]) begin
                    // Sr + header R: the target still selected by a 10-bit write address
                    if (a10_sel && last_a10[9:8] == b[2:1]) begin
                        seg.addr    = last_a10;
                        seg.a10_ctx = 1;
                    end else begin
                        a10_sel = 0;
                        `uvm_info(get_name(), $sformatf("10-bit read header 0x%02h without a selected 10-bit target: addresses nobody", b), UVM_MEDIUM)
                    end
                    if (!ack) a10_sel = 0;
                end else begin
                    a10_sel = 0;           // a new 10-bit selection: the low byte decides
                end
            end else begin
                seg.addr = {3'b000, b[7:1]};
                seg.rw   = b[0];
                seg.gc   = (b == 8'h00);
                a10_sel  = 0;              // Sr + another address ends a 10-bit selection
            end
        end else if (seg.addr10 && !seg.rw && seg.nb() == 1) begin
            seg.abytes.push_back(b);
            seg.aack.push_back(ack);
            seg.addr[7:0] = b;
            last_a10      = seg.addr;
            a10_sel       = ack;
        end else if (!seg.rw) begin
            seg.wdata.push_back(b);
            seg.wack.push_back(ack);
        end else begin
            seg.rdata.push_back(b);
            seg.mack.push_back(ack);
        end
        if (!ack) begin
            ign = 1;               // NACK: the controller must now STOP or repeat START
            ign_falls = 0;
        end
    endfunction

    function void finish();
        odve_i2c_item tr;
        odve_i2c_seg  s0, s1;
        int special;
        bit timed_out;
        if (segs.size() == 0 || segs[0].nb() == 0) begin
            segs.delete();
            return;
        end
        if (segs[segs.size() - 1].nb() == 0) void'(segs.pop_back());   // Sr then STOP
        tr = odve_i2c_item::type_id::create("tr");
        s0 = segs[0];
        tr.addr       = s0.addr;
        tr.addr10     = s0.addr10;
        tr.wdata      = s0.wdata;
        tr.wack       = s0.wack;
        tr.is_gc      = s0.gc && !s0.rw;
        tr.aborted    = aborted;
        tr.stretched  = stretched;
        tr.max_scl_low = max_low;
        foreach (segs[i]) begin
            tr.segs.push_back(segs[i]);
            foreach (segs[i].aack[k]) tr.aack.push_back(segs[i].aack[k]);
        end
        tr.addr_ack = 1;
        foreach (tr.aack[i]) if (!tr.aack[i]) tr.addr_ack = 0;
        if (segs.size() == 1) begin
            tr.kind  = s0.rw ? I2C_READ : I2C_WRITE;
            tr.rdata = s0.rdata;
        end else begin
            s1 = segs[1];
            if (segs.size() == 2 && !s0.rw && s1.rw && s0.addr_acked() && s0.wack.size() == s0.wdata.size()
                && !(s0.wack.size() > 0 && !s0.wack[s0.wack.size() - 1]))
                tr.kind = (s0.addr10 && s0.wdata.size() == 0) ? I2C_READ : I2C_WRITE_READ;
            else
                tr.kind = I2C_RAW;
            tr.rdata = s1.rdata;
            if (tr.kind == I2C_RAW) begin
                tr.rdata.delete();
                foreach (segs[i]) foreach (segs[i].rdata[k]) tr.rdata.push_back(segs[i].rdata[k]);
            end
        end
        // the controller-receiver NACKs the last byte of every read segment (3.1.6 #5)
        timed_out = cfg.t_timeout != 0 && max_low >= cfg.t_timeout;
        foreach (segs[i]) begin
            if (segs[i].mack.size() > 0 && segs[i].mack[segs[i].mack.size() - 1]) begin
                if (i == segs.size() - 1) tr.mack_last = 1;
                if (!aborted && !timed_out)
                    bus_err($sformatf("controller ACKed the last byte it read before %s: %s", (i == segs.size() - 1) ? "STOP" : "a repeated START", tr.convert2string()));
            end
        end
        tr.nrd = tr.rdata.size();
        foreach (tr.wack[i]) if (!tr.wack[i]) tr.wr_nack = 1;
        segs.delete();
        n_seen++;
        if (tr.aborted)   n_aborted++;
        if (tr.stretched) n_stretched++;
        special = tr.aborted ? 2 : tr.is_gc ? 1 : 0;
        `uvm_info(get_name(), tr.convert2string(), UVM_HIGH)
        `odve_cov_sample(odve_i2c_cg, int'(tr.kind), tr.addr10, int'(tr.wdata.size()), int'(tr.rdata.size()), tr.addr_ack, tr.wr_nack, special, tr.stretched)
        item_collected_port.write(tr);
    endfunction

    virtual task run_phase(uvm_phase phase);
        bit scl, sda, pscl = 1, psda = 1, rise, fall, start_c, stop_c, ack, xz, pxz = 0;
        int unsigned lowcnt = 0, hicnt = 0, idle = 0;
        forever begin
            @(posedge vif.clk);
            if (vif.rst_n !== 1'b1) begin
                if (busy) begin
                    n_rst_discard++;
                    `uvm_info(get_name(), $sformatf("bus reset inside a transfer: %0d segment(s) discarded", segs.size()), UVM_MEDIUM)
                end
                busy = 0; segs.delete(); seg = null; seen_stop = 0; a10_sel = 0; ign = 0; pend_own = 0;
                aborted = 0; stretched = 0; max_low = 0; hd_cnt = 0;
                pscl = (vif.scl === 1'b1); psda = (vif.sda === 1'b1); lowcnt = 0; hicnt = 0; idle = 0; pxz = 0;
                continue;
            end
            xz = xz_seen();
            if (xz && !pxz)
                xz_err($sformatf("X/Z on the bus: SCL=%b SDA=%b, target pair scl %b/%b sda %b/%b (o/oe)",
                                 vif.scl, vif.sda, vif.d_scl_o, vif.d_scl_oe, vif.d_sda_o, vif.d_sda_oe));
            pxz = xz;
            scl = (vif.scl === 1'b1);
            sda = (vif.sda === 1'b1);
            rise    = scl && !pscl;
            fall    = !scl && pscl;
            start_c = scl && pscl && psda && !sda;
            stop_c  = scl && pscl && !psda && sda;

            if (busy && vif.t_scl_pull === 1'b1) stretched = 1;
            if (rise && busy) begin
                if (cfg.min_t_low != 0 && lowcnt < cfg.min_t_low)
                    timing_err($sformatf("tLOW %0d cycles < %0d", lowcnt, cfg.min_t_low));
                if (lowcnt > max_low) max_low = lowcnt;
            end
            if (fall && busy) begin
                if (hd_cnt != 0) begin
                    if (cfg.min_t_hd_sta != 0 && hd_cnt < cfg.min_t_hd_sta)
                        timing_err($sformatf("tHD;STA %0d cycles < %0d", hd_cnt, cfg.min_t_hd_sta));
                    hd_cnt = 0;
                end else if (cfg.min_t_high != 0 && hicnt < cfg.min_t_high) begin
                    timing_err($sformatf("tHIGH %0d cycles < %0d", hicnt, cfg.min_t_high));
                end
            end

            if (start_c) begin
                if (busy) begin
                    if (nfall != 0 && !ign) begin
                        aborted = 1;
                        bus_err($sformatf("repeated START inside a byte (after %0d bits)", bitcnt));
                    end
                end else begin
                    if (seen_stop && cfg.min_t_buf != 0 && idle < cfg.min_t_buf)
                        timing_err($sformatf("tBUF %0d cycles < %0d", idle, cfg.min_t_buf));
                    aborted = 0; stretched = 0; max_low = 0;
                    segs.delete();
                    a10_sel = 0;
                end
                busy   = 1;
                hd_cnt = 1;
                new_segment();
            end else if (stop_c) begin
                if (busy) begin
                    if (cfg.min_t_su_sto != 0 && hicnt < cfg.min_t_su_sto)
                        timing_err($sformatf("tSU;STO %0d cycles < %0d", hicnt, cfg.min_t_su_sto));
                    if (nfall != 0 && !ign) begin
                        aborted = 1;
                        bus_err($sformatf("STOP inside a byte (after %0d bits)", bitcnt));
                    end
                    finish();
                end
                busy = 0; seen_stop = 1; seg = null; pend_own = 0; a10_sel = 0;
            end else if (busy && ign) begin
                // after a NACK: the 9th clock ends, SCL rises once for the
                // Sr/P - a second fall without S/P is a clock nobody may give
                if (fall) begin
                    ign_falls++;
                    if (ign_falls == 2) bus_err("SCL clocked on after a NACK: the controller must send a STOP or a repeated START (UM10204 3.1.6)");
                end
            end else if (busy && !ign) begin
                if (rise) begin
                    bitcnt++;
                    if (bitcnt <= 8) begin
                        sh = {sh[6:0], sda};
                        // only the transmitter of this bit may pull SDA - except
                        // the controller preparing a STOP right after a read
                        // address (SMBus Quick Command read): judged at the fall
                        if (bitcnt == 1 && !mst_tx() && vif.m_sda_pull === 1'b1 && vif.t_sda_pull !== 1'b1)
                            pend_own = 1;
                        else if (mst_tx() ? vif.t_sda_pull === 1'b1 : vif.m_sda_pull === 1'b1)
                            bus_err($sformatf("%s pulls SDA during bit %0d sent by the %s", mst_tx() ? "target" : "controller", 8 - bitcnt, mst_tx() ? "controller" : "target"));
                    end else begin
                        // acknowledge: only the receiver may pull SDA
                        if (mst_tx() ? vif.m_sda_pull === 1'b1 : vif.t_sda_pull === 1'b1)
                            bus_err($sformatf("%s (the transmitter) pulls SDA during the acknowledge", mst_tx() ? "controller" : "target"));
                        ack = !sda;
                        byte_done(sh, ack);
                    end
                end
                if (fall) begin
                    if (pend_own) begin
                        pend_own = 0;
                        bus_err("controller pulls SDA during bit 7 sent by the target");
                    end
                    if (bitcnt >= 9) begin
                        bitcnt = 0;
                        nfall  = 0;
                    end else if (bitcnt >= 1) begin
                        nfall++;
                    end
                end
            end

            // run lengths, for the next sample's checks
            if (scl) begin hicnt++; lowcnt = 0; end else begin lowcnt++; hicnt = 0; end
            if (busy && scl && !sda && hd_cnt != 0 && !start_c) hd_cnt++;
            if (!busy && scl && sda) idle++; else idle = 0;
            if (busy && !scl && lowcnt > max_low) max_low = lowcnt;
            pscl = scl;
            psda = sda;
        end
    endtask
endclass
