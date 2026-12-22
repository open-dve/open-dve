// SCL clocked on after a NACK (UM10204 3.1.6: after a NACK the controller
// must send a STOP or a repeated START): the master's nack_clocks knob gives
// 1..3 extra SCL clocks, SDA released, after an absent 7-bit address (write
// and read), an absent 10-bit low byte (A2), a NACKed register pointer and
// a NACKed first segment of an I2C_RAW transfer (before its Sr). The
// monitor must flag every one exactly once (I2C_BUS_ERR, demoted to info
// here and counted: injected = detected), never a NACK followed directly by
// STOP (two control cases), and the target must answer normally after
// each (read-back checked by the scoreboard). REQ-I2C-003.
class i2c_nackclk_test extends base_test;
    `uvm_component_utils(i2c_nackclk_test)

    int unsigned n_inj = 0;

    function new(string name = "i2c_nackclk_test", uvm_component parent = null);
        super.new(name, parent);
    endfunction : new

    virtual function void end_of_elaboration_phase(uvm_phase phase);
        super.end_of_elaboration_phase(phase);
        env_o.agt.mon.set_report_severity_id_override(UVM_ERROR, "I2C_BUS_ERR", UVM_INFO);
    endfunction

    task inj(odve_i2c_item it, int unsigned nclk);
        it.nack_clocks = nclk;
        xfer(it);
        if (nclk != 0) n_inj++;
        rd_regs(0, 4);
    endtask

    virtual task run_phase(uvm_phase phase);
        odve_i2c_item it;
        bit [7:0] d[$];
        super.run_phase(phase);
        phase.raise_objection(this);
        rand_bytes(d, 4);
        wr_regs(0, d);
        it = mk(I2C_WRITE, 10'h033);            it.wdata = '{8'h00, 8'h11};   inj(it, 1);   // absent address, write
        it = mk(I2C_READ, 10'h033);             it.nrd = 2;                   inj(it, 3);   // absent address, read
        it = mk(I2C_WRITE, 10'h033);            it.wdata = '{8'h00};          inj(it, 0);   // control: NACK, then STOP
        it = mk(I2C_WRITE, 10'h2A6, 1);         it.wdata = '{8'h00};          inj(it, 1);   // 10-bit: A1 ACK, A2 NACK
        it = mk(I2C_WRITE, 10'(TGT_ADDR7));     it.wdata = '{8'h10, 8'h55};   inj(it, 2);   // pointer 16: data NACK
        it = mk(I2C_WRITE, 10'(TGT_ADDR7));     it.wdata = '{8'h20};          inj(it, 0);   // control: data NACK, then STOP
        it = mk(I2C_RAW, 10'h000);                                                          // NACKed segment, then Sr
        it.segs = '{seg('{a7(7'h33, 0)}, '{8'h00}), seg('{a7(TGT_ADDR7, 0)}, '{8'h02, 8'h3C})};
        inj(it, 1);
        rd_regs(0, 4);
        phase.drop_objection(this);
    endtask : run_phase

    virtual function void check_phase(uvm_phase phase);
        super.check_phase(phase);
        if (env_o.agt.drv.n_nack_clk != n_inj)
            `uvm_error(get_name(), $sformatf("%0d injections planned, the master made %0d", n_inj, env_o.agt.drv.n_nack_clk))
        if (env_o.agt.mon.n_bus_err != n_inj)
            `uvm_error(get_name(), $sformatf("%0d transfers clocked on after a NACK, monitor flagged %0d", n_inj, env_o.agt.mon.n_bus_err))
    endfunction
endclass : i2c_nackclk_test
