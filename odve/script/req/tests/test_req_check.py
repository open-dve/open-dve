"""Unit tests of req_check.py.

    cd odve/script/req && python3 -m unittest discover -s tests
"""
import io
import os
import sys
import tempfile
import unittest

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
import req_check as rc   # noqa: E402

SUBMIT = """xyz_basic     : TESTNAME=basic_test
xyz_basic_mem : TESTNAME=basic_test RUN_OPTS+=+xyz_slave=mem
xyz_basic_seq : TESTNAME=basic_test RUN_OPTS+=+xyz_slave=seq
xyz_err       : TESTNAME=err_test
xyz_std_w16   : TESTNAME=basic_test
xyz_std_w24   : TESTNAME=basic_test
"""
TESTS = "class basic_test extends base_test;\nendclass\nclass err_test extends base_test;\nendclass\n"

REQ = """# XYZ agent - requirements and traceability

Runs are `xyz_<x>` against the DUT and `xyz_<x>_mem` with `+xyz_slave=mem`; coverage `xyz_cg`.

| ID | Requirement | Spec | Verified by |
| --- | --- | --- | --- |
| REQ-XYZ-001 | A thing. | 1 | `basic_test` (`xyz_basic`, `_mem`) |
| REQ-XYZ-002 | Another. | 2 | `err_test`; passive monitor check only |
| REQ-XYZ-003 | Widths. | 3 | `xyz_std_w16`, `_w24` |
| REQ-XYZ-004 | Not modelled. | 4 | not verified |

**REQ-XYZ-005** A bold one.
Verified: `xyz_basic_seq`.

## Traceability: requirement -> submit runs

| Requirement | Runs |
| --- | --- |
| REQ-XYZ-001, 003 | xyz_basic, _mem/_seq; xyz_std_* |
| 002 | xyz_err |
| 004-005 | the `_seq` runs |
"""


class ReqCheckTest(unittest.TestCase):
    def setUp(self):
        self.d = tempfile.TemporaryDirectory()
        self.agent = os.path.join(self.d.name, "xyz")
        for sub in ("doc", "vrf/work/rlist", "vrf/tb/tests"):
            os.makedirs(os.path.join(self.agent, sub))
        self.write("vrf/work/rlist/submit.list", SUBMIT)
        self.write("vrf/tb/tests/tests.sv", TESTS)

    def tearDown(self):
        self.d.cleanup()

    def write(self, rel, text):
        with open(os.path.join(self.agent, rel), "w") as f:
            f.write(text)

    def check(self, req):
        self.write("doc/req.md", req)
        out = io.StringIO()
        n = rc.check_agent(self.agent, out)
        return n, out.getvalue()

    def test_clean_document(self):
        n, text = self.check(REQ)
        self.assertEqual(n, 0, text)
        self.assertIn("5 requirements, 5 traced, 1 unverified, 1 partly verified", text)
        self.assertIn("unverified: REQ-XYZ-004", text)
        self.assertIn("partly verified: REQ-XYZ-002", text)

    def test_duplicate_id(self):
        n, text = self.check(REQ.replace("| REQ-XYZ-003 | Widths.", "| REQ-XYZ-002 | Widths."))
        self.assertIn("E1 REQ-XYZ-002 defined again", text)

    def test_untraced_requirement(self):
        n, text = self.check(REQ.replace("| REQ-XYZ-001, 003 |", "| REQ-XYZ-001 |"))
        self.assertIn("E2 REQ-XYZ-003 is not in the traceability section", text)

    def test_untraced_but_unverified_is_a_note(self):
        n, text = self.check(REQ.replace("| 004-005 |", "| 005 |"))
        self.assertEqual(n, 0, text)
        self.assertIn("absent from the traceability section (allowed): REQ-XYZ-004", text)

    def test_undefined_and_foreign_ids(self):
        n, text = self.check(REQ.replace("| 002 | xyz_err |", "| 002, 009, REQ-ABC-001 | xyz_err |"))
        self.assertIn("E3 REQ-XYZ-009 is not defined", text)
        self.assertIn("E3 REQ-ABC-001: another agent's id", text)

    def test_missing_run_and_test(self):
        n, text = self.check(REQ.replace("| 002 | xyz_err |", "| 002 | xyz_err, xyz_gone, xyz_nope*; `gone_test` |"))
        self.assertIn("E4 run xyz_gone is not in submit.list", text)
        self.assertIn("E4 run xyz_nope* is not in submit.list", text)
        self.assertIn("E5 test class gone_test does not exist", text)

    def test_submit_testname_must_exist(self):
        self.write("vrf/work/rlist/submit.list", SUBMIT + "xyz_x : TESTNAME=missing_test\n")
        n, text = self.check(REQ)
        self.assertIn("E6 xyz_x: TESTNAME=missing_test", text)

    def test_matrix_and_run_per_row_tables(self):
        req = REQ.split("## Traceability")[0] + """## Traceability

| Requirement | xyz_basic(_mem/_seq) | xyz_err |
| --- | --- | --- |
| 001-003 | x | x |
| 005 | x (_seq) | |

| Run | Test | Requirements |
| --- | --- | --- |
| xyz_std_w16 | basic_test | 003 |
| xyz_missing | basic_test | 004 |
"""
        n, text = self.check(req)
        self.assertEqual(n, 1, text)
        self.assertIn("E4 run xyz_missing is not in submit.list", text)

    def test_shorthand_and_skips(self):
        refs = rc.run_refs("`jtag_arc`, `_mem`, `_seq`; +jtag_err=oe (`jtag_err_oe`), jtag_cg, `jtag_<x>`", {"jtag"})
        self.assertEqual(refs, [("jtag_arc",), ("jtag_arc_mem", "jtag_mem"), ("jtag_arc_seq", "jtag_seq"),
                                ("jtag_err_oe",)])
        # a file name or path is no run; a run at the end of a sentence is
        self.assertEqual(rc.run_refs("model in `vrf/tb/env/jtag_ref.sv`, jtag_ref.sv; runs jtag_a.", {"jtag"}),
                         [("jtag_a",)])
        self.assertEqual(rc.req_refs("REQ-SMB-002..009, 012", "SMB"),
                         [("range", 2, 9), ("id", 12, None)])

    def test_repo_documents_parse(self):
        # every agent's req.md must at least yield definitions and a trace section
        root = os.path.dirname(os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__)))))
        import glob
        for req in glob.glob(os.path.join(root, "comp", "agents", "*", "doc", "req.md")):
            doc = rc.ReqDoc(req, {os.path.basename(os.path.dirname(os.path.dirname(req)))})
            self.assertTrue(doc.defs, req)
            self.assertTrue(doc.has_trace, req)


if __name__ == "__main__":
    unittest.main()
