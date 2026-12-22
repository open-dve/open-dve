// RFFE slave driver: the same receiver as the RTL slave in vrf/dut (oversampled
// at the TB clock, SSC detection, odd parity on every frame), answering to
// cfg.usid and, for writes, to the broadcast USID 0. A frame with a parity
// error ends the sequence for the slave: a bad command or address frame is
// ignored completely, a bad write data frame and the frames after it are
// dropped (the ones before are written). Reads of registers it does not
// implement are answered with a No Response Frame (nine driven zeros).
// Two modes (cfg.slv_mode):
//
//   ODVE_RFFE_SLV_MEM  autonomous: the registers live here (cfg.nregs).
//   ODVE_RFFE_SLV_SEQ  reactive: each decoded request goes out on req_port
//                      (the slave sequencer's req_fifo) - a read once its
//                      address is known, a write once its data frames are
//                      in - and the response item comes back from the
//                      responding sequence (seq/odve_rffe_slv_mem_seq.sv):
//                      read data + nrf_mask, nothing for a write.
//
// Bus reset (rst_n low after the power-on reset): SDATA released, the
// sequence in progress dropped, the registers cleared - in MEM mode here, in
// SEQ mode by a request with bus_reset set to the responding sequence.
class odve_rffe_slv_drv extends uvm_driver #(odve_rffe_item);
    `uvm_component_utils(odve_rffe_slv_drv)

    typedef enum { S_IDLE, S_CMD, S_ADDR, S_WDATA, S_MBPC, S_RDATA, S_SBPC } st_e;

    virtual odve_rffe_if vif;
    odve_rffe_cfg        cfg;
    uvm_analysis_port #(odve_rffe_item) req_port;

    bit [7:0]      mem [int unsigned];   // MEM mode
    int unsigned   n_req = 0;

    st_e           st = S_IDLE;
    bit            in_rst = 1;           // the power-on reset needs no clearing
    int unsigned   n_rst = 0;
    bit            sc, sd, sc_q, sd_q, armed, rise, fall;
    bit [12:0]     sh;
    int unsigned   bcnt, acnt, fidx;
    bit [8:0]      rframe;
    odve_rffe_item cur, rsp;

    function new(string name = "odve_rffe_slv_drv", uvm_component parent = null);
        super.new(name, parent);
    endfunction

    virtual function void build_phase(uvm_phase phase);
        super.build_phase(phase);
        req_port = new("req_port", this);
    endfunction

    // MEM mode: read response / write from the driver's own registers
    function odve_rffe_item respond_from_mem(odve_rffe_item req);
        odve_rffe_item r = odve_rffe_item::type_id::create("rsp");
        if (req.is_read()) begin
            r.data     = new[req.nbytes];
            r.nrf_mask = '0;
            for (int i = 0; i < int'(req.nbytes); i++) begin
                int unsigned a = req.byte_addr(i);
                if (a < cfg.nregs) r.data[i] = mem.exists(a) ? mem[a] : 8'h00;
                else               r.nrf_mask[i] = 1'b1;
            end
        end else if (req.kind == ODVE_RFFE_REG0_WR) begin
            mem[0] = {1'b0, req.data[0][6:0]};
        end else begin
            foreach (req.data[i]) begin
                int unsigned a = req.byte_addr(i);
                if (a < cfg.nregs) mem[a] = req.data[i];
            end
        end
        return r;
    endfunction

    task handle(odve_rffe_item req);
        n_req++;
        `uvm_info(get_name(), {"request ", req.convert2string()}, UVM_HIGH)
        if (cfg.slv_mode == ODVE_RFFE_SLV_MEM) begin
            rsp = respond_from_mem(req);
        end else begin
            req_port.write(req);                // the responding sequence picks it up ...
            seq_item_port.get_next_item(rsp);   // ... and answers in zero time
            seq_item_port.item_done();
        end
    endtask

    function void drive(bit oe, bit o);
        vif.s_sdata_oe <= oe;
        vif.s_sdata_o  <= o;
    endfunction

    // command frame complete in sh
    task decode();
        bit [3:0] sa = sh[12:9];
        cur = odve_rffe_item::type_id::create("req");
        st  = S_IDLE;
        if (!(^sh)) return;                                       // parity error: not for us
        if (!cur.decode(sh[8:1])) return;                         // unsupported command
        cur.usid = sa;
        if (!(sa == cfg.usid || (sa == 4'h0 && !cur.is_read()))) return;
        if (cur.kind == ODVE_RFFE_REG0_WR) begin
            handle(cur);
            return;
        end
        acnt = cur.naddr();
        cur.data = new[0];
        if (acnt != 0)        st = S_ADDR;
        else if (cur.is_read()) begin st = S_MBPC; handle(cur); end
        else                  st = S_WDATA;
    endtask

    // a write ends: after its last data frame, or at the first bad one
    task end_write(int unsigned ngood);
        bit [7:0] d[] = cur.data;
        st = S_IDLE;
        if (ngood == 0) return;
        cur.data   = new[ngood];
        foreach (cur.data[i]) cur.data[i] = d[i];
        cur.nbytes = ngood;
        handle(cur);
    endtask

    task step();
        case (st)
            S_CMD: if (fall) begin
                sh = {sh[11:0], sd};
                if (++bcnt == 13) begin bcnt = 0; decode(); end
            end
            S_ADDR: if (fall) begin
                sh = {sh[11:0], sd};
                if (++bcnt == 9) begin
                    bcnt = 0;
                    if (!(^sh[8:0])) st = S_IDLE;
                    else begin
                        cur.addr = {cur.addr[7:0], sh[8:1]};
                        if (--acnt == 0) begin
                            if (cur.is_read()) begin st = S_MBPC; handle(cur); end
                            else st = S_WDATA;
                        end
                    end
                end
            end
            S_WDATA: if (fall) begin
                sh = {sh[11:0], sd};
                if (++bcnt == 9) begin
                    bcnt = 0;
                    if (!(^sh[8:0])) end_write(fidx);
                    else begin
                        cur.data = new[fidx + 1](cur.data);
                        cur.data[fidx] = sh[8:1];
                        if (++fidx == cur.nbytes) end_write(fidx);
                    end
                end
            end
            S_MBPC: if (fall) begin           // the master's bus park ends: our turn
                st   = S_RDATA;
                bcnt = 0;
                fidx = 0;
            end
            S_RDATA: if (rise) begin
                if (bcnt == 0) rframe = rsp.nrf_mask[fidx] ? 9'h000 : {rsp.data[fidx], ~^rsp.data[fidx]};
                drive(1'b1, rframe[8 - bcnt]);
                if (++bcnt == 9) begin
                    bcnt = 0;
                    if (++fidx == cur.nbytes) st = S_SBPC;
                end
            end
            S_SBPC: begin
                if (rise) begin drive(1'b1, 1'b0); bcnt = 1; end
                else if (fall && bcnt == 1) begin drive(1'b0, 1'b0); st = S_IDLE; end
            end
            default: ;
        endcase
    endtask

    task bus_reset();
        odve_rffe_item r;
        n_rst++;
        drive(1'b0, 1'b0);
        if (cfg.slv_mode == ODVE_RFFE_SLV_MEM) begin
            mem.delete();
            `uvm_info(get_name(), "bus reset: registers cleared", UVM_MEDIUM)
        end else begin
            r = odve_rffe_item::type_id::create("rst");
            r.usid      = cfg.usid;
            r.bus_reset = 1;
            handle(r);
        end
    endtask

    virtual task run_phase(uvm_phase phase);
        drive(1'b0, 1'b0);
        forever begin
            @(posedge vif.clk);
            if (vif.rst_n !== 1'b1) begin
                st = S_IDLE; armed = 0; sc_q = 0; sd_q = 0;
                if (!in_rst) bus_reset();
                in_rst = 1;
                continue;
            end
            in_rst = 0;
            sc   = (vif.sclk === 1'b1);
            sd   = (vif.sdata === 1'b1);
            rise = sc && !sc_q;
            fall = !sc && sc_q;
            if (rise) armed = 0;
            else if (!sc && !sc_q && sd && !sd_q) armed = 1;
            else if (!sc && !sc_q && !sd && sd_q && armed) begin   // SSC: (re)start
                armed = 0;
                st    = S_CMD;
                bcnt  = 0;
                fidx  = 0;
                sh    = '0;
                drive(1'b0, 1'b0);
            end
            sc_q = sc;
            sd_q = sd;
            step();
        end
    endtask
endclass
