// Bus reset (rst_n) in the middle of traffic (REQ-SPI-028), four times:
//   1  in the command word of a cs0 write (bit 3)
//   2  in the second data word of a cs1 (16-bit, mode 3, LSB first) write
//   3  in a data word of a cs0 read
//   4  in the idle gap between two words of a cs1 read (word_gap)
// Before each the registers of both slaves hold random data. What each side
// does (README "Bus reset"): the master drops its frame (rst_cut, checked
// here), the monitor discards the partial frame and sends the scoreboard a
// reset marker, both slaves (RTL or agents) clear their registers to 0 and
// release MISO. After every reset the test reads all 64 registers of both
// slaves - 0, checked here and by the scoreboard - and then runs normal
// write/read-back traffic.
class reset_test extends base_test;
    `uvm_component_utils(reset_test)
    int unsigned n_cut = 0, n_state = 0;

    function new(string name = "reset_test", uvm_component parent = null);
        super.new(name, parent);
    endfunction : new

    // random contents in every register of both slaves
    task fill(odve_spi_reg_seq s);
        for (int cs = 0; cs < 2; cs++) begin
            int unsigned B = odve_spi_slv_model::bytes_per_word(env_o.cfg.dev[cs].word_bits);
            bit [31:0] wd[$];
            repeat (64 / B) begin
                bit [31:0] v = rng.u32();
                wd.push_back(v);
            end
            s.write(cs, 0, wd);
        end
    endtask

    // one frame, the bus reset pulsed after `bits` sampling edges (+ `extra` cycles)
    task cut(odve_spi_reg_seq s, int unsigned cs, bit rd, int unsigned nwords, int unsigned bits,
             int unsigned extra = 0, int unsigned word_gap = 0);
        virtual odve_spi_if vif = env_o.cfg.vif;
        odve_spi_item it;
        bit [31:0]    wd[$];
        repeat (nwords) begin
            bit [31:0] v = rng.u32();
            wd.push_back(v);
        end
        fork
            s.xfer(cs, rd, rng.below(64), wd, it, word_gap);
            begin
                wait (vif.cs_n[cs] === 1'b0);
                repeat (bits) @(posedge vif.sclk);              // both formats in use sample on rising sclk
                repeat (1 + extra) @(posedge vif.clk);
                pulse_reset();
            end
        join
        if (!it.rst_cut) `uvm_error(get_name(), $sformatf("%s: the reset hit it, but the master did not report it cut", it.convert2string()))
        else n_cut++;
    endtask

    // every register of both slaves back at its reset value 0
    task check_state(odve_spi_reg_seq s);
        for (int cs = 0; cs < 2; cs++) begin
            int unsigned B = odve_spi_slv_model::bytes_per_word(env_o.cfg.dev[cs].word_bits);
            bit [31:0] rd[$];
            s.read(cs, 0, 64 / B, rd);
            foreach (rd[i])
                if (rd[i] !== 0) begin
                    `uvm_error(get_name(), $sformatf("cs%0d register word %0d = 0x%0h after reset, expected 0", cs, i, rd[i]))
                    break;
                end
        end
        n_state++;
    endtask

    task traffic(odve_spi_reg_seq s);
        wr_rd(s, 0, rng.below(64), 4);
        wr_rd(s, 1, rng.below(64), 4);
    endtask

    virtual task run_phase(uvm_phase phase);
        odve_spi_reg_seq s = reg_seq("rst");
        super.run_phase(phase);
        phase.raise_objection(this);
        fill(s);
        cut(s, 0, 0, 4, 3);                                       // 1: command word
        check_state(s); traffic(s); fill(s);
        cut(s, 1, 0, 4, 16 + 16 + 5);                             // 2: second data word of a write
        check_state(s); traffic(s); fill(s);
        cut(s, 0, 1, 8, 8 + 8 * 2 + 4);                           // 3: data word of a read
        check_state(s); traffic(s); fill(s);
        cut(s, 1, 1, 4, 16 + 16, 8, 20);                          // 4: gap between words
        check_state(s); traffic(s);
        phase.drop_objection(this);
    endtask : run_phase

    virtual function void check_phase(uvm_phase phase);
        super.check_phase(phase);
        if (n_cut != 4)   `uvm_error(get_name(), $sformatf("%0d frames reported cut by the master, expected 4", n_cut))
        if (n_state != 4) `uvm_error(get_name(), $sformatf("reset state checked %0d times, expected 4", n_state))
        if (env_o.agt.mon.n_resets != 4 || env_o.agt.mon.n_rst_cut != 4)
            `uvm_error(get_name(), $sformatf("monitor saw %0d resets, %0d inside a frame; expected 4 and 4", env_o.agt.mon.n_resets, env_o.agt.mon.n_rst_cut))
        if (env_o.scb_o.n_resets != 4) `uvm_error(get_name(), $sformatf("scoreboard reset its model %0d times, expected 4", env_o.scb_o.n_resets))
        foreach (env_o.agt_s[i])
            if (env_o.agt_s[i] != null && env_o.agt_s[i].slv_drv.n_resets != 4)
                `uvm_error(get_name(), $sformatf("slave agent %0d saw %0d resets, expected 4", i, env_o.agt_s[i].slv_drv.n_resets))
    endfunction
endclass : reset_test
