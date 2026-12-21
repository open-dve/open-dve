// One segment of an I2C transfer: the address phase after a START or a
// repeated START and the bytes up to the next Sr or STOP. An odve_i2c_item
// carries every segment of its transfer in segs[] - the monitor fills it
// from the pins, the master driver executes it for I2C_RAW - so that the
// acknowledge of each address byte, and which address each Sr carried, is
// never folded into one flag (UM10204 3.1.11: A1, A2, A3 are distinct).
class odve_i2c_seg;
    // ---- request (I2C_RAW) / as observed -----------------------------------
    bit [7:0]    abytes[$];     // address bytes exactly as on the bus: 7-bit / general call 1 byte,
                                // 10-bit write header + low byte, 10-bit read header alone
    bit [7:0]    wdata[$];      // write segment: the bytes after the address
    int unsigned nrd = 0;       // read segment (request): bytes to read, the last one NACKed
    // ---- results -------------------------------------------------------------
    bit          aack[$];       // acknowledge of every address byte that was sent
    bit          wack[$];       // acknowledge of every written byte
    bit [7:0]    rdata[$];      // bytes read
    bit          mack[$];       // the controller's acknowledge of every byte read
    // ---- decoded by the monitor ---------------------------------------------
    bit [9:0]    addr;          // 7-bit address in [6:0]; 10-bit: the full address
    bit          addr10, rw, gc;
    bit          a10_ctx = 0;   // a 10-bit read header after Sr that matches the 10-bit write
                                // address still selected (3.1.11): addr is that address; 0 on an
                                // isolated read header (addr = {a9 a8, 00h}, nobody may answer it)

    function bit is_read();
        return abytes.size() > 0 && abytes[0][0];
    endfunction

    // every address byte that was sent was acknowledged
    function bit addr_acked();
        if (aack.size() == 0) return 0;
        foreach (aack[i]) if (!aack[i]) return 0;
        return 1;
    endfunction

    // bytes on the bus in this segment, address bytes included
    function int unsigned nb();
        return abytes.size() + wdata.size() + rdata.size();
    endfunction

    function odve_i2c_seg clone();
        odve_i2c_seg s = new();
        s.abytes = abytes; s.wdata = wdata; s.nrd = nrd;
        s.aack = aack; s.wack = wack; s.rdata = rdata; s.mack = mack;
        s.addr = addr; s.addr10 = addr10; s.rw = rw; s.gc = gc; s.a10_ctx = a10_ctx;
        return s;
    endfunction

    function string convert2string();
        string s = "[";
        foreach (abytes[i]) s = {s, $sformatf("%s%02h%s", (i != 0) ? " " : "", abytes[i], (i < aack.size()) ? (aack[i] ? "A" : "N") : "-")};
        s = {s, "]"};
        foreach (wdata[i]) s = {s, $sformatf(" %02h%s", wdata[i], (i < wack.size() && !wack[i]) ? "(N)" : "")};
        if (rdata.size() > 0) begin
            s = {s, " r:"};
            foreach (rdata[i]) s = {s, $sformatf(" %02h", rdata[i])};
        end else if (is_read() && nrd != 0) begin
            s = {s, $sformatf(" nrd=%0d", nrd)};
        end
        return s;
    endfunction
endclass
