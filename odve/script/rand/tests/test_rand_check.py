"""Unit tests of rand_check.py's multi-draw rule (README rule 4).

    cd odve/script/rand && python3 -m unittest discover -s tests
"""
import os
import sys
import tempfile
import unittest

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
import rand_check   # noqa: E402

FLAGGED = [
    "wr_rd(s, cs, rng.below(64), rng.urand(1, 3));",
    "x = {rng.u16(), rng.u16()};",
    "x = rng.u16() + rng.u16();",
    "x = pkg::f(rng.u16()) + pkg::g(rng.u16());",
    "x = rng.urand(rng.u16(), rng.u16());",
    "x = {rng.chance(50) ? 1'b1 : 1'b0, rng.chance(50) ? 1'b1 : 1'b0};",
    "rd(rng.chance(50) ? A : B, rng.urand(1, 3), d);",
    "it.wdata = '{8'(b), 8'(rng.u16()), 8'(`odve_rand(it).u16())};",
    "v = f(rng.u16(),\n      rng.u16());",
]
CLEAN = [
    "a = rng.u32(); b = rng.u32();",
    "y = rng.urand(0, rng.below(5));",
    "if (rng.chance(5)) z = rng.u32();",
    "w = rng.chance(50) ? rng.u32() : rng.u16();",
    "w = c ? x[rng.index(3)] : y[rng.index(4)];",
    "case (rng.index(3)) 0: k = rng.u32(); 1: k = rng.u16(); endcase",
    "for (int i = 0; i < 4; i++) d[i] = rng.u16();",
    "s = rng.spawn(\"x\"); // rng.u16() + rng.u16() in a comment",
    "q = rng.u16() + rng.u16();  // odve_rand: ok - waived",
    "$display(\"%0d %0d\", a, rng.u16());",
]


def check(stmt):
    with tempfile.NamedTemporaryFile("w", suffix=".sv", delete=False) as f:
        f.write("module m;\n  initial begin\n    " + stmt + "\n  end\nendmodule\n")
    try:
        return rand_check.scan(f.name)
    finally:
        os.remove(f.name)


class MultiDrawTest(unittest.TestCase):
    def test_flagged(self):
        for stmt in FLAGGED:
            with self.subTest(stmt=stmt):
                hits = check(stmt)
                self.assertEqual(len(hits), 1, hits)
                self.assertIn("odve_rand draws in one expression", hits[0][2])
                self.assertEqual(hits[0][1], 3)

    def test_clean(self):
        for stmt in CLEAN:
            with self.subTest(stmt=stmt):
                self.assertEqual(check(stmt), [])


if __name__ == "__main__":
    unittest.main()
