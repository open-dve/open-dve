#!/usr/bin/env python3
"""Requirements traceability check of the agents' doc/req.md (G6).

For every agent under comp/agents/ that has a doc/req.md (or the agent dirs
given), it reads

  - the requirement definitions: table rows whose first cell is an id
    (| REQ-I2C-001 | text | spec | verified by |) or bold paragraphs
    (**REQ-JTAG-001** text ... Verified: ...);
  - the traceability section (the heading containing "Traceability", up to
    the next heading of the same or a higher level): every table in it. The
    requirement column is the one whose header says "Requirement"; ids there
    may be full (REQ-SMB-013) or bare (013), listed (001, 002) or ranges
    (001-008, 002..009). The other cells - and the header cells, for the
    run-per-column matrices - name submit runs: i2c_nack, wildcards
    (i2c_rand*, uart_*_mem) and shorthands attached to the run before them
    (jtag_arc, _mem, _seq; rffe_bound(_mem/_seq)); a shorthand with no run
    before it in the cell (the `_mem` runs) means every run ending in it.
  - vrf/work/rlist/submit.list (run names, TESTNAME=) and the classes
    declared under vrf/tb/ (test classes).

and checks that

  E1 every requirement id is defined once;
  E2 every defined id appears in the traceability section (one its own row
     marks unverified may be left out: nothing verifies it - it is listed);
  E3 every id the traceability section names is defined (range ends too);
  E4 every run named in req.md exists in submit.list (a wildcard matches one);
  E5 every test class named in req.md (a token ending in _test) exists;
  E6 every TESTNAME in submit.list is a class of the testbench;

Errors make the exit code 1. Reported, not errors: requirements marked
unverified in their own row ("not verified", "unverified", "-") or only
partly ("partial", "partly", "passive", "positive only", "not checked"),
and submit runs that no requirement names.

    req_check.py [agent dir ...] [--root <odve>] [-q]
    cd odve/script/req && python3 -m unittest discover -s tests
"""
import argparse
import fnmatch
import glob
import os
import re
import sys

_ID_RE = re.compile(r"REQ-([A-Z0-9]+)-(\d+)")
_TABLE_ROW = re.compile(r"^\s*\|(.*)\|\s*$")
_SEP_ROW = re.compile(r"^\s*\|?\s*:?-{2,}:?\s*(\|\s*:?-{2,}:?\s*)*\|?\s*$")
_HEADING = re.compile(r"^(#+)\s+(.*)$")
_BOLD_DEF = re.compile(r"^\s*\*\*(REQ-[A-Z0-9]+-\d+)\*\*\s*(.*)$")
_UNVERIFIED = re.compile(r"\bnot verified\b|\bunverified\b", re.I)
_PARTIAL = re.compile(r"\bpartial(ly)?\b|\bpartly\b|\bpassive(ly)?\b|positive only|positive direction|"
                      r"positive sense|\bnot checked\b", re.I)


def cells(line):
    m = _TABLE_ROW.match(line)
    if not m:
        return None
    return [c.strip() for c in m.group(1).split("|")]


def tables(lines, start=0, stop=None):
    """[(header cells, [(line no, cells)])] of the markdown tables in
    lines[start:stop] (line numbers 1-based)."""
    out, i = [], start
    stop = len(lines) if stop is None else stop
    while i < stop:
        hdr = cells(lines[i])
        if hdr is not None and i + 1 < stop and _SEP_ROW.match(lines[i + 1]):
            rows, j = [], i + 2
            while j < stop and cells(lines[j]) is not None:
                rows.append((j + 1, cells(lines[j])))
                j += 1
            out.append((hdr, rows))
            i = j
        else:
            i += 1
    return out


def trace_section(lines):
    """(start, stop) line indexes of the Traceability section, or None."""
    for i, ln in enumerate(lines):
        m = _HEADING.match(ln)
        if m and "traceab" in m.group(2).lower() and not any(
                _HEADING.match(l) and "traceab" in l.lower() for l in lines[i + 1:]):
            # the last such heading: a title "requirements and traceability"
            # is not the section
            level = len(m.group(1))
            for j in range(i + 1, len(lines)):
                n = _HEADING.match(lines[j])
                if n and len(n.group(1)) <= level:
                    return i + 1, j
            return i + 1, len(lines)
    return None


def req_refs(text, prefix):
    """Requirement numbers a cell names: [(kind, a, b)] with kind "id" (b is
    None) or "range" (inclusive). `prefix` is the agent's id prefix (I2C)."""
    out = []
    t = _ID_RE.sub(lambda m: m.group(2) if m.group(1) == prefix else f"<{m.group(0)}>", text)
    for m in re.finditer(r"<(REQ-[A-Z0-9]+-\d+)>", t):
        out.append(("foreign", m.group(1), None))
    t = re.sub(r"<REQ-[A-Z0-9]+-\d+>", " ", t)
    for m in re.finditer(r"(?<![\w.])(\d{3})\s*(?:-|\.\.|–)\s*(\d{3})(?![\w])|(?<![\w.])(\d{3})(?![\w])", t):
        if m.group(1):
            out.append(("range", int(m.group(1)), int(m.group(2))))
        else:
            out.append(("id", int(m.group(3)), None))
    return out


# Names that share the agent prefix but are not runs: covergroups,
# coverpoints, packages, interfaces.
_NOT_RUN = re.compile(r"_(cg|cp|pkg|if)$")


def run_refs(text, prefixes):
    """Run-name references in a cell, in order. Each is a tuple of fnmatch
    patterns, any of which may match: a shorthand "_x" after a run either
    appends to it (jtag_arc, _mem -> jtag_arc_mem) or replaces its last
    segment (i2s_std_w16, _w24 -> i2s_std_w24; uart_flow_mem/_seq ->
    uart_flow_seq) - the docs use both. Skipped: plusarg names
    (+i2c_slave=...), placeholders (uart_<x>), covergroup-like names, file
    names and paths (vrf/tb/env/mdio_ref.sv)."""
    out, base = [], None
    text = text.replace("`", " ")
    for m in re.finditer(r"[A-Za-z0-9_*]+", text):
        tok = m.group(0)
        before = text[m.start() - 1] if m.start() else " "
        after = text[m.end()] if m.end() < len(text) else " "
        after2 = text[m.end() + 1] if m.end() + 1 < len(text) else " "
        is_path = before == "/" or (after == "." and after2.isalnum())   # vrf/tb/env/mdio_ref.sv
        if tok.endswith("_test") or before == "+" or after in "<=" or tok.endswith("_") \
                or _NOT_RUN.search(tok) or is_path:
            continue
        if tok.startswith("_") and len(tok) > 1:
            if base:
                alts = [base + tok]
                if "_" in base:
                    alts.append(base.rsplit("_", 1)[0] + tok)
                out.append(tuple(alts))
            else:
                out.append(("*" + tok,))
            continue
        head = tok.split("_", 1)[0]
        if "_" in tok and head in prefixes:
            out.append((tok,))
            base = tok if "*" not in tok else None
    return out


def test_refs(text):
    return [t for t in re.findall(r"\b[a-z][a-z0-9_]*_test\b", text)]


class ReqDoc:
    """What one req.md defines and traces."""

    def __init__(self, path, prefixes):
        self.path = path
        with open(path, encoding="utf-8", errors="replace") as f:
            self.lines = f.read().splitlines()
        self.prefix = None          # id prefix, e.g. I2C
        self.defs = {}              # num -> (line, verified text)
        self.dups = []              # (num, line, first line)
        self.traced = set()         # nums the trace section names
        self.bad_refs = []          # (line, text)
        self.runs = []              # (line, (pattern, alternative...))
        self.tests = []             # (line, name)
        sec = trace_section(self.lines)
        self.has_trace = sec is not None
        lo, hi = sec if sec else (len(self.lines), len(self.lines))
        self._defs(lo, hi)
        self._trace(lo, hi, prefixes)
        self._mentions(prefixes)

    def _define(self, ident, line, verified):
        m = _ID_RE.match(ident)
        if self.prefix is None:
            self.prefix = m.group(1)
        if m.group(1) != self.prefix:
            self.bad_refs.append((line, f"{ident}: id prefix differs from {self.prefix}"))
        num = int(m.group(2))
        if num in self.defs:
            self.dups.append((num, line, self.defs[num][0]))
        else:
            self.defs[num] = (line, verified)

    def _defs(self, lo, hi):
        outside = [(0, lo), (hi, len(self.lines))]
        for a, b in outside:
            for hdr, rows in tables(self.lines, a, b):
                for ln, c in rows:
                    m = _ID_RE.fullmatch(c[0].strip("*` ")) if c else None
                    if m:
                        self._define(m.group(0), ln, c[-1] if len(c) > 1 else "")
            i = a
            while i < b:
                m = _BOLD_DEF.match(self.lines[i])
                if m:
                    j, text = i + 1, [m.group(2)]
                    while j < b and self.lines[j].strip() and not _BOLD_DEF.match(self.lines[j]) \
                            and not _HEADING.match(self.lines[j]):
                        text.append(self.lines[j])
                        j += 1
                    body = " ".join(text)
                    v = body.split("Verified:", 1)[1] if "Verified:" in body else body
                    self._define(m.group(1), i + 1, v)
                    i = j
                else:
                    i += 1

    def id_str(self, num):
        return f"REQ-{self.prefix}-{num:03d}"

    def _trace(self, lo, hi, prefixes):
        for hdr, rows in tables(self.lines, lo, hi):
            rcol = next((k for k, h in enumerate(hdr) if "requirement" in h.lower()), None)
            if rcol is None:
                continue
            for k, h in enumerate(hdr):
                if k != rcol:
                    self.runs += [(lo, p) for p in run_refs(h, prefixes)]
            for ln, c in rows:
                if rcol >= len(c):
                    continue
                for kind, a, b in req_refs(c[rcol], self.prefix):
                    if kind == "foreign":
                        self.bad_refs.append((ln, f"{a}: another agent's id"))
                    elif kind == "id":
                        if a not in self.defs:
                            self.bad_refs.append((ln, f"{self.id_str(a)} is not defined"))
                        self.traced.add(a)
                    else:
                        for end in (a, b):
                            if end not in self.defs:
                                self.bad_refs.append((ln, f"range end {self.id_str(end)} is not defined"))
                        self.traced.update(n for n in self.defs if a <= n <= b)

    def _mentions(self, prefixes):
        """Run and test names anywhere in the file (definitions included)."""
        lo_hi = trace_section(self.lines)
        for i, ln in enumerate(self.lines):
            in_trace = lo_hi and lo_hi[0] <= i < lo_hi[1]
            c = cells(ln)
            if in_trace and c is not None:
                # trace tables: run names come from the non-requirement cells
                self.runs += [(i + 1, p) for cell in c for p in run_refs(cell, prefixes)
                              if not re.fullmatch(r"[\d\s,.\-–REQ]*", cell)]
            elif not in_trace and ("`" in ln or c is not None):
                # elsewhere only code-quoted names count: prose mentions
                # like "the i2c_slave plusarg" are not run references
                for q in re.findall(r"`([^`]+)`", ln) if c is None else [ln]:
                    self.runs += [(i + 1, p) for p in run_refs(q, prefixes)]
            self.tests += [(i + 1, t) for t in test_refs(ln)]

    def unverified(self):
        return sorted(n for n, (_, v) in self.defs.items()
                      if _UNVERIFIED.search(v) or v.strip(" -`") == "")

    def partial(self):
        return sorted(n for n, (_, v) in self.defs.items()
                      if n not in self.unverified() and _PARTIAL.search(v))


def submit_runs(agent):
    """{run name: TESTNAME or None} of the agent's submit.list."""
    path = os.path.join(agent, "vrf", "work", "rlist", "submit.list")
    runs = {}
    if not os.path.isfile(path):
        return runs
    with open(path, encoding="utf-8", errors="replace") as f:
        lines = f.read().splitlines()
    for ln in lines:
        ln = ln.split("#", 1)[0].strip()
        if ":" not in ln:
            continue
        name, _, opts = ln.partition(":")
        m = re.findall(r"(?:^|\s)TESTNAME=(\S+)", opts)
        runs[name.strip()] = m[-1].strip("'\"") if m else None
    return runs


def tb_classes(agent):
    names = set()
    for p in glob.glob(os.path.join(agent, "vrf", "tb", "**", "*.sv*"), recursive=True):
        with open(p, encoding="utf-8", errors="replace") as f:
            names.update(re.findall(r"^\s*(?:virtual\s+)?class\s+(\w+)", f.read(), re.M))
    return names


def check_agent(agent, out=sys.stdout, quiet=False):
    """Check one agent; returns the number of errors."""
    name = os.path.basename(os.path.normpath(agent))
    req = os.path.join(agent, "doc", "req.md")
    if not os.path.isfile(req):
        print(f"{name}: no doc/req.md - skipped", file=out)
        return 0
    runs = submit_runs(agent)
    prefixes = {r.split("_", 1)[0] for r in runs} or {name}
    doc = ReqDoc(req, prefixes)
    classes = tb_classes(agent)
    errs = []
    rel = os.path.relpath(req)
    if not doc.defs:
        errs.append(f"{rel}: no requirement definitions found")
    if not doc.has_trace:
        errs.append(f"{rel}: no Traceability section")
    for num, ln, first in doc.dups:
        errs.append(f"{rel}:{ln}: E1 {doc.id_str(num)} defined again (first at line {first})")
    untraced_unverified = []
    if doc.has_trace:
        unv_set = set(doc.unverified())
        for num in sorted(set(doc.defs) - doc.traced):
            if num in unv_set:
                # nothing verifies it, so there is nothing to trace: a note
                untraced_unverified.append(doc.id_str(num))
            else:
                errs.append(f"{rel}:{doc.defs[num][0]}: E2 {doc.id_str(num)} is not in the traceability section")
    for ln, msg in doc.bad_refs:
        errs.append(f"{rel}:{ln}: E3 {msg}")
    seen = set()
    for ln, pat in doc.runs:
        if pat in seen:
            continue
        seen.add(pat)
        if not any(fnmatch.fnmatchcase(r, alt) for r in runs for alt in pat):
            errs.append(f"{rel}:{ln}: E4 run {' / '.join(pat)} is not in submit.list")
    for ln, t in doc.tests:
        if t not in classes and (ln, t) not in seen:
            seen.add((ln, t))
            errs.append(f"{rel}:{ln}: E5 test class {t} does not exist under vrf/tb")
    for r, t in runs.items():
        if t and t not in classes:
            errs.append(f"submit.list: E6 {r}: TESTNAME={t} is not a class under vrf/tb")
    named = {r for r in runs if any(fnmatch.fnmatchcase(r, a) for _, p in doc.runs for a in p)}
    unv, part = doc.unverified(), doc.partial()
    print(f"{name}: {len(doc.defs)} requirements, {len(doc.traced & set(doc.defs))} traced, "
          f"{len(unv)} unverified, {len(part)} partly verified; {len(runs)} submit runs, "
          f"{len(runs) - len(named)} not named; {len(errs)} error(s)", file=out)
    for e in errs:
        print("  ERROR " + e, file=out)
    if not quiet:
        if unv:
            print("  unverified: " + ", ".join(doc.id_str(n) for n in unv), file=out)
        if untraced_unverified:
            print("  unverified and absent from the traceability section (allowed): "
                  + ", ".join(untraced_unverified), file=out)
        if part:
            print("  partly verified: " + ", ".join(doc.id_str(n) for n in part), file=out)
        if len(named) < len(runs):
            print("  runs no requirement names: " + ", ".join(sorted(set(runs) - named)), file=out)
    return len(errs)


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("agents", nargs="*", help="agent dirs (default: every comp/agents/* with doc/req.md)")
    ap.add_argument("--root", default=os.environ.get("ODVE") or
                    os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__)))),
                    help="odve root (default $ODVE, else this script's tree)")
    ap.add_argument("-q", "--quiet", action="store_true", help="errors and the per-agent line only")
    args = ap.parse_args(argv)
    agents = args.agents or sorted(d for d in glob.glob(os.path.join(args.root, "comp", "agents", "*"))
                                   if os.path.isfile(os.path.join(d, "doc", "req.md")))
    total = sum(check_agent(a, quiet=args.quiet) for a in agents)
    print(f"req_check: {len(agents)} agent(s), {total} error(s)")
    return 1 if total else 0


if __name__ == "__main__":
    sys.exit(main())
