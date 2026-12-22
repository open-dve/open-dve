# I2C agent - requirements

Spec references are to NXP UM10204 Rev. 7.0 (see `spec.md`). "submit" is
`vrf/work/rlist/submit.list`; every test named there runs on both simulators.
Runs: `<test>` against the RTL target (`+i2c_slave=dut`), `_mem` / `_seq`
against the slave agent in MEM / SEQ mode, `_multi` with both on one bus
at different addresses. "Rejected by" names the checker that fails a
wrong implementation.

| ID | Requirement | Spec | Verified by |
| --- | --- | --- | --- |
| REQ-I2C-001 | The master generates START, repeated START and STOP (SDA edge while SCL HIGH) and the monitor and both targets recognise them. | 3.1.4 | every test; monitor reconstructs each transfer, scoreboard checks it (any misdetected condition shows as a wrong ACK/data) |
| REQ-I2C-002 | Bytes are 8 bits MSB first followed by an acknowledge clock; data is checked byte by byte. | 3.1.5 | every test; scoreboard compares every written/read byte; coverpoints `cp_nwr`, `cp_nrd` |
| REQ-I2C-003 | A target acknowledges its own 7-bit address and nobody acknowledges an absent address; the master ends a NACKed transfer with STOP (or, in a multi-segment transfer, Sr); a controller that clocks on after a NACK is flagged. | 3.1.6 (1), 3.1.10 | `i2c_nack_test` (dut, mem): expected acknowledge of every address byte (`item.aack`) checked by the test and by the scoreboard; `cp_addr_ack`. `i2c_nackclk_test` (dut, mem, seq): the master's `nack_clocks` knob clocks SCL 1..3 times after 5 NACKs (absent address W and R, 10-bit A2, pointer, an `I2C_RAW` segment before its Sr), two NACKs followed directly by STOP as controls. Rejected by: the monitor's "SCL clocked on after a NACK" check (I2C_BUS_ERR) - flagged = injected = 5 (`n_bus_err`), the master's own count `n_nack_clk`. Mutation-checked: with the check disabled the test fails (0 of 5 flagged). |
| REQ-I2C-004 | Write transfer: controller-transmitter to target-receiver, any length (0..20 data bytes after the pointer). | 3.1.10 Fig. 11 | `i2c_basic_test`, `i2c_rand_test` (dut, mem, seq); `cp_kind.wr`, `cp_nwr` |
| REQ-I2C-005 | Read transfer: the controller acknowledges every byte but the last, which it NACKs before STOP or Sr. The monitor flags an ACKed last byte. | 3.1.6 (5), 3.1.10 Fig. 12 | `i2c_basic_test`, `i2c_rand_test`, `i2c_sel10_test` (read segments followed by Sr); monitor check (I2C_BUS_ERR) of the last byte of every read segment in every run; `cp_kind.rd` |
| REQ-I2C-006 | Combined format: write, repeated START, read, without releasing the bus. | 3.1.10 Fig. 13 | `i2c_basic_test`, `i2c_rand_test`; `cp_kind.wr_rd`, `cp_seq` |
| REQ-I2C-007 | 10-bit addressing: header 11110 a9 a8 + low byte; A1 by every target matching a9..a8, A2 by the one matching the low byte; read via Sr + header R to the target addressed before (A3); a 10-bit header R after START (not Sr) is not acknowledged. | 3.1.11 Fig. 14, 15 | `i2c_addr10_test` (dut, seq), `i2c_rand_test`, `i2c_nack_test` (A1 NACK on a header mismatch; A1 ACK + A2 NACK on a low-byte mismatch; isolated read header after START NACKed - `I2C_RAW`). Rejected by: the scoreboard's per-segment replay, which predicts A1, A2, A3 separately from its own target models, and by the tests' own `aack` comparisons; `x_kind_addr10` |
| REQ-I2C-008 | A target NACKs a data byte it cannot accept (register pointer >= 16); the master stops. | 3.1.6 (3) | `i2c_nack_test`, `i2c_rand_test` (p_bad_ptr); scoreboard per-byte ACK check; `cp_wr_nack.nack` |
| REQ-I2C-009 | General call: the target acknowledges address 0 (write); second byte 06h resets its registers and pointer (software reset); other second bytes are NACKed; the START byte (address 0, read) is acknowledged by nobody. | 3.1.12 Table 4, 3.1.13, 3.1.14 | `i2c_gencall_test` (dut, seq); scoreboard models the reset; `cp_special.gen_call` |
| REQ-I2C-010 | Target register model (TB/DUT design, not spec): first written byte = pointer, auto-increment with wrap 15 -> 0, current-address read keeps the pointer across transfers. | - (DUT definition, `vrf/dut/dut.sv`) | `i2c_basic_test`, `i2c_rand_test`, `i2c_addr10_test`; scoreboard pointer model; `cp_nwr.wrap`, `cp_nrd.wrap` |
| REQ-I2C-011 | Clock stretching: a target may hold SCL low after an acknowledge; the controller waits until SCL is really HIGH before timing tHIGH; the monitor reports stretched transfers. | 3.1.5, 3.1.9 | `i2c_stretch_test` (dut, mem, seq): requires the monitor to see stretching with CTRL != 0 and none with CTRL = 0; scoreboard keeps checking data; `cp_stretch` |
| REQ-I2C-012 | Data validity / SDA ownership: during a bit only its transmitter, during the acknowledge only the receiver may pull SDA. | 3.1.3, 3.1.6 | monitor check (I2C_BUS_ERR) active in every run; no violation is injected (passive verification only) |
| REQ-I2C-013 | A START or STOP inside a byte is flagged by the monitor as a bus error and the transfer reported as aborted. | 3.1.3, 3.1.5 | `i2c_abort_test` (dut, seq): 8 injected aborts (after 1..7 bits of a data byte, inside an address byte), exactly 8 flagged, 7 aborted transfers reported; `cp_special.aborted` |
| REQ-I2C-014 | After an aborted transfer the target drops the partial byte and answers the next transfer normally. | 3.1.4 (S/P reset the target's byte state) | `i2c_abort_test`: full read-back checked by the scoreboard after every abort |
| REQ-I2C-015 | Bus timing: the master meets tLOW, tHIGH, tHD;STA, tSU;STA, tSU;STO, tBUF (cfg, scaled Table 11); the monitor checks tLOW, tHIGH, tHD;STA, tSU;STO, tBUF minima. | Table 11 | monitor I2C_TIMING checks active in every run (0 errors); no violation injected |
| REQ-I2C-016 | Both agent roles work: the master against the RTL target and against the slave agent; the slave agent in MEM (model in the driver) and SEQ (responding sequence) mode. | - (framework) | submit runs with `+i2c_slave=dut|mem|seq` |
| REQ-I2C-017 | Multi-controller arbitration and clock synchronization. | 3.1.7, 3.1.8 | not verified (single controller; not modelled - the master only flags a transmitted 1 read back as 0, `I2C_ARB`) |
| REQ-I2C-018 | Hs-mode, Fast-mode Plus, Ultra Fast-mode, START byte procedure, bus clear, Device ID, general call 04h/hardware general call. | 3.1.15-3.1.17, 5 | not verified (not modelled) |
| REQ-I2C-019 | The 10-bit selection lasts until STOP or until an Sr is followed by a different target address: after Sr + another 7-bit address (even the same device's), the general call, a 10-bit header with other a9..a8, or a 10-bit write to another low byte, the read header is NACKed by the previously selected target; Sr + its own read header keeps it (repeatedly). | 3.1.11 (both bullets) | `i2c_sel10_test` (dut, seq, multi): 12 multi-segment cases. Rejected by: the test's expected `aack` per case and the scoreboard (selection state per target; with `multi` a second target at 2A6h whose registers hold the complement of the DUT's, so a target answering a header that is not its own corrupts the data read - AND of both). Mutation-checked: the previous RTL / slave driver (selection kept across other addresses) fail `i2c_sel10` / `i2c_sel10_seq` with 29 UVM_ERRORs each. |

| REQ-I2C-020 | A bus reset (rst_n) in the middle of a transfer - inside an address byte, at the address acknowledge, inside a written byte, at a data acknowledge, inside a read byte while the target drives SDA - releases both lines while reset is low, drops the transfer (master item `rst_drop`, sequence notified), is no protocol error and leaves no report; the target returns to its reset state (registers, pointer, CTRL stretch 0) and answers normally afterwards. | device definition (rst_n) | `i2c_reset_test` (dut, mem, seq): 5 resets, each after loading every register non-zero. Rejected by: the test's read-back of all 16 registers (00h) and of no stretching, the scoreboard (target models reset on rst_n, then every byte compared), the counts master dropped = monitor discarded = scoreboard resets (= slave agent resets) = 5 and `n_bus_err` = 0, the release check during reset. Mutation-checked: a DUT whose registers survive rst_n fails. |
| REQ-I2C-021 | X/Z on SCL or SDA (or an X on the RTL target's enables, or an X/Z output while enabled) is flagged by the monitor before the lines are turned into bits (I2C_XZ). | - (4-state hygiene) | `i2c_xz_test` (dut, mem; ModelSim): an X and a Z-enable on SDA through the spare driver pair, one sample each, while SCL is low; flagged = injected = 2. On Verilator (2-state) the injection is skipped and reported. Mutation-checked: with the check removed the test fails (0 of 2). |

## Traceability: requirement -> submit runs

| Requirement | Runs |
| --- | --- |
| REQ-I2C-001, 002 | all 27 |
| REQ-I2C-003 | i2c_nack, i2c_nack_mem, i2c_nackclk, i2c_nackclk_mem, i2c_nackclk_seq (+ passive monitor check in all 27) |
| REQ-I2C-004, 005, 006 | i2c_basic, i2c_basic_mem, i2c_rand, i2c_rand_mem, i2c_rand_seq (005 also i2c_sel10*) |
| REQ-I2C-007 | i2c_addr10, i2c_addr10_seq, i2c_rand*, i2c_nack*, i2c_sel10* |
| REQ-I2C-008 | i2c_nack, i2c_nack_mem, i2c_rand* |
| REQ-I2C-009 | i2c_gencall, i2c_gencall_seq |
| REQ-I2C-010 | i2c_basic*, i2c_rand*, i2c_addr10* |
| REQ-I2C-011 | i2c_stretch, i2c_stretch_mem, i2c_stretch_seq |
| REQ-I2C-012, 015 | all 27 (passive) |
| REQ-I2C-013, 014 | i2c_abort, i2c_abort_seq |
| REQ-I2C-016 | the `_mem`, `_seq` and `_multi` runs |
| REQ-I2C-017, 018 | not verified |
| REQ-I2C-019 | i2c_sel10, i2c_sel10_seq, i2c_sel10_multi |
| REQ-I2C-020 | i2c_reset, i2c_reset_mem, i2c_reset_seq |
| REQ-I2C-021 | i2c_xz, i2c_xz_mem (ModelSim; skipped on Verilator) |

19 requirements verified (2 of them passively, without fault injection; 1 on ModelSim only), 2 not verified.

## Known gaps

- A multi-target bus is exercised by `i2c_sel10_multi` only; the other tests
  run with one target.
