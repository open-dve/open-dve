`ifndef ODVE_SMBUS_AGENT_PKG
`define ODVE_SMBUS_AGENT_PKG
package odve_smbus_agent_pkg;
    `include "uvm_macros.svh"
    `include "odve_macro.sv"
    import uvm_pkg::*;
    import odve_rand_pkg::*;
    import odve_i2c_item_pkg::*;
    import odve_i2c_agent_pkg::*;
    import odve_i2c_seq_lib_pkg::*;     // odve_i2c_item_seq: the master driver's transport
    import odve_smbus_item_pkg::*;

    typedef enum { ODVE_SMBUS_MASTER, ODVE_SMBUS_SLAVE }    odve_smbus_role_e;
    typedef enum { ODVE_SMBUS_SLV_MEM, ODVE_SMBUS_SLV_SEQ } odve_smbus_slv_mode_e;

    // Functional coverage of the SMBus messages (doc/fcov-plan.md 4.1),
    // sampled by the monitor once per message.
    //   proto    odve_smbus_proto_e     pec/pec_ok  a PEC byte / it matched (pec_ok
    //                                    sampled only when there is a PEC: Quick
    //                                    Command and PEC-less messages prove nothing)
    //   ack      every byte ACKed       count       block read byte count
    //   timeout  SCL low >= tTIMEOUT    alert       SMBALERT# low at the end
    //   nw       data bytes written (block write length)
`ifdef ODVE_COV_NATIVE
    covergroup odve_smbus_cg with function sample(int proto, bit pec, bit pec_ok, bit ack, int count, bit timeout, bit alert, int nw);
        cp_proto: coverpoint proto {
            bins quick_w = {0}; bins quick_r = {1}; bins send_byte = {2}; bins recv_byte = {3};
            bins write_byte = {4}; bins read_byte = {5}; bins write_word = {6}; bins read_word = {7};
            bins proc_call = {8}; bins block_write = {9}; bins block_read = {10}; bins block_proc_call = {11};
            bins ara = {12}; bins unknown = {13};
        }
        cp_pec:     coverpoint pec     { bins no = {0}; bins yes = {1}; }
        cp_pec_ok:  coverpoint pec_ok iff (pec) { bins bad = {0}; bins good = {1}; }
        cp_ack:     coverpoint ack     { bins nack = {0}; bins ack = {1}; }
        cp_count:   coverpoint count   { bins zero = {0}; bins one = {1}; bins mid = {[2:31]}; bins max = {32}; }
        cp_nw:      coverpoint nw      { bins zero = {0}; bins one = {1}; bins two = {2}; bins mid = {[3:31]}; bins max = {32}; }
        cp_timeout: coverpoint timeout { bins none = {0}; bins timeout = {1}; }
        cp_alert:   coverpoint alert   { bins idle = {0}; bins asserted = {1}; }
        x_proto_pec: cross cp_proto, cp_pec {
            ignore_bins quick   = binsof(cp_proto.quick_w) && binsof(cp_pec.yes);
            ignore_bins quick_r = binsof(cp_proto.quick_r) && binsof(cp_pec.yes);
            ignore_bins unk     = binsof(cp_proto.unknown) && binsof(cp_pec.yes);
        }
    endgroup

    // Every message by protocol x direction x PEC on the bus x outcome
    // (sampled by the monitor once per message, next to odve_smbus_cg):
    //   dir      0 the message ends with a write (the host sends the last byte
    //            and the PEC), 1 it has a read part (the device sends the PEC)
    //   pec      a PEC byte was transferred
    //   outcome  0 ok, 1 NACKed (address or a data byte; no PEC fault),
    //            2 PEC wrong (on a write the device NACKs it too), 3 cut short
    //            (timeout, START/STOP inside a byte, shorter than the
    //            protocol) - not part of this cross (ignored at the point)
    // Illegal: what the monitor's decode cannot produce (a hit is a decode
    // bug). Ignored: legal on an SMBus, but no device that follows 6.4/6.5
    // with this TB's command set gives it - a device NACKs only an address,
    // an unsupported code, a byte count above 32 or a wrong PEC; any NACK
    // ends the write, so no PEC follows it; a NACKed address is a Quick
    // Command (or ARA) on the bus; a process call without its read part is
    // cut short. (A PMBus device NACKs data to read-only codes too: in the
    // pmbus TB those hits land in ignored bins.)
    covergroup odve_smbus_msg_cg with function sample(int proto, int dir, bit pec, int outcome);
        cp_m_proto: coverpoint proto {
            bins quick_w = {0}; bins quick_r = {1}; bins send_byte = {2}; bins recv_byte = {3};
            bins write_byte = {4}; bins read_byte = {5}; bins write_word = {6}; bins read_word = {7};
            bins proc_call = {8}; bins block_write = {9}; bins block_read = {10}; bins block_proc_call = {11};
            bins ara = {12}; bins unknown = {13};
        }
        cp_m_dir:     coverpoint dir     { bins wr = {0}; bins rd = {1}; }
        cp_m_pec:     coverpoint pec     { bins no = {0}; bins yes = {1}; }
        cp_m_outcome: coverpoint outcome { bins ok = {0}; bins nack = {1}; bins pec_bad = {2}; ignore_bins cut = {3}; }
        x_proto_dir_pec_outcome: cross cp_m_proto, cp_m_dir, cp_m_pec, cp_m_outcome {
            illegal_bins wr_proto_rd = (binsof(cp_m_proto.quick_w) || binsof(cp_m_proto.send_byte) || binsof(cp_m_proto.write_byte)
                                        || binsof(cp_m_proto.write_word) || binsof(cp_m_proto.block_write)) && binsof(cp_m_dir.rd);
            illegal_bins rd_proto_wr = (binsof(cp_m_proto.quick_r) || binsof(cp_m_proto.recv_byte) || binsof(cp_m_proto.read_byte)
                                        || binsof(cp_m_proto.read_word) || binsof(cp_m_proto.block_read) || binsof(cp_m_proto.ara)) && binsof(cp_m_dir.wr);
            illegal_bins pec_no_place = (binsof(cp_m_proto.quick_w) || binsof(cp_m_proto.quick_r) || binsof(cp_m_proto.unknown)) && binsof(cp_m_pec.yes);
            illegal_bins bad_no_pec   = binsof(cp_m_pec.no) && binsof(cp_m_outcome.pec_bad);
            ignore_bins nack_then_pec = binsof(cp_m_pec.yes) && binsof(cp_m_outcome.nack);
            ignore_bins rd_nack_data  = binsof(cp_m_dir.rd) && binsof(cp_m_outcome.nack) && !(binsof(cp_m_proto.quick_r) || binsof(cp_m_proto.ara));
            ignore_bins wr_nack_known = binsof(cp_m_outcome.nack) && (binsof(cp_m_proto.send_byte) || binsof(cp_m_proto.write_byte)
                                        || binsof(cp_m_proto.write_word) || binsof(cp_m_proto.proc_call));
            ignore_bins call_wr_only  = (binsof(cp_m_proto.proc_call) || binsof(cp_m_proto.block_proc_call)) && binsof(cp_m_dir.wr) && !binsof(cp_m_outcome.nack);
            ignore_bins unknown_wr_ok = binsof(cp_m_proto.unknown) && binsof(cp_m_dir.wr) && binsof(cp_m_outcome.ok);
        }
    endgroup
`endif

    typedef class odve_smbus_dev_model;
    `include "odve_smbus_cfg.sv"
    `include "slv/odve_smbus_dev_model.sv"
    `include "mon/odve_smbus_mon.sv"
    `include "mst/odve_smbus_mst_drv.sv"
    `include "odve_smbus_sqr.sv"
    `include "odve_smbus_agent.sv"
endpackage
`endif
