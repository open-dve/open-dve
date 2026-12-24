// Reference model of the flash (written independently of the agent's
// odve_qspi_flash_model; the RTL flash and the slave agent must both match
// it). Every frame from the monitor is checked against the expected flash
// state and then applied to it:
//   - whether the flash takes the command: opcode valid in the mode, not
//     BUSY (except 05h/35h), QE for quad instructions;
//   - who drives io (tr.slv_oe, the flash's own enables - a released line
//     and one driven to 1 both read FFh): an ignored command and any
//     non-read command leave every flash enable off [QSPI_SCB_DRV]; a taken
//     read enables exactly its data lanes [QSPI_SCB_DRV] and drives its data
//     clocks [QSPI_SCB_NODRV];
//   - read data (array, status, JEDEC ID, SFDP);
//   - WEL / QE / program (AND, page wrap) / erase effects, only with WEL
//     and with cs_n raised on the right boundary.
// BUSY is predicted from time, never from the status being checked: an
// operation (program / erase / status write) starts at the cs_n rise of its
// frame (t_end) and lasts cfg.tpp / tse / tw cycles - the scaled TB timing,
// the RTL flash's TPP/TSE/TW and the slave agent's cfg - within a tolerance
// of busy_early / busy_late cycles (+qspi_busy_early=, +qspi_busy_late=;
// widen them, and set cfg.tpp/tse/tw from the datasheet, for an external
// flash). For time t after the start:
//   t <  T - early   BUSY must be 1 (and WEL 1)       else [QSPI_SCB_BUSY] premature clear
//   t >  T + late    BUSY must be 0 (and WEL 0)       else [QSPI_SCB_BUSY] stuck
//   in between       either; a status byte showing 0 ends the operation there.
// A status byte is judged at the falling sclk edge it was launched on
// (rd_t - half_period), whether the flash takes a command at the edge that
// completed its instruction (t_cmd). No status poll is needed for the
// operation to end: a command after T + late finds the flash idle (WEL clear)
// and must be taken (n_unpolled counts those). A non-status command inside the
// tolerance window is ambiguous: a read decides by whether the flash drove,
// anything else is a warning [QSPI_SCB_AMBIG] and the nominal time decides.
//
// WEL is judged in every status-1 byte on its own, separately from BUSY
// [QSPI_SCB_WEL]: 1 wherever BUSY is (or must be) 1, else the model's WEL
// (WREN sets, WRDI and the end of an operation clear it). The message says
// which fault it is: cleared while the operation is still BUSY (premature),
// still set after the operation ended (not cleared at completion), set with
// no WREN, or lost after a WREN. A status byte whose BUSY bit is already
// reported [QSPI_SCB_BUSY] is not judged on WEL as well, so the two faults
// are counted apart (wel_test injects each WEL fault through the slave
// agent's cfg.wel_fault and requires no QSPI_SCB_BUSY).
//
// Bus reset (a marker item from the monitor, tr.rst_mark): WEL, QE, BUSY
// back to 0 (the flash's reset state; the monitor discarded the frame the
// reset cut, which the flash does not execute either). An operation that may
// still have been running (busy_at != 0) leaves its bytes - the page bytes
// of a program, the whole sector of an erase - undefined: they are not
// compared (n_undef counts the skipped bytes) until an erase, or a program
// of 00h, makes them known again.
`uvm_analysis_imp_decl(_qspi)

class scb extends uvm_component;
    `uvm_component_utils(scb)

    uvm_analysis_imp_qspi #(odve_qspi_item, scb) qspi_imp;
    odve_qspi_cfg cfg;

    localparam int MEM = 8192;
    bit [7:0]    mem [MEM];
    bit          unk [MEM];               // content undefined (operation cut by a reset)
    bit          wel = 0, qe = 0;
    bit          wel_by_op = 0;           // WEL was last cleared by an operation's end
    int unsigned n_resets = 0, n_undef = 0, n_undef_set = 0;
    int unsigned n_wel_chk = 0, n_wel_early = 0, n_wel_stuck = 0, n_wel_spur = 0, n_wel_lost = 0;
    int unsigned op_bytes [$];            // the running operation's array bytes
    int unsigned n_frames = 0, n_rd_bytes = 0, n_prog = 0, n_erase = 0, n_ignored = 0, n_unchecked = 0;

    // the self-timed operation, monitor cycles
    bit          op_run = 0;              // started and not known to be over
    longint      op_t0;                   // its frame's cs_n rise
    int unsigned op_d;                    // nominal duration
    int unsigned busy_early = 8, busy_late = 8;
    int unsigned n_ops = 0, n_st_busy = 0, n_st_done = 0, n_unpolled = 0, n_ambig = 0;

    `odve_cov_create(qspi_flash_cg)

    function new(string name = "scb", uvm_component parent = null);
        super.new(name, parent);
    endfunction

    virtual function void build_phase(uvm_phase phase);
        super.build_phase(phase);
        qspi_imp = new("qspi_imp", this);
        foreach (mem[i]) begin mem[i] = 8'hFF; unk[i] = 0; end
        void'($value$plusargs("qspi_busy_early=%d", busy_early));
        void'($value$plusargs("qspi_busy_late=%d", busy_late));
    endfunction

    function bit [7:0] sfdp(bit [7:0] a);
        bit [31:0] d = MEM * 8 - 1;
        bit [7:0]  hdr [16] = '{8'h53, 8'h46, 8'h44, 8'h50, 8'h06, 8'h01, 8'h00, 8'hFF,
                                8'h00, 8'h06, 8'h01, 8'h09, 8'h80, 8'h00, 8'h00, 8'hFF};
        if (a < 16) return hdr[a];
        if (a >= 8'h84 && a <= 8'h87) return d[8 * (a - 8'h84) +: 8];
        return 8'hFF;
    endfunction

    function int kind_of(bit [7:0] c);
        case (c)
            QSPI_READ, QSPI_FREAD, QSPI_DOR, QSPI_DIOR, QSPI_QOR, QSPI_QIOR: return 0;
            QSPI_PP, QSPI_QPP:      return 1;
            QSPI_SE:                return 2;
            QSPI_WRSR2:             return 3;
            QSPI_WREN:              return 4;
            QSPI_WRDI:              return 5;
            QSPI_RDSR1, QSPI_RDSR2: return 6;
            QSPI_RDID:              return 7;
            QSPI_SFDP:              return 8;
            default:                return 9;
        endcase
    endfunction

    function void err(odve_qspi_item tr, string msg, string id = "");
        `uvm_error((id == "") ? get_name() : id, $sformatf("%s: %s", tr.convert2string(), msg))
    endfunction

    // BUSY at time t: 1 must be busy, 0 must be idle, 2 either (tolerance window)
    function int busy_at(longint t);
        if (!op_run) return 0;
        if (t < op_t0 + longint'(op_d) - longint'(busy_early)) return 1;
        if (t > op_t0 + longint'(op_d) + longint'(busy_late))  return 0;
        return 2;
    endfunction

    // the operation is over: seen at a status byte (polled), or by time
    function void op_over(bit polled);
        if (!polled) n_unpolled++;
        `uvm_info(get_name(), $sformatf("operation started at %0d (%0d cycles) over: %s", op_t0, op_d, polled ? "status poll" : "by time"), UVM_HIGH)
        op_run    = 0;
        wel       = 0;
        wel_by_op = 1;
    endfunction

    function void op_start(odve_qspi_item tr, int unsigned d);
        op_run = 1; op_t0 = tr.t_end; op_d = d;
        n_ops++;
    endfunction

    // rst_n fell at tr.t_end
    function void bus_reset(odve_qspi_item tr);
        n_resets++;
        if (op_run && busy_at(tr.t_end) != 0) begin
            foreach (op_bytes[k]) unk[op_bytes[k]] = 1;
            n_undef_set += op_bytes.size();
            `uvm_info(get_name(), $sformatf("bus reset %0d cycles into an operation of %0d: its %0d bytes are undefined until rewritten",
                                            tr.t_end - op_t0, op_d, op_bytes.size()), UVM_LOW)
        end
        op_run = 0; op_bytes.delete();
        wel = 0; qe = 0; wel_by_op = 0;
    endfunction

    // the WEL bit w of status byte i, BUSY expected eb
    function void check_wel(odve_qspi_item tr, int unsigned i, bit eb, bit w);
        bit ew = eb ? 1'b1 : wel;
        n_wel_chk++;
        if (w == ew) return;
        if (eb) begin
            n_wel_early++;
            err(tr, $sformatf("status byte %0d: WEL clear while BUSY (%0d cycles into an operation of %0d): cleared before the operation ended",
                              i, longint'(tr.rd_t[i]) - op_t0, op_d), "QSPI_SCB_WEL");
        end else if (w && wel_by_op) begin
            n_wel_stuck++;
            err(tr, $sformatf("status byte %0d: WEL still set with BUSY clear after the operation that started at %0d: not cleared at completion", i, op_t0), "QSPI_SCB_WEL");
        end else if (w) begin
            n_wel_spur++;
            err(tr, $sformatf("status byte %0d: WEL set without a WREN (none since the last WRDI / operation / reset)", i), "QSPI_SCB_WEL");
        end else begin
            n_wel_lost++;
            err(tr, $sformatf("status byte %0d: WEL clear after a WREN, nothing since clears it", i), "QSPI_SCB_WEL");
        end
    endfunction

    // status register 1 byte i of tr; returns the expected byte (WEL judged
    // here by check_wel, the returned byte carries the observed WEL)
    function bit [7:0] status1(odve_qspi_item tr, int unsigned i, ref bit busy_seen);
        bit     b  = tr.rdata[i][0];
        bit     w  = tr.rdata[i][1];
        longint t  = (i < tr.rd_t.size()) ? tr.rd_t[i] - longint'(cfg.half_period) : tr.t_end;
        int     st = busy_at(t);
        bit     eb;
        if (b) busy_seen = 1;
        case (st)
            1: begin                                      // must be busy
                if (!b) begin
                    err(tr, $sformatf("status byte %0d: BUSY clear %0d cycles after the operation started, it lasts %0d (-%0d): premature end",
                                      i, t - op_t0, op_d, busy_early), "QSPI_SCB_BUSY");
                    return tr.rdata[i];                   // reported once, not again as a data or WEL mismatch
                end
                n_st_busy++;
                eb = 1;
            end
            2: begin                                      // tolerance window: a 0 ends it here
                if (!b) op_over(1);
                eb = b;
            end
            default: begin                                // must be idle
                if (op_run) op_over(1);
                if (b) begin
                    err(tr, (n_ops == 0) ? $sformatf("status byte %0d: BUSY set with no operation started", i)
                                         : $sformatf("status byte %0d: BUSY set %0d cycles after the last operation started, it lasts %0d (+%0d): stuck",
                                                     i, t - op_t0, op_d, busy_late), "QSPI_SCB_BUSY");
                    return tr.rdata[i];
                end
                if (n_ops > 0) n_st_done++;
                eb = 0;
            end
        endcase
        if (i < tr.rd_t.size()) check_wel(tr, i, eb, w);
        return {6'b0, w, eb};
    endfunction

    function void write_qspi(odve_qspi_item tr);
        odve_qspi_fmt_t f = odve_qspi_fmt(tr.cmd, tr.qpi, cfg.bus.qpi_dummy);
        int unsigned    hdr = odve_qspi_hdr_clks(f);
        bit             exact = !tr.truncated && tr.partial_bits == 0;
        bit             status = tr.cmd inside {QSPI_RDSR1, QSPI_RDSR2};
        bit [3:0]       dmask = (f.data_lanes == 4) ? 4'hF : (f.data_lanes == 2) ? 4'h3 : 4'h2;
        bit             taken, busy = 0;
        int             outcome = 0;
        bit             wrap = 0, over = 0, busy_seen = 0;
        if (tr.rst_mark) begin bus_reset(tr); return; end
        n_frames++;
        if (!f.valid || tr.nclk < 8 / f.cmd_lanes) begin               // unknown opcode / not even an instruction
            if (tr.slv_oe != 0) err(tr, $sformatf("no instruction taken, yet the flash enabled io lanes %b", tr.slv_oe), "QSPI_SCB_DRV");
            return;
        end

        // BUSY at the instruction, from time
        if (!status) case (busy_at(tr.t_cmd))
            0: begin busy = 0; if (op_run) op_over(0); end
            1: busy = 1;
            default: if (f.data_out && tr.nclk > hdr && !(f.needs_qe && !qe)) begin
                         busy = (tr.slv_oe == 0);                  // a read shows its decision
                         if (!busy) op_over(0);
                     end else begin
                         busy = (tr.t_cmd < op_t0 + longint'(op_d));
                         n_ambig++;
                         `uvm_warning("QSPI_SCB_AMBIG", $sformatf("%s: instruction %0d cycles after the operation started (%0d +-%0d/%0d): outcome not predictable, taken as %s",
                                                                tr.convert2string(), tr.t_cmd - op_t0, op_d, busy_early, busy_late, busy ? "busy" : "idle"))
                         if (!busy) op_over(0);
                     end
        endcase

        taken = !busy && !(f.needs_qe && !qe);
        if (!taken) begin
            outcome = busy ? 1 : 3;
            n_ignored++;
            if (tr.slv_oe != 0)
                err(tr, $sformatf("ignored command (%s), yet the flash enabled io lanes %b", busy ? "busy" : "QE = 0", tr.slv_oe), "QSPI_SCB_DRV");
            `odve_cov_sample(qspi_flash_cg, kind_of(tr.cmd), outcome, 0, 0, 0)
            return;
        end

        // who drives: the flash only on a taken read's data lanes
        if (!f.data_out) begin
            if (tr.slv_oe != 0) err(tr, $sformatf("command without read data, yet the flash enabled io lanes %b", tr.slv_oe), "QSPI_SCB_DRV");
        end else begin
            if (tr.slv_oe & ~dmask) err(tr, $sformatf("the flash enabled io lanes %b, its data lanes are %b", tr.slv_oe, dmask), "QSPI_SCB_DRV");
            if (tr.nclk > hdr && tr.slv_oe == 0) err(tr, $sformatf("taken read with %0d data clock(s), but the flash never drove", tr.nclk - hdr), "QSPI_SCB_NODRV");
        end

        // read-type data
        if (f.data_out && tr.proto_err) n_unchecked++;
        else if (f.data_out) begin
            foreach (tr.rdata[i]) begin
                bit [7:0] exp;
                case (tr.cmd)
                    QSPI_RDSR1: exp = status1(tr, i, busy_seen);
                    QSPI_RDSR2: exp = {6'b0, qe, 1'b0};
                    QSPI_RDID:  exp = (i % 3 == 0) ? 8'hEF : (i % 3 == 1) ? (tr.qpi ? 8'h60 : 8'h40) : 8'h0D;
                    QSPI_SFDP:  exp = sfdp(8'(tr.addr[7:0] + i));
                    default:    begin
                                    exp = mem[(tr.addr + i) % MEM]; if ((tr.addr % MEM) + i >= MEM) wrap = 1;
                                    if (unk[(tr.addr + i) % MEM]) begin n_undef++; continue; end   // cut by a reset: not compared
                                end
                endcase
                if (tr.rdata[i] !== exp) begin err(tr, $sformatf("byte %0d = %02h, expected %02h", i, tr.rdata[i], exp)); break; end
                n_rd_bytes++;
            end
        end

        // effects at cs_n rise
        case (tr.cmd)
            QSPI_WREN:  begin wel = 1; wel_by_op = 0; end
            QSPI_WRDI:  begin wel = 0; wel_by_op = 0; end
            QSPI_WRSR2: if (!wel) outcome = 2;
                        else if (!exact || tr.wdata.size() != 1) outcome = 4;
                        else begin qe = tr.wdata[0][1]; op_bytes.delete(); op_start(tr, cfg.tw); end
            QSPI_PP, QSPI_QPP:
                        if (!wel) outcome = 2;
                        else if (!exact || tr.wdata.size() == 0) outcome = 4;
                        else begin
                            int unsigned base = (tr.addr % MEM) & ~32'hFF;
                            bit [7:0]    pb [int unsigned];
                            foreach (tr.wdata[i]) begin
                                pb[(tr.addr[7:0] + i) % 256] = tr.wdata[i];
                                if (tr.addr[7:0] + i >= 256) wrap = 1;
                            end
                            op_bytes.delete();
                            foreach (pb[k]) begin
                                if (!unk[base + k] && (pb[k] & ~mem[base + k])) over = 1;
                                mem[base + k] &= pb[k];
                                if (pb[k] == 8'h00) unk[base + k] = 0;      // all bits programmed: known again
                                op_bytes.push_back(base + k);
                            end
                            op_start(tr, cfg.tpp);
                            n_prog++;
                        end
            QSPI_SE:    if (!wel) outcome = 2;
                        else if (!exact || tr.nclk != hdr) outcome = 4;
                        else begin
                            int unsigned base = (tr.addr % MEM) & ~32'hFFF;
                            op_bytes.delete();
                            for (int k = 0; k < 4096; k++) begin mem[base + k] = 8'hFF; unk[base + k] = 0; op_bytes.push_back(base + k); end
                            op_start(tr, cfg.tse);
                            n_erase++;
                        end
            default: ;
        endcase
        `odve_cov_sample(qspi_flash_cg, kind_of(tr.cmd), outcome, wrap, over, busy_seen)
    endfunction

    virtual function void report_phase(uvm_phase phase);
        `uvm_info(get_name(), $sformatf("%0d frames: %0d data bytes read and checked, %0d programs, %0d erases, %0d ignored commands, %0d reads not checked (protocol error)",
                                        n_frames, n_rd_bytes, n_prog, n_erase, n_ignored, n_unchecked), UVM_LOW)
        `uvm_info(get_name(), $sformatf("WEL: %0d status bytes judged; faults: %0d cleared while BUSY, %0d not cleared at completion, %0d set without WREN, %0d lost after WREN",
                                        n_wel_chk, n_wel_early, n_wel_stuck, n_wel_spur, n_wel_lost), UVM_LOW)
        `uvm_info(get_name(), $sformatf("bus resets: %0d, %0d bytes made undefined by a cut operation, %0d undefined bytes read and not compared",
                                        n_resets, n_undef_set, n_undef), UVM_LOW)
        `uvm_info(get_name(), $sformatf("BUSY timing: %0d operations (window -%0d/+%0d cycles), %0d status bytes required BUSY = 1, %0d required it clear after an operation, %0d operations ended without a status poll, %0d ambiguous instructions",
                                        n_ops, busy_early, busy_late, n_st_busy, n_st_done, n_unpolled, n_ambig), UVM_LOW)
        if (n_frames == 0) `uvm_error(get_name(), "no QSPI frames observed")
    endfunction
endclass : scb
