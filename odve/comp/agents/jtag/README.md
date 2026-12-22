# odve JTAG agent (IEEE 1149.1 TAP)

A UVM agent for the JTAG test access port: TCK, TMS, TDI, TDO and the
optional TRST_n. One agent class plays either side:

- **master** = JTAG host. Owns TCK (derived from the TB clock), keeps its own
  copy of the TAP state and offers the operations reset (5x TMS=1 or a
  TRST_n pulse), goto-state (shortest TMS path to any of the 16 states), IR
  scan, DR scan (any length 0..255, optional pause in Pause-xR with Exit2
  resume) and idle cycles in Run-Test/Idle; scans return the bits shifted
  out.
- **slave** = behavioural TAP: the 16-state controller, an IR of
  `tap_ir_len[0]` bits (default 4, Capture 0...01), IDCODE, BYPASS, USERDATA (32-bit R/W) and an 8-bit boundary
  register for EXTEST/SAMPLE-PRELOAD. `SLV_MEM`: registers in the driver;
  `SLV_SEQ`: the driver asks a responding sequence at each Capture-DR /
  Update-DR / TRST_n (`odve_jtag_slv_reg_seq`).
- **monitor** (either role, `cfg.has_mon`): runs its own TAP controller from
  TMS/TRST_n, publishes every reset and every IR/DR scan (bits in = updated
  value, bits out = captured value, pauses, idle cycles before it) with the
  instruction of every TAP of the chain (decoded from the chain description
  `cfg.tap_ir_len`), checks TDO enable only in Shift states, every TAP's
  Capture-IR `01` pattern and unknown values (before any 2-state
  conversion), and samples the coverage (instructions per TAP included).

Protocol summary and sources: [`doc/spec.md`](doc/spec.md). Requirements and
traceability: [`doc/req.md`](doc/req.md).

## Layout

```
intf/odve_jtag_if.sv                 tck tms tdi trst_n | tdo tdo_oe (bus) | s_tdo s_tdo_oe (slave agent) | dbg_state
src/item/odve_jtag_item_pkg.sv       TAP state enum, odve_jtag_next(), kinds, odve_jtag_vec_t (ODVE_JTAG_MAX_LEN=256)
src/item/odve_jtag_item.sv           one operation / observed reset or scan / slave request
src/agent/odve_jtag_agent_pkg.sv     roles, slave modes, opcodes, covergroups odve_jtag_cg + odve_jtag_fsm_cg
src/agent/odve_jtag_tap_model.sv     TAP registers (capture/update), shared by slave driver, slave seq and scoreboard
src/agent/odve_jtag_cfg.sv, _agent.sv, _sqr.sv, _slv_sqr.sv
src/agent/mon/odve_jtag_mon.sv
src/agent/mst/odve_jtag_mst_drv_base.sv
src/agent/slv/odve_jtag_slv_drv.sv
seq/                                 reset/goto/ir/dr/idle sequences, odve_jtag_rand_seq, odve_jtag_slv_reg_seq
list/agent.f, item.f, seq.f
vrf/dut/jtag_tap.sv, dut.sv          RTL TAP and an NTAP daisy-chain wrapper
vrf/tb/                              top, env (cc, scb), tests
vrf/work/{run,mini,check,common,rlist}
```

## Configuration (`odve_jtag_cfg`)

| Field | Default | Meaning |
|-------|---------|---------|
| `role` | `ODVE_JTAG_MASTER` | `ODVE_JTAG_MASTER` (host) or `ODVE_JTAG_SLAVE` (TAP) |
| `slv_mode` | `ODVE_JTAG_SLV_MEM` | slave: `SLV_MEM` autonomous, `SLV_SEQ` reactive |
| `has_mon` | 1 | build the monitor (one per bus) |
| `tck_half` | 1 | master: TB clock cycles per TCK phase |
| `tap_ir_len` | empty (= one TAP of `ir_len` bits) | chain description: IR length of each TAP, [0] nearest TDI; the monitor decodes each TAP's instruction from it |
| `ir_len` | 4 | total IR length of the chain (random IR scans) |
| `check_ir_capture`, `check_tdo_oe`, `check_tdo_edge` | 1 | monitor checks (`JTAG_IRCAP`, `JTAG_OE`, `JTAG_EDGE`: TDO/enable change only at falling TCK) |
| `idcode`, `pins` | `32'h1234_5679`, `8'hA5` | slave: IDCODE value, pins seen by the boundary register |
| `err_ir_capture`, `err_tdo_oe`, `err_tdo_edge` | 0 | slave fault injection (Capture-IR 0000 / TDO always enabled / TDO driven at the rising TCK) |
| `err_x_tdi_at` | 0 | master fault injection: TDI driven X for bit `err_x_tdi_at-1` of every DR scan (4-state simulators) |

Opcodes: EXTEST 0000, SAMPLE/PRELOAD 0001, IDCODE 0010, USERDATA 1000
(zero-extended in a longer IR), BYPASS all ones; any other code acts as
BYPASS.

Resets: the host issues them (TRST_n pulse or 5 TCKs with TMS=1), so no host
operation is ever outstanding. The monitor drops a scan cut by TRST_n
without an error and publishes the reset; a TMS reset from Shift-xR passes
Update-xR, so the monitor publishes the shortened scan and then the reset.
The scoreboard applies both to its model (instructions back to IDCODE; TRST_n
also clears USERDATA and the boundary latch), so everything after a reset is
checked against the reset state.

## Testbench

`vrf/dut/dut.sv` is a synthesizable chain of `NTAP` `jtag_tap`s (IR length
per TAP from `IRLENS`); `top.sv` instantiates a single TAP (`dut_i`) and a
chain of two with 4- and 5-bit IRs (`chain_i`) and routes one of them, or
the slave agent, onto TDO. Each TAP's boundary-controlled outputs `pins_o`
and the core values `core_i` behind them (a counter in `top.sv`) are
visible through `vrf/tb/jtag_pins_if.sv`. Plusargs (read by `top.sv` and
`tb/env/cc.sv`):

| Plusarg | Values | |
|---------|--------|---|
| `+jtag_slave=` | `dut` (default), `chain`, `mem`, `seq` | who plays the target |
| `+jtag_err=` | `none` (default), `oe`, `ircap`, `edge` | fault injection into the slave agent (`mem`/`seq` only), for `err_test` |

The env always has the master agent (with the monitor) and the scoreboard,
plus the slave agent (no monitor) for `mem`/`seq`. The scoreboard keeps one
`odve_jtag_tap_model` per TAP and checks every bit out of every scan, and
runs its own TAP controller from an IEEE 1149.1 transition table, compared
at every TCK with the RTL, the monitor and both drivers (`SCB_TAP`). After
every operation it compares the monitor's per-TAP instructions with its
model (`SCB_INSTR`), and at every TCK it checks the RTL TAPs' boundary pins:
the model's boundary latch under EXTEST, the core value otherwise
(`SCB_PINS`). The chain description (`cc::ir_len(k)`) goes to the monitor
(`cfg.tap_ir_len`) and to the model separately.

## Running

```bash
cd odve/comp/agents/jtag/vrf/work/run
source sourceme
make aclean all run TESTNAME=rand_test RUN_OPTS+=+jtag_slave=chain         # ModelSim
make aclean all run TESTNAME=rand_test VERILATOR=1                         # Verilator
./regress.py submit -j 2 -exer                                             # 37 runs
./regress.py submit -j 2 -exer -ropts="VERILATOR=1"
./regress.py submit -j 2 -cov -ropts="VERILATOR=1"                         # + functional coverage
```

## Tests -> requirements

| Test | Entries in `submit` | Requirements |
|------|---------------------|--------------|
| `idcode_test` | jtag_idcode, _mem, _seq, _chain | 003, 004, 005, 014 |
| `bypass_test` | jtag_bypass, _chain | 006, 007 |
| `user_test` | jtag_user, _mem, _seq, _chain | 009, 010, 017 |
| `len_test` | jtag_len, _seq | 012 |
| `pause_test` | jtag_pause, _mem | 013 |
| `reset_test` | jtag_reset, _seq, _mem, _chain | 002, 003 (incl. mid-scan), 004, 010 |
| `bsr_test` | jtag_bsr, _mem, _chain | 008 (pins under EXTEST / core) |
| `goto_test` | jtag_goto, _mem | 001, 020 |
| `chain_test` | jtag_chain | 011, 017, 023 |
| `rand_test` | jtag_rand, _mem, _seq, _chain | 007, 012, 013, 014, 017 |
| `err_test` | jtag_err_oe (mem), jtag_err_ircap (seq), jtag_err_edge (mem) | 011, 015, 016 |
| `tap_arc_test` | jtag_arc, _mem, _seq, _chain | 001 (all 32 arcs), 018 |
| `x_test` | jtag_x, _chain | 021 (X on TDI/TDO; ModelSim only) |

All runs: 015, 018, 019 (mem/seq), 020, 021 (positive), 023 (per-TAP
instructions), 008 (pins), 016/011 monitor checks.
`mini` = `jtag_rand`.

## Known limitations

- One instruction set (opcodes zero-extended to the TAP's IR length); the
  monitor assumes every TAP's Capture-IR is 0...01 to decode an IR scan
  shorter than the chain.
- The boundary register is a plain 8-bit register: no cell structure, no
  BSDL, no separate input/output cells.
- ModelSim-ASE 20.1 mis-decoded the instruction when the RTL's instruction
  constants had the parameter-dependent width `IRLEN` in a chain of TAPs
  with different `IRLEN`; the RTL keeps its IR registers 8 bits wide.
- Optional instructions (INTEST, CLAMP, HIGHZ, USERCODE, RUNBIST) and
  1149.1-2013 additions are not modelled.
- TCK is generated from the TB clock with zero-delay edges; no setup/hold
  or clock-to-out timing is modelled or checked.
- The slave agent models a single TAP (the chain is RTL only).
- The master pauses a scan at most once (one `pause_at` per item); the
  monitor counts any number of pauses.
- `goto_test` waits `#1` after each move before comparing states.
- The RTL TAPs get a power-on reset with a real falling edge (`por_n` in
  `top.sv`): Verilator has no X->0 edge at time 0, so an async reset that is
  merely low from the start is never seen there.
