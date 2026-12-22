# SMBus agent - requirements

Spec references are to SMBus 3.3 (see `spec.md`). Runs are entries of
`vrf/work/rlist/submit.list` (23, all on both simulators): `<test>` against
the RTL device, `_mem` / `_seq` against the slave agent. "Rejected by"
names the checker that fails a wrong implementation.

| ID | Requirement | Spec | Verified by |
| --- | --- | --- | --- |
| REQ-SMB-001 | Messages are carried by the I2C layer (START, Sr, STOP, ACK/NACK, 7-bit address); the smbus monitor decodes the i2c monitor's transfers. | 5, 6.5 | every run; the i2c monitor's checks stay active underneath |
| REQ-SMB-002 | Quick Command, both R/W# values; the device takes the R/W# bit as the command. | 6.5.1 | `smbus_proto_test` (STATUS.QUICK read back after each), `smbus_rand_test`; `cp_proto.quick_w/quick_r` |
| REQ-SMB-003 | Send Byte. | 6.5.2 | `smbus_proto_test`, `smbus_alert_test`, `smbus_rand_test`; `cp_proto.send_byte` |
| REQ-SMB-004 | Receive Byte. | 6.5.3 | `smbus_proto_test` and every STATUS read; `cp_proto.recv_byte` |
| REQ-SMB-005 | Write Byte and Write Word (low byte first). | 6.5.4 | `smbus_proto_test`, `smbus_rand_test`; scoreboard register model |
| REQ-SMB-006 | Read Byte and Read Word: command, repeated START, read; the host NACKs the last byte. | 6.5.5 | `smbus_proto_test`, `smbus_rand_test`; scoreboard data check |
| REQ-SMB-007 | Process Call: word written, word returned in the same message. | 6.5.6 | `smbus_proto_test`, `smbus_rand_test`; scoreboard (inverted word) |
| REQ-SMB-008 | Block Write / Block Read with a byte count 0..32 that excludes the PEC. | 6.5.7 | `smbus_proto_test` (0, 1, 5, 32), `smbus_rand_test`; `cp_nw`, `cp_count` |
| REQ-SMB-009 | Block Write-Block Read Process Call (M written, N returned). | 6.5.8 | `smbus_proto_test` (M = 4, 0), `smbus_rand_test` |
| REQ-SMB-010 | PEC generation: CRC-8 (x^8+x^2+x+1) over all bytes from the START, addresses included; the host appends it to writes, the device to reads. | 6.4 | `smbus_pec_test`: fixed known answers computed outside the TB (check value "123456789" -> F4h; Write Word 3Ah/11h/1234h -> 70h; Read Word -> 14h) against the SV helper `odve_smbus_pec`, the PEC the host sends (and the device must ACK) and the PEC the device returns. Every PEC message of every run: the scoreboard recomputes the PEC with its **own** CRC-8 (table driven, the table built at start-up by polynomial long division - not the bit-serial helper the host, the monitor and the device model share - and checked at start-up against 7 known answers computed in Python, `uvm_fatal` on a mismatch), compares the monitor's verdict with it and uses its own verdict for the write decisions. Rejected by: the scoreboard (a helper error shared by host, monitor and model no longer goes unnoticed), the known answers. `cp_pec_ok.good` (sampled only with a PEC). |
| REQ-SMB-011 | PEC checking: a wrong PEC from the host is NACKed by the device and the message is not processed; a wrong PEC from the device is detected by host, monitor and scoreboard. | 6.4.1 | `smbus_pec_test` (dut, mem, seq): 4 write protocols with a wrong PEC, read-back unchanged, STATUS.PEC_ERR; device-side corruption in mem/seq on all 7 read protocols with a PEC (Receive Byte, Read Byte, Read Word, Process Call, Block Read, Block Process Call, ARA); injected count = monitor flags (SMB_PEC) = scoreboard flags (SCB_PEC, own CRC) |
| REQ-SMB-012 | Every protocol except Quick Command works with and without PEC (Quick Command has no PEC variant; Host Notify is not modelled), and every outcome a device can give happens per protocol, direction and PEC presence. | 6.4 | `smbus_proto_test` (both passes; Quick Command without PEC in both), `smbus_rand_test` (50 %), `smbus_pec_test`, `smbus_err_test`, `smbus_alert_test`; cross `x_proto_pec` (Quick Command x PEC ignored) and the cross `x_proto_dir_pec_outcome` of `odve_smbus_msg_cg` (protocol x direction x PEC present x outcome ok/NACK/PEC wrong; impossible combinations illegal - e.g. Quick Command with PEC, a write protocol with a read part, a wrong PEC without a PEC - and combinations no compliant device gives ignored, each with its reason in the covergroup): 42 goal bins, 100 % over submit. Rejected by: the scoreboard's data / ACK checks and the monitor's SMB_PEC check on each PEC variant; an illegal cross bin hit is a UVM error. |
| REQ-SMB-013 | SMBALERT#: the device asserts it (SET_ALERT, errors); only an alerting device ACKs the ARA and returns its address in the 7 MSBs; it releases SMBALERT# after that byte is read; CLEAR_STATUS releases it. | A.2 Fig. 65 | `smbus_alert_test` (dut, seq), `smbus_pec_test`, `smbus_rand_test`; scoreboard compares SMBALERT# after every message; `cp_alert`, `cp_proto.ara` |
| REQ-SMB-014 | ARA read with PEC. | A.2 Fig. 66 | `smbus_alert_test`, `smbus_pec_test` |
| REQ-SMB-015 | Clock-low timeout: after SMBCLK low longer than tTIMEOUT (scaled 600 cycles) the device releases the bus and resets (before tTIMEOUT,MAX, monitor check SMB_TIMEOUT) and drops the message; a low phase below tTIMEOUT,MIN does not reset it. | 4.2.2, Table 2 note 3 | `smbus_timeout_test` (dut, mem, seq): writes and reads timed out, STATUS.TMO, read-back unchanged, 300-cycle hold without reset, monitor counts exactly 2 timeouts; `cp_timeout` |
| REQ-SMB-016 | Unsupported command codes (written or read) and block counts above the device's limit (Block Write and Block Write-Block Read Process Call) are NACKed and flagged in STATUS; reading a write-only code is flagged; an absent address is acknowledged by nobody. | 6.5 ("results ... undefined", device definition), I2C 3.1.6 #3 | `smbus_err_test` (dut, mem), `smbus_alert_test`; scoreboard ACK prediction; `cp_ack.nack`, `cp_proto.unknown`, NACK bins of `x_proto_dir_pec_outcome` |
| REQ-SMB-017 | A write is carried out only when the message is complete and error free (a short message is ignored without error). | PMBus Part II 10.8.4 (device definition) | `smbus_err_test`, `smbus_pec_test`, `smbus_timeout_test`; scoreboard commits only complete messages |
| REQ-SMB-018 | Cumulative device clock stretching per message stays within tLOW:SEXT. | 4.2.3/4.2.4 | monitor SMB_SEXT check active in every run; nothing stretches (passive only) |
| REQ-SMB-019 | Both roles: host against the RTL device and against the slave agent in MEM and SEQ mode. | - | `_mem` / `_seq` runs |
| REQ-SMB-020 | Host Notify, Write/Read 32/64, ARP, multi-master arbitration, tLOW:MEXT, SMBDAT low timeout. | 6.5.9-6.5.13, 6.6, 4.2.5 | not verified (not modelled) |
| REQ-SMB-021 | Reading past the PEC: the device sends FFh for every further byte while the host keeps ACKing, however many (no counter wraps back into the response); nothing else changes. | PMBus Part II 10.8.6 (shared engine) | `smbus_overread_test` (dut, mem): 3, 255, 256, 257, 512 bytes past the PEC of a Read Byte, long over-reads of Read Word, Block Read, Process Call, Receive Byte; STATUS still 80h, SMBALERT# released, normal reads afterwards. Rejected by: the test (every excess byte) and the scoreboard (`rd_excess` = FFh, in every run). Mutation-checked: the previous engine (8-bit `rcnt`/`ntx` wrapping) fails with 52 UVM_ERRORs (register data again 256 bytes into the response). |

| REQ-SMB-022 | A bus reset (rst_n) in the middle of a message - inside the address byte, the command code, a written data byte, the host's PEC, at the device's acknowledge of the command code, inside a data byte and inside the PEC the device sends - drops the message (host item `rst_drop`), releases SMBCLK, SMBDAT and SMBALERT# while reset is low, reports nothing of it (no protocol or PEC error, no coverage), and returns the device to its reset state (every register 0, block empty, STATUS 80h, SMBALERT# released); normal messages work after it. | device definition (rst_n) | `smbus_reset_test` (dut, mem, seq): 7 resets, each after loading every register, a block and SET_ALERT. Rejected by: the test's read-back of every register, STATUS and SMBALERT#, the scoreboard (`reset_model()` on rst_n, then every read compared), the counts dropped = discarded = scoreboard resets = 7, the release check during reset. |
| REQ-SMB-023 | X/Z on SMBALERT# (or an X on the RTL device's alert enable) is flagged by the smbus monitor (SMB_XZ), X/Z on SMBCLK/SMBDAT by the i2c monitor underneath (I2C_XZ). | - (4-state hygiene) | `smbus_xz_test` (dut, seq; ModelSim): 1 unknown on SMBDAT, an X and a Z-enable on SMBALERT#, injected = flagged per monitor; on Verilator (2-state) the injection is skipped and reported. |

## Traceability: requirement -> submit runs

| Requirement | Runs |
| --- | --- |
| REQ-SMB-001 | all 23 |
| REQ-SMB-002..009, 012 | smbus_proto, smbus_proto_mem, smbus_proto_seq, smbus_rand, smbus_rand_mem, smbus_rand_seq (012 cross: + smbus_pec*, smbus_err*, smbus_alert*) |
| REQ-SMB-010 | smbus_pec, smbus_pec_mem, smbus_pec_seq (known answers), + every run with PEC traffic |
| REQ-SMB-011 | smbus_pec, smbus_pec_mem, smbus_pec_seq |
| REQ-SMB-013, 014 | smbus_alert, smbus_alert_seq, smbus_pec*, smbus_rand* |
| REQ-SMB-015 | smbus_timeout, smbus_timeout_mem, smbus_timeout_seq |
| REQ-SMB-016, 017 | smbus_err, smbus_err_mem, smbus_pec*, smbus_timeout* |
| REQ-SMB-018 | all 23 (passive) |
| REQ-SMB-019 | the `_mem` and `_seq` runs |
| REQ-SMB-020 | not verified |
| REQ-SMB-021 | smbus_overread, smbus_overread_mem |
| REQ-SMB-022 | smbus_reset, smbus_reset_mem, smbus_reset_seq |
| REQ-SMB-023 | smbus_xz, smbus_xz_seq (ModelSim; skipped on Verilator) |

22 requirements verified (1 passively, 1 on ModelSim only), 1 not verified.

## Known gaps

- Messages that end early (`complete = 0`: aborted, timed out, a short
  write) are counted (`n_short`) but not reported as errors. A short
  *read* is now checked for the bytes that did arrive; a short *write* is
  dropped by the device (REQ-SMB-017), so there is nothing to compare.
- The bad-PEC outcome on reads is only reachable against the slave agent
  (`bad_rd_pec`); the RTL device never sends a wrong PEC. The cross reaches
  100 % only over the whole submit list (dut + mem + seq runs merged).
- The PEC helper is still shared by host, monitor and device model; the
  scoreboard is now independent of it (own table, own known answers).
- The SMBus coverage model compiled here also contains the i2c agent's
  `odve_i2c_cg` (the transport's monitor samples it); its 10-bit, general
  call and abort bins are never hit on an SMBus, so the model total stays
  below 100 % although both SMBus groups are complete.
