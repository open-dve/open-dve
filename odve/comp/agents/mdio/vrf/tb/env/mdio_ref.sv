// Expectation model of the PHYs on the bus, for the scoreboard only.
//
// Independent of the agent's slave-side model (odve_mdio_phy_model, used by
// the slave driver and the responding sequence): written separately from
// the frame rules of doc/spec.md (sections 3-5: Clause 22 / Clause 45 frame
// fields from R2/R4, the post-read-increment rule from IEEE 802.3-2005 45.3,
// R6) and the device profile of spec.md section 7, with its own frame
// decode, its own storage and its own address-register rules. What it
// shares with the agent is the transaction type (odve_mdio_item: the fields
// the monitor fills in) and the profile constants of odve_mdio_agent_pkg
// (ODVE_MDIO_ID1/ID2/BMCR_RST/BMSR/MMD_STAT/DEVS/MMD_PMA/MMD_PCS/NRW45),
// which are also the RTL PHY's parameters - nothing that computes a result.
// It does not look at item.kind (decoded by odve_mdio_item::decode, shared
// with the slave driver): it decodes the ST and OP bits the monitor saw
// (st_raw, op_raw).
//
// Rules, per frame:
//   - ignored unless at least pre_min ones preceded ST (a PHY without
//     preamble suppression - status bit 6 = 0 - needs 32);
//   - ST = 01 (Clause 22): OP 10 read, 01 write of register REGAD of the
//     PHY at PHYAD; OP 00 / 11 are not Clause 22 operations: ignored;
//   - ST = 00 (Clause 45): PRTAD + DEVAD select one MMD, which has one
//     address register; OP 00 loads it with the data field, 01 writes and
//     11 reads the register it holds, 10 reads it and then adds one to the
//     address register - except when it holds 65535: "the MMD shall not
//     increment the address register" (R6, 45.3); write and read leave it
//     unchanged;
//   - a write-type frame (C22 write, C45 address / write) is acted on only
//     with turnaround 10 (a design choice of this PHY, spec.md 5); a read
//     is answered whatever the line did in TA (the STA releases it);
//   - device profile: every PHY / port address in the list has the same
//     registers. Clause 22: 0 control RW (reset BMCR_RST), 1 status RO,
//     2 / 3 identifier RO, 4..31 RW (reset 0). Each port has MMDs 1 and 3
//     (others absent: no answer) with: 0 control RW, 1 status RO, 2 / 3
//     identifier RO, 5 devices in package RO, 0x8000..0x8000+NRW45-1 RW,
//     everything else reads 0 and ignores writes; all RW registers and the
//     address register reset to 0.
class mdio_ref_phy;                       // one Clause 22 register set
    bit [15:0] ctrl;
    bit [15:0] gen[4:31];
    function new();
        ctrl = ODVE_MDIO_BMCR_RST;
        foreach (gen[i]) gen[i] = 16'h0000;
    endfunction
endclass

class mdio_ref_mmd;                       // one Clause 45 MMD
    bit [15:0] areg;                      // the MMD's address register
    bit [15:0] ctrl;
    bit [15:0] vs[ODVE_MDIO_NRW45];       // 0x8000.. RW window
    function new();
        areg = 16'h0000;
        ctrl = 16'h0000;
        foreach (vs[i]) vs[i] = 16'h0000;
    endfunction
endclass

class mdio_ref;
    int unsigned  pre_min = 32;
    bit [4:0]     addrs[$];               // PHY / port addresses that exist
    mdio_ref_phy  phy[int];               // by PHYAD
    mdio_ref_mmd  mmd[int];               // by PRTAD * 32 + DEVAD

    // (re)build every device at its reset state: at start and on a bus reset
    function void reset();
        phy.delete();
        mmd.delete();
        foreach (addrs[i]) begin
            mdio_ref_phy p = new();
            mdio_ref_mmd m1 = new();
            mdio_ref_mmd m3 = new();
            phy[int'(addrs[i])] = p;
            mmd[int'(addrs[i]) * 32 + int'(ODVE_MDIO_MMD_PMA)] = m1;
            mmd[int'(addrs[i]) * 32 + int'(ODVE_MDIO_MMD_PCS)] = m3;
        end
    endfunction

    function void set_addrs(bit [4:0] a[$], int unsigned pmin);
        addrs   = a;
        pre_min = pmin;
        reset();
    endfunction

    protected function bit [15:0] c22_read(mdio_ref_phy p, bit [4:0] r);
        if (r == 5'd0) return p.ctrl;
        if (r == 5'd1) return ODVE_MDIO_BMSR;
        if (r == 5'd2) return ODVE_MDIO_ID1;
        if (r == 5'd3) return ODVE_MDIO_ID2;
        return p.gen[r];
    endfunction

    protected function void c22_write(mdio_ref_phy p, bit [4:0] r, bit [15:0] d);
        if (r == 5'd0)      p.ctrl = d;
        else if (r >= 5'd4) p.gen[r] = d;
        // 1..3 read-only: the write is ignored
    endfunction

    protected function bit in_window(bit [15:0] a);
        return a[15] && (a[14:0] < 15'(ODVE_MDIO_NRW45));
    endfunction

    protected function bit [15:0] c45_read(mdio_ref_mmd m);
        case (m.areg)
            16'h0000: return m.ctrl;
            16'h0001: return ODVE_MDIO_MMD_STAT;
            16'h0002: return ODVE_MDIO_ID1;
            16'h0003: return ODVE_MDIO_ID2;
            16'h0005: return ODVE_MDIO_DEVS;
            default:  return in_window(m.areg) ? m.vs[int'(m.areg[14:0])] : 16'h0000;
        endcase
    endfunction

    protected function void c45_write(mdio_ref_mmd m, bit [15:0] d);
        if (m.areg == 16'h0000)  m.ctrl = d;
        else if (in_window(m.areg)) m.vs[int'(m.areg[14:0])] = d;
    endfunction

    // One observed frame: returns 1 when a device answers it (read) or acts
    // on it (write-type), updating the expected state; rd = the expected
    // read data of an answered read.
    function bit frame(odve_mdio_item tr, output bit [15:0] rd);
        bit wr_ok = (tr.ta == 2'b10);
        rd = 16'h0000;
        if (tr.pre_len < pre_min) return 0;
        if (tr.st_raw == 2'b01) begin                              // Clause 22
            mdio_ref_phy p;
            if (!phy.exists(int'(tr.phyad))) return 0;
            p = phy[int'(tr.phyad)];
            if (tr.op_raw == 2'b10) begin
                rd = c22_read(p, tr.regad);
                return 1;
            end
            if (tr.op_raw == 2'b01 && wr_ok) begin
                c22_write(p, tr.regad, tr.data);
                return 1;
            end
            return 0;                                              // OP 00/11, or bad TA
        end
        if (tr.st_raw == 2'b00) begin                              // Clause 45
            mdio_ref_mmd m;
            int k = int'(tr.phyad) * 32 + int'(tr.regad);
            if (!mmd.exists(k)) return 0;
            m = mmd[k];
            case (tr.op_raw)
                2'b00: if (wr_ok) begin m.areg = tr.data; return 1; end
                2'b01: if (wr_ok) begin c45_write(m, tr.data); return 1; end
                2'b11: begin rd = c45_read(m); return 1; end
                2'b10: begin
                    rd = c45_read(m);
                    if (m.areg != 16'hFFFF) m.areg = m.areg + 16'h0001;
                    return 1;
                end
            endcase
            return 0;
        end
        return 0;
    endfunction
endclass
