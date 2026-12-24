# i3c - verification requirements

Each requirement: statement, reference (section of `doc/spec.md`, which
names the public source it comes from - the I3C Basic PDF itself was not
read, see spec.md section 1), and how it is verified. "Monitor" checks run
in every test; "scb" = the scoreboard's target model (`vrf/tb/env/scb.sv`);
coverpoints are in `odve_i3c_cg` (`src/agent/odve_i3c_agent_pkg.sv`). Test
names are the `submit.list` entries.

| ID | Requirement | Ref | Verified by |
| --- | --- | --- | --- |
| REQ-I3C-001 | The controller generates START, repeated START and STOP as SDA edges while SCL is high; SDA otherwise changes only while SCL is low. | spec 3 | Monitor decodes every transfer from these conditions; a transfer ending inside a byte is a UVM_ERROR. All tests. |
| REQ-I3C-002 | SCL is driven push-pull by the controller only; SCL low and high last at least 2 clks inside a transfer. | spec 2, 3 | Interface: `scl = m_scl_o` (no other driver exists). Monitor timing check, all tests. |
| REQ-I3C-003 | In the address header after START and in every ACK bit, SDA is open-drain: nobody drives it high. | spec 2, 4.1 | Monitor `check_od` (`drive_hi` of the interface at each SCL rise): header + ACK of every START segment, IBI / Hot-Join headers, the ACK bit of every header after Sr (private after 7E/W, direct CCC per target, a controller header after a served IBI) and the whole ENTDAA round (7E/R ACK, ID, address, ACK). All tests. No `submit` test injects the fault; a mutation (controller drives push-pull high in the ACK of a direct CCC after Sr, ccc_test both) was rejected by `check_od` - the Sr ACK bits were unchecked before 2026-12. |
| REQ-I3C-004 | No two SDA drivers fight (push-pull high against a low). | spec 2 | Monitor contention check every clk (interface `contention`, per-driver enables), all tests (0 errors). It cannot see two drivers sending the same value; that case is left to REQ-005/026's per-driver ACK and address checks. Not negatively tested in `submit`; it fired in the REQ-026 mutation (two targets on one address returning different PIDs). |
| REQ-I3C-005 | Every target ACKs the broadcast header 7'h7E/W, with or without a dynamic address. | spec 4.2 | scb `chk_ack_by`: the monitor reports which target drivers pulled the ACK bit low (`item.ack_by`, from the interface's `t_sda_*`/`d_sda_*` enables, not the resolved SDA, which shows only that *some* target ACKed); for every CCC_BC and ENTDAA it must equal the set of online targets, and for a directed header (private, direct CCC) exactly the target the model puts at that address. Mutation (target agent silent on 7E/W, ccc_test both): 9 UVM_ERRORs, where the resolved-ACK check alone passed. The 7E/W ahead of a private transfer or a direct CCC (no item of its own) is checked the same way since 2026-12: the monitor puts its ACK on the following item (`bc_ack`, `bc_ack_by`; a NACKed 7E/W with nothing after it gives a PRIV_WR item at 7'h7E), scb `chk_bc_ack` requires every online target. Mutation (target agent stops ACKing 7E/W once it has a dynamic address, i.e. exactly the 7E/W headers in front of private transfers; priv_test): `+i3c_target=both` 56 UVM_ERRORs from `chk_bc_ack` (`ACKed by targets 10, every online one = 11` - the RTL target's ACK hid it on the resolved bus, so the transfer went on), `+i3c_target=mem` 100 (`7E/W ... ACK=0 with 1 target(s)`); before, the first passed with no error and the second gave only a warning plus data mismatches. Limit: a passive deployment that exposes only SDA gets the weaker guarantee, which the single-target runs (i3c_daa_dut, i3c_priv_mem, i3c_ccc_seq, ...) cover per target. i3c_ccc, i3c_daa*, all tests (RSTDAA first). |
| REQ-I3C-006 | Private write: first byte = register pointer, later bytes written with auto-increment; each byte followed by an odd-parity T-bit. | spec 4.1 | scb register model + every read compared; monitor parity check. i3c_priv*, i3c_daa*, cp_kind.priv_wr, cp_len. |
| REQ-I3C-007 | Private read: bytes from the pointer, auto-increment; T=1 while more data, T=0 on the last register (the target ends the read). | spec 4.1 | scb checks data and each T-bit against the model; priv_test full-file read (16 bytes, t_end) and last-two-registers read. i3c_priv*, cp_tend.target_end. |
| REQ-I3C-008 | The controller may end a read after a T=1 with a repeated START (abort); the target releases SDA on SCL rising after T=1. | spec 4.1 | priv_test one-byte read (`t_end` = 0 checked), random reads shorter than the data; scb; monitor (no contention, Sr+P decode). cp_tend.ctrl_abort. |
| REQ-I3C-009 | A private transfer may start with S <DA> directly (no 7E header, arbitrated header). | spec 4.1 | priv_test `use_7e = 0` write + read, scb. i3c_priv*. |
| REQ-I3C-010 | A header to an address no target owns is NACKed and the controller ends with P. | spec 5 | priv_test (0x5A), daa_test (old addresses after RSTDAA), ccc_test (direct CCCs to 0x5B), scb ACK checks. x_kind_ack nack bins. |
| REQ-I3C-011 | ENTDAA: every target without a dynamic address arbitrates with {PID, BCR, DCR} on open-drain SDA; the lowest wins the round, receives the address and ACKs it. | spec 4.3 | scb checks the winner's ID per round against the lowest online unassigned ID and that all targets end up assigned; monitor checks the round is open-drain. i3c_daa (2 targets), i3c_daa_dut, all tests via `assign_all`. cp_kind.entdaa. |
| REQ-I3C-012 | ENTDAA ends when no target ACKs `Sr 7E/R`; with every target assigned, no round is answered. | spec 4.3 | daa_test second ENTDAA (0 rounds), setdasa_test ENTDAA after SETDASA. |
| REQ-I3C-013 | The ENTDAA address carries odd parity; on a wrong one the winner NACKs and takes part in the next round. | spec 4.3, 5 | parity_test (round 0 bad parity: NACK, then N+1 rounds), scb `daa_ack == daa_par_ok`, monitor flags an ACK with bad parity. i3c_parity, i3c_parity_mem. |
| REQ-I3C-014 | RSTDAA makes every target forget its dynamic address. | spec 4.2 | daa_test: after RSTDAA + ENTDAA with a new pool the old addresses NACK; scb. cp_ccc.rstdaa. |
| REQ-I3C-015 | SETDASA (direct, to the static address) gives a target without a dynamic address one; a target that has one, or an unknown static address, NACKs. | spec 4.2 | setdasa_test (RTL 0x50 -> 0x40, agent 0x51 -> 0x41, 0x52 NACK, second SETDASA NACK), scb. cp_ccc.setdasa. |
| REQ-I3C-016 | ENEC/DISEC (broadcast and direct) set/clear the target's interrupt (bit 0) and Hot-Join (bit 3) enables. | spec 4.2 | ccc_test (both forms), ibi_test (DISEC stops IBIs, ENEC re-enables; scb errors on any IBI from a disabled target). cp_ccc enec/disec bins. |
| REQ-I3C-017 | SETMWL (broadcast, direct) stores a 16-bit value that GETMWL returns MSB first. | spec 4.2 | ccc_test, scb GETMWL compare. |
| REQ-I3C-018 | GETPID (6 bytes, MSB first), GETBCR, GETDCR return the target's identity; the target ends each with T=0. | spec 4.2 | daa_test, ccc_test, setdasa_test; scb compares payload and length/T. |
| REQ-I3C-019 | GETSTATUS returns bit 5 = protocol error (cleared by the read) and bit 0 = IBI pending. | spec 4.2 | parity_test (set, then clear), ccc_test (clear), ibi_test (pending after DISEC, clear after delivery); scb checks bit 5, the test bit 0. |
| REQ-I3C-020 | A write byte with a wrong T-bit is ignored by the target together with the rest of the transfer, and sets the protocol-error status. | spec 4.1, 5 | parity_test: bad T on byte 2 and on the pointer byte, read-back compared with the scb model (which drops the same bytes), GETSTATUS[5]. i3c_parity (RTL), i3c_parity_mem (agent). cp_perr.err. |
| REQ-I3C-021 | The monitor detects every write T-bit parity error. | spec 5 | parity_test: `mon.n_perr_seen` == number injected (write and ENTDAA). |
| REQ-I3C-022 | IBI: a target with an address, events enabled and BCR[1] requests a START on an idle bus, arbitrates {DA, R}; on the controller's ACK it sends its Mandatory Data Byte (T=0) when BCR[2], nothing otherwise. | spec 4.4 | ibi_test step 1: RTL target (MDB checked by scb), agent target (no payload). i3c_ibi, i3c_ibi_dut. cp_kind.ibi. |
| REQ-I3C-023 | Simultaneous IBIs: the lower dynamic address wins the arbitration, the other is served next. | spec 4.4 | ibi_test step 2 (order checked). i3c_ibi. |
| REQ-I3C-024 | A pending IBI also arbitrates in the header after any controller START (not after Sr); the controller serves it and retries its own transfer. | spec 4.4 | ibi_test step 3 (raised during back-to-back traffic, idle gaps < t_aval). i3c_ibi, i3c_ibi_dut. |
| REQ-I3C-025 | A NACKed IBI stays pending and is retried; the controller can disable it with DISEC sent after the Sr following its NACK; ENEC lets it through. | spec 4.4 | ibi_test step 4: NACK seen, DISEC accepted, no further requests for 2000 clks, GETSTATUS pending, ENEC, delivered, pending cleared. |
| REQ-I3C-026 | Hot-Join: a target without an address (ENHJ set) requests 7'h02/W; the controller ACKs or NACKs; after an ACK an ENTDAA assigns the target a dynamic address no other target holds, and the targets already assigned keep theirs. | spec 4.3, 4.4 | Controller: persistent allocation (`da_used` in `odve_i3c_mst_drv_base`, cleared by RSTDAA; an ENTDAA skips addresses in use or reserved). scb: `chk_unique` after every ENTDAA and ACKed SETDASA (no two online targets share an address, none reserved), `by_da()` errors when two online targets match, Hot-Join only from an unassigned target. hotjoin_test (NACK then ACK, the same pool for both ENTDAAs): exactly 1 round won by the joiner's ID, RTL target's address unchanged, joiner's different, GETPID at each address = that target's PID, different data written to both, then both read back. With the old allocation (every ENTDAA restarts at pool[0]) the run fails: duplicate 0x30 flagged by `chk_unique`, `by_da`, the test, `chk_ack_by`, the monitor's contention check and the read-back (168 UVM_ERRORs); before, it passed. i3c_hotjoin. cp_kind.hotjoin. |
| REQ-I3C-027 | The agent's target role behaves like the RTL target: autonomous (registers in the driver) and reactive (registers in a responding sequence). | spec 4.1 | i3c_priv_mem, i3c_priv_seq, i3c_ccc_seq, i3c_parity_mem, i3c_daa / i3c_ibi / i3c_setdasa / i3c_hotjoin (both targets on one bus): the same scoreboard model holds. |
| REQ-I3C-028 | The monitor publishes one item per private transfer, CCC (per target for direct CCCs), ENTDAA (all rounds), IBI and Hot-Join, and samples the coverage group. | spec 4 | scb consumes every item (its counters are in each log); `-cov` regression: cp_kind all 8 bins. |
| REQ-I3C-029 | Every random value comes from an `odve_rand` stream (same values on every simulator for the same SEED). | comp/common/rand/README | `script/rand/rand_check.py comp/agents/i3c` exit 0. |
| REQ-I3C-031 | A bus reset (rst_n low, controller and targets together) at any point of a transfer returns every target to its reset state - no dynamic address, events enabled, MWL 0x0010, no protocol error, registers 0, no pending IBI or Hot-Join request - and the controller to an empty address-allocation table; the controller's item in progress is returned with `rst_drop` set; the monitor discards the cut-off transfer without a protocol error; afterwards ENTDAA assigns addresses again (from the pool's first address) and traffic works. | spec 4.5 | reset_test: 5 resets, at the 7E/W header after START, the ACK of the private header after Sr, private write data, private read data (target push-pull), the ENTDAA ID phase; after each: `rst_drop` on the item, monitor `n_rst_drop` and driver `n_rst_drop` = resets, `da_used`/`da_bcr` empty, a read at each old address NACKed (scb, whose models are reset on rst_n), no IBI / Hot-Join for 300 clks before and after the new ENTDAA although one of each was pending, ENTDAA round r gets pool[r], all 16 registers read 0 with T=0 on the last, GETMWL 0x0010, GETSTATUS 0x0000, the target agent's state fields, then 12 random transfers checked by the scb. i3c_reset (RTL), i3c_reset_mem, i3c_reset_seq, i3c_reset_both. Mutations, each rejected: allocation table kept (`allocation table not cleared`, `ENTDAA round 0 offered 0x31 ... pool[0] = 0x30 expected`; 10 UVM_ERRORs), target agent keeps a Hot-Join request (`hj_pending=1`, `1 Hot-Join(s) after the reset`; 10), RTL target keeps its dynamic address through reset (`old dynamic address 0x30 still ACKed`, the scb's ACK and `ack_by` checks on that read, `ENTDAA assigned 0 address(es), 1 target(s)`; 6). |
| REQ-I3C-032 | The monitor flags an unknown (X/Z) SCL, SDA or SDA output enable while rst_n is high, before turning the sample into a bit (id `I3C_XZ`), and goes on with the last known value. | spec 5 | xz_test (ModelSim): top.sv forces one clk of X on SDA and one of Z on SCL inside SCL low phases; a report catcher counts the `I3C_XZ` errors: expected 2 = detected 2 = monitor `n_xz`, scb clean. On Verilator (2-state) the injection is compiled out and the test reports the skip (expected 0). Mutation (bus check removed): xz_test fails `expected 2, detected 0`. i3c_xz. |
| REQ-I3C-030 | HDR modes, multi-lane, controller handoff and the other features listed in spec 6 as not modelled. | spec 6 | not verified (out of scope of the model). |

## Traceability: requirement -> tests

| Requirement | i3c_daa | i3c_daa_dut | i3c_priv | i3c_priv_mem | i3c_priv_seq | i3c_priv_both | i3c_ccc | i3c_ccc_seq | i3c_parity | i3c_parity_mem | i3c_ibi | i3c_ibi_dut | i3c_setdasa | i3c_hotjoin | i3c_reset | i3c_reset_mem | i3c_reset_seq | i3c_reset_both | i3c_xz |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| 001-005 | x | x | x | x | x | x | x | x | x | x | x | x | x | x | x | x | x | x | x |
| 006 | x | x | x | x | x | x |  |  | x | x | x | x | x | x | x | x | x | x | x |
| 007 |  |  | x | x | x | x |  |  |  |  |  |  |  |  | x | x | x | x |  |
| 008 | x | x | x | x | x | x |  |  | x | x | x | x | x | x | x | x | x | x | x |
| 009 |  |  | x | x | x | x |  |  |  |  |  |  |  |  |  |  |  |  |  |
| 010 | x | x | x | x | x | x | x | x |  |  |  |  |  |  | x | x | x | x |  |
| 011 | x | x | x | x | x | x | x | x | x | x | x | x |  | x | x | x | x | x | x |
| 012 | x | x |  |  |  |  |  |  |  |  |  |  | x |  |  |  |  |  |  |
| 013 |  |  |  |  |  |  |  |  | x | x |  |  |  |  |  |  |  |  |  |
| 014 | x | x |  |  |  |  | x | x | x | x |  |  | x |  | x | x | x | x | x |
| 015 |  |  |  |  |  |  |  |  |  |  |  |  | x |  |  |  |  |  |  |
| 016 |  |  |  |  |  |  | x | x |  |  | x | x |  |  |  |  |  |  |  |
| 017 |  |  |  |  |  |  | x | x |  |  |  |  |  |  |  |  |  |  |  |
| 018 | x | x |  |  |  |  | x | x |  |  |  |  | x |  |  |  |  |  |  |
| 019 |  |  |  |  |  |  | x | x | x | x | x | x |  |  | x | x | x | x |  |
| 020 |  |  |  |  |  |  |  |  | x | x |  |  |  |  |  |  |  |  |  |
| 021 |  |  |  |  |  |  |  |  | x | x |  |  |  |  |  |  |  |  |  |
| 022 |  |  |  |  |  |  |  |  |  |  | x | x |  |  |  |  |  |  |  |
| 023 |  |  |  |  |  |  |  |  |  |  | x |  |  |  |  |  |  |  |  |
| 024 |  |  |  |  |  |  |  |  |  |  | x | x |  |  |  |  |  |  |  |
| 025 |  |  |  |  |  |  |  |  |  |  | x | x |  |  |  |  |  |  |  |
| 026 |  |  |  |  |  |  |  |  |  |  |  |  |  | x |  |  |  |  |  |
| 027 | x |  |  | x | x | x | x | x |  | x | x |  | x | x |  | x | x | x |  |
| 028 | x | x | x | x | x | x | x | x | x | x | x | x | x | x | x | x | x | x | x |
| 031 |  |  |  |  |  |  |  |  |  |  |  |  |  |  | x | x | x | x |  |
| 032 |  |  |  |  |  |  |  |  |  |  |  |  |  |  |  |  |  |  | x |
| 029 | (rand_check.py, not a simulation) |
| 030 | not verified |

32 requirements: 30 verified by tests in `submit` (032 only on
ModelSim, see its row; 003 and 004 only
positively in `submit`: the checks run everywhere but no listed test injects
the fault; both were seen to fire in the 2026-12 mutation runs named in the
table), 029
by `rand_check.py`, 030 not verified (out of scope).
