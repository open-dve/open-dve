"""Execution manifest and JUnit XML of one regression (regress.py).

Every regression gets an execution id. It goes to each run through the
environment (ODVE_EXEC_ID, which make imports as a variable; cov.mk writes it
into every cov.dump header), into the manifest and into the JUnit file, and
regress.py's coverage merge takes only dumps that carry it. The files, in the
work dir the regression ran in:

  regress_<list>.manifest.json   what ran, where, with what (format odve-regress-manifest 1)
  regress_<list>.junit.xml       one <testcase> per list entry, for CI test reporting

Both are rewritten by every regression of that list in that work dir; the
manifest is first written before the compile (status "running") so that an
aborted regression still leaves a record of what was attempted."""
import datetime
import json
import os
import re
import secrets
import shutil
import subprocess
import xml.etree.ElementTree as ET

FORMAT = "odve-regress-manifest 1"


def new_exec_id(list_name, now=None):
    """<list>-<UTC yyyymmddThhmmssZ>-<6 hex>: sortable, unique enough for
    parallel regressions started in the same second, and one shell token."""
    now = now or datetime.datetime.now(datetime.timezone.utc)
    safe = re.sub(r"[^A-Za-z0-9_.-]", "_", list_name) or "list"
    return f"{safe}-{now.strftime('%Y%m%dT%H%M%SZ')}-{secrets.token_hex(3)}"


def _run(cmd, cwd=None, timeout=30):
    try:
        r = subprocess.run(cmd, cwd=cwd, capture_output=True, text=True, timeout=timeout)
        # rstrip only: `git status --porcelain` lines start with a blank
        return r.returncode, (r.stdout + r.stderr).rstrip()
    except (OSError, subprocess.SubprocessError) as e:
        return -1, str(e)


def git_info(path):
    """{"rev", "branch", "dirty", "dirty_files"} of the checkout holding
    `path`. dirty counts tracked files only: every regression leaves untracked
    run dirs behind, which say nothing about the sources that were tested."""
    rc, rev = _run(["git", "-C", path, "rev-parse", "HEAD"])
    rev = rev.strip()
    if rc != 0:
        return {"rev": None, "branch": None, "dirty": None, "dirty_files": []}
    _, branch = _run(["git", "-C", path, "rev-parse", "--abbrev-ref", "HEAD"])
    branch = branch.strip()
    rc, st = _run(["git", "-C", path, "status", "--porcelain", "--untracked-files=no"])
    files = [l[3:] for l in st.splitlines() if l.strip()] if rc == 0 else []
    return {"rev": rev, "branch": branch, "dirty": bool(files) if rc == 0 else None,
            "dirty_files": files[:50]}


def make_var(opts, var):
    """The last plain VAR=value in a make argument string, or None."""
    vals = re.findall(r"(?:^|\s)" + re.escape(var) + r"=(\S+)", opts or "")
    return vals[-1].strip("'\"") if vals else None


def simulator(ropts, env=None):
    """"verilator" when the regression's make arguments (or the environment,
    which make imports) select it - VERILATOR=1 or the legacy VERI=1 - else
    "questa" (ModelSim/Questa, the default path)."""
    env = os.environ if env is None else env
    for var in ("VERILATOR", "VERI"):
        v = make_var(ropts, var)
        if v is None:
            v = env.get(var)
        if v == "1":
            return "verilator"
    return "questa"


def simulator_version(sim):
    """First line of the simulator's own version string, or "unknown"."""
    if sim == "verilator":
        root = os.environ.get("VERILATOR_ROOT")
        exe = os.path.join(root, "bin", "verilator") if root else None
        if not exe or not os.path.isfile(exe):
            exe = shutil.which("verilator")
        cmd = [exe, "--version"] if exe else None
    else:
        exe = shutil.which("vsim")
        cmd = [exe, "-version"] if exe else None
    if not cmd:
        return "unknown (not on PATH)"
    rc, out = _run(cmd)
    line = next((l.strip("# ").strip() for l in out.splitlines() if l.strip("# ").strip()), "")
    return line if rc == 0 and line else f"unknown ({out.splitlines()[-1] if out else rc})"


def write_json(path, data):
    """Write atomically: a reader never sees half a manifest."""
    tmp = path + ".tmp"
    with open(tmp, "w") as f:
        json.dump(data, f, indent=2)
        f.write("\n")
    os.replace(tmp, path)


def junit_xml(suite, exec_id, jobs, properties=None, timestamp=None):
    """JUnit XML text. `jobs` are the manifest's job dicts (name, test,
    verdict, reason, seconds, seed, log, error, cmd). A failed run becomes a
    <failure> whose message is the verdict reason and whose text holds the
    extracted error, the repro command and the log path."""
    failures = sum(1 for j in jobs if j["verdict"] != "PASS")
    total = sum(j.get("seconds") or 0.0 for j in jobs)
    root = ET.Element("testsuites", name=suite, tests=str(len(jobs)),
                      failures=str(failures), errors="0", time=f"{total:.3f}")
    ts = ET.SubElement(root, "testsuite", name=suite, tests=str(len(jobs)),
                       failures=str(failures), errors="0", skipped="0",
                       time=f"{total:.3f}", timestamp=timestamp or "")
    props = ET.SubElement(ts, "properties")
    for k, v in [("exec_id", exec_id)] + sorted((properties or {}).items()):
        ET.SubElement(props, "property", name=str(k), value="" if v is None else str(v))
    for j in jobs:
        tc = ET.SubElement(ts, "testcase", classname=f"{suite}.{j.get('test') or j['name']}",
                           name=j["name"], time=f"{(j.get('seconds') or 0.0):.3f}")
        if j["verdict"] != "PASS":
            f = ET.SubElement(tc, "failure", message=j.get("reason") or "failed", type="FAIL")
            f.text = "\n".join(x for x in (
                f"error: {j.get('error')}" if j.get("error") else None,
                f"seed : {j.get('seed')}" if j.get("seed") else None,
                f"repro: {j.get('repro')}" if j.get("repro") else None,
                f"log  : {j.get('log')}" if j.get("log") else None) if x)
        out = ET.SubElement(tc, "system-out")
        out.text = f"seed={j.get('seed')} run_dir={j.get('run_dir')} log={j.get('log')}"
    ET.indent(root)
    return '<?xml version="1.0" encoding="UTF-8"?>\n' + ET.tostring(root, encoding="unicode") + "\n"


def write_junit(path, *args, **kw):
    tmp = path + ".tmp"
    with open(tmp, "w") as f:
        f.write(junit_xml(*args, **kw))
    os.replace(tmp, path)
