// Reference model of the SMBus device (written from its definition in
// vrf/dut/dut.sv, independently of the agent's odve_smbus_ref_model),
// checked against every message the host agent's monitor decodes:
//   * address ACK (the device, the ARA only while SMBALERT# is expected)
//   * whether the message was ACKed through: unsupported command, block
//     count > 32 and a wrong PEC must be NACKed, everything else ACKed
//   * every byte read: registers, word registers, process-call results,
//     block register and block process call, STATUS, the ARA answer
//   * SMBALERT# at the end of every message against the expected state
//   * writes take effect only when complete, error free and not timed out
//   * an over-read (the host ACKs the PEC and reads on): every byte after
//     the PEC is FFh, however many (PMBus Part II 10.8.6; the counters of
//     the RTL engine must not wrap back into the response)
//   * a read cut short (aborted / short message) is still checked for the
//     bytes that did arrive
//   * the PEC of every message that carries one, with the scoreboard's own
//     CRC-8 (not the odve_smbus_pec helper the host, the monitor and the
//     device model share): table driven, the table built at start-up by
//     polynomial long division of b * x^8 by x^8 + x^2 + x + 1 and checked
//     against known answers computed outside the TB; the monitor's verdict
//     (pec_ok) must agree with it (SCB_PEC), the write decisions use the
//     scoreboard's own verdict, and a wrong PEC sent by the device on a read
//     is an error (SCB_PEC; the PEC test injects those and counts them)
//   * bus reset (rst_n falls after power-up): the model returns to the
//     device's reset state (registers 0, block empty, STATUS 80h, SMBALERT#
//     released); the message the reset cut off is never reported
`uvm_analysis_imp_decl(_smbus)

class scb extends uvm_component;
    `uvm_component_utils(scb)

    uvm_analysis_imp_smbus #(odve_smbus_item, scb) smbus_imp;
    odve_smbus_cfg cfg;

    bit [7:0]  bregs[8];
    bit [15:0] wregs[4];
    bit [7:0]  blk[$];
    bit        st_tmo, st_quick, st_alert_req, st_cmd_err, st_pec_err, alert;
    bit [7:0]  crc_tab[256];
    int unsigned n_msg = 0, n_rd_bytes = 0, n_commit = 0, n_err = 0, n_nack_exp = 0, n_excess = 0;
    int unsigned n_pec_chk = 0, n_rd_pec_bad = 0, n_reset = 0;

    function new(string name = "scb", uvm_component parent = null);
        super.new(name, parent);
    endfunction

    virtual function void build_phase(uvm_phase phase);
        super.build_phase(phase);
        smbus_imp = new("smbus_imp", this);
        reset_model();
        build_crc_tab();
    endfunction

    // the device's reset state
    function void reset_model();
        foreach (bregs[i]) bregs[i] = 8'h00;
        foreach (wregs[i]) wregs[i] = 16'h0000;
        blk.delete();
        {st_tmo, st_quick, st_alert_req, st_cmd_err, st_pec_err, alert} = '0;
    endfunction

    // ---- the scoreboard's own CRC-8 (SMBus 3.3 6.4) ------------------------
    // crc_tab[b] = (b(x) * x^8) mod (x^8 + x^2 + x + 1): long division of the
    // 16-bit dividend {b, 00h} by the 9-bit divisor 107h, from the top bit.
    function void build_crc_tab();
        bit [15:0] r;
        bit [7:0]  q[$];
        for (int b = 0; b < 256; b++) begin
            r = {8'(b), 8'h00};
            for (int k = 15; k >= 8; k--) if (r[k]) r = r ^ (16'h0107 << (k - 8));
            crc_tab[b] = r[7:0];
        end
        // known answers (Python, bit-serial CRC-8 poly 07h init 00h): the
        // CRC-8/SMBUS catalogue check value, the PEC test's two messages, and
        // single bytes that each select one table row
        q = '{8'h31, 8'h32, 8'h33, 8'h34, 8'h35, 8'h36, 8'h37, 8'h38, 8'h39}; kat("check value \"123456789\"", q, 8'hF4);
        q = '{8'h74, 8'h11, 8'h34, 8'h12}; kat("Write Word 3Ah/11h/1234h", q, 8'h70);
        q = '{8'h74, 8'h11, 8'h75, 8'h34, 8'h12}; kat("Read Word 3Ah/11h -> 1234h", q, 8'h14);
        q = '{8'h01}; kat("01h", q, 8'h07);
        q = '{8'h80}; kat("80h", q, 8'h89);
        q = '{8'hFF}; kat("FFh", q, 8'hF3);
        q = '{8'h5A, 8'hA5, 8'h00, 8'hFF}; kat("5A A5 00 FF", q, 8'h1B);
    endfunction

    function bit [7:0] pec_of(bit [7:0] q[$]);
        bit [7:0] c = 8'h00;
        foreach (q[i]) c = crc_tab[c ^ q[i]];
        return c;
    endfunction

    function void kat(string what, bit [7:0] q[$], bit [7:0] exp);
        bit [7:0] got = pec_of(q);
        if (got !== exp) `uvm_fatal("SCB_PEC", $sformatf("scoreboard CRC-8 table wrong: %s -> 0x%02h, expected 0x%02h", what, got, exp))
    endfunction

    // The message bytes the PEC covers (from the address byte on) and the
    // PEC on the bus; 0 when the message carries none.
    function bit pec_msg(odve_smbus_item m, ref bit [7:0] msg[$], output bit [7:0] pec);
        int n;
        msg.delete();
        pec = 8'h00;
        if (!m.pec_present) return 0;
        if (m.raw_rd.size() == 0) begin                 // a write: the last byte written is the PEC
            if (m.raw_wr.size() < 1) return 0;
            msg.push_back({m.addr, 1'b0});
            for (int i = 0; i + 1 < m.raw_wr.size(); i++) msg.push_back(m.raw_wr[i]);
            pec = m.raw_wr[m.raw_wr.size() - 1];
            return 1;
        end
        n = m.raw_rd.size() - m.rd_excess.size() - 1;   // read: response, PEC, excess
        if (n < 0) return 0;
        if (!(m.proto inside {SMB_RECV_BYTE, SMB_ARA, SMB_QUICK_R})) begin
            msg.push_back({m.addr, 1'b0});
            foreach (m.raw_wr[i]) msg.push_back(m.raw_wr[i]);
        end
        msg.push_back({m.addr, 1'b1});
        for (int i = 0; i < n; i++) msg.push_back(m.raw_rd[i]);
        pec = m.raw_rd[n];
        return 1;
    endfunction

    // every bus reset after power-up: back to the reset state
    virtual task run_phase(uvm_phase phase);
        virtual odve_i2c_if b;
        if (cfg == null || cfg.i2c_vif == null) return;
        b = cfg.i2c_vif;
        wait (b.rst_n === 1'b1);
        forever begin
            wait (b.rst_n !== 1'b1);
            n_reset++;
            reset_model();
            `uvm_info(get_name(), "bus reset: device model back to its reset state", UVM_MEDIUM)
            wait (b.rst_n === 1'b1);
        end
    endtask

    function bit [7:0] status();
        return {1'b1, 2'b00, st_tmo, st_quick, st_alert_req, st_cmd_err, st_pec_err};
    endfunction

    function void err(odve_smbus_item m, string msg);
        n_err++;
        `uvm_error(get_name(), $sformatf("%s: %s", m.convert2string(), msg))
    endfunction

    function void chk_rd(odve_smbus_item m, bit [7:0] exp[$]);
        if (m.rdata.size() != exp.size()) begin
            err(m, $sformatf("%0d data bytes read, expected %0d", m.rdata.size(), exp.size()));
            return;
        end
        foreach (exp[i]) begin
            n_rd_bytes++;
            if (m.rdata[i] !== exp[i]) err(m, $sformatf("data byte %0d = 0x%02h, expected 0x%02h", i, m.rdata[i], exp[i]));
        end
    endfunction

    // the bytes that arrived of a read that ended early
    function void chk_prefix(odve_smbus_item m, bit [7:0] exp[$]);
        foreach (m.rdata[i]) begin
            if (i >= exp.size()) break;
            n_rd_bytes++;
            if (m.rdata[i] !== exp[i]) err(m, $sformatf("data byte %0d = 0x%02h, expected 0x%02h (short message)", i, m.rdata[i], exp[i]));
        end
    endfunction

    function void write_smbus(odve_smbus_item m);
        odve_smbus_cmd_e k;
        bit exp_ack, cmd_err, pec_err, rd_unsup, pec_good;
        bit [7:0] exp[$], pmsg[$], pec;
        n_msg++;
        // the PEC, by the scoreboard's own CRC
        pec_good = 1;
        if (pec_msg(m, pmsg, pec)) begin
            n_pec_chk++;
            pec_good = (pec_of(pmsg) == pec);
            if (pec_good != m.pec_ok)
                err(m, $sformatf("monitor says the PEC is %s, the scoreboard's CRC gives 0x%02h for PEC 0x%02h", m.pec_ok ? "right" : "wrong", pec_of(pmsg), pec));
            if (!pec_good && m.raw_rd.size() > 0) begin
                n_rd_pec_bad++;
                `uvm_error("SCB_PEC", $sformatf("%s: the device sent PEC 0x%02h, expected 0x%02h", m.convert2string(), pec, pec_of(pmsg)))
            end
        end
        foreach (m.rd_excess[i]) begin
            n_excess++;
            if (m.rd_excess[i] !== 8'hFF) err(m, $sformatf("byte %0d past the PEC = 0x%02h, expected FFh", i, m.rd_excess[i]));
        end
        if (m.alert != alert) err(m, $sformatf("SMBALERT# %s, expected %s", m.alert ? "asserted" : "released", alert ? "asserted" : "released"));

        if (m.addr == SMB_ARA_ADDR) begin
            if (m.addr_ack != alert) err(m, $sformatf("ARA %s while SMBALERT# is %s", m.addr_ack ? "ACKed" : "NACKed", alert ? "expected" : "not expected"));
            if (m.addr_ack) begin
                exp.push_back({DEV_ADDR, 1'b0});
                chk_rd(m, exp);
                if (m.rdata.size() >= 1) alert = 0;
            end
            return;
        end
        if (m.addr != DEV_ADDR) begin
            if (m.addr_ack) err(m, "an absent address was ACKed");
            return;
        end
        if (!m.addr_ack) begin
            err(m, "the device's address was NACKed");
            return;
        end
        if (m.timeout) begin            // the device resets; nothing of the message takes effect
            st_tmo = 1;
            return;
        end
        if (m.aborted) return;

        k = cfg.cmd_tab[m.cmd];
        cmd_err = 0;
        pec_err = 0;
        rd_unsup = 0;
        case (m.proto)
            SMB_QUICK_W: st_quick = 0;
            SMB_QUICK_R: st_quick = 1;
            SMB_RECV_BYTE: begin
                exp.push_back(status());
                chk_rd(m, exp);
            end
            SMB_UNKNOWN: begin
                cmd_err = 1;               // an unsupported code is NACKed; a Send Byte code read is ACKed, answers nothing
                rd_unsup = (k != SMB_CMD_NONE);
            end
            default: begin
                if (m.proto inside {SMB_BLOCK_WRITE, SMB_BLOCK_PROC_CALL} && m.wcount > 32) cmd_err = 1;
                if (m.pec_present && !pec_good && m.proto inside {SMB_SEND_BYTE, SMB_WRITE_BYTE, SMB_WRITE_WORD, SMB_BLOCK_WRITE}) pec_err = 1;   // the host's PEC
            end
        endcase
        exp_ack = !(cmd_err || pec_err) || rd_unsup;
        if (!exp_ack) n_nack_exp++;
        if (m.ack != exp_ack) err(m, $sformatf("message %s, expected %s", m.ack ? "ACKed" : "NACKed", exp_ack ? "ACK" : "NACK"));

        if (exp_ack && m.ack && !rd_unsup) begin
            case (m.proto)
                SMB_READ_BYTE:  exp.push_back(bregs[m.cmd[2:0]]);
                SMB_READ_WORD:  begin exp.push_back(wregs[m.cmd[1:0]][7:0]); exp.push_back(wregs[m.cmd[1:0]][15:8]); end
                SMB_PROC_CALL, SMB_BLOCK_PROC_CALL: foreach (m.wdata[i]) exp.push_back(~m.wdata[i]);
                SMB_BLOCK_READ: foreach (blk[i]) exp.push_back(blk[i]);
                default: ;
            endcase
            if (m.complete && m.proto inside {SMB_BLOCK_READ, SMB_BLOCK_PROC_CALL} && m.count != exp.size())
                err(m, $sformatf("byte count %0d, expected %0d", m.count, exp.size()));
            if (m.proto inside {SMB_READ_BYTE, SMB_READ_WORD, SMB_PROC_CALL, SMB_BLOCK_READ, SMB_BLOCK_PROC_CALL}) begin
                if (m.complete) chk_rd(m, exp);
                else            chk_prefix(m, exp);
            end
            // writes: only complete messages
            if (m.complete && !m.pec_present || m.complete && pec_good) begin
                case (m.proto)
                    SMB_WRITE_BYTE:  begin bregs[m.cmd[2:0]] = m.wdata[0]; n_commit++; end
                    SMB_WRITE_WORD:  begin wregs[m.cmd[1:0]] = {m.wdata[1], m.wdata[0]}; n_commit++; end
                    SMB_BLOCK_WRITE: begin blk = m.wdata; n_commit++; end
                    SMB_SEND_BYTE: begin
                        n_commit++;
                        if (m.cmd == 8'h40) begin
                            {st_tmo, st_quick, st_alert_req, st_cmd_err, st_pec_err} = '0;
                            alert = 0;
                        end else begin
                            st_alert_req = 1;
                            alert = 1;
                        end
                    end
                    default: ;
                endcase
            end
        end
        if (cmd_err) begin st_cmd_err = 1; alert = 1; end
        if (pec_err) begin st_pec_err = 1; alert = 1; end
    endfunction

    virtual function void report_phase(uvm_phase phase);
        `uvm_info(get_name(), $sformatf("%0d messages checked: %0d bytes read, %0d bytes past a PEC, %0d writes carried out, %0d expected NACKs, %0d PECs recomputed (%0d wrong device PECs), %0d bus resets, %0d errors",
                                        n_msg, n_rd_bytes, n_excess, n_commit, n_nack_exp, n_pec_chk, n_rd_pec_bad, n_reset, n_err), UVM_LOW)
        if (n_msg == 0) `uvm_error(get_name(), "no SMBus messages observed")
    endfunction
endclass : scb
