"""Unit tests of the regression verdict (runlog.py) and the job resolution
(list2json.py).

    cd odve/script/regress && python3 -m unittest discover -s tests
"""
import os
import sys
import tempfile
import unittest

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
from runlog import parse_run_log, extract_error, summary_counts   # noqa: E402
from list2json import list2json                                  # noqa: E402


def summary(err=0, fatal=0, prefix="", cut=None):
    """A UVM 1.1d report summary as Verilator (prefix "") or Questa ("# ")
    logs it; `cut` drops every line from the one starting with it on."""
    lines = ["--- UVM Report Summary ---", "", "Quit count :     0 of     1",
             "** Report counts by severity", "UVM_INFO :    4", "UVM_WARNING :    0",
             f"UVM_ERROR :    {err}", f"UVM_FATAL :    {fatal}", "** Report counts by id",
             "[RNTST]     1", "[TEST_DONE]     1"]
    if cut:
        lines = lines[:next(i for i, l in enumerate(lines) if l.startswith(cut))]
    return "\n".join(prefix + l if l else prefix.rstrip() for l in lines) + "\n"


SEED = "*** ODVE_SEED: 1234\n"


class RunLogTest(unittest.TestCase):
    def setUp(self):
        self.dir = tempfile.TemporaryDirectory()

    def tearDown(self):
        self.dir.cleanup()

    def log(self, text):
        path = os.path.join(self.dir.name, "run.log")
        with open(path, "w") as f:
            f.write(text)
        return path

    def judge(self, text, rc=0):
        return parse_run_log(self.log(text), rc)

    # ------------------------------------------------------------- passing
    def test_verilator_clean_summary_passes(self):
        s = self.judge("UVM_INFO @ 0: reporter [RNTST] Running test rw_test...\n" + summary() + SEED)
        self.assertTrue(s.passed, s.reason)
        self.assertEqual((s.errors, s.fatals, s.seed), (0, 0, "1234"))

    def test_questa_clean_summary_passes(self):
        s = self.judge("# UVM_INFO @ 0: reporter [RNTST] Running test\n" + summary(prefix="# ")
                       + "# Errors: 0, Warnings: 2\n" + SEED)
        self.assertTrue(s.passed, s.reason)

    # ------------------------------------------------------------- failing counts
    def test_error_count_fails(self):
        s = self.judge("UVM_ERROR t.sv(3) @ 10: x [CHK] bad data\n" + summary(err=1) + SEED)
        self.assertFalse(s.passed)
        self.assertEqual(s.reason, "UVM_ERROR=1 UVM_FATAL=0")
        self.assertEqual(s.last_error, "UVM_ERROR t.sv(3) @ 10: x [CHK] bad data")

    def test_questa_fatal_count_fails(self):
        s = self.judge(summary(fatal=1, prefix="# "))
        self.assertFalse(s.passed)
        self.assertEqual(s.fatals, 1)

    # ------------------------------------------------------------- incomplete
    def test_only_error_counter_fails(self):
        s = self.judge(summary(cut="UVM_FATAL"))
        self.assertFalse(s.passed)
        self.assertIn("incomplete", s.reason)
        self.assertIn("UVM_FATAL", s.reason)

    def test_only_fatal_counter_fails(self):
        s = self.judge("# ** Report counts by severity\n# UVM_FATAL :    0\n")
        self.assertFalse(s.passed)
        self.assertIn("UVM_ERROR", s.reason)

    def test_bare_counters_without_header_fail(self):
        s = self.judge("UVM_ERROR :    0\nUVM_FATAL :    0\n")
        self.assertFalse(s.passed)
        self.assertIn("no UVM report summary", s.reason)

    def test_truncated_log_fails(self):
        s = self.judge("UVM_INFO @ 0: reporter [RNTST] Running test\n" + summary(cut="** Report counts by severity"))
        self.assertFalse(s.passed)
        self.assertIn("no UVM report summary", s.reason)

    def test_truncated_inside_block_fails(self):
        s = self.judge(summary(prefix="# ", cut="UVM_ERROR"))
        self.assertFalse(s.passed)
        self.assertIn("incomplete", s.reason)

    def test_empty_log_fails(self):
        self.assertFalse(self.judge("").passed)

    # ------------------------------------------------------------- several summaries
    def test_last_summary_decides(self):
        self.assertFalse(self.judge(summary() + summary(err=2)).passed)
        self.assertTrue(self.judge(summary(err=2) + summary()).passed)

    def test_earlier_complete_summary_does_not_fill_in_a_cut_one(self):
        s = self.judge(summary() + summary(cut="UVM_FATAL"))
        self.assertFalse(s.passed)
        self.assertIn("incomplete", s.reason)

    def test_summary_counts_block(self):
        self.assertIsNone(summary_counts("nothing here\n"))
        self.assertEqual(summary_counts(summary(err=3, prefix="# ")),
                         {"INFO": 4, "WARNING": 0, "ERROR": 3, "FATAL": 0})

    # ------------------------------------------------------------- tool-level errors (P1)
    def test_questa_error_line_fails_clean_summary(self):
        s = self.judge("# ** Error: (vsim-3601) Iteration limit 10000000 reached at time 5 ns.\n"
                       + summary(prefix="# ") + "# Errors: 1, Warnings: 0\n" + SEED)
        self.assertFalse(s.passed)
        self.assertIn("simulator error despite a clean UVM summary", s.reason)
        self.assertIn("vsim-3601", s.reason)

    def test_questa_assertion_fails_clean_summary(self):
        s = self.judge(summary(prefix="# ") + "# ** Error: Assertion error.\n"
                       "#    Time: 50 ns Started: 40 ns  Scope: top.a_chk File: top.sv Line: 9\n" + SEED)
        self.assertFalse(s.passed)
        self.assertIn("Assertion error", s.reason)

    def test_questa_fatal_line_fails(self):
        s = self.judge("# ** Fatal: (vsim-3421) Value -1 is out of range 0 to 15.\n" + summary(prefix="# "))
        self.assertFalse(s.passed)
        self.assertIn("** Fatal", s.reason)

    def test_verilator_timestamped_assertion_fails(self):
        s = self.judge(summary() + "[50] %Error: top.sv:9: Assertion failed in TOP.top: bad\n" + SEED)
        self.assertFalse(s.passed)
        self.assertIn("%Error: top.sv:9", s.reason)
        self.assertIn("Assertion failed", extract_error(os.path.join(self.dir.name, "run.log")))

    def test_verilator_fatal_fails(self):
        s = self.judge("%Fatal: t.sv:3: stop\n" + summary())
        self.assertFalse(s.passed)

    def test_vsim_error_tally_alone_fails(self):
        s = self.judge(summary(prefix="# ") + "# Errors: 2, Warnings: 0\n")
        self.assertFalse(s.passed)
        self.assertIn("vsim's own error count", s.reason)

    def test_warnings_and_known_lines_pass(self):
        s = self.judge("# ** Warning: (vsim-3116) Problem reading symbols from /x/linuxaloem/ld-linux.so.2 : "
                       "module was not loaded at requested address.\n"
                       "# ** Warning: Design size of 50079 statements exceeds ModelSim-Intel FPGA Starter "
                       "Edition recommended capacity.\n"
                       "%Warning-WIDTH: t.sv:1: something\n"
                       "# UVM_INFO x.sv(1) @ 0: mon [mon] 3 frames, 0 errors\n"
                       + summary(prefix="# ") + "# Errors: 0, Warnings: 2\n" + SEED)
        self.assertTrue(s.passed, s.reason)

    def test_error_text_inside_a_uvm_message_is_not_a_tool_error(self):
        s = self.judge("UVM_INFO t.sv(1) @ 0: x [X] saw ** Error: in the DUT text and %Error too\n" + summary())
        self.assertTrue(s.passed, s.reason)

    def test_benign_whitelist_is_honoured(self):
        import re
        import runlog
        runlog.BENIGN_TOOL_ERRORS.append(re.compile(r"harmless thing"))
        try:
            s = self.judge("# ** Error: harmless thing\n" + summary(prefix="# "))
            self.assertTrue(s.passed, s.reason)
        finally:
            runlog.BENIGN_TOOL_ERRORS.pop()

    # ------------------------------------------------------------- make / timeout / missing
    def test_make_failure_fails_even_with_clean_summary(self):
        s = self.judge(summary(), rc=2)
        self.assertFalse(s.passed)
        self.assertEqual(s.reason, "make exited 2")

    def test_timeout_marker_wins(self):
        s = self.judge("UVM_INFO @ 0: reporter [RNTST] Running\n" + SEED
                       + "*** ODVE_TIMEOUT: killed after 1 min (TIMEOUT=1) - simulation did not finish\n", rc=124)
        self.assertFalse(s.passed)
        self.assertTrue(s.timed_out)
        self.assertIn("killed after 1 min", s.reason)
        self.assertTrue(extract_error(os.path.join(self.dir.name, "run.log")).startswith("ODVE_TIMEOUT:"))

    def test_timeout_marker_wins_over_a_clean_summary(self):
        s = self.judge(summary() + "*** ODVE_TIMEOUT: killed after 1 min\n", rc=0)
        self.assertFalse(s.passed)
        self.assertTrue(s.timed_out)

    def test_missing_log(self):
        path = os.path.join(self.dir.name, "nope", "run.log")
        s = parse_run_log(path, 0)
        self.assertFalse(s.passed)
        self.assertIn("no run.log", s.reason)
        self.assertIn("make exited 2", parse_run_log(path, 2).reason)


class ResolveTest(unittest.TestCase):
    def data(self, *entries):
        return list2json().convert2j(list(entries))

    def test_ropts_run_dir_is_the_effective_one(self):
        l2j = list2json()
        d = l2j.convert2j(["a : TESTNAME=t"])
        self.assertEqual(l2j.resolve(d, "RUN_DIR=other"), {"a": "other"})
        self.assertEqual(l2j.gencmd(d, "RUN_DIR=other"),
                         ["make run RUN_DIR=a TESTNAME=t RUN_DIR=other"])

    def test_entry_run_dir(self):
        l2j = list2json()
        self.assertEqual(l2j.resolve(l2j.convert2j(["a : TESTNAME=t RUN_DIR=x", "b : TESTNAME=t"])),
                         {"a": "x", "b": "b"})

    def test_ropts_run_dir_collides_for_several_entries(self):
        l2j = list2json()
        with self.assertRaisesRegex(ValueError, "RUN_DIR=other"):
            l2j.resolve(l2j.convert2j(["a : TESTNAME=t", "b : TESTNAME=u"]), "RUN_DIR=other")

    def test_entry_run_dir_collides_with_a_name(self):
        l2j = list2json()
        with self.assertRaisesRegex(ValueError, "'a', 'b'"):
            l2j.resolve(l2j.convert2j(["a : TESTNAME=t", "b : TESTNAME=u RUN_DIR=./a"]))

    def test_per_entry_comp_dir_rejected(self):
        l2j = list2json()
        with self.assertRaisesRegex(ValueError, "COMP_DIR=d2"):
            l2j.resolve(l2j.convert2j(["a : TESTNAME=t COMP_DIR=d2"]))
        # with -ropts' COMP_DIR last on every command, compile and runs agree
        l2j = list2json()
        self.assertEqual(l2j.resolve(l2j.convert2j(["a : TESTNAME=t COMP_DIR=d2"]), "COMP_DIR=b2"), {"a": "a"})

    def test_run_opts_append_is_not_a_run_dir(self):
        self.assertIsNone(list2json.last_var("RUN_OPTS+=+RUN_DIR=x", "RUN_DIR"))


if __name__ == "__main__":
    unittest.main()
