// Passive observer of the QSPI bus, cycle based: samples every line at each
// posedge of the system clock and reconstructs each frame (cs_n low ... high)
// from its rising sclk edges with odve_qspi_decoder, in the mode the bus is
// in (cfg.bus.qpi, cfg.bus.cpol). The frame goes out on item_collected_port and into
// the coverage.
//
// Protocol checks (uvm_error, id in brackets; QSPI_UNK is a warning):
//   [QSPI_CPOL]    sclk not at its idle level (cpol) when cs_n falls or rises
//   [QSPI_LEAD]    cs_n fall -> first sclk edge shorter than min_lead     (tSLCH)
//   [QSPI_TRAIL]   last sclk edge -> cs_n rise shorter than min_trail     (tCHSH)
//   [QSPI_IDLE]    cs_n high shorter than min_idle                        (tSHSL)
//   [QSPI_IO_CONT] two drivers enabled on one io line (once per episode)
//   [QSPI_IO_Z]    a lane the master must drive in the current phase is not
//                  driven, or the flash drove some data-out clocks/lanes of a
//                  frame but left a lane it must drive undriven (cfg.chk_undriven;
//                  once per frame)
//   [QSPI_TRUNC]   cs_n rose inside the instruction/address/dummy phase or mid data byte
//   [QSPI_EXTRA]   clocks after a command that has no data phase
//   [QSPI_UNK]     opcode not defined in this mode (warning)
//   [QSPI_XZ]      X/Z on cs_n or sclk (once per episode), or on an io lane
//                  the current clock needs (master's or flash's) at a rising
//                  sclk edge (once per frame) - checked on the 4-state value
//                  before it is turned into bits; a 2-state simulator
//                  (Verilator) never has one
// Bus reset (rst_n low): a frame in progress is discarded - not published,
// not sampled for coverage, not a protocol error - and a marker item
// (tr.rst_mark = 1, t_end = the cycle rst_n fell, rst_in_frame) goes out
// instead, so the scoreboard flushes its expectations in order with the
// frames. No checks run while rst_n is low.
// A read-type frame the flash leaves wholly undriven is not a protocol error
// by itself - the flash ignores reads while BUSY or without QE - so the
// monitor only publishes it: tr.slv_oe (per-lane OR of the flash enables
// f_io_oe over the frame) and tr.slv_z (data-out clocks with a needed flash
// lane undriven) go to the scoreboard, which knows whether the command was
// taken. Each frame also carries its timing in monitor cycles (t_start,
// t_cmd, t_end, rd_t[] per read byte) for the scoreboard's BUSY timing model.
class odve_qspi_mon extends uvm_monitor;
    `uvm_component_utils(odve_qspi_mon)

    uvm_analysis_port #(odve_qspi_item) item_collected_port;
    virtual odve_qspi_if vif;
    odve_qspi_cfg        cfg;
    odve_qspi_decoder    dec;
    int unsigned         n_seen = 0, n_resets = 0, n_rst_cut = 0;
    bit                  act = 0;      // inside a frame

    `odve_cov_create(odve_qspi_cg)

    function new(string name = "odve_qspi_mon", uvm_component parent = null);
        super.new(name, parent);
    endfunction

    virtual function void build_phase(uvm_phase phase);
        super.build_phase(phase);
        item_collected_port = new("item_collected_port", this);
        dec = odve_qspi_decoder::type_id::create("dec");
    endfunction

    function void proto_error(string id, string msg);
        if (act && dec.tr != null) dec.tr.proto_err = 1;
        `uvm_error(id, msg)
    endfunction

    virtual task run_phase(uvm_phase phase);
        bit      cs_p, sclk_p, cont_p = 0, z_seen, xz_p = 0, xz_seen, in_rst = 0;
        longint  cyc = 0, t_fall, t_edge, t_rise = -1;
        int unsigned nedge, z_clk;

        wait (vif.rst_n === 1'b1);
        @(posedge vif.clk);
        cs_p = vif.cs_n; sclk_p = vif.sclk;
        forever begin
            bit       cs, sclk, cont, xz;
            bit [3:0] io;
            @(posedge vif.clk);
            cyc++;

            // bus reset: drop the frame, tell the scoreboard, check nothing
            if (vif.rst_n !== 1'b1) begin
                if (!in_rst) begin
                    odve_qspi_item m = odve_qspi_item::type_id::create("rst");
                    in_rst = 1;
                    m.rst_mark = 1; m.rst_in_frame = act; m.t_end = cyc;
                    if (act) begin
                        n_rst_cut++;
                        `uvm_info(get_name(), $sformatf("bus reset inside a frame (%0d clocks of %02h): discarded", dec.rcnt, dec.tr.cmd), UVM_MEDIUM)
                    end
                    act = 0;
                    n_resets++;
                    item_collected_port.write(m);
                end
                cs_p = 1'b1; sclk_p = cfg.bus.cpol; cont_p = 0; xz_p = 0;
                continue;
            end
            if (in_rst) begin
                in_rst = 0;
                t_rise = cyc;                                     // deselected through the reset
            end

            // X/Z before anything becomes a bit
            xz = $isunknown({vif.cs_n, vif.sclk});
            if (xz && !xz_p) proto_error("QSPI_XZ", $sformatf("cs_n=%b sclk=%b: unknown value on a control line", vif.cs_n, vif.sclk));
            xz_p = xz;
            cs = vif.cs_n; sclk = vif.sclk; io = vif.io;

            cont = 0;
            for (int i = 0; i < 4; i++) if (vif.io_ndrv[i] > 1) cont = 1;
            if (cont && !cont_p) proto_error("QSPI_IO_CONT", $sformatf("io: two drivers on one line (ndrv %0d %0d %0d %0d)", vif.io_ndrv[3], vif.io_ndrv[2], vif.io_ndrv[1], vif.io_ndrv[0]));
            cont_p = cont;

            if (act) begin
                if (!cs) dec.tr.slv_oe |= vif.f_io_oe;            // flash enables while selected
                if (sclk != sclk_p) begin
                    if (nedge == 0 && cyc - t_fall < cfg.min_t(cfg.min_lead))
                        proto_error("QSPI_LEAD", $sformatf("first sclk edge %0d cycle(s) after cs_n fell, min %0d", cyc - t_fall, cfg.min_t(cfg.min_lead)));
                    if (sclk) begin                               // rising: sample
                        int unsigned k = dec.rcnt;
                        bit [3:0] mneed = dec.master_lanes(k);
                        bit [3:0] sneed = dec.slave_lanes(k);
                        if (!xz_seen && $isunknown(vif.io & (mneed | sneed))) begin
                            xz_seen = 1;
                            proto_error("QSPI_XZ", $sformatf("clock %0d (%s) of %02h: io=%b, unknown value on a lane in use (%b)",
                                                             k, dec.phase(k).name(), dec.tr.cmd, vif.io, mneed | sneed));
                        end
                        if (cfg.chk_undriven && !z_seen) begin
                            for (int i = 0; i < 4; i++)
                                if (mneed[i] && vif.io_ndrv[i] == 0 && !z_seen) begin
                                    z_seen = 1;
                                    proto_error("QSPI_IO_Z", $sformatf("clock %0d (%s) of %02h: io%0d not driven by the master", k, dec.phase(k).name(), dec.tr.cmd, i));
                                end
                        end
                        if (sneed != 0) begin
                            bit z = 0;
                            for (int i = 0; i < 4; i++) if (sneed[i] && vif.io_ndrv[i] == 0) z = 1;
                            if (z) begin
                                if (dec.tr.slv_z == 0) z_clk = k;
                                dec.tr.slv_z++;
                            end
                            if (dec.shn == 0) dec.tr.rd_t.push_back(cyc);  // first clock of a read byte
                        end
                        dec.rise(io);
                        if (dec.rcnt == dec.cmd_clks) begin
                            dec.tr.t_cmd = cyc;
                            if (dec.tr.unknown)
                                `uvm_warning("QSPI_UNK", $sformatf("opcode %02h is not defined in %s mode", dec.tr.cmd, dec.tr.qpi ? "QPI" : "SPI"))
                        end
                    end
                    nedge++;
                    t_edge = cyc;
                end
                if (cs) begin                                     // close
                    odve_qspi_item tr;
                    if (cfg.chk_undriven && !z_seen && dec.tr.slv_z != 0 && dec.tr.slv_oe != 0) begin
                        z_seen = 1;
                        proto_error("QSPI_IO_Z", $sformatf("%02h: the flash drove lanes %b but left a data lane undriven on %0d clock(s), first at clock %0d",
                                                           dec.tr.cmd, dec.tr.slv_oe, dec.tr.slv_z, z_clk));
                    end
                    if (sclk !== cfg.bus.cpol) proto_error("QSPI_CPOL", $sformatf("cs_n rose with sclk=%0b (mode %0d)", sclk, cfg.bus.cpol ? 3 : 0));
                    if (nedge > 0 && cyc - t_edge < cfg.min_t(cfg.min_trail))
                        proto_error("QSPI_TRAIL", $sformatf("cs_n rose %0d cycle(s) after the last edge, min %0d", cyc - t_edge, cfg.min_t(cfg.min_trail)));
                    tr = dec.finish();
                    tr.t_end = cyc;
                    if (!tr.unknown) begin
                        if (tr.truncated)
                            proto_error("QSPI_TRUNC", $sformatf("%02h: cs_n rose after %0d of %0d header clocks", tr.cmd, tr.nclk, dec.hdr));
                        else if (tr.partial_bits)
                            proto_error("QSPI_TRUNC", $sformatf("%02h: cs_n rose %0d bit(s) into a data byte", tr.cmd, tr.partial_bits));
                        else if (dec.f.data_lanes == 0 && tr.nclk > dec.hdr)
                            proto_error("QSPI_EXTRA", $sformatf("%02h: %0d clock(s) after a command without data", tr.cmd, tr.nclk - dec.hdr));
                    end
                    n_seen++;
                    `uvm_info(get_name(), tr.convert2string(), UVM_HIGH)
                    `odve_cov_sample(odve_qspi_cg, tr.cmd, dec.f.fmt_code, tr.qpi, tr.wdata.size() + tr.rdata.size(), (tr.truncated || tr.partial_bits) ? 1 : 0, cfg.bus.cpol)
                    item_collected_port.write(tr);
                    act = 0;
                    t_rise = cyc;
                end
            end
            if (!act && cs_p && !cs) begin                        // open
                act = 1; nedge = 0; z_seen = 0; xz_seen = 0; t_fall = cyc;
                dec.start(cfg.bus.qpi, cfg.bus.qpi_dummy);
                dec.tr.t_start = cyc; dec.tr.t_cmd = -1; dec.tr.slv_oe = '0; dec.tr.slv_z = 0;
                if (sclk !== cfg.bus.cpol) proto_error("QSPI_CPOL", $sformatf("cs_n fell with sclk=%0b (mode %0d)", sclk, cfg.bus.cpol ? 3 : 0));
                if (t_rise >= 0 && cyc - t_rise < cfg.min_t(cfg.min_idle))
                    proto_error("QSPI_IDLE", $sformatf("cs_n high for %0d cycle(s), min %0d", cyc - t_rise, cfg.min_t(cfg.min_idle)));
            end
            cs_p = cs; sclk_p = sclk;
        end
    endtask
endclass
