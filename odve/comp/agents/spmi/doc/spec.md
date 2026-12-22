# MIPI SPMI - protocol summary for the odve agent

What the `spmi` agent, its RTL slave (`vrf/dut/dut.sv`) and its testbench
implement, written for verification engineers. The MIPI SPMI specification
(v1.0 2008, v2.0 2012) is **members-only**; nothing here is copied from it.
Every fact below is marked with the public source it was taken from, or as an
**assumption** of this model where no public source was found.

## 1. References

| # | Title | Version / date | URL | Access | Used for |
| --- | --- | --- | --- | --- | --- |
| S1 | MIPI Alliance Specification for System Power Management Interface (SPMI) | v2.0 (adopted Q3 2012) | https://www.mipi.org/specifications/system-power-management-interface | **members only - not read** | (authoritative; not available) |
| S2 | MIPI Alliance, "MIPI SPMI System Power Management Interface" overview slides (MIPI_SPM_Interface_Overview_r01.pdf) | 2012 | https://www.mipi.org/hubfs/MIPI_SPM_Interface_Overview_r01.pdf | public | 2-wire bidirectional SDATA/SCLK; up to 4 masters, up to 16 slaves; SCLK only during a transaction; LS 32 kHz-15 MHz, HS 32 kHz-26 MHz; master and slave arbitration; slave group IDs; 8-/16-bit addressing; bursts up to 16 bytes (8-bit address) / 8 bytes (16-bit address); **odd parity**; "ACK/NACK on certain commands (SPMI v2.0)"; v2.0 masters work with v1.0 non-request-capable slaves "if the Master ignores the value present on SDATA during the ACK/NACK cycle"; dedicated Reset, Sleep, Shutdown, Wakeup, Authenticate commands; Register 0 Write; pull-down on SDATA (device or PCB); 1.2/1.8 V; 50 pF |
| S3 | Linux kernel `include/linux/spmi.h`, `drivers/spmi/spmi.c` | v6.6 (2023) | https://github.com/torvalds/linux/blob/v6.6/include/linux/spmi.h | public (GPL) | command codes: `EXT_WRITE 0x00`, `RESET 0x10`, `SLEEP 0x11`, `SHUTDOWN 0x12`, `WAKEUP 0x13`, `AUTHENTICATE 0x14`, `MSTR_READ 0x15`, `MSTR_WRITE 0x16`, `TRANSFER_BUS_OWNERSHIP 0x1A`, `DDB_MASTER_READ 0x1B`, `DDB_SLAVE_READ 0x1C`, `EXT_READ 0x20`, `EXT_WRITEL 0x30`, `EXT_READL 0x38`, `WRITE 0x40`, `READ 0x60`, `ZERO_WRITE 0x80`; limits: register read/write 5-bit address, extended 8-bit address 1..16 bytes, extended long 16-bit address 1..8 bytes, zero write = 7-bit data to register 0 |
| S4 | Prodigy Technovations, "SPMI Protocol Introduction" | web page (prodigytechno.com/?p=19673), read 2026-11-15 | https://www.prodigytechno.com/?p=19673 | public | SSC = "rising edge followed by a falling edge on SDATA while SCLK remains at a logic low level" (master drives SDATA high one period, low one period); command frame 13 bits (4-bit address, 8-bit command, parity); data/address frames 9 bits; a command sequence = bus arbitration, SSC, frames, ACK/NACK (for command sequences that have it), bus park; SCLK controlled by the master |
| S5 | US patent 10,496,568, "Technique for RFFE and SPMI register-0 write datagram functional extension" | granted 2019 | https://patents.google.com/patent/US10496568 | public (read via Google Patents) | SPMI and RFFE share the command frame (SSC, 4-bit slave address, 8-bit command code, parity) and the Register-0 Write (the only code with MSB 1, 7 data bits) |
| S6 | US patents 12,164,460 and 11,360,916 (SPMI acknowledgement) | 2024 / 2022 | https://patents.google.com/patent/US12164460B2/en | public (read via Google Patents, 2026-12) | the ACK/NACK bit is "transmitted at the end of a datagram, after first bus park signaling", followed by a second bus park; for a unique SID the slave drives SDATA high "to acknowledge successful receipt" (1 = ACK); a slave that does not drive leaves the line low (keeper / pull-down); a parking slave "drives SDATA low and then releases SDATA to an undriven state"; for a group SID the polarity is inverted (silent = OK) - not modelled. The background section of the patent is self-contradictory on the polarity; FIG. 6 is used here. |
| S7 | Tektronix application note "Debugging SPMI power management buses with an oscilloscope" (48W-61436-0) | - | https://download.tek.com/document/Debugging-SPMI_App-Note_48W-61436-0_02.pdf | public (PDF read 2026-12; the tek.com HTML page answers HTTP 403) | "Between sequences, the bus is idle (where both SDATA and SCLK signals are at logic low levels)"; SSC = "a positive pulse on SDATA while SCLK is low"; command frame = "four address bits followed by eight command bits and an odd parity bit", data/address frames = "eight data/address bits followed by an odd parity bit"; No Response command and data/address frames: "all bits (including parity bits) are 0s" |
| S8 | Linux kernel `drivers/spmi/spmi.c`, comments of `spmi_command_reset/sleep/wakeup/shutdown` | master, read 2026-12 | https://github.com/torvalds/linux/blob/master/drivers/spmi/spmi.c | public (GPL) | "The Reset command initializes the Slave and forces all registers to their reset values. The Slave shall enter the STARTUP state"; Sleep: "the user defined SLEEP state"; Wakeup: "from the SLEEP state to the ACTIVE state"; Shutdown: "the SHUTDOWN state". Controller drivers (`hisi-spmi-controller.c`, `spmi-mtk-pmif.c`) encode the byte count as length - 1. |
| S9 | Apple SPMI controller driver patch series (linux-devicetree list archive) | 2026 | https://ratatoskr.run/linux-devicetree/2026/07/17328735/t | public | the controller checks the ACK bit on Register Write, Register 0 Write, Extended (Long) Write and Reset / Sleep / Shutdown / Wakeup; reads report per-frame parity status, no ACK |
| S10 | US patent 11,366,508 (SPMI / RFFE signalling) | 2022 | https://patents.google.com/patent/US11366508B1/en | public (read via Google Patents) | bus park = "a falling edge ... on SDATA while SCLK ... is in a high signaling state", "provided by the bus master driving SDATA low"; the SSC pulse lasts "at least one cycle" of SCLK |

Not available and not used: the SPMI specification text (S1): arbitration
sequences, timing tables, the exact bus park release point. Section 8 lists
every statement of this summary with the public source that supports it, or
marks it unconfirmed.

## 2. Signals and electrical model

| Signal | Driven by | Notes |
| --- | --- | --- |
| `SCLK` | the bus owner master only, and only during a sequence [S2, S4] | the agent's master driver generates it from the TB clock |
| `SDATA` | master during its frames and bus park; the addressed slave during read data, the ACK/NACK bit and its bus park | bidirectional [S2] |

SDATA is push-pull with a pull-down [S2] (modelled as a bus keeper that holds
the last value, which is 0 after every bus park). In the testbench there is
**no `inout`/`tri`**: every driver has its own `*_o`/`*_oe` (`odve_spmi_if`:
`m_sdata_o/oe`, `s_sdata_o/oe`; the RTL slaves' `sdata_o/sdata_oe` ports) and
`vrf/tb/top.sv` resolves the line from the enables; `oe_all` carries every
enable to the monitor, which flags contention.

Clocking model: a bit is launched at the SCLK rising edge and sampled at the
falling edge (**unconfirmed** for SPMI - no public SPMI source names the
edges; the RFFE datasheets state exactly this for RFFE, whose frame format
SPMI shares [S5]); SCLK and SDATA are low when the bus is idle [S7].

## 3. Sequence structure and timing

```
         SSC         command frame (13 bits)      address/data frames       BPC   ACK  BPC
SCLK  ____________/~\_/~\_ ... /~\_/~\_ ... /~\_/~\_ ... /~\_/~\_          /~\_  /~\_ /~\_
SDATA __/~~~~\____<S3><S2>... <C0>< P ><A7>... < P ><D7>... < P >        <0>z  <A>  <0>z
        SSC        master                                                 mst   slv  slv
```

- **Bus arbitration** [S2, S4]: not modelled - the agent is the only master
  and owns the bus; no request-capable slaves (see 7).
- **SSC** [S4, S7, S10]: SDATA high for one SCLK period then low for one,
  SCLK low (S4: one period each; S10: at least one cycle).
- **Command frame** [S4, S5, S7]: `SA[3:0]` (SID), `C[7:0]`, parity - 13 bits.
- **Address / data frames** [S4, S7]: 8 bits + parity; MSB first is
  **unconfirmed** for SPMI (stated publicly only for RFFE).
- **Parity** [S2, S7]: odd.
- **Bus park (BPC)** [S6, S10]: the current driver drives 0 while SCLK is
  high and then releases SDATA to the keeper; that the release happens at
  the falling edge (and the `drv_lat` allowance) is an **assumption**.
  What the monitor demands of it: "Bus park and ownership" below.
- **ACK/NACK** [S2, S6, S9]: every non-read command (Register 0 Write, all
  writes, Reset/Sleep/Shutdown/Wakeup [S9]) ends with: master BPC, one
  ACK/NACK bit driven by the addressed slave (**1 = ACK** [S6, FIG. 6], 0 =
  NACK; a slave that does not respond leaves the parked 0, i.e. NACK), slave
  BPC [S6]. Reads have no ACK/NACK bit (their data frames carry parity) [S9].
  SPMI v1.0 slaves have no ACK cycle [S2] - not modelled.
- **Read**: master BPC after its last frame, the slave's data frames, slave
  BPC (as in RFFE, where public datasheets show it; **unconfirmed** for SPMI
  beyond informal descriptions).

### Bus park and ownership (checks of this model)

The monitor records, for every bit, the enables of all SDATA drivers
(`oe_all`) at every TB clock while SCLK is high, the value at the falling
edge and the enables after it. With `cfg.drv_lat` = 1 TB clock (the RTL
slaves oversample SCLK, so they turn their enable on one clock after a
rising edge and off one clock after a falling edge; the master switches in
the same clock as SCLK):

- **Owner of a bit**: master frames and the master's BPC - the master, for
  the whole high phase, nobody else. The slave's bits (read data, or the
  ACK/NACK bit) - the driver of the first of them (after `drv_lat`), the
  same driver for every following bit and the slave's BPC; when the first
  is undriven no slave answered (passive NRF / NACK) and every bit, the BPC
  included, must stay undriven. The scoreboard knows which case applies
  (`item.slv_drv` must be non-zero exactly when the SID is present and the
  command frame - and for a read the address frames - had good parity), so
  an actively driven NRF/NACK and the bus keeper's 0 are told apart.
- **BPC violations** (counted per class in `mon.n_park[]`, a UVM_ERROR
  unless `cfg.chk_park` is cleared): `MISSING` - the owner is never enabled
  while SCLK is high (the line is only held by the bus keeper, even if that
  reads 0; an owner still enabled from the previous bit at the rising edge
  and gone before the falling edge counts as `EARLY`); `WRONG_OWNER` - any
  other driver is enabled; `EARLY` - the owner is not enabled through the
  whole high phase up to the falling edge; `LATE` - a driver of the BPC is
  still enabled `drv_lat` clocks after the falling edge. An actively driven
  BPC must be 0. The release latency the SPMI specification allows was not
  available (S1): this is ODVE's model, an **assumption**.

## 4. Command sequences

Slave ID: 4 bits, up to 16 slaves [S2]. Register addresses: 5 / 8 / 16 bits
[S3]. Multi-byte accesses address consecutive registers; extended addresses
wrap at 8 bits, long at 16 (**assumption**).

| Kind (`odve_spmi_kind_e`) | Command field [S3] | Frames after the command | Bytes [S3] | ACK/NACK |
| --- | --- | --- | --- | --- |
| Register 0 Write | `1DDD_DDDD` | none | 7 bits | yes |
| Register Write | `010A_AAAA` | 1 data | 1 | yes |
| Register Read | `011A_AAAA` | BPC, 1 data (slave), BPC | 1 | - |
| Extended Register Write | `0000_BBBB` | 1 address, BC+1 data | 1..16 | yes |
| Extended Register Read | `0010_BBBB` | 1 address, BPC, BC+1 data, BPC | 1..16 | - |
| Extended Register Write Long | `0011_0BBB` | 2 address, BC+1 data | 1..8 | yes |
| Extended Register Read Long | `0011_1BBB` | 2 address, BPC, BC+1 data, BPC | 1..8 | - |
| Reset | `0001_0000` | none | - | yes |
| Sleep | `0001_0001` | none | - | yes |
| Shutdown | `0001_0010` | none | - | yes |
| Wakeup | `0001_0011` | none | - | yes |
| Authenticate `0x14`, Master Read/Write `0x15/0x16`, Transfer Bus Ownership `0x1A`, DDB reads `0x1B/0x1C` | | **not modelled**: the RTL slave ignores them, the monitor reports "unsupported command" | | |

Which commands carry ACK/NACK: S2 says "certain commands"; the choice above
(every non-read) is an **assumption**.

Effect of the PM commands [S8]: Reset forces every register to its reset
value (0 here) and puts the slave in **STARTUP**; Sleep -> SLEEP; Shutdown ->
SHUTDOWN; Wakeup -> ACTIVE (S8: from SLEEP). **Assumptions** of this model:
Wakeup gives ACTIVE from every state (STARTUP and SHUTDOWN included - what
ends STARTUP in a real slave is not public); the slave keeps answering every
command in every state; `rst_n` (section "Bus reset") gives ACTIVE. The RTL
slave and the slave agent expose the state as a read-only register at
address 0x40 (`NREG`): 0 ACTIVE, 1 SLEEP, 2 SHUTDOWN, 3 STARTUP (and as the
RTL port `pm_state`). Until 2026-12 the model had Reset go to ACTIVE; S8
contradicts that and it was changed.

## 5. Error and special conditions

| Condition | Model | Source |
| --- | --- | --- |
| Parity error in the command frame | the slave ignores the sequence: no ACK (NACK seen), no read data (NRF) | assumption |
| Parity error in an address frame | write: nothing written, NACK; read: ignored (NRF) | assumption |
| Parity error in a write data frame | that frame and the following ones dropped, earlier ones written, NACK | assumption |
| Command to an absent SID | nobody drives: NACK / NRF | S6 (undriven line reads low) |
| Read of an unimplemented register | No Response Frame: nine zeros, parity included, driven by the slave | NRF format: S7 (SPMI defines No Response data and command frames); that an unimplemented register answers with one: assumption. The 13-bit command-frame NRF is not modelled. |
| Write to an unimplemented / read-only register | ignored, ACK | assumption |
| SSC inside a sequence | slaves restart; monitor reports an aborted sequence | assumption |
| Contention, data change at the sampling edge, wrong driver of a bit, BPC missing / wrong owner / released early or late, non-zero BPC | monitor errors | model checks (3) |

### Bus reset (this model)

The SPMI pins have no reset line; `rst_n` is the testbench's system reset of
every device on the bus (a power-on or a board reset), which the test can
assert at any time (`base_test::bus_reset`, `odve_spmi_if.rst_req`). What
each component does with it - ODVE's definition, no SPMI source involved:

| Component | On `rst_n` low |
| --- | --- |
| RTL slave | asynchronous reset: registers 0, power state ACTIVE, SDATA released, receiver idle |
| master driver | abandons the item it drives at once (SCLK low, SDATA released), hands it back with `item_done()` and `item.bus_reset` = 1 (data / ack meaningless, not retried); starts the next item 2 TB clocks after `rst_n` rises |
| slave agent | SDATA released, the sequence in progress dropped; registers cleared and ACTIVE - MEM mode in the driver, SEQ mode through a request with `bus_reset` = 1 that the responding sequence answers like Reset, but with ACTIVE |
| monitor | the sequence being collected is discarded: not published, no coverage sample, no protocol error, counted in `n_rst_discard`; a pending bus park release check is dropped; an item with `bus_reset` = 1 goes out on `rst_port` (after a sequence that completed before the reset). `ph` / `rst_ph` give the phase. No X/Z or contention check while `rst_n` is low. |
| scoreboard | model back to the reset values (registers 0, ACTIVE) for both slaves; the discarded sequence never reached it |
| coverage | only complete sequences are sampled |

A sequence that completed (its last bus park seen) before the reset is
published and applied before the reset clears the model again.

### X/Z

The monitor checks SCLK, SDATA and `oe_all` with `$isunknown` at every TB
clock while `rst_n` is high, and `rst_n` itself always, before it turns them
into 2-state bits (UVM_ERROR id `SPMI_X`; `cfg.chk_x` cleared: counted in
`n_x` only). On Verilator (2-state) no X can reach it.

## 6. Timing parameters the agent models

| Knob | Default | Meaning |
| --- | --- | --- |
| `cfg.sclk_half` | 2 | TB clocks (10 ns) per SCLK half period: SCLK = 25 MHz in simulation (S2 allows up to 26 MHz HS). >= 2: the RTL slave oversamples and answers one clock after an edge. |
| `cfg.idle_halfs` | 4 | idle half periods between sequences (0 = back to back) |
| `cfg.drv_lat` | 1 | TB clocks a driver may take to turn its enable on after a rising edge / off after a BPC's falling edge (monitor) |
| `cfg.chk_park` | 1 | BPC violations are UVM_ERRORs; cleared they are only counted (negative test) |

No analog timing is modelled.

## 7. Modelled / not modelled

Modelled: SSC, command/address/data frames, odd parity, Register 0 Write,
Register Write/Read, Extended Register Write/Read (1..16), Extended Register
Write/Read Long (1..8), Reset/Sleep/Shutdown/Wakeup, ACK/NACK, bus park, read
turnaround, NRF, parity-error handling, back-to-back sequences, **one master
with two slaves** (SID 5: RTL or slave agent; SID A: RTL).

Not modelled: **bus arbitration** (master/slave arbitration, A-bit and
SR-bit, priority levels, round robin) - with a single master the master
simply starts with the SSC; multiple masters, request-capable slaves,
Master Read/Write, Transfer Bus Ownership, Authenticate, DDB reads, group
slave IDs, SPMI v1.0 compatibility mode (ignoring the ACK cycle), the power
state's effect on command acceptance, low/high speed classes beyond the
cycle model, analog timing.

## 8. Public-source check (2026-12)

Each statement this model depends on, against the sources of section 1
that were actually readable. "Unconfirmed" means no readable public source
was found; the model keeps the statement as an assumption. No readable
source was found to contradict any statement except the one marked changed.

| Statement | Status | Source |
| --- | --- | --- |
| SCLK/SDATA idle low | confirmed | S7 |
| Launch at the SCLK rising edge, sample at the falling edge | unconfirmed for SPMI (public for RFFE only) | - |
| SSC: SDATA high one SCLK period, low one, SCLK low | confirmed | S4, S7, S10 |
| Command frame SID[3:0] + C[7:0] + parity; 8-bit + parity frames; odd parity | confirmed | S4, S5, S7, S2 |
| Frames MSB first | unconfirmed for SPMI | - |
| Command codes and byte limits (5/8/16-bit addresses, 1 / 1..16 / 1..8 bytes, BC = n - 1) | confirmed | S3, S8 |
| Bus park: driver drives 0 while SCLK high, then releases to the keeper | confirmed | S6, S10 |
| Bus park release exactly at the falling edge (`drv_lat`) | unconfirmed | - |
| ACK/NACK after the master BPC, then a slave BPC | confirmed | S6 |
| 1 = ACK (unique SID) | confirmed (patent FIG. 6; its background text is inconsistent) | S6 |
| ACK on every write, Register 0 Write and PM command; none on reads | confirmed | S9 |
| Read: master BPC, slave data frames, slave BPC | unconfirmed for SPMI (informal sources and RFFE only) | - |
| No Response Frame = all zeros incl. parity | confirmed | S7 |
| An unimplemented register is read as NRF | unconfirmed | - |
| Consecutive registers in a burst; wrap at 8 / 16 bits | unconfirmed | - |
| Reset: registers to reset values, state STARTUP | confirmed - **changed** (the model had ACTIVE) | S8 |
| Sleep -> SLEEP, Shutdown -> SHUTDOWN, Wakeup -> ACTIVE | confirmed (Wakeup from SLEEP) | S8 |
| Wakeup from STARTUP / SHUTDOWN, answering in every state | unconfirmed | - |
| Parity-error handling of the slave (section 5) | unconfirmed | - |
| LS 32 kHz-15 MHz, HS 32 kHz-26 MHz; 4 masters, 16 slaves | confirmed | S2, S7 |
