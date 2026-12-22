# PMBus agent - requirements

Spec references are to PMBus 1.3.1 Part II (see `spec.md`). Runs are the
16 entries of `vrf/work/rlist/submit.list`: `<test>` against the RTL device,
`_mem` / `_seq` against the slave agent. "Rejected by" names the checker
that fails a wrong implementation.

| ID | Requirement | Spec | Verified by |
| --- | --- | --- | --- |
| REQ-PMB-001 | Every command is sent with the SMBus protocol of its Table 31 transaction type and starts with a write address; the monitor flags other protocols and messages that start with a read (PMB_PROTO). | 5.4.1, Table 31, 10.9.1 | every run (monitor check); `pmbus_fault_test` provokes it twice and requires exactly 2 flags |
| REQ-PMB-002 | PMBUS_REVISION reads 33h (Part I 1.3, Part II 1.3). | 22.1 Table 27 | `pmbus_basic_test` (with and without PEC) |
| REQ-PMB-003 | CAPABILITY reads 90h (PEC, 100 kHz, SMBALERT#). | 11.12 | `pmbus_basic_test`, `pmbus_pec_test` |
| REQ-PMB-004 | PAGE selects the output: OPERATION, ON_OFF_CONFIG, VOUT_COMMAND, STATUS, READ_VOUT/IOUT per page; PAGE reads back. | 11.10 | `pmbus_page_test` (dut, seq), `pmbus_basic_test`, `pmbus_rand_test`; scoreboard per-page model; cross `x_paged_page` |
| REQ-PMB-005 | OPERATION bit 7 turns the output on/off; STATUS OFF follows. | 12.1.1, 17.1 | `pmbus_basic_test`, `pmbus_page_test` |
| REQ-PMB-006 | ON_OFF_CONFIG bits 4/3 decide whether OPERATION is needed; reserved bits [7:5] are invalid data. | 12.2 Table 10 | `pmbus_basic_test`, `pmbus_page_test`, `pmbus_fault_test` |
| REQ-PMB-007 | VOUT_MODE reads the ULINEAR16 mode and exponent; a write to the fixed VOUT_MODE is rejected as invalid data. | 8.3.1 Table 2 | `pmbus_basic_test`, `pmbus_fault_test` |
| REQ-PMB-008 | VOUT_COMMAND / READ_VOUT in ULINEAR16 (V * 2^N, N from VOUT_MODE); host and monitor decode the value. | 8.4.1.1, 13.2, 18.4 | `pmbus_basic_test` (1.2 V, 1.8 V within 1 LSB), `pmbus_page_test`, `pmbus_rand_test`; `cp_vbin` |
| REQ-PMB-009 | READ_IOUT in LINEAR11 (Y * 2^N); encode/decode helpers. | 7.3, 18.5 | `pmbus_basic_test` (2.5 A, 1.25 A, 0 A; helper checks incl. negative values) |
| REQ-PMB-010 | STATUS_BYTE (OFF, CML) and STATUS_WORD (+ PG_STATUS#) reflect state; OFF/PG_STATUS# always current. | 17.1, 17.2, 10.2.3 | `pmbus_basic_test`, `pmbus_page_test`, `pmbus_fault_test`; scoreboard compares every status read |
| REQ-PMB-011 | Unsupported command codes (a manufacturer code, a Table 31 code the device lacks, written or read) and data to read-only codes are NACKed and set STATUS_CML bit 7. | 10.9.2 | `pmbus_fault_test` (dut, mem, seq), `pmbus_rand_test`; `cp_cmd.unsupported`, `cp_cml.cmd_err` |
| REQ-PMB-012 | A wrong PEC is NACKed, the command is not executed, STATUS_CML bit 5 is set. | 10.8.1 | `pmbus_pec_test` (dut, seq): 6 write commands; after each the addressed register (PAGE, OPERATION, ON_OFF_CONFIG, VOUT_COMMAND/READ_VOUT, STATUS_CML) is read back unchanged, and a CLEAR_FAULTS with a wrong PEC must leave an earlier fault bit set (CML 60h). Rejected by: the test's read-backs and CML values, the scoreboard (commits only error-free writes), the monitor's SMB_PEC count = injected. |
| REQ-PMB-013 | Invalid data (PAGE 2/9/FFh, OPERATION with margining, ON_OFF_CONFIG reserved bits, VOUT_MODE write) is not executed and sets STATUS_CML bit 6. | 10.9.3, 12.1.7, 12.2 | `pmbus_fault_test` (OPERATION, ON_OFF_CONFIG, VOUT_MODE, PAGE read back unchanged after each rejected write), `pmbus_page_test`, `pmbus_rand_test`; scoreboard models every write; `cp_cml.data_err` |
| REQ-PMB-014 | Too many bytes written: NACK, not executed, bit 6; reading past the PEC: FFh for every further byte however long the host ACKs, bit 1; a message starting with a read: FFh, bit 1; a read of the send-only CLEAR_FAULTS: bit 7. | 10.8.5, 10.8.6, 10.9.1 | `pmbus_fault_test` (dut, mem, seq): over-reads of 1, 3, 255, 256, 257 and 512 bytes past the PEC of PMBUS_REVISION, each followed by STATUS_CML = 02h, STATUS_BYTE.CML, SMBALERT#, its release (ARA or CLEAR_FAULTS) and a normal read. Rejected by: the test (33h, good PEC, every excess byte FFh) and the scoreboard in every run (data, the device's PEC against the CRC of the message, FFh after the PEC, after the ARA answer and after a read at START). Mutation-checked: the previous engine (8-bit counters) returns 33h again 256 bytes in and fails with 18 UVM_ERRORs. |
| REQ-PMB-015 | Writing 1s to STATUS_CML clears exactly those bits; CLEAR_FAULTS clears all and releases SMBALERT#; a CLEAR_FAULTS with a wrong PEC clears nothing; STATUS_BYTE.CML follows STATUS_CML. | 10.2.4, 10.2.5.1, 15.1 | `pmbus_fault_test`, `pmbus_page_test`, `pmbus_pec_test` |
| REQ-PMB-016 | Every communication fault notifies the host by SMBALERT#; the ARA read returns the device address and releases it. | 10.2.2, 10.6.1, SMBus A.2 | `pmbus_fault_test`; scoreboard compares SMBALERT# after every message in every run; `cp_alert` |
| REQ-PMB-017 | Every command works with and without PEC. | 10.8.1, SMBus 6.4 | `pmbus_basic_test` (both passes), `pmbus_pec_test`, `pmbus_rand_test`; `cp_pec` |
| REQ-PMB-018 | Both roles: host against the RTL device and against the slave agent in MEM and SEQ mode. | - | `_mem` / `_seq` runs |
| REQ-PMB-019 | PAGE FFh, group command, ZONE, PAGE_PLUS, STORE/RESTORE, fault limits and responses, DIRECT/VID/IEEE formats, BUSY, CONTROL pin. | 4.3, 4.4, 10.5, 10.8.7, 11.x | not verified (not modelled) |
| REQ-PMB-020 | A bus reset (rst_n) in the middle of a command - inside the address, the command code, a data byte, the host's PEC, at the command's acknowledge, inside a data byte the device sends - drops the command (host item `rst_drop`), releases SMBCLK/SMBDAT/SMBALERT# while reset is low, reports nothing of it (no protocol error), and returns the device to the profile's reset values: PAGE 0, OPERATION 00h, ON_OFF_CONFIG 18h, VOUT_COMMAND 0200h/0333h, STATUS_CML 00h, STATUS_BYTE 40h (OFF only), SMBALERT# released; the monitor's tracked PAGE is 0 again; normal commands work after it. | profile (spec.md "Device profile"); Part II 10.2.4 "or power" | `pmbus_reset_test` (dut, mem, seq): 6 resets, each after moving the device to PAGE 1 with changed per-page values and a CML fault. Rejected by: the test's read-back of every reset value on both pages, the scoreboard (`reset_model()` on rst_n, then every read compared), the counts dropped = discarded = scoreboard resets = 6, the release check during reset, the monitor's `page`. Mutation-checked: an RTL device whose PAGE survives the reset fails (the scoreboard: PAGE read 01h, expected 00h). |

SMBus-level behaviour underneath (timeouts, ARA, PEC arithmetic, every
protocol) is verified by the smbus agent's own requirements (`../smbus/doc/req.md`).

## Traceability: requirement -> submit runs

| Requirement | Runs |
| --- | --- |
| REQ-PMB-001 | all 16 (monitor), pmbus_fault, pmbus_fault_mem, pmbus_fault_seq (injected) |
| REQ-PMB-002, 003, 005, 006, 008, 009, 010, 017 | pmbus_basic, pmbus_basic_mem, pmbus_basic_seq (+ pmbus_rand*, pmbus_page*, pmbus_pec*) |
| REQ-PMB-004 | pmbus_page, pmbus_page_seq, pmbus_basic*, pmbus_rand* |
| REQ-PMB-007, 011, 013, 014, 015, 016 | pmbus_fault, pmbus_fault_mem, pmbus_fault_seq (+ pmbus_page*, pmbus_rand*; 015 also pmbus_pec*) |
| REQ-PMB-012 | pmbus_pec, pmbus_pec_seq |
| REQ-PMB-018 | the `_mem` and `_seq` runs |
| REQ-PMB-019 | not verified |
| REQ-PMB-020 | pmbus_reset, pmbus_reset_mem, pmbus_reset_seq |

19 requirements verified, 1 not verified.

## Known gaps

- The PMBus device is one specific two-page implementation; the scoreboard
  models that device, not every behaviour Part II allows. `spec.md` "Device
  profile" now states which behaviour is PMBus 1.3.1 and which is this
  profile's choice, and which files describe the profile; a second profile
  is not provided.
- X/Z: the PMBus monitor samples no pins; the 4-state checks are those of
  the i2c (SMBCLK/SMBDAT) and smbus (SMBALERT#) monitors underneath,
  verified by the X/Z tests of those two agents (their `xz` runs).
- `force_proto` messages (a command sent with another protocol) bypass the
  host's own PEC check; their response is checked by the scoreboard only.
