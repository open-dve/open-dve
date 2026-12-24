# MIPI RFFE - protocol summary for the odve agent

What the `rffe` agent, its RTL slave (`vrf/dut/dut.sv`) and its testbench
implement, written for verification engineers. The MIPI RFFE specification
itself is **members-only**; nothing here is copied from it. Every fact below is
marked with the public source it was taken from, or as an **assumption** of
this model where no public source was found.

## 1. References

| # | Title | Version / date | URL | Access | Used for |
| --- | --- | --- | --- | --- | --- |
| R1 | MIPI Alliance Specification for RF Front-End Control Interface (RFFE) | v1.x / v2.x / v3.0 | https://www.mipi.org/specifications/rf-front-end | **members only - not read** | (authoritative; not available) |
| R2 | National Instruments, "MIPI RFFE Communication for RF Semiconductor Devices" (white paper) | web page, read 2026-11-15 | https://www.ni.com/en/solutions/semiconductor/rf-validation-characterization/5g-device-validation/mipi-rffe-communication-for-rf-semiconductor-devices.html | public | command list with address widths and byte counts; "No Response Frame (all 0s)"; 2 uA pull-downs per slave; ~10 MHz typical rate |
| R3 | Prodigy Technovations, "RFFE protocol" article | web page (prodigytechno.com/?p=19604), read 2026-11-15 | https://prodigytechno.com/?p=19604 | public | SSC definition, 13-bit command frame (4-bit SA + 8-bit command + parity), 9-bit data/address frames, odd parity, NRF all zero incl. parity (active or passive), SCLK always from the bus owner master, SDATA bidirectional for read-capable slaves, v1 single master / v2 up to 4 masters |
| R4 | US patent 10,970,243, "Front end serial bus automatic bus park tri-state activation" | granted 2021 | https://patents.google.com/patent/US10970243 | public (read via Google Patents) | "half of a clock cycle for the current driver to drive the data bus line to a logic low and then tristate" (bus park); "An SREAD command allows for the RFFE bus master ... to sample the data bus line not on the falling edge of the serial clock (SCLK) but instead on the following rising clock edge"; master samples read data at falling edges otherwise; read frame = SSC (SCLK held 0), SA[3:0], CMD[2:0], ADDR[4:0], parity, then D[7:0] from the slave, ending with a bus park |
| R5 | US patent 10,496,568, "Technique for RFFE and SPMI register-0 write datagram functional extension" | granted 2019 | https://patents.google.com/patent/US10496568 | public (read via Google Patents) | SSC, 4-bit slave address, 8-bit command code, parity bit (P) - the same for RFFE and SPMI; "the lone command code having a most significant bit of '1' corresponds to a Register-0 Write command" (7-bit data); register commands: 5 address bits + one 8-bit data frame; extended: 8 address bits, up to 16 bytes; extended long: 16-bit address, up to 8 bytes; "up to 15 slave devices may be coupled to one RFFE bus" |
| R6 | TI E2E forum thread "extended write format for LM8335 not working" | 2016 | https://e2e.ti.com/support/interface-group/interface/f/interface-forum/499889/extended-write-format-for-lm8335-not-working | public - **only the search-engine excerpt was read** | the extended register write auto-increments the register address for each data byte (the device conforms to RFFE v1.10) |
| R7 | Linux kernel `include/linux/spmi.h`, `drivers/spmi/spmi.c` (v6.6) | 2023 | https://github.com/torvalds/linux/blob/v6.6/include/linux/spmi.h | public (GPL) | SPMI command codes, which RFFE shares for the command subset modelled here (see 4.2) |
| R8 | Texas Instruments LM3279 datasheet (RFFE v1.10 slave) | - | https://www.ti.com/lit/ds/symlink/lm3279.pdf | public (read 2026-12) | "Data is written on the rising edge ... of the SCLK signal by both Master and Slaves. Master and Slave both read the data on the falling edge"; recognises the "broadcast Slave Address (SID) of 0000b"; Register Write `010` + A[4:0], Register Read `011`, Register 0 Write C7 = 1 + D[6:0]; read waveform: master frames, bus park, slave D7..D0 + P, bus park; "Signal not driven; pull-down only" after the bus park; "Half speed readback SCLK = 13 MHz"; VIO = asynchronous enable/reset, `PM_TRIG` PWR_MODE 01 = default settings |
| R9 | Infineon BGSX44MU18 datasheet (RFFE 2.1 slave) | - | https://www.infineon.com/assets/row/public/documents/30/49/infineon-bgsx44mu18-datasheet-en.pdf | public (read 2026-12) | "Regular read full speed or half speed up to 13 MHz (MIPI RFFE 1.10-2.x) ... Master samples data on falling edge" vs "sRead (synchronous Read) ... (MIPI 2.x feature) ... Master samples data on rising edge"; masked write is a v2.1 option; "only 7 LSBs in Reg 0 can be addressed"; reset via VIO, `PM_TRIG` or register SW_RST; `PM_TRIG` writable by broadcast/GSID writes; 32 kHz-26 MHz for every command, 26-52 MHz for writes only (v2.x) |
| R10 | US patent 10,019,406 (RFFE masked write) | - | https://patents.google.com/patent/US10019406 | public (read via Google Patents) | Extended Register Write Long: "maximum allowed byte count ... is 8 bytes"; masked write built from the reserved command range |
| R11 | SG Micro SGM11112M datasheet (RFFE slave) | - | https://www.sg-micro.com/rect/assets/1eb0a43e-6296-47f9-8e06-7e027dab9d2a/SGM11112M.pdf | public (read 2026-12) | command frames and read waveform as R8; `PM_TRIG` startup: "All registers are reset to the default" |

Not available and not used: the RFFE specification text (R1), its timing
tables, the trigger / masked-write / interrupt chapters. Section 8 lists
every statement of this summary with the public source that supports it, or
marks it unconfirmed.

## 2. Signals and electrical model

| Signal | Driven by | Notes |
| --- | --- | --- |
| `SCLK` | the (bus owner) master only [R3] | the agent's master driver generates it from the TB clock |
| `SDATA` | master during command/address/write data frames and its bus park; the addressed slave during read data frames and its bus park [R3, R4] | bidirectional |
| `VIO` | - | not modelled (no power / reset pin model) |

SDATA is push-pull with a bus keeper/weak pull-down (R2 mentions per-slave
pull-downs). In the testbench there is **no `inout`/`tri`**: every driver has
its own `*_o`/`*_oe` (`odve_rffe_if`: `m_sdata_o/oe` for the master agent,
`s_sdata_o/oe` for the slave agent; the RTL slaves have `sdata_o/sdata_oe`
ports), and `vrf/tb/top.sv` resolves the line: the enabled driver's value, or
the bus keeper's last value when nobody drives (0 after every bus park).
`oe_all` carries every enable to the monitor, which flags contention (two
enables at once).

Clocking model: the bit is launched at the SCLK rising edge and every
receiver samples it at the falling edge [R8; R4 for the master's read
data unless SREAD]; SCLK and SDATA are low when the bus is idle [R8: the
line is only held by the pull-down after a bus park, both held low before
VIO].

## 3. Sequence structure and timing

```
            SSC         command frame (13 bits)        address/data frames (9 bits each)   BPC
SCLK  ______________/~\_/~\_/~\ ... /~\_/~\_/~\_ ... _/~\_/~\ ... /~\_/~\_______________/~\______
SDATA ____/~~~~~\___< S3>< S2>...<C0>< P ><A7>...<A0>< P ><D7>...< P >                 <0 >-z--
          SSC: SDATA high then low, SCLK low        each frame MSB first, odd parity      bus park
```

- **SSC** [R3]: SDATA rises and then falls while SCLK stays low (master drives
  it high for one SCLK period, then low for one). The agent's master holds
  each level for one SCLK period (2 x `sclk_half` TB clocks). An SSC is
  unique on the bus because data only changes while SCLK is high.
- **Command frame** [R3, R5]: `SA[3:0]` (USID), `C[7:0]`, parity `P` - 13 bits.
- **Address / data frame** [R3]: 8 bits MSB first + parity.
- **Parity** [R3]: odd - the number of ones in the frame including `P` is odd.
- **Bus park cycle (BPC)** [R4]: one SCLK cycle; the current SDATA driver
  drives 0 while SCLK is high and releases SDATA at the falling edge. What
  the monitor demands of it is in "Bus park and ownership" below.
- **Write**: SSC, command frame, address frame(s), data frame(s), master BPC.
- **Read** [R4 for the hand-over; turnaround details are an **assumption**]:

```
SCLK  ... _/~\_/~\_  /~\_   /~\_/~\_ ... /~\_  /~\_
SDATA ... <A0>< P >  <0>z   <D7><D6> ... < P >  <0>z
          master     master  slave (data frames)  slave
                     BPC                          BPC
```
  The master parks the bus after its last frame; the addressed slave drives
  the data frames from the next rising edge, then parks the bus itself.
- **Half-speed read** [R8, R9]: the master may clock the readback at a
  lower SCLK rate (half speed, up to 13 MHz against 26 MHz) and still
  samples at the **falling** edge. Rising-edge sampling is a different,
  v2.x feature - Synchronous Read (sRead) [R9; R4 calls it SREAD] - which
  is **not modelled**. (Until 2026-12 the model sampled half-speed read data
  at the next rising edge, mixing the two; R9 contradicts that and it was
  changed: the master driver, the monitor and the scoreboard now take the
  falling-edge value at both rates.) Modelled as `cfg.half_speed_read`: read
  data frames at half the SCLK rate; the RTL slave needs no change (it
  reacts to edges). Whether the spec halves exactly or allows any lower
  rate: not known (R1);
  this model (**assumption**) requires every data bit period - rising edge
  to the next rising edge, the last one ending at the slave's BPC - to be
  either the command period P (full speed) or 2*P (half speed) within
  `cfg.rate_tol_pct` (10 %; in simulation the periods are whole TB clocks,
  so with P = 4 clocks only 4 and 8 pass), the same for every bit of the
  read. The intervals at the command rate around the data - the master's
  turnaround BPC before the first data bit and the slave's BPC after the
  last - are not data bit periods and are excluded. Anything else (1.25x,
  1.5x, 3x, a mix of rates, one slow bit) is an irregular read data clock.
  The scoreboard compares the bytes the monitor sampled with the ones the
  master driver returned.

### Bus park and ownership (checks of this model)

The monitor records, for every bit, the enables of all SDATA drivers
(`oe_all`) at every TB clock while SCLK is high, the value at the falling
edge and the enables after it. With `cfg.drv_lat` = 1 TB clock (the RTL
slaves oversample SCLK, so they turn their enable on one clock after a
rising edge and off one clock after a falling edge; the master switches in
the same clock as SCLK):

- **Owner of a bit**: master frames and the master's BPC - the master, for
  the whole high phase, nobody else. The slave's read data - the driver of
  the first data bit (after `drv_lat`), the same driver for every following
  bit and the slave's BPC; when the first data bit is undriven no slave
  answered (passive NRF) and every bit, the BPC included, must stay
  undriven. The scoreboard knows which case applies (`item.slv_drv` must
  be non-zero exactly for a read to a present USID without a parity error
  in its command/address frames), so an actively driven NRF and the bus
  keeper's 0 are told apart.
- **BPC violations** (counted per class in `mon.n_park[]`, a UVM_ERROR
  unless `cfg.chk_park` is cleared): `MISSING` - the owner is never enabled
  while SCLK is high (the line is only held by the bus keeper, even if that
  reads 0; an owner still enabled from the previous bit at the rising edge
  and gone before the falling edge counts as `EARLY`); `WRONG_OWNER` - any
  other driver is enabled; `EARLY` - the owner is not enabled through the
  whole high phase up to the falling edge; `LATE` - a driver of the BPC is
  still enabled `drv_lat` clocks after the falling edge. An actively driven
  BPC must be 0. This is ODVE's electrical model: the release latency
  allowed by the MIPI specification was not available (R1) and is an
  **assumption** here.

## 4. Command sequences

### 4.1 Addressing

- 4-bit USID in the command frame [R3, R5]. **USID 0 is the broadcast ID**
  [R8: "broadcast Slave Address (SID) of 0000b"; R9: broadcast writes]:
  every slave accepts a write to it; R5's "up to 15 slave devices" on one
  bus fits. That reads are never sent to USID 0 (and a slave ignores one)
  is **unconfirmed** by a public source. The monitor flags a read to USID 0
  as an error.
- Register address: 5 bits (register commands), 8 bits (extended), 16 bits
  (extended long) [R2, R5].
- Multi-byte accesses address consecutive registers [R6]. **Assumption:**
  extended addresses wrap at 8 bits, long ones at 16 bits.

### 4.2 Command codes

The command-field encodings below are the ones the Linux SPMI core uses
(R7: `SPMI_CMD_EXT_WRITE 0x00`, `EXT_READ 0x20`, `EXT_WRITEL 0x30`,
`EXT_READL 0x38`, `WRITE 0x40`, `READ 0x60`, `ZERO_WRITE 0x80`); RFFE uses the
same frame format and command set for these sequences (R5 treats "RFFE and
SPMI" Register-0 Write as the same datagram). That RFFE reuses the SPMI codes
bit for bit is an **assumption** (no public RFFE code table was found).

| Kind (`odve_rffe_kind_e`) | Command field | Frames after the command | Bytes | Source |
| --- | --- | --- | --- | --- |
| Register 0 Write | `1DDD_DDDD` | none (7 data bits in the command) | 7 bits | R2, R5, R7 |
| Register Write | `010A_AAAA` | 1 data | 1 | R2, R7 |
| Register Read | `011A_AAAA` | BPC, 1 data (slave), BPC | 1 | R2, R7 |
| Extended Register Write | `0000_BBBB` | 1 address, BC+1 data | 1..16 | R2, R7 |
| Extended Register Read | `0010_BBBB` | 1 address, BPC, BC+1 data, BPC | 1..16 | R2, R7 |
| Extended Register Write Long | `0011_0BBB` | 2 address (MSB first), BC+1 data | 1..8 | R5, R7, R10 (R2's table says "up to 16" for the write; R5 and R10 say up to 8 and the 3-bit BC field allows 8 - the agent uses 8) |
| Extended Register Read Long | `0011_1BBB` | 2 address, BPC, BC+1 data, BPC | 1..8 | R2, R7 |
| (`0001_xxxx`: masked write, other v2 codes) | - | not modelled: the RTL slave ignores them, the monitor reports "unsupported command" | | |

Register 0 Write sets register 0 to `{0, D[6:0]}`. R9 only says that the
7 LSBs of register 0 can be addressed this way; that bit 7 is cleared
(rather than kept) is **unconfirmed**.

## 5. Error and special conditions

| Condition | Model | Source |
| --- | --- | --- |
| No Response Frame (NRF) | a data frame of all zeros including parity; a slave not addressed leaves SDATA undriven (passive: the parked 0 is read), an addressed slave reading an unimplemented register drives nine zeros (active). Not a parity error. | R2, R3 |
| Parity error in the command frame | the slave ignores the sequence (reads: passive NRF) | **assumption** |
| Parity error in an address frame | the slave ignores the sequence | **assumption** |
| Parity error in a write data frame | that frame and the following ones are dropped; earlier frames are written (the RTL slave writes each frame as it arrives) | **assumption** |
| Write to an unimplemented register | ignored | **assumption** |
| SSC inside a sequence | the slaves restart on it; the monitor reports an aborted sequence | **assumption** |
| Contention, data change at the sampling edge, wrong driver of a bit, BPC missing / wrong owner / released early or late, non-zero BPC, irregular read data clock | monitor errors | model checks (3) |

### Bus reset (this model)

`rst_n` stands for the RFFE slaves' VIO reset (R8, R9, R11: registers back
to their defaults when VIO is applied); the master's `rst_n` is the same
signal. The test can assert it at any time (`base_test::bus_reset`,
`odve_rffe_if.rst_req`). The software resets (`PM_TRIG` power mode,
SW_RST, R8/R9/R11) are not modelled. What each component does with it -
ODVE's definition:

| Component | On `rst_n` low |
| --- | --- |
| RTL slave | asynchronous reset: registers 0, SDATA released, receiver idle |
| master driver | abandons the item it drives at once (SCLK low, SDATA released), hands it back with `item_done()` and `item.bus_reset` = 1 (read data meaningless, not retried) and does **not** send it on `done_port`; starts the next item 2 TB clocks after `rst_n` rises |
| slave agent | SDATA released, the sequence in progress dropped; registers cleared - MEM mode in the driver, SEQ mode through a request with `bus_reset` = 1 to the responding sequence |
| monitor | the sequence being collected is discarded: not published, no coverage sample, no protocol error (also no read-clock check), counted in `n_rst_discard`; a pending bus park release check is dropped; an item with `bus_reset` = 1 goes out on `rst_port` (after a sequence that completed before the reset). `ph` / `rst_ph` give the phase. No X/Z or contention check while `rst_n` is low. |
| scoreboard | model back to 0 for both slaves; reads not yet paired between the monitor and the master are dropped |
| coverage | only complete sequences are sampled |

### X/Z

The monitor checks SCLK, SDATA and `oe_all` with `$isunknown` at every TB
clock while `rst_n` is high, and `rst_n` itself always, before it turns them
into 2-state bits (UVM_ERROR id `RFFE_X`; `cfg.chk_x` cleared: counted in
`n_x` only). On Verilator (2-state) no X can reach it.

## 6. Timing parameters the agent models

| Knob | Default | Meaning |
| --- | --- | --- |
| `cfg.sclk_half` | 2 | TB clocks (10 ns) per SCLK half period: SCLK = 25 MHz in simulation. Must be >= 2, because the RTL slave oversamples and answers one clock after an SCLK edge. Real RFFE rates (R2: ~10 MHz typical) are not otherwise modelled. |
| `cfg.idle_halfs` | 4 | idle half periods between sequences (0 = back to back) |
| `cfg.half_speed_read` | 0 | read data frames at half rate, sampled on the next rising edge |
| `cfg.drv_lat` | 1 | TB clocks a driver may take to turn its enable on after a rising edge / off after a BPC's falling edge (monitor) |
| `cfg.rate_tol_pct` | 10 | tolerance of a read data bit period against P or 2*P (monitor) |
| `cfg.chk_park`, `cfg.chk_rate` | 1 | BPC / read data clock violations are UVM_ERRORs; cleared they are only counted (negative tests) |

No analog timing (setup/hold in ns, slew limits, VIO levels) is modelled; the
monitor's "SDATA changed at the falling edge" check is the cycle-level
equivalent of setup.

## 7. Modelled / not modelled

Modelled: SSC, command/address/data frames, odd parity on every frame,
Register 0 Write, Register Write/Read, Extended Register Write/Read (1..16),
Extended Register Write/Read Long (1..8), bus park cycle, read turnaround,
half-speed read, broadcast USID 0 for writes, NRF (active and passive),
parity-error handling in the slave, back-to-back sequences, one master with
two slaves (one RTL + RTL or slave agent).

Not modelled: multi-master operation and bus ownership hand-over (RFFE v2),
masked write and the other `0001_xxxx` codes, trigger registers
(`PM_TRIG` etc.), USID programming sequences, the standard registers
(product/manufacturer ID, `PM_TRIG`, USID register), interrupts / Synchronous
Read (v2.1+), extended clock rates, VIO / power-up behaviour, analog timing.

## 8. Public-source check (2026-12)

Each statement this model depends on, against the sources of section 1
that were actually readable. "Unconfirmed" means no readable public source
was found; the model keeps the statement as an assumption. No readable
source was found to contradict any statement except the one marked changed.

| Statement | Status | Source |
| --- | --- | --- |
| Launch at the SCLK rising edge, sample at the falling edge; idle low | confirmed | R8, R4 |
| SSC: SDATA high one SCLK period, low one, SCLK low | confirmed | R3 |
| Command frame USID[3:0] + C[7:0] + parity; 8-bit + parity frames; odd parity | confirmed | R3, R5 |
| Register Write `010`, Register Read `011`, Register 0 Write `1` + D[6:0] | confirmed | R8, R11, R5 |
| Extended / Extended Long code ranges `0000`, `0010`, `0011_0`, `0011_1`; `0001_xxxx` reserved | unconfirmed (no public RFFE code table; the SPMI codes R7) | - |
| Extended Register Write Long: up to 8 bytes | confirmed | R5, R10 (R2 says 16) |
| Bus park: drive 0 while SCLK high, release; read = master BPC, slave frames, slave BPC | confirmed | R4, R8, R11 |
| Bus park release exactly at the falling edge (`drv_lat`) | unconfirmed | - |
| USID 0 = broadcast for writes | confirmed | R8, R9 |
| Reads never addressed to USID 0 | unconfirmed | - |
| NRF = all zeros incl. parity, passive or active | confirmed | R2, R3 |
| An unimplemented register is read as NRF | confirmed (R2: invalid register -> NRF) | R2 |
| Half-speed read: slower readback clock, sampled at the falling edge | confirmed - **changed** (the model sampled at the next rising edge) | R8, R9 |
| Half speed = exactly 2x the command period | unconfirmed (R8/R9: 13 vs 26 MHz classes) | - |
| Register 0 Write clears bit 7 | unconfirmed | - |
| Consecutive registers in a burst | unconfirmed (only a search-engine excerpt of R6 says so) | - |
| Wrap at 8 / 16 bits | unconfirmed | - |
| Parity-error handling of the slave (section 5) | unconfirmed | - |
| Reset by VIO returns registers to defaults | confirmed | R8, R9, R11 |
| Rates: 32 kHz-26 MHz, 26-52 MHz writes only (v2.x); up to 15 slaves | confirmed | R9, R5 |
