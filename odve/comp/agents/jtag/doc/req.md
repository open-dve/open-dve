# JTAG agent - requirements

Requirements of the odve `jtag` agent and its testbench, traced to the
protocol summary (`doc/spec.md`, which cites the public sources R1-R6 - the
IEEE 1149.1 text itself was not available) and to what verifies them in the
`submit` regression (`vrf/work/rlist/submit.list`). "Every run" means every
entry of `submit`, on all target variants (`+jtag_slave=dut|chain|mem|seq`).

Verification mechanisms:

- **SCB** - `vrf/tb/env/scb.sv`: a model of the TAP chain (one
  `odve_jtag_tap_model` per TAP) that recomputes every bit shifted out of
  every IR/DR scan the monitor reports and applies every update; any
  difference is a `SCB_TDO` UVM_ERROR. Fails a run with no scan at all.
- **TAP** - also in `scb.sv`: a second TAP controller built from its own
  16 x 2 table `ieee_next` (transcribed from the IEEE 1149.1 state diagram,
  not from the agent's `odve_jtag_next`), advanced by TMS at every rising
  TCK; at every falling TCK the RTL TAP (`dbg_state`), the monitor, the
  master driver and the slave agent must be in the state it says, else
  `SCB_TAP`. Every (state, TMS) arc taken is recorded (`arcs_seen()`).
- **INSTR** - also in `scb.sv`: after every reported operation, the
  instruction the monitor decoded for each TAP (`item.tap_instr[k]`, from
  the chain description `cfg.tap_ir_len`) must equal that TAP's model
  instruction, else `SCB_INSTR`.
- **PINS** - also in `scb.sv`: the RTL TAPs' boundary-controlled output pins
  (`pins_o`, seen through `vrf/tb/jtag_pins_if.sv`) at every TCK: the model's
  boundary update latch while the TAP's instruction is EXTEST, the core's
  value (`core_i`, changing every clk) otherwise, else `SCB_PINS`.
- **MON** - protocol checks in `odve_jtag_mon` (UVM_ERROR ids `JTAG_X`,
  `JTAG_OE`, `JTAG_IRCAP`, `JTAG_LEN`, `JTAG_EDGE`), active in every run.
- **TEST** - explicit `expect_ok(...)` checks in the test (`TEST` errors).
- **COV** - coverpoints of `odve_jtag_cg` / `odve_jtag_fsm_cg` /
  `odve_jtag_instr_cg` (FCOV=1).

## Requirements

**REQ-JTAG-001** The TAP controller has the 16 states and moves between
them on the TMS level at each rising TCK, per the transition table.
Spec: spec.md "TAP controller" (R2, R3, R4). Verified: `tap_arc_test`
(`jtag_arc`, `_mem`, `_seq`, `_chain`) drives one deterministic raw-TMS walk,
planned from the scoreboard's IEEE table, that takes all 32 (state, TMS)
arcs; TAP compares RTL, monitor, master driver and slave agent with the
IEEE table at every TCK (a wrong arc in the RTL or in `odve_jtag_next` is
an `SCB_TAP` error - checked by flipping Pause-IR/TMS=0 in
`odve_jtag_next`: `SCB_TAP` at TCK 27) and the test fails unless all 32
arcs were taken on the bus. The same per-TCK check runs in every other run.
`goto_test` (`jtag_goto`, `jtag_goto_mem`) walks to all 16 states and 40
random ones (TEST). COV `odve_jtag_fsm_cg.cp_state` (16 bins), `cp_arc`
(32 bins, one per arc, written from the IEEE diagram).

**REQ-JTAG-002** Five or more TCKs with TMS=1 bring the TAP to
Test-Logic-Reset from any state. Spec: "TAP controller" (R2, R3). Verified:
`reset_test` (`jtag_reset`, `jtag_reset_seq`) from each of the 16 states,
then reads IDCODE (TEST, SCB); in the middle of an IR scan and of a DR scan
with bits already shifted (`mid_scan_resets`, also `jtag_reset_mem`,
`jtag_reset_chain`): the TMS=1 path passes Update-IR/Update-DR, so the
partly shifted value is latched (USERDATA checked against the value
computed by the test) before Test-Logic-Reset selects IDCODE in every TAP
(TEST on the model's per-TAP instruction, INSTR, SCB, PINS). The master
driver also errors if its own copy is not in TLR after the sequence.
Checked by mutation: an RTL TAP whose Test-Logic-Reset keeps the
instruction fails `reset_test` (TEST, `SCB_TDO`). COV `cp_trst.tms`.

**REQ-JTAG-003** TRST_n low resets the TAP asynchronously to
Test-Logic-Reset, also in the middle of a scan; the interrupted scan updates
nothing. Spec: "Signals", "Error / abnormal conditions" (R2). Verified:
`reset_test` (TRST_n from random states, from Shift-DR with 0 bits and -
`mid_scan_resets` - from Shift-IR and Shift-DR with 1..30 bits shifted;
`jtag_reset`, `_seq`, `_mem`, `_chain`), `idcode_test` (all variants); the
monitor drops the cut scan without an error and reports a reset, the
scoreboard model goes to IDCODE / USERDATA 0 / boundary latch 0 in every
TAP (SCB, INSTR, PINS), the test reads IDCODE and USERDATA = 0 (TEST).
The host issues the reset itself, so no host operation is outstanding.
COV `cp_trst.trst`.

**REQ-JTAG-004** Power-on reset and Test-Logic-Reset select IDCODE.
Spec: "Instructions" (R5, R6). Verified: `idcode_test` reads the IDCODE
without an IR scan after power-on, after a TMS reset and after TRST_n
(TEST, SCB); `reset_test` after every reset.

**REQ-JTAG-005** IDCODE is a 32-bit read-only register with bit 0 = 1 and
the TAP's value (TAP k: `32'h1234_5679 + k * 32'h1000_0000`). Spec:
"Instructions" (R5). Verified: `idcode_test` on `dut`, `mem`, `seq`, `chain`
(both TAPs' IDs in a 64-bit scan) (TEST, SCB); `chain_test`.

**REQ-JTAG-006** BYPASS (all-ones opcode) selects a 1-bit register that
captures 0: a DR scan comes back delayed by one bit per TAP. Spec:
"Instructions" (R2, R5). Verified: `bypass_test` (`jtag_bypass`,
`jtag_bypass_chain`: 2-bit delay) with random lengths 1..64 (TEST, SCB);
`chain_test`. COV `cp_instr.bypass`.

**REQ-JTAG-007** Every opcode without an assigned register selects BYPASS.
Spec: "Instructions". Verified: `bypass_test` (0011, 0101, 1001, 1110),
`rand_test` (random unassigned opcodes) (TEST, SCB). COV `cp_instr.unassigned`.

**REQ-JTAG-008** EXTEST and SAMPLE/PRELOAD are present: both select the
8-bit boundary register, which captures the pins and latches the shifted
value at Update-DR. The boundary-controlled output pins carry that latch
only while the instruction is EXTEST (from the falling TCK of Update-IR /
Update-DR); under SAMPLE/PRELOAD, BYPASS, IDCODE, USERDATA and after a reset
they follow the core logic. Spec: "Instructions" (R2, R4). Verified:
`bsr_test` (`jtag_bsr`, `jtag_bsr_mem`, `jtag_bsr_chain`) checks the
captured pins (TEST), every bit (SCB) and the pins at each step - SAMPLE and
PRELOAD (core), EXTEST right after Update-IR (the PRELOADed value), after
every Update-DR (the value shifted in), BYPASS/IDCODE (core again), EXTEST
again (latch kept), TMS reset (latch kept), TRST_n (latch cleared) (TEST);
PINS compares the pins of every RTL TAP with the model at every TCK of every
run (8 k checks in `jtag_rand_chain`), and `bsr_test` fails unless PINS ran
under EXTEST. Checked by mutation: an RTL TAP that drives the latch under
SAMPLE/PRELOAD too fails at the first TCK after the IR scan (`SCB_PINS`)
and in the test. The slave agent has no pins: in `_mem`/`_seq` runs the
single RTL TAP follows the bus and its pins are checked against the model.
COV `cp_instr.extest`, `cp_instr.sample`.

**REQ-JTAG-009** USERDATA is a 32-bit read/write register: a DR scan
returns the current value and Update-DR stores the shifted value; scans
may follow each other with no Run-Test/Idle cycle in between. Spec:
"Instructions". Verified: `user_test` (`jtag_user`, `_mem`, `_seq`)
12 back-to-back writes incl. all-ones/all-zeros, each read checked (TEST,
SCB). COV `cp_instr.user`, `cp_idle.b2b`.

**REQ-JTAG-010** USERDATA keeps its value over a TMS reset and is cleared
by TRST_n and power-on reset. Spec: "Instructions" (model choice).
Verified: `reset_test`, `user_test` (TEST, SCB).

**REQ-JTAG-011** Capture-IR loads a pattern whose two LSBs are 01; the
monitor flags an IR scan in which any TAP's two capture bits (at the
offset its position and the chain description give) are not 1, 0. Spec:
"Scans and timing" (R3, common knowledge). Verified: MON `JTAG_IRCAP` on
every IR scan of every run; `chain_test` checks the 9-bit chain capture
(TEST); `err_test` with `+jtag_err=ircap` (`jtag_err_ircap`) injects
0000 in the slave agent and requires the monitor to report it.

**REQ-JTAG-012** IR and DR scans have any length from 0 to
`ODVE_JTAG_MAX_LEN-1` (255) bits: shorter than the register keeps part of
the capture, longer passes TDI through. Spec: "Scans and timing".
Verified: `len_test` (`jtag_len`, `jtag_len_seq`): IR 0..9 bits, DR 0, 1, 2,
31, 32, 33, 64, 100, 255 bits (SCB); `rand_test` 0..80 bits. COV `cp_len`.
A scan longer than 256 bits is flagged by MON `JTAG_LEN` (not exercised).

**REQ-JTAG-013** A scan can stop in Pause-IR/Pause-DR for any number of
TCKs and resume through Exit2 -> Shift, or end through Exit2 -> Update,
without changing the shifted data. Spec: "Scans and timing" (R2).
Verified: `pause_test` (`jtag_pause`, `jtag_pause_mem`) pauses DR scans
after bit 1, 5, 16, len-1, len (Exit2 -> Update) and an IR scan before and
at its end (TEST, SCB); `rand_test`. The master pauses a scan at most
once; scans with several pauses are not generated (the monitor would count
them). COV `cp_pause`, `x_kind_pause`,
`cp_arc.ex2dr_0_shdr/ex2ir_0_shir/ex2dr_1_upddr/ex2ir_1_updir`.

**REQ-JTAG-014** The host can run any number of TCKs in Run-Test/Idle
between operations; the monitor counts them. Spec: "TAP controller".
Verified: idle cycles in `idcode_test`, `user_test`, `bsr_test`,
`rand_test` (IDLE operations); COV `cp_idle`.

**REQ-JTAG-015** TMS and TDI change at the falling TCK and are sampled at
the rising TCK; TDO and its enable change at the falling TCK and TDO is
sampled by host and monitor at the rising TCK. Spec: "Signals", "Scans and
timing" (R2, R3, R4). Verified: TDO/enable edges by MON `JTAG_EDGE` in
every run (each change of either line must fall on a falling TCK edge, or
on a TRST_n assertion); `err_test` with `+jtag_err=edge` (`jtag_err_edge`)
makes the slave agent change them just after the rising edge and requires
`JTAG_EDGE` - the scoreboard stays clean in that run, which shows that
correct scan data alone does not prove the edge: a TDO that changes at
another moment before the sampling edge yields the same bits. The
sampling side (TMS/TDI/TDO at the rising TCK) is by construction of master
driver, slave driver, RTL and monitor; a target that sampled at the wrong
edge would be caught by SCB only when its data differ. TMS/TDI change
timing of the host is not checked by the monitor (by construction).

**REQ-JTAG-016** TDO is enabled exactly in Shift-IR and Shift-DR (3-state
otherwise, read as 1 on the bus). Spec: "Signals" (R4). Verified: MON
`JTAG_OE` in every run; `err_test` with `+jtag_err=oe` (`jtag_err_oe`)
injects an always-on enable and requires the monitor to report it.

**REQ-JTAG-017** In a daisy chain the IR scan is the concatenation of all
IRs and the DR scan the concatenation of the selected registers, the TAP
nearest TDO first out. The TAPs may have different IR lengths (the chain
here: tap[0] 4 bits, tap[1] 5 bits; BYPASS = all ones in each TAP's own
length). Spec: "Daisy chain". Verified: `chain_test` (9-bit IR scans,
IDCODE+IDCODE 64 bits, BYPASS+BYPASS, USERDATA+BYPASS both ways, values
kept per TAP, the 4-bit BYPASS code 1111 being unassigned 01111 in the
5-bit TAP) (TEST, SCB, INSTR); `idcode_test`, `bypass_test`, `user_test`,
`bsr_test`, `reset_test`, `rand_test`, `tap_arc_test` on `+jtag_slave=chain`.

**REQ-JTAG-023** Given the chain description (IR length of each TAP, from
the TB configuration), the monitor reports after every Update-IR the
instruction of each TAP of the chain (`item.tap_instr`), coverage counts the
instructions per TAP, and the scoreboard checks each TAP's instruction
against its own model. Spec: "Daisy chain". Verified: INSTR after every
operation of every run (`jtag_*_chain`: two TAPs, 4 and 5 bits);
`chain_test` also checks the model's instructions (TEST). Checked by
mutation: a chain description with a wrong IR length for tap[1] (4 instead
of 5) fails `chain_test` at the first IR scan (`SCB_INSTR` and the per-TAP
`JTAG_IRCAP`). COV `odve_jtag_instr_cg.x_tap_instr` (TAP x instruction);
`odve_jtag_cg.cp_instr` is tap[0]'s instruction, decoded with its real IR
length.

**REQ-JTAG-018** The master agent (JTAG host) offers reset (TMS or TRST_n),
goto-state, IR scan, DR scan (with optional pause), idle-cycle and raw-TMS
(`JTAG_TMS`, one TMS/TDI bit per TCK) operations, returning the bits shifted out. Spec: "TAP controller",
"Scans and timing". Verified: used by every test; results checked by TEST
and SCB.

**REQ-JTAG-019** The slave agent is a behavioural TAP with IDCODE, BYPASS,
USERDATA and boundary registers, autonomous (`SLV_MEM`) or with its data
registers in a responding sequence (`SLV_SEQ`), and behaves like the RTL
TAP. Verified: `*_mem` and `*_seq` entries of `submit` run the same tests
against the same scoreboard model as the RTL (SCB, TEST, MON).

**REQ-JTAG-020** The monitor reconstructs every reset and every scan from
the pins alone - TAP state from TMS, captured value (bits out), updated
value (bits in), pauses, idle cycles - and publishes it. Verified: every
run (SCB checks every published scan; fails a run without scans); `goto_test`
compares the monitor's state.

**REQ-JTAG-021** The monitor flags unknown TCK, TRST_n or TMS at a rising
TCK and unknown TDI/TDO while shifting (`JTAG_X`), before converting them
to 2-state. Verified: active in every run (no false reports); `x_test`
(`jtag_x`, `jtag_x_chain`) makes the host drive TDI as X for one bit of
three BYPASS DR scans (`cfg.err_x_tdi_at`) and requires exactly 6 `JTAG_X`
(the TDI bit, and the TDO bit the RTL bypass register passes on n_taps TCKs
later) - expected and detected counts compared. ModelSim only: Verilator
is 2-state, the test reports the skip and passes with 0 expected.

**REQ-JTAG-022** All random values come from `odve_rand` streams (same
values for the same `+SEED` on both simulators); no `rand`, `randomize()`,
`$urandom`, `$random`. Verified: `script/rand/rand_check.py
odve/comp/agents/jtag` exits 0 (static check, not a simulation).

## Traceability

| Requirement | Tests (submit entries) | Mechanism |
|-------------|------------------------|-----------|
| REQ-JTAG-001 | jtag_arc, _mem, _seq, _chain (all 32 arcs); jtag_goto, jtag_goto_mem; all (per-TCK) | TAP, TEST, SCB, COV |
| REQ-JTAG-002 | jtag_reset, _seq, _mem, _chain, jtag_idcode* | TEST, SCB, INSTR, PINS, COV |
| REQ-JTAG-003 | jtag_reset, _seq, _mem, _chain, jtag_idcode* , jtag_rand* | TEST, SCB, INSTR, PINS, COV |
| REQ-JTAG-004 | jtag_idcode, _mem, _seq, _chain; jtag_reset* | TEST, SCB |
| REQ-JTAG-005 | jtag_idcode, _mem, _seq, _chain; jtag_chain | TEST, SCB |
| REQ-JTAG-006 | jtag_bypass, jtag_bypass_chain, jtag_chain | TEST, SCB, COV |
| REQ-JTAG-007 | jtag_bypass, jtag_bypass_chain, jtag_rand* | TEST, SCB, COV |
| REQ-JTAG-008 | jtag_bsr, jtag_bsr_mem, jtag_bsr_chain; all (PINS) | TEST, SCB, PINS, COV |
| REQ-JTAG-009 | jtag_user, _mem, _seq | TEST, SCB, COV |
| REQ-JTAG-010 | jtag_reset, jtag_reset_seq, jtag_user* | TEST, SCB |
| REQ-JTAG-011 | all (MON); jtag_chain; jtag_err_ircap | MON, TEST |
| REQ-JTAG-012 | jtag_len, jtag_len_seq, jtag_rand* | SCB, COV |
| REQ-JTAG-013 | jtag_pause, jtag_pause_mem, jtag_rand* | TEST, SCB, COV |
| REQ-JTAG-014 | jtag_idcode*, jtag_user*, jtag_bsr*, jtag_rand* | SCB, COV |
| REQ-JTAG-015 | all (MON); jtag_err_edge | MON (`JTAG_EDGE`) |
| REQ-JTAG-016 | all (MON); jtag_err_oe | MON |
| REQ-JTAG-017 | jtag_chain, jtag_*_chain | TEST, SCB, INSTR |
| REQ-JTAG-018 | all; raw TMS operation: jtag_arc* | TEST, SCB, TAP |
| REQ-JTAG-019 | all *_mem, *_seq | TEST, SCB, MON |
| REQ-JTAG-020 | all | SCB |
| REQ-JTAG-021 | all; jtag_x, jtag_x_chain (ModelSim; skip on Verilator) | MON |
| REQ-JTAG-022 | - (rand_check.py) | static |
| REQ-JTAG-023 | all (INSTR); jtag_chain and every jtag_*_chain | INSTR, MON, TEST, COV |

23 requirements: 22 verified in `submit` (REQ-JTAG-021's failing path on
ModelSim only, Verilator being 2-state); REQ-JTAG-022 by the static
checker.
