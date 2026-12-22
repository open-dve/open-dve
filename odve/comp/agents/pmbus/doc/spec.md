# PMBus - protocol summary for verification

## References

| Document | Version | Date | URL | Access |
| --- | --- | --- | --- | --- |
| PMBus Power System Management Protocol Specification, Part I - General Requirements, Transport and Electrical Interface | Rev. 1.3.1 | 13 March 2015 | https://pmbus.org/wp-content/uploads/2022/01/PMBus-Specification-Rev-1-3-1-Part-I-20150313.pdf | public (archive) |
| PMBus Power System Management Protocol Specification, Part II - Command Language | Rev. 1.3.1 | 13 March 2015 | https://pmbus.org/wp-content/uploads/2022/01/PMBus-Specification-Rev-1-3-1-Part-II-20150313.pdf | public (archive) |
| SMBus Specification (transport) | 3.3 | 12 May 2024 | http://smbus.org/specs/SMBus_3_3_20240512.pdf | public |

The current PMBus revision (1.4, per the pmbus.org specification archive
page) is free but requires registration; it was not used. Revision 1.3.1 is
the newest one downloadable without registration from the pmbus.org
archive. Sections read in Part II: 7.3 (LINEAR11), 8.3-8.4.1 (VOUT_MODE,
ULINEAR16), 10.2.3-10.2.5 (clearing status bits), 10.6.1 (SMBALERT#), 10.8
(data transmission faults), 10.9 (data content faults), 11.10 (PAGE), 12.1
(OPERATION), 12.2 (ON_OFF_CONFIG), 15.1 (CLEAR_FAULTS), 17.1/17.2
(STATUS_BYTE/STATUS_WORD), 17.7 table of STATUS_CML bits, 22.1
(PMBUS_REVISION), Appendix I Table 31 (command summary). Part I was only
skimmed (title, structure); its transport chapter defers to SMBus.

## Signals and electrical model

PMBus uses the SMBus signals: SMBCLK, SMBDAT (open drain, the i2c agent's
`odve_i2c_if`) and SMBALERT# (`odve_smbus_if`). The optional CONTROL pin is
not modelled (taken as asserted). No tristates: per-party pulls resolved as
pull-ups (see the i2c and smbus specs).

## Message formats

Every PMBus command is an SMBus message of the type given by Table 31
(Part II 5.4: all packets start with a write address and the command code):

```
Write Byte  OPERATION   S 40h Wr A 01h A Data A [PEC A] P
Read Word   READ_IOUT   S 40h Wr A 8Ch A Sr 40h Rd A Low A High [A PEC] N P
Send Byte   CLEAR_FAULTS S 40h Wr A 03h A [PEC A] P
```

Commands used here (Table 31):

| Code | Name | Write | Read | Bytes | Format |
| --- | --- | --- | --- | --- | --- |
| 00h | PAGE | Write Byte | Read Byte | 1 | raw |
| 01h | OPERATION | Write Byte | Read Byte | 1 | bits |
| 02h | ON_OFF_CONFIG | Write Byte | Read Byte | 1 | bits |
| 03h | CLEAR_FAULTS | Send Byte | - | 0 | - |
| 19h | CAPABILITY | - | Read Byte | 1 | bits |
| 20h | VOUT_MODE | Write Byte | Read Byte | 1 | mode + exponent |
| 21h | VOUT_COMMAND | Write Word | Read Word | 2 | ULINEAR16 |
| 78h | STATUS_BYTE | Write Byte | Read Byte | 1 | bits |
| 79h | STATUS_WORD | Write Word | Read Word | 2 | bits |
| 7Eh | STATUS_CML | Write Byte | Read Byte | 1 | bits |
| 8Bh | READ_VOUT | - | Read Word | 2 | ULINEAR16 |
| 8Ch | READ_IOUT | - | Read Word | 2 | LINEAR11 |
| 98h | PMBUS_REVISION | - | Read Byte | 1 | 2 x 4 bits |

The agent also names (for decoding) PHASE, WRITE_PROTECT, STORE/RESTORE_DEFAULT_ALL,
VOUT_TRIM, VOUT_CAL_OFFSET, VOUT_MAX, STATUS_VOUT, STATUS_IOUT, READ_VIN,
READ_TEMPERATURE_1, MFR_ID; the TB device does not support them.

## Data formats

```
LINEAR11 (7.3)          | N (5 bit, 2's c.) | Y (11 bit, 2's complement) |   X = Y * 2^N
                          15             11   10                        0
VOUT_MODE (8.3)         | rel | mode[1:0] | parameter (5) |  mode 00 = ULINEAR16, parameter = exponent N
ULINEAR16 (8.4.1.1)     | V (16 bit unsigned) |   Voltage = V * 2^N, N from VOUT_MODE
```
Examples: F00Ah = 10 * 2^-2 = 2.5 A; with VOUT_MODE 17h (N = -9) 0266h = 1.199 V.

## Paging (11.10)

PAGE selects which output the following commands address; pages 00h-1Fh
are for multiple outputs, FFh means all outputs. The TB device has pages 0
and 1; OPERATION, ON_OFF_CONFIG, VOUT_COMMAND, STATUS_BYTE/WORD, READ_VOUT,
READ_IOUT are per page.

## Status and faults

STATUS_BYTE (17.1): 7 BUSY, 6 OFF, 5 VOUT_OV, 4 IOUT_OC, 3 VIN_UV, 2
TEMPERATURE, 1 CML, 0 NONE_OF_THE_ABOVE. STATUS_WORD (17.2) = STATUS_BYTE +
high byte (7 VOUT, 6 IOUT/POUT, 5 INPUT, 4 MFR, 3 PG_STATUS#, 2 FANS, 1
OTHER, 0 UNKNOWN). STATUS_CML: 7 invalid/unsupported command, 6 invalid/
unsupported data, 5 PEC failed, 1 other communication fault.

| Fault (Part II) | Device response |
| --- | --- |
| Corrupted data / PEC (10.8.1) | NACK the PEC (preferred), ignore the command, CML + bit 5, notify |
| Too few bits, START/STOP in a byte (10.8.2/3) | flush, CML + bit 1, notify |
| Host sends too few bytes (10.8.4) | preferably no error |
| Host sends too many bytes (10.8.5) | NACK the extra bytes, flush, CML + bit 6, notify |
| Reading too many bytes (10.8.6) | send FFh "as long as the host keeps clocking and acknowledging" (any length - the engine's counters saturate), CML + bit 1, notify |
| Read bit set at the start (10.9.1) | ACK the address, send FFh, CML + bit 1, notify |
| Unsupported command (10.9.2) | NACK the code and data, flush, CML + bit 7, notify |
| Invalid or unsupported data (10.9.3) | NACK the data if possible, flush, CML + bit 6, notify |

Status bits stay set until cleared by writing 1s to that status register
(10.2.4, not STATUS_BYTE/WORD), CLEAR_FAULTS (15.1, also releases
SMBALERT#) or power; OFF and PG_STATUS# always show the current state.
Notification is SMBALERT# + ARA (10.6.1, SMBus A.2).

## The TB device (`vrf/dut/dut.sv`, `odve_pmbus_dev_model`)

Address 40h, pages 0/1, VOUT_MODE fixed 17h (ULINEAR16, N = -9),
CAPABILITY 90h (PEC, 100 kHz, SMBALERT#), PMBUS_REVISION 33h, OPERATION
accepted when bits [5:4] = 00 and [1:0] = 00 (no margining, AVSBus,
reserved bit), ON_OFF_CONFIG when bits [7:5] = 0, output on =
!OOC[4] || !OOC[3] || OPERATION[7], READ_VOUT = VOUT_COMMAND when on,
READ_IOUT = 2.5 A / 1.25 A when on. STATUS_BYTE/WORD/CAPABILITY/READ_*/
PMBUS_REVISION are read only (a data byte to them is NACKed, CML bit 7).
Timeouts and START/STOP inside a byte set CML bit 1.

## Device profile

PMBus defines a command language and how a device reacts to faults; which
commands a device implements, how many pages it has, which output format
it reports voltages in and its power-on values are the device's own. The
TB device is one such *profile*. The table separates what the agent and
the TB treat as PMBus 1.3.1 itself (checked for any device) from what is
this two-page profile's choice (another device may differ). "Spec" points
at the Part II section the behaviour comes from; where the summary above
records a preference ("preferred", "preferably"), the profile takes the
preferred option and says so.

| Area | PMBus 1.3.1 (protocol, any device) | This profile's choice |
| --- | --- | --- |
| Transport | SMBus messages; every packet starts with a write address and the command code (5.4); a message starting with a read is the 10.9.1 fault | address 40h; PEC supported on every command, optional per message; 100 kHz |
| Command codes | the code numbers, names and the SMBus transaction type of each (Appendix I Table 31); an unsupported code gets the 10.9.2 response | 13 commands: PAGE, OPERATION, ON_OFF_CONFIG, CLEAR_FAULTS, CAPABILITY, VOUT_MODE, VOUT_COMMAND, STATUS_BYTE, STATUS_WORD, STATUS_CML, READ_VOUT, READ_IOUT, PMBUS_REVISION; everything else is unsupported. Read-only here: CAPABILITY, VOUT_MODE (a write is invalid data, CML bit 6), STATUS_BYTE/WORD (a data byte is NACKed, CML bit 7), READ_VOUT/IOUT, PMBUS_REVISION |
| PAGE | PAGE selects the output the paged commands address; 00h-1Fh outputs, FFh all outputs (11.10); a value the device does not have is invalid data (10.9.3) | pages 0 and 1; FFh not supported (invalid data); per page: OPERATION, ON_OFF_CONFIG, VOUT_COMMAND, the OFF / PG_STATUS# bits, READ_VOUT, READ_IOUT; common: CAPABILITY, VOUT_MODE, STATUS_CML (one fault register), PMBUS_REVISION; PAGE resets to 0 |
| OPERATION / ON_OFF_CONFIG | bit meanings (12.1, 12.2) | OPERATION accepted only with bits [5:4] = 00 and [1:0] = 00 (no margining, no AVSBus); ON_OFF_CONFIG only with bits [7:5] = 0; CONTROL pin taken as asserted; output on = !OOC[4] \|\| !OOC[3] \|\| OPERATION[7] |
| Numeric formats | LINEAR11 (7.3); VOUT_MODE selects the VOUT format, ULINEAR16 with mode 00 (8.3, 8.4.1) | VOUT_MODE fixed 17h: ULINEAR16, exponent -9; READ_IOUT LINEAR11 with exponent -2 (2.5 A page 0, 1.25 A page 1 when on, else 0 A); no DIRECT / VID / IEEE half |
| Status | STATUS_BYTE / STATUS_WORD / STATUS_CML bit assignments (17.1, 17.2, 17.7); bits latch until cleared by writing 1s (10.2.4), CLEAR_FAULTS (15.1) or power; OFF and PG_STATUS# show the current state | only CML, OFF, PG_STATUS# are ever set (no VOUT/IOUT/INPUT/TEMP faults); BUSY always 0; STATUS_BYTE/WORD cannot be written |
| Fault response | the 10.8 / 10.9 table above: NACK what the table says, flush the message, set the CML bit, notify the host; read past the PEC: FFh for as long as the host clocks (10.8.6) | PEC fault: the PEC byte is NACKed (the preferred response); too few bytes: no error (the preferred response, 10.8.4); notification by SMBALERT# + ARA (10.6.1), released by CLEAR_FAULTS or the ARA read; timeouts and START/STOP inside a byte: CML bit 1; a Write Word to a byte command without PEC is taken as Write Byte + PEC (see the design choice below) |
| Reset | none beyond "or power" for the status bits | bus reset (rst_n) = power-on: PAGE 0, OPERATION 00h, ON_OFF_CONFIG 18h, VOUT_COMMAND 0200h (1.0 V) / 0333h (1.6 V), STATUS_CML 00h, SMBALERT# released; the message in progress is dropped without a fault |

What is checked as protocol (any device): the monitor's `PMB_PROTO`
checks (a message starting with a read, a command sent with another
transaction type than Table 31's), the SMBus and I2C checks underneath, the
value decoders (LINEAR11/ULINEAR16 given the exponent). Everything in the
right-hand column is only in the profile's files.

### Swapping in another device profile

| Where | What describes the profile |
| --- | --- |
| `vrf/dut/dut.sv` | the RTL device: command table (`q_kind`, `q_wr_ok`), read mux, write effects, reset values |
| `src/agent/slv/odve_pmbus_dev_model.sv` | the agent's device (slave role): hooks `cmd_kind`, `wr_ok`, `rd_ok`, `do_write`, `do_read`, `recv_byte`, `quick`, `error`, `dev_reset` - extend `odve_pmbus_dev_model` (or `odve_smbus_dev_model`) and set `cfg.model` |
| `odve_pmbus_cfg` | `npages` (valid PAGE values for the monitor's page tracking), `vout_exp` (the VOUT_MODE exponent until a VOUT_MODE read is seen), `addr` |
| `vrf/tb/env/scb.sv` | the TB's reference model of the profile: `supported()`, `dlen()`, `value_of()`, `commit()`, the read-only list, `reset_model()` |
| tests | the profile's values (`pmbus_basic_test` identification and defaults, `pmbus_page_test`, `pmbus_reset_test`) |

Not part of the profile (protocol, shared): `odve_pmbus_cmd_kind()` and
the code names (Table 31; extend them only for manufacturer codes), the
host driver, the monitor, the format helpers.

## Modelled / not modelled

Modelled: the 13 commands above on two pages, with and without PEC;
LINEAR11 and ULINEAR16 encoding/decoding; STATUS_BYTE, STATUS_WORD (OFF,
CML, PG_STATUS#), STATUS_CML; the fault responses of the table; SMBALERT#
with ARA, CLEAR_FAULTS, bit clearing of STATUS_CML; monitor checks that a
command uses its Table 31 protocol and that no message starts with a read.

Not modelled: PAGE FFh (all pages - rejected as invalid data by the TB
device), group command (4.3), ZONE_READ/WRITE, PAGE_PLUS_READ/WRITE, the
memory model (STORE/RESTORE), fault limits and responses, warnings,
VOUT_TRIM/MARGIN/MAX/scale loop, DIRECT, VID and IEEE half-precision
formats, the CONTROL pin, BUSY (10.8.7), writing STATUS_BYTE (BUSY clear)
and STATUS_WORD, manufacturer commands, AVSBus (Part III), Part I
electrical specifications.

Design choice: a host that sends a Write Word to a byte command without PEC
looks, on the bus, exactly like a Write Byte with PEC; the device checks the
extra byte as a PEC and reports a PEC failure (bit 5) unless it happens to
be the correct PEC. The "too many bytes" case (bit 6) is the byte after
that.
