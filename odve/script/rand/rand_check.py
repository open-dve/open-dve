#!/usr/bin/env python3
"""Find random-number calls that bypass odve_rand_pkg.

$urandom, $urandom_range, $random, srandom() and randomize() use each
simulator's own generator, so the same seed gives different values on
Verilator and Questa/ModelSim; a bare $dist_* call is evaluated more or less
than once by Verilator in some expressions. Every value should come from an
odve_rand stream (comp/common/rand/README). This scans SystemVerilog sources,
comments and strings excluded, and lists every such call.

    rand_check.py <file or directory> ...    # exit 1 if anything is found

Directories are searched for *.sv, *.svh, *.v, *.vh. odve_rand_pkg.sv itself
is skipped. A line may carry a waiver comment, for a call whose value does
not affect stimulus or checking:

    seed = $urandom;   // odve_rand: ok - <why>

It also lists every expression holding two or more odve_rand draws
(`.u16( .u32( .u64( .bits( .below( .urand( .urand64( .urange( .irand(
.chance( .index( .weighted( .spawn(`), against rule 4 of the README: the
operands of one expression, the arguments of one call, the members of a
concatenation may be evaluated in any order, so

    wr_rd(s, cs, rng.below(64), rng.urand(1, 3));     // reported
    x = {rng.u16(), rng.u16()};                       // reported

can give each field a different value on another simulator. Draw into
variables, one statement each. Conditions are separate expressions: a draw
in the condition of an if/case/while/for or before the `?` of a ?: is not
counted with the draws of the statement or branch it selects, and each
branch of a ?: counts on its own (only one of them runs). The waiver on any
line of the statement covers it.
"""
import argparse
import os
import re
import sys

EXTS = (".sv", ".svh", ".v", ".vh")
SKIP = {"odve_rand_pkg.sv"}
CALL = re.compile(
    r"(\$urandom_range|\$urandom|\$random|\$dist_\w+"
    r"|\bstd\s*::\s*randomize|\brandomize\s*\(|\bsrandom\s*\(|\b[gs]et_randstate\s*\()")
WAIVER = re.compile(r"//\s*odve_rand:\s*ok\b")
# A call that advances an odve_rand stream (comp/common/rand/odve_rand_pkg.sv).
DRAW = re.compile(r"\.\s*(u16|u32|u64|bits|below|urand64|urand|urange|irand|chance|index|weighted|spawn)\s*\(")
# Keywords whose parenthesised operand is a condition, evaluated on its own
# before the statement it controls.
COND_KW = re.compile(r"\b(if|while|case|casex|casez|for|repeat|foreach|wait)\s*\(")


def strip(text):
    """Comments and string literals blanked out, line breaks kept, so line
    numbers stay right. Returns the stripped text and the comment text per
    line (where a waiver is looked for)."""
    out, notes = [], {}
    i, n, line = 0, len(text), 1
    while i < n:
        c = text[i]
        if text.startswith("//", i):
            j = text.find("\n", i)
            j = n if j < 0 else j
            notes[line] = notes.get(line, "") + text[i:j]
            out.append(" " * (j - i))
            i = j
        elif text.startswith("/*", i):
            j = text.find("*/", i + 2)
            j = n if j < 0 else j + 2
            chunk = text[i:j]
            out.append("".join("\n" if ch == "\n" else " " for ch in chunk))
            line += chunk.count("\n")
            i = j
        elif c == '"':
            j = i + 1
            while j < n and text[j] != '"' and text[j] != "\n":
                j += 2 if text[j] == "\\" else 1
            j = min(j + 1, n)
            out.append(" " * (j - i))
            i = j
        else:
            if c == "\n":
                line += 1
            out.append(c)
            i += 1
    return "".join(out), notes


def _close(code, i):
    """Index just past the ')' matching the '(' at code[i]."""
    depth = 0
    for j in range(i, len(code)):
        if code[j] == "(":
            depth += 1
        elif code[j] == ")":
            depth -= 1
            if depth == 0:
                return j + 1
    return len(code)


def _segments(code, lo, hi):
    """Split code[lo:hi] (one statement) at the condition operands of
    if/case/while/for/...: each such operand is a span of its own, evaluated
    before the rest. Returns a list of (start, end)."""
    out, i, start = [], lo, lo
    while i < hi:
        m = COND_KW.match(code, i) if (i == 0 or not (code[i - 1].isalnum() or code[i - 1] in "_$")) else None
        if m:
            p = m.end() - 1
            end = min(_close(code, p), hi)
            out.append((start, i))
            out.append((p, end))
            i = start = end
            continue
        i += 1
    out.append((start, hi))
    return out


def _unordered(code, a, b):
    """True when the draws at a < b are evaluated in an order the language
    leaves open. Between them, at the nesting level they share: a ',' means
    two arguments or concatenation members (open); else a '?' or ':' means a
    ?: condition and branch, or its two branches (fixed: the condition first,
    one branch only); else they are operands of one operator (open)."""
    depth, low, seps = 0, 0, []
    for i in range(a, b):
        c = code[i]
        if c in "([{":
            depth += 1
        elif c in ")]}":
            depth -= 1
            if depth < low:
                low, seps = depth, []
        elif c in ",?:" and code[i - 1:i + 2].find("::") < 0:
            seps.append((depth, c))
    at = {c for d, c in seps if d == low}
    if "," in at:
        return True
    return not ({"?", ":"} & at)


def multi_draws(code):
    """(offset of the first draw, number of draws, span) for every span of
    `code` (comments and strings already blanked) holding two or more draws
    whose order of evaluation is open."""
    hits = []
    stmt = 0
    for m in re.finditer(r";|\bbegin\b|\bend\b|\bfork\b|\bjoin\w*\b|\belse\b", code + ";"):
        for lo, hi in _segments(code, stmt, min(m.start(), len(code))):
            # a draw inside another draw's argument list (rng.urand(0,
            # rng.below(5))) is evaluated before it: not a pair
            draws = [(d.start(), min(_close(code, d.end() - 1), hi)) for d in DRAW.finditer(code, lo, hi)]
            bad = set()
            for i, (pa, ea) in enumerate(draws):
                for pb, eb in draws[i + 1:]:
                    if pb < ea:
                        continue
                    if _unordered(code, pa, pb):
                        bad.update((pa, pb))
            if bad:
                hits.append((min(bad), len(bad), lo, hi))
        stmt = m.end()
    return hits


def scan(path):
    try:
        with open(path, encoding="utf-8", errors="replace") as f:
            text = f.read()
    except OSError as e:
        print(f"rand_check: {path}: {e}", file=sys.stderr)
        return []
    code, notes = strip(text)
    raw = text.split("\n")
    hits = []
    for no, ln in enumerate(code.split("\n"), 1):
        for m in CALL.finditer(ln):
            if WAIVER.search(notes.get(no, "")):
                continue
            hits.append((path, no, m.group(1).replace(" ", ""), raw[no - 1].strip()))
    for off, n, lo, hi in multi_draws(code):
        first, last = code.count("\n", 0, lo) + 1, code.count("\n", 0, hi) + 1
        if any(WAIVER.search(notes.get(k, "")) for k in range(first, last + 1)):
            continue
        no = code.count("\n", 0, off) + 1
        hits.append((path, no, f"{n} odve_rand draws in one expression", raw[no - 1].strip()))
    hits.sort(key=lambda h: h[1])
    return hits


def files(args):
    for a in args:
        if os.path.isdir(a):
            for root, dirs, names in os.walk(a):
                dirs.sort()
                for f in sorted(names):
                    if f.endswith(EXTS) and f not in SKIP:
                        yield os.path.join(root, f)
        elif os.path.basename(a) not in SKIP:
            yield a


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("paths", nargs="+", help="SystemVerilog files or directories")
    ap.add_argument("-q", "--quiet", action="store_true", help="print only the summary line")
    a = ap.parse_args()
    hits, nfiles = [], 0
    for f in files(a.paths):
        nfiles += 1
        hits += scan(f)
    if not a.quiet:
        for path, no, what, src in hits:
            print(f"{path}:{no}: {what}: {src}")
    print(f"rand_check: {len(hits)} finding(s) (calls outside odve_rand, expressions with "
          f"several odve_rand draws) in {nfiles} file(s)")
    return 1 if hits else 0


if __name__ == "__main__":
    sys.exit(main())
