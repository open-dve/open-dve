"""Unit tests of tr_trace_diff.py.

    cd odve/script/rand && python3 -m unittest discover -s tests
"""
import io
import os
import sys
import tempfile
import unittest

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
import tr_trace_diff as td   # noqa: E402

BASE = ["35.000 WR addr=0x00000004 data=0x00000011", "55.000 RD addr=0x00000004 data=0x00000011"]


class TrTraceDiffTest(unittest.TestCase):
    def setUp(self):
        self.d = tempfile.TemporaryDirectory()

    def tearDown(self):
        self.d.cleanup()

    def trace(self, work, run, stream, rows, end=True):
        p = os.path.join(self.d.name, work, run)
        os.makedirs(p, exist_ok=True)
        with open(os.path.join(p, f"tr_trace.{stream}.log"), "w") as f:
            f.write("".join(r + "\n" for r in rows) + (f"# end {len(rows)}\n" if end else ""))
        return os.path.join(self.d.name, work)

    def cmp(self, a, b):
        out = io.StringIO()
        res = td.compare(a, b, out)
        return res, out.getvalue()

    def test_identical_work_dirs(self):
        a = self.trace("A", "apb_rw", "trc_mst", BASE)
        b = self.trace("B", "apb_rw", "trc_mst", BASE)
        self.trace("A", "apb_rd", "trc_mst", BASE[:1])
        self.trace("B", "apb_rd", "trc_mst", BASE[:1])
        (n, bad), text = self.cmp(a, b)
        self.assertEqual((n, bad), (2, 0), text)
        self.assertEqual(td.main([a, b]), 0)

    def test_content_difference(self):
        a = self.trace("A", "r", "s", BASE)
        b = self.trace("B", "r", "s", [BASE[0], "55.000 RD addr=0x00000004 data=0x00000012"])
        (n, bad), text = self.cmp(a, b)
        self.assertEqual(bad, 1)
        self.assertIn("transaction #1 (content)", text)
        self.assertEqual(td.main([a, b]), 1)

    def test_time_only_difference(self):
        a = self.trace("A", "r", "s", BASE)
        b = self.trace("B", "r", "s", [BASE[0], "65.000 RD addr=0x00000004 data=0x00000011"])
        _, text = self.cmp(a, b)
        self.assertIn("(time only)", text)

    def test_uniform_time_unit_factor_is_not_a_difference(self):
        a = self.trace("A", "r", "s", ["0.050 WR x", "0.070 RD y"])
        b = self.trace("B", "r", "s", ["50.000 WR x", "70.000 RD y"])
        (n, bad), text = self.cmp(a, b)
        self.assertEqual(bad, 0, text)
        self.assertIn("times of B = 1000 x times of A", text)
        b2 = self.trace("C", "r", "s", ["50.000 WR x", "80.000 RD y"])
        (n, bad), text = self.cmp(a, b2)
        self.assertEqual(bad, 1)
        self.assertIn("(time only)", text)

    def test_length_and_unclosed(self):
        a = self.trace("A", "r", "s", BASE)
        b = self.trace("B", "r", "s", BASE[:1], end=False)
        (n, bad), text = self.cmp(a, b)
        self.assertEqual(bad, 1)
        self.assertIn("2 vs 1 transactions; first extra on A: #1", text)
        self.assertIn("not closed on B", text)

    def test_missing_stream_and_run(self):
        a = self.trace("A", "r", "s", BASE)
        self.trace("A", "r", "t", BASE)
        self.trace("A", "q", "s", BASE)
        b = self.trace("B", "r", "s", BASE)
        _, text = self.cmp(a, b)
        self.assertIn("r/t: stream only on A", text)
        self.assertIn("q: traces only on A", text)

    def test_run_dirs_given_directly(self):
        a = self.trace("A", "x_run", "s", BASE)
        b = self.trace("B", "y_run", "s", BASE)
        (n, bad), _ = self.cmp(os.path.join(a, "x_run"), os.path.join(b, "y_run"))
        self.assertEqual((n, bad), (1, 0))

    def test_nothing_to_compare(self):
        os.makedirs(os.path.join(self.d.name, "E1"))
        os.makedirs(os.path.join(self.d.name, "E2"))
        self.assertEqual(td.main([os.path.join(self.d.name, "E1"), os.path.join(self.d.name, "E2")]), 2)


if __name__ == "__main__":
    unittest.main()
