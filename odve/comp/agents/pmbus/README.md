# odve PMBus agent

UVM agent for PMBus (Power System Management Protocol, revision 1.3.1 Part
I/II), layered on the `smbus` agent, which is layered on the `i2c` agent.
The host (master) sends PMBus commands - each as the SMBus protocol of its
Part II Table 31 transaction type - and decodes LINEAR11 / ULINEAR16
values; the device (slave) is a PMBus device model on the SMBus slave
(paging, OPERATION, ON_OFF_CONFIG, VOUT_MODE/VOUT_COMMAND, STATUS_BYTE/
WORD/CML, READ_VOUT/IOUT, CAPABILITY, PMBUS_REVISION, CLEAR_FAULTS, the
Part II 10.8/10.9 fault responses, SMBALERT#). Protocol summary:
`doc/spec.md`; requirements and tests: `doc/req.md`.

## Reuse (design choice)

PMBus adds a command language to SMBus and nothing to its signals, so:
no interface of its own (SMBCLK/SMBDAT = `odve_i2c_if`, SMBALERT# =
`odve_smbus_if`); `list/agent.f` includes `smbus/list/agent.f` (which
includes the i2c lists) and `smbus/list/seq.f`; `odve_pmbus_agent` contains
an `odve_smbus_agent` named `smb` (whose cfg - role, address, Table 31
command table, model - it derives); the device model extends
`odve_smbus_dev_model`; the RTL DUT is the smbus message engine
(`smbus/vrf/dut/odve_smbus_tgt_eng.sv`) on the i2c target layer
(`i2c/vrf/dut/odve_i2c_tgt_phy.sv`) plus the PMBus command set in
`vrf/dut/dut.sv`.

## Device profile

The TB device (RTL and `odve_pmbus_dev_model`) is one PMBus device
profile: 13 commands, pages 0/1, VOUT_MODE 17h (ULINEAR16, N = -9),
READ_IOUT in LINEAR11, the preferred 10.8/10.9 fault responses with
SMBALERT#, fixed reset values. `doc/spec.md` "Device profile" separates
that from what PMBus 1.3.1 mandates for any device, and lists the files to
replace for another device (RTL, device model, `npages`/`vout_exp`, the
scoreboard's model, the tests' expected values).

## Bus reset

`rst_n` low in the middle of a command (`pmbus_reset_test`, driven from
`vrf/tb/top.sv` by the global `uvm_event` `odve_bus_reset`): the host drops
the command in flight - the i2c driver releases the bus at once, the item
comes back with `rst_drop = 1` and is counted in `n_dropped`, not
`n_items`; the monitors discard the partial transfer (no error, no
coverage sample); the device (RTL, or `dev_reset()` of the model via the
i2c slave driver's `I2C_EV_RESET`), the scoreboard's model and the
monitor's tracked PAGE go back to the profile's reset values (PAGE 0,
defaults on both pages, STATUS_CML 0, SMBALERT# released).

## Layout

| Path | Contents |
| --- | --- |
| `src/item/` | `odve_pmbus_item`, command codes `PMB_*`, `odve_pmbus_cmd_kind()` (Table 31), `odve_pmbus_cmd_name()`, LINEAR11/ULINEAR16 helpers |
| `src/agent/` | `odve_pmbus_cfg`, `odve_pmbus_agent`, `odve_pmbus_sqr`, `odve_pmbus_value()`, covergroup `odve_pmbus_cg` |
| `src/agent/mst/` | `odve_pmbus_mst_drv`: command -> SMBus message on `smb.sqr` |
| `src/agent/slv/` | `odve_pmbus_dev_model`: the PMBus device (smbus model hooks) |
| `src/agent/mon/` | `odve_pmbus_mon`: page/VOUT_MODE tracking, value decoding, PMB_PROTO checks, coverage |
| `seq/` | `odve_pmbus_item_seq`, `odve_pmbus_rand_seq`, `odve_pmbus_slv_seq` (responder) |
| `vrf/dut/dut.sv` | the PMBus device RTL (command set, paging, status) |

## Configuration (`odve_pmbus_cfg`)

- `role` `ODVE_PMBUS_MASTER` / `ODVE_PMBUS_SLAVE`; `slv_mode`
  `ODVE_PMBUS_SLV_MEM` (model in the i2c slave driver) / `ODVE_PMBUS_SLV_SEQ`
  (start `odve_pmbus_slv_seq` with `model = cfg.model` on
  `<agent>.smb.i2c.slv_sqr`).
- `vif` (SMBALERT#), `i2c_vif` (SMBCLK/SMBDAT), optional `smb_cfg`;
  `addr` (40h), `model`, `npages` (2), `vout_exp` (VOUT_MODE exponent used
  for ULINEAR16 until a VOUT_MODE read is seen; -9).
- Item: `op` (`PMB_WRITE`, `PMB_READ`, `PMB_SEND`), `cmd`, `wdata`, `pec`;
  injection `force_proto` (another SMBus protocol), `bad_pec`, `extra_rd`
  (read on past the PEC); results `rdata`, `value`, `ack`, `nack_byte`,
  `pec_ok`, `rd_excess`; monitor adds `page`,
  `alert`, `raw_wr`/`raw_rd`.
- Monitor error id `PMB_PROTO`; the SMBus checks (`SMB_PEC`, `SMB_TIMEOUT`,
  `SMB_SEXT`, `SMB_XZ`) and the I2C checks (incl. `I2C_XZ`) run
  underneath. The PMBus monitor samples no pins itself, so it has no X/Z
  check of its own.

## Running

```bash
cd odve/comp/agents/pmbus/vrf/work/run
source sourceme
make aclean all run TESTNAME=pmbus_rand_test [VERILATOR=1]
./regress.py submit -j 2 -exer [-ropts="VERILATOR=1"] [-cov]
```
`+pmbus_slave=dut|mem|seq` selects the device (default the RTL).

## Tests

| Test | What | Requirements |
| --- | --- | --- |
| `pmbus_basic_test` | identification, OPERATION/ON_OFF_CONFIG, VOUT_COMMAND/READ_VOUT/READ_IOUT values, STATUS, both pages, with/without PEC, format helpers | 002-010, 017 |
| `pmbus_page_test` | per-page state, invalid PAGE values | 004, 010, 013, 015 |
| `pmbus_fault_test` | unsupported codes, read-only writes, invalid data (register read back unchanged after each), too many bytes, reading 1/3/255/256/257/512 bytes past the PEC (every byte FFh), read at START, STATUS_CML clearing, ARA, CLEAR_FAULTS | 001, 007, 011, 013-016 |
| `pmbus_pec_test` | all commands with PEC, wrong PEC on every writable command (register unchanged), wrong-PEC CLEAR_FAULTS keeps earlier faults | 012, 015, 017 |
| `pmbus_rand_test` | 40 random commands, both pages, 5 % invalid | 001, 004, 008, 011, 013 |
| `pmbus_reset_test` | bus reset inside address, command code, data, PEC, command ACK, read data; then every reset value on both pages, SMBALERT#, the monitor's PAGE | 020 |

`submit.list`: all six on the DUT, `basic/fault/rand/reset` with `mem`,
`basic/page/fault/pec/rand/reset` with `seq` (16 runs).

## Known limitations

PMBus 1.3.1 (not 1.4, which needs registration). No PAGE FFh, group
command, ZONE, PAGE_PLUS, store/restore, fault limits and responses,
DIRECT/VID/IEEE formats, BUSY, CONTROL pin; STATUS_BYTE/WORD read only in
the TB device. A Write Word to a byte command without PEC is reported by
the device as a PEC failure (it is indistinguishable from Write Byte + PEC).
