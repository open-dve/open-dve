#!/usr/bin/env python3
"""Compare the transaction traces of two runs (odve_tr_trace, +ODVE_TR_TRACE).

A trace is tr_trace.<stream>.log in a run directory, one line per transaction
the subscriber saw: "<time in ns> <convert2string()>", closed by "# end <n>".
The same test with the same SEED must give identical traces on ModelSim and
Verilator (stimulus from odve_rand is simulator-independent). For every
stream the first differing transaction is reported - by content (the
simulators did something different) or only by time (the same transaction,
observed at another time) - together with the transaction count of both
sides; the earliest difference is usually the cause, the rest consequences.
Time stamps that differ by one power-of-ten factor throughout (the two
simulators running the testbench under different time units) are compared
after scaling, and the factor is reported.

    tr_trace_diff.py <A> <B> [-n N]

A and B are each either a run directory holding tr_trace.*.log files, or a
work directory whose run directories hold them (a regression's work dir):
run directories are then paired by name, so

    tr_trace_diff.py apb/vrf/work/run apb/vrf/work/mini

compares every run of one regression with the same-named run of the other.
Exit 0 when every paired stream is identical, 1 on any difference (including
a stream or run present on one side only), 2 when nothing could be compared.
"""
import argparse
import glob
import math
import os
import sys

PREFIX, SUFFIX = "tr_trace.", ".log"


def load(path):
    """[(time, text)] of one trace file, and whether it has its end marker
    (a missing one means the run stopped before report_phase)."""
    rows, complete = [], False
    with open(path, errors="replace") as f:
        for ln in f:
            ln = ln.rstrip("\n")
            if ln.startswith("# end"):
                complete = True
                continue
            if not ln.strip() or ln.startswith("#"):
                continue
            t, _, text = ln.partition(" ")
            rows.append((t, text))
    return rows, complete


def streams(run_dir):
    """{stream: path} of the traces directly in run_dir."""
    out = {}
    for p in sorted(glob.glob(os.path.join(run_dir, PREFIX + "*" + SUFFIX))):
        out[os.path.basename(p)[len(PREFIX):-len(SUFFIX)]] = p
    return out


def runs(root):
    """{run name: run dir}: root itself when it holds traces, else each
    sub-directory that does."""
    if streams(root):
        return {os.path.basename(os.path.normpath(root)): root}
    out = {}
    for d in sorted(glob.glob(os.path.join(root, "*", ""))):
        if streams(d):
            out[os.path.basename(os.path.normpath(d))] = d
    return out


def time_scale(ra, rb):
    """The power of ten k with time_B == k * time_A for every transaction
    both sides agree on, when there is one other than 1, else 1. ModelSim
    and Verilator can run one testbench under different time units (a
    module without `timescale takes the simulator's default: ps on this
    ModelSim, 1ns from Makefile.veri's --timescale on Verilator), which
    scales every time stamp by the same factor without changing what
    happens; such traces still compare equal, with a note."""
    for (ta, xa), (tb, xb) in zip(ra, rb):
        try:
            fa, fb = float(ta), float(tb)
        except ValueError:
            return 1
        if xa == xb and fa > 0 and fb > 0:
            k = fb / fa
            p = round(math.log10(k)) if k > 0 else 0
            if p != 0 and abs(k - 10.0 ** p) <= 1e-6 * k:
                return 10 ** p if p > 0 else 10.0 ** p
            return 1
    return 1


def _same_time(ta, tb, k):
    if k == 1:
        return ta == tb
    try:
        fa, fb = float(ta) * k, float(tb)
    except ValueError:
        return False
    return abs(fa - fb) <= 1e-6 * max(abs(fb), 1.0)


def diff_stream(a, b, k=None):
    """Differences between two loaded traces, as a list of strings (empty
    when identical): the first differing transaction, and the counts. Times
    are compared after scaling A by k (time_scale() when not given)."""
    (ra, ca), (rb, cb) = a, b
    k = time_scale(ra, rb) if k is None else k
    out = []
    for i, (x, y) in enumerate(zip(ra, rb)):
        if x[1] != y[1] or not _same_time(x[0], y[0], k):
            kind = "time only" if x[1] == y[1] else "content"
            out.append(f"first difference at transaction #{i} ({kind}):\n"
                       f"      A: {x[0]} {x[1]}\n      B: {y[0]} {y[1]}")
            break
    if len(ra) != len(rb):
        n = min(len(ra), len(rb))
        extra, side = (ra, "A") if len(ra) > len(rb) else (rb, "B")
        out.append(f"{len(ra)} vs {len(rb)} transactions; first extra on {side}: "
                   f"#{n} {extra[n][0]} {extra[n][1]}")
    if not ca or not cb:
        out.append("trace not closed on " + " and ".join(s for s, c in (("A", ca), ("B", cb)) if not c)
                   + " (the run stopped before report_phase)")
    return out


def compare(a_root, b_root, out=sys.stdout):
    """Compare two run/work dirs; returns (n streams compared, n differing)."""
    ra, rb = runs(a_root), runs(b_root)
    if len(ra) == 1 and len(rb) == 1:
        # two run dirs given directly: pair them whatever their names
        label = list(ra)[0] if list(ra) == list(rb) else f"{list(ra)[0]} vs {list(rb)[0]}"
        ra, rb = {label: list(ra.values())[0]}, {label: list(rb.values())[0]}
    compared = differing = 0
    for name in sorted(set(ra) | set(rb)):
        if name not in ra or name not in rb:
            print(f"{name}: traces only on {'A' if name in ra else 'B'}", file=out)
            differing += 1
            continue
        sa, sb = streams(ra[name]), streams(rb[name])
        for s in sorted(set(sa) | set(sb)):
            if s not in sa or s not in sb:
                print(f"{name}/{s}: stream only on {'A' if s in sa else 'B'}", file=out)
                differing += 1
                continue
            compared += 1
            ta, tb = load(sa[s]), load(sb[s])
            k = time_scale(ta[0], tb[0])
            note = f"; times of B = {k:g} x times of A (different time units)" if k != 1 else ""
            d = diff_stream(ta, tb, k)
            if d:
                differing += 1
                print(f"{name}/{s}: DIFFERENT{note}", file=out)
                for line in d:
                    print("   " + line, file=out)
            else:
                print(f"{name}/{s}: identical ({len(ta[0])} transactions{note})", file=out)
    return compared, differing


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("a", help="run dir or work dir (side A)")
    ap.add_argument("b", help="run dir or work dir (side B)")
    args = ap.parse_args(argv)
    compared, differing = compare(args.a, args.b)
    if compared == 0 and differing == 0:
        print("no tr_trace.*.log found on either side (run with RUN_OPTS+=+ODVE_TR_TRACE)")
        return 2
    print(f"{compared} stream(s) compared, {differing} different")
    return 1 if differing else 0


if __name__ == "__main__":
    sys.exit(main())
