// RFFE master: owns SCLK and drives every master frame. Cycle based on the
// TB clock: one SCLK half period is cfg.sclk_half clocks, every pin changes
// with a non-blocking assignment at a posedge.
//
//   bit:  SCLK rises and the master puts the bit on SDATA in the same clock;
//         receivers sample on the falling edge.
//   SSC:  SDATA high for one SCLK period, then low for one, SCLK held low.
//   BPC:  the bus park cycle: the current driver drives 0 while SCLK is high
//         and releases SDATA at the falling edge.
//   read: after the command/address frames the master parks the bus (BPC),
//         the slave drives the data frames, the slave parks the bus. With
//         cfg.half_speed_read the read data frames run at half the SCLK
//         rate, still sampled at the falling edge (doc/spec.md 3).
// Read data and the NRF mask are written back into the item, which then goes
// out on done_port (the scoreboard compares it with what the monitor saw).
//
// Bus reset (rst_n low, doc/spec.md "Bus reset"): the item being driven is
// abandoned at once - SCLK low, SDATA released - and handed back with
// item_done() and bus_reset set, without going out on done_port (its read
// data is meaningless; the item is not retried). The next item starts 2 TB
// clocks after the reset ends; an item fetched during a reset waits for that.
//
// Injection knobs of the item (negative tests):
//   inj_par_frame  invert one frame's parity bit
//   inj_park       MISSING: the master's bus park cycle is not driven (only
//                  the bus keeper holds SDATA); EARLY: driven for the first
//                  TB clock of SCLK high only; LATE: released one SCLK half
//                  period after the falling edge; WRONG_OWNER: the master
//                  drives the slave's bus park cycle of a read
//   inj_rd_per / inj_rd_mix   read data bit periods off the nominal rate
class odve_rffe_mst_drv_base extends uvm_driver #(odve_rffe_item);
    `uvm_component_utils(odve_rffe_mst_drv_base)

    virtual odve_rffe_if vif;
    odve_rffe_cfg        cfg;
    uvm_analysis_port #(odve_rffe_item) done_port;   // every completed item, read data included

    function new(string name = "odve_rffe_mst_drv_base", uvm_component parent = null);
        super.new(name, parent);
    endfunction

    virtual function void build_phase(uvm_phase phase);
        super.build_phase(phase);
        done_port = new("done_port", this);
    endfunction

    task hwait(int unsigned n);
        repeat (n * cfg.sclk_half) @(posedge vif.clk);
    endtask

    task tx_bit(bit b);
        vif.sclk       <= 1'b1;
        vif.m_sdata_oe <= 1'b1;
        vif.m_sdata_o  <= b;
        hwait(1);
        vif.sclk       <= 1'b0;
        hwait(1);
    endtask

    // 8 bits MSB first + odd parity (inverted when flip is set)
    task tx_frame(bit [7:0] v, bit flip);
        for (int i = 7; i >= 0; i--) tx_bit(v[i]);
        tx_bit(~^v ^ flip);
    endtask

    task tx_cmd(bit [3:0] sa, bit [7:0] c, bit flip);
        bit [11:0] v = {sa, c};
        for (int i = 11; i >= 0; i--) tx_bit(v[i]);
        tx_bit(~^v ^ flip);
    endtask

    task ssc();
        vif.m_sdata_oe <= 1'b1;
        vif.m_sdata_o  <= 1'b1;
        hwait(2);
        vif.m_sdata_o  <= 1'b0;
        hwait(2);
    endtask

    // the master's bus park cycle (inj: the injected violation, doc above)
    task bpc(odve_rffe_park_e inj = ODVE_RFFE_PARK_OK);
        vif.sclk       <= 1'b1;
        vif.m_sdata_oe <= (inj != ODVE_RFFE_PARK_MISSING);
        vif.m_sdata_o  <= 1'b0;
        if (inj == ODVE_RFFE_PARK_EARLY) begin
            @(posedge vif.clk);
            vif.m_sdata_oe <= 1'b0;
            repeat (cfg.sclk_half - 1) @(posedge vif.clk);
        end else begin
            hwait(1);
        end
        vif.sclk <= 1'b0;
        if (inj != ODVE_RFFE_PARK_LATE) vif.m_sdata_oe <= 1'b0;
        hwait(1);
        if (inj == ODVE_RFFE_PARK_LATE) vif.m_sdata_oe <= 1'b0;
    endtask

    // one SCLK period of `hi` + `lo` TB clocks with the slave driving; the bit
    // is sampled at the falling edge (at full and at half speed)
    task rx_bit(int unsigned hi, int unsigned lo, output bit b);
        vif.sclk <= 1'b1;
        repeat (hi) @(posedge vif.clk);
        b = vif.sdata;
        vif.sclk <= 1'b0;
        repeat (lo) @(posedge vif.clk);
    endtask

    task drive(odve_rffe_item it);
        int unsigned f = 0;   // frame number, for the parity injection
        bit [7:0] a[2];
        a[0] = it.addr[15:8];
        a[1] = it.addr[7:0];
        ssc();
        tx_cmd(it.usid, it.cmd_byte(), it.inj_par_frame == 0);
        f++;
        for (int i = 2 - it.naddr(); i < 2; i++) begin
            tx_frame(a[i], it.inj_par_frame == int'(f));
            f++;
        end
        if (!it.is_read()) begin
            if (it.kind != ODVE_RFFE_REG0_WR)
                for (int i = 0; i < int'(it.nbytes); i++) begin
                    tx_frame(it.data[i], it.inj_par_frame == int'(f));
                    f++;
                end
            bpc(it.inj_park);
        end else begin
            bit          hs  = cfg.half_speed_read;
            int unsigned nom = (hs ? 4 : 2) * cfg.sclk_half;   // nominal data bit period
            int unsigned nb  = 9 * it.nbytes;
            bit [8:0]    v;
            bit          b;
            bpc((it.inj_park == ODVE_RFFE_PARK_WRONG_OWNER) ? ODVE_RFFE_PARK_OK : it.inj_park);
            it.data     = new[it.nbytes];
            it.nrf_mask = '0;
            for (int k = 0; k < int'(nb); k++) begin
                int unsigned p = (it.inj_rd_per != 0) ? it.inj_rd_per : nom;
                if (it.inj_rd_mix == 1)                   p = (k % 2) ? 2 * cfg.sclk_half : 4 * cfg.sclk_half;
                if (it.inj_rd_mix == 2 && k == int'(nb) - 1) p = 2 * nom;
                rx_bit(p / 2, p - p / 2, b);
                v = {v[7:0], b};
                if (k % 9 == 8) begin
                    it.data[k / 9] = v[8:1];
                    if (v == 9'h0) it.nrf_mask[k / 9] = 1'b1;
                end
            end
            if (it.inj_park == ODVE_RFFE_PARK_WRONG_OWNER) begin
                bpc();                // the master parks the slave's cycle itself
            end else begin
                vif.sclk <= 1'b1;     // the slave's bus park cycle
                hwait(1);
                vif.sclk <= 1'b0;
                hwait(1);
            end
        end
        hwait(cfg.idle_halfs);
        done_port.write(it);
    endtask

    function void idle();
        vif.sclk       <= 1'b0;
        vif.m_sdata_oe <= 1'b0;
        vif.m_sdata_o  <= 1'b0;
    endfunction

    task wait_reset_end();
        wait (vif.rst_n === 1'b1);
        repeat (2) @(posedge vif.clk);
    endtask

    int unsigned n_rst_abort = 0;   // items a bus reset cut short

    virtual task run_phase(uvm_phase phase);
        idle();
        wait_reset_end();
        forever begin
            seq_item_port.get_next_item(req);
            if (vif.rst_n !== 1'b1) wait_reset_end();
            `uvm_info(get_name(), {"drive ", req.convert2string()}, UVM_HIGH)
            fork begin   // own process: the disable reaches only the threads forked here
                fork
                    drive(req);
                    @(negedge vif.rst_n);
                join_any
                disable fork;
            end join
            if (vif.rst_n !== 1'b1) begin
                idle();
                req.bus_reset = 1;
                n_rst_abort++;
                `uvm_info(get_name(), {"bus reset: item abandoned: ", req.convert2string()}, UVM_MEDIUM)
                wait_reset_end();
            end
            seq_item_port.item_done();
        end
    endtask
endclass
