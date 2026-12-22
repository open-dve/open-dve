// Connectivity / configuration of the testbench.
//   +qspi_slave=dut   the RTL flash in vrf/dut (default)
//   +qspi_slave=mem   the slave agent, flash model inside its driver
//   +qspi_slave=seq   the slave agent, flash model in a responding sequence
//   +qspi_mode=0|3    SPI mode of the bus (sclk idle level), default 0
//   +qspi_wel_fault=none|early|stuck|spurious
//                     make the slave agent's flash model get WEL wrong
//                     (odve_qspi_wel_fault_e; wel_test) - needs mem or seq
// top.sv reads +qspi_slave too, to keep the RTL flash deselected.
class cc extends uvm_component;
    `uvm_component_utils(cc)

    string slave = "dut";
    int    mode  = 0;
    string wel_fault_s = "none";
    odve_qspi_wel_fault_e wel_fault = ODVE_QSPI_WEL_NONE;

    function new(string name = "cc", uvm_component parent = null);
        super.new(name, parent);
        if (!$value$plusargs("qspi_slave=%s", slave)) slave = "dut";
        if (!(slave inside {"dut", "mem", "seq"}))
            `uvm_fatal(get_name(), $sformatf("+qspi_slave=%s: expected dut, mem or seq", slave))
        if (!$value$plusargs("qspi_mode=%d", mode)) mode = 0;
        if (!(mode inside {0, 3}))
            `uvm_fatal(get_name(), $sformatf("+qspi_mode=%0d: expected 0 or 3", mode))
        void'($value$plusargs("qspi_wel_fault=%s", wel_fault_s));
        case (wel_fault_s)
            "none":     wel_fault = ODVE_QSPI_WEL_NONE;
            "early":    wel_fault = ODVE_QSPI_WEL_EARLY;
            "stuck":    wel_fault = ODVE_QSPI_WEL_STUCK;
            "spurious": wel_fault = ODVE_QSPI_WEL_SPURIOUS;
            default:    `uvm_fatal(get_name(), $sformatf("+qspi_wel_fault=%s: expected none, early, stuck or spurious", wel_fault_s))
        endcase
        if (wel_fault != ODVE_QSPI_WEL_NONE && !slave_is_agent())
            `uvm_fatal(get_name(), "+qspi_wel_fault needs the slave agent (+qspi_slave=mem|seq): the fault is in its flash model")
    endfunction

    function bit slave_is_agent();
        return slave inside {"mem", "seq"};
    endfunction
endclass : cc
