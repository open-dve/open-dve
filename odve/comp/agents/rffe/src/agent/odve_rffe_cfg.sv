class odve_rffe_cfg extends uvm_object;
    `uvm_object_utils(odve_rffe_cfg)

    odve_rffe_role_e     role     = ODVE_RFFE_MASTER;
    odve_rffe_slv_mode_e slv_mode = ODVE_RFFE_SLV_MEM;   // slave role only
    bit                  has_mon  = 1;                    // one monitor per bus, or every sequence is seen twice
    virtual odve_rffe_if vif;

    // master
    int unsigned sclk_half       = 2;   // TB clocks per SCLK half period (>= 2: the RTL slaves answer one clock after an edge)
    int unsigned idle_halfs      = 4;   // SCLK half periods of idle (SCLK and SDATA low) between sequences
    bit          half_speed_read = 0;   // read data frames at half the SCLK rate (sampled at the falling edge)

    // slave
    bit [3:0]    usid  = 4'h5;          // Unique Slave ID it answers to (and the broadcast ID 0 for writes)
    int unsigned nregs = 64;            // MEM mode: implemented registers 0..nregs-1, others read as NRF

    // monitor
    bit          chk_parity = 1;        // parity errors in master frames are UVM_ERRORs (clear for injection tests)
    bit          chk_park   = 1;        // bus park / ownership violations are UVM_ERRORs; cleared: only counted (mon.n_park)
    bit          chk_x      = 1;        // an X/Z on SCLK, SDATA or an enable out of reset is a UVM_ERROR (RFFE_X); cleared: only counted (mon.n_x)
    bit          chk_rate   = 1;        // an irregular read data clock is a UVM_ERROR; cleared: only counted (mon.n_rate_err)
    int unsigned drv_lat    = 1;        // TB clocks a driver may take to turn its SDATA enable on after a rising edge
                                        // and off after a bus park's falling edge (the RTL slaves' oversampling latency)
    int unsigned rate_tol_pct = 10;     // a read data bit period matches the command period P (full speed) or 2*P
                                        // (half speed) when it is within this many % of it

    function new(string name = "odve_rffe_cfg");
        super.new(name);
    endfunction
endclass
