"""Unit tests of the execution manifest / JUnit writer (manifest.py).

    cd odve/script/regress && python3 -m unittest discover -s tests
"""
import datetime
import json
import os
import subprocess
import sys
import tempfile
import unittest
import xml.etree.ElementTree as ET

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
import manifest as mf   # noqa: E402

JOBS = [
    {"name": "apb_rw", "test": "rw_test", "verdict": "PASS", "reason": "UVM_ERROR=0 UVM_FATAL=0",
     "seconds": 1.5, "seed": "42", "run_dir": "/w/apb_rw", "log": "/w/apb_rw/run.log"},
    {"name": "apb_rd", "test": "read_test", "verdict": "FAIL", "reason": "UVM_ERROR=1 UVM_FATAL=0",
     "seconds": 2.0, "seed": "7", "run_dir": "/w/apb_rd", "log": "/w/apb_rd/run.log",
     "error": "UVM_ERROR x.sv(1) @ 5: scb [scb] mismatch", "repro": "make run ... SEED=7"},
]


class ManifestTest(unittest.TestCase):
    def test_exec_id_shape_and_uniqueness(self):
        t = datetime.datetime(2026, 12, 22, 10, 11, 12, tzinfo=datetime.timezone.utc)
        a, b = mf.new_exec_id("sub mit", t), mf.new_exec_id("sub mit", t)
        self.assertRegex(a, r"^sub_mit-20261222T101112Z-[0-9a-f]{6}$")
        self.assertNotEqual(a, b)

    def test_simulator_selection(self):
        self.assertEqual(mf.simulator("", {}), "questa")
        self.assertEqual(mf.simulator("VERILATOR=1", {}), "verilator")
        self.assertEqual(mf.simulator("SEED=3 VERI=1", {}), "verilator")
        self.assertEqual(mf.simulator("VERILATOR=1 VERILATOR=0", {}), "questa")
        self.assertEqual(mf.simulator("", {"VERILATOR": "1"}), "verilator")

    def test_make_var_last_wins(self):
        self.assertEqual(mf.make_var("TESTNAME=a RUN_OPTS+=+x TESTNAME=b", "TESTNAME"), "b")
        self.assertIsNone(mf.make_var("RUN_OPTS+=+TESTNAME=a", "TESTNAME"))

    def test_junit(self):
        xml = mf.junit_xml("submit", "submit-x-1", JOBS, {"simulator": "verilator"}, "2026-12-22")
        root = ET.fromstring(xml.split("\n", 1)[1])
        ts = root.find("testsuite")
        self.assertEqual((ts.get("tests"), ts.get("failures")), ("2", "1"))
        props = {p.get("name"): p.get("value") for p in ts.iter("property")}
        self.assertEqual(props["exec_id"], "submit-x-1")
        self.assertEqual(props["simulator"], "verilator")
        cases = {c.get("name"): c for c in ts.iter("testcase")}
        self.assertIsNone(cases["apb_rw"].find("failure"))
        f = cases["apb_rd"].find("failure")
        self.assertEqual(f.get("message"), "UVM_ERROR=1 UVM_FATAL=0")
        self.assertIn("SEED=7", f.text)
        self.assertEqual(cases["apb_rd"].get("classname"), "submit.read_test")

    def test_write_json_atomic(self):
        with tempfile.TemporaryDirectory() as d:
            p = os.path.join(d, "m.json")
            mf.write_json(p, {"a": 1})
            self.assertEqual(json.load(open(p)), {"a": 1})
            self.assertEqual(os.listdir(d), ["m.json"])

    def test_git_info(self):
        with tempfile.TemporaryDirectory() as d:
            self.assertIsNone(mf.git_info(d)["rev"])           # not a checkout
            def git(*a):
                subprocess.run(["git", "-C", d] + list(a), check=True, capture_output=True)
            try:
                git("init", "-q")
                git("-c", "user.email=a@b", "-c", "user.name=t", "commit", "-q", "--allow-empty", "-m", "x")
            except (OSError, subprocess.CalledProcessError):
                self.skipTest("git not usable here")
            open(os.path.join(d, "f"), "w").write("1")          # untracked: not dirty
            g = mf.git_info(d)
            self.assertRegex(g["rev"], r"^[0-9a-f]{40}$")
            self.assertFalse(g["dirty"])
            git("add", "f")
            self.assertTrue(mf.git_info(d)["dirty"])
            git("-c", "user.email=a@b", "-c", "user.name=t", "commit", "-q", "-m", "f")
            open(os.path.join(d, "f"), "w").write("2")          # " M f": the leading blank matters
            self.assertEqual(mf.git_info(d)["dirty_files"], ["f"])


if __name__ == "__main__":
    unittest.main()
