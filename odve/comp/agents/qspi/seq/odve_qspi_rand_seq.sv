// n random flash operations in the current bus mode: reads with every read
// instruction the mode offers (quad ones only when `qe` says QE is set),
// page programs, now and then a sector erase or a status / ID read.
// Programs and erases wait for BUSY to clear.
class odve_qspi_rand_seq extends odve_qspi_base_seq;
    `uvm_object_utils(odve_qspi_rand_seq)

    int unsigned n         = 20;
    int unsigned max_bytes = 24;
    bit          qe        = 0;     // the flash has QE set: quad instructions allowed
    int unsigned erase_pct = 5;

    function new(string name = "odve_qspi_rand_seq");
        super.new(name);
    endfunction

    virtual task body();
        bit [7:0] spi_rd[$] = '{QSPI_READ, QSPI_FREAD, QSPI_DOR, QSPI_DIOR};
        bit [7:0] qpi_rd[$] = '{QSPI_FREAD, QSPI_QIOR};
        int unsigned w[];
        init_rng();
        w = new[5];
        w[0] = 50; w[1] = 30; w[2] = erase_pct; w[3] = 10; w[4] = 5;
        if (qe) begin spi_rd.push_back(QSPI_QOR); spi_rd.push_back(QSPI_QIOR); end
        repeat (n) begin
            odve_qspi_item it = odve_qspi_item::type_id::create("it");
            bit [7:0] d[$];
            bit       qpi = p_sequencer.cfg.bus.qpi;
            bit [7:0]    cmd;
            int unsigned nb;
            it.rng       = rng.spawn("it");
            it.mem_bytes = 8192;
            it.max_bytes = max_bytes;
            `odve_rand(it)
            // one draw per statement (comp/common/rand/README rule 4)
            case (rng.weighted(w))
                0: begin
                    if (qpi) cmd = qpi_rd[rng.index(qpi_rd.size())];
                    else     cmd = spi_rd[rng.index(spi_rd.size())];
                    read(cmd, it.addr, it.nrd, d);
                end
                1: begin
                    cmd = QSPI_PP;
                    if (!qpi && qe && !rng.chance(50)) cmd = QSPI_QPP;
                    page_program(cmd, it.addr, it.wdata);
                end
                2: erase(it.addr);
                3: begin
                    cmd = rng.chance(50) ? QSPI_RDSR1 : QSPI_RDSR2;
                    nb  = rng.urand(1, 3);
                    rd_reg(cmd, nb, d);
                end
                default: begin
                    nb = rng.urand(3, 6);
                    rd_reg(QSPI_RDID, nb, d);
                end
            endcase
        end
    endtask
endclass
