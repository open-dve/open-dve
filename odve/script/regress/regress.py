#!/usr/bin/env python3
"""Regression runner. Builds once (`make clean all`), then runs every entry of
../rlist/<name>.list as `make run RUN_DIR=<entry> <entry opts>` with up to
-max_jobs in flight. Each run is judged from its own <RUN_DIR>/run.log (UVM
report summary, last UVM_ERROR/UVM_FATAL message) and its log is printed the
moment that job finishes, while the rest keep running; a summary table follows
once all of them are done. Every run gets RUN_OPTS+=+UVM_MAX_QUIT_COUNT=1 so a
simulation stops at its first UVM error, unless the list entry or -ropts sets
+UVM_MAX_QUIT_COUNT itself; other UVM plusargs go the same way, e.g.
-ropts="RUN_OPTS+=+UVM_VERBOSITY=UVM_HIGH". Every run gets its own random
seed (make's SEED, see script/common/run.mk) unless -ropts="SEED=<n>" or the
list entry pins one; the seed is shown on each status line and, with -exer,
with the command that re-runs the failure under it. Each run is also capped at
TIMEOUT minutes by the Makefiles (default 180, see script/common/run.mk);
a run killed on the clock says so in its verdict.

Every regression has an execution id (<list>-<UTC time>-<hex>), exported to
the compile and every run as ODVE_EXEC_ID (cov.mk writes it into each
cov.dump header, and the -cov merge takes only dumps carrying it), and leaves
two files in the work dir (manifest.py): regress_<list>.manifest.json (id,
time, git rev + dirty flag, simulator + version, -ropts, list, and per run its
name, test, seed, run dir, verdict, reason, duration, command) and
regress_<list>.junit.xml (one testcase per list entry, for CI)."""
import sys
import argparse
import glob
import json
import os
import re
import subprocess
import time


odve_name="ODVE"
if odve_name in os.environ:
    odve=os.environ[odve_name]
    print ( f"ODVE variable is ({odve})")
else : 
    print ( f"ODVE is not defined")
    exit (1)

lib_path=f"{odve}/script/regress/"
sys.path.append(lib_path)
#local python classes
from readlist  import readlist
from list2json import list2json
from jobrunner import JobRunner
from runlog    import parse_run_log, extract_error
import manifest as mf


def seed_tag(status):
    """" seed=<n>" for a status line, empty when the log carried no marker."""
    return f"  seed={status.seed}" if status.seed else ""


def repro_cmd(result, status):
    """The make command that re-runs this job with the same seed: make takes
    the last assignment on its command line, so SEED= appended to the
    original command pins the seed and changes nothing else."""
    return f"{result.command} SEED={status.seed}" if status.seed else result.command

cwd=os.getcwd()
RULE = "=" * 78
THIN = "-" * 78
# Plusargs every run gets through RUN_OPTS+= unless the list entry or -ropts
# already carries the same +UVM_ key: stop at the first UVM error rather than
# simulate on past it. UVM takes the first +UVM_MAX_QUIT_COUNT it sees, so a
# user's value must replace ours, not follow it.
DEFAULT_PLUSARGS = "+UVM_MAX_QUIT_COUNT=1"


def test_name(opts):
    """UVM test a list entry names, for the -exer report. Empty when the entry
    sets none: the TB then runs whatever top.sv's run_test() call hardcodes."""
    m = re.search(r"(?:^|\s)TESTNAME=(\S+)", opts)
    return m.group(1).strip("'\"") if m else ""


def print_output(result, tail):
    """Dump a job's captured make output (whole thing, or the last `tail` lines)."""
    text = result.stdout
    if result.stderr.strip():
        text += ("\n" if text and not text.endswith("\n") else "") + result.stderr
    lines = text.splitlines()
    if tail and len(lines) > tail:
        print(f"... ({len(lines) - tail} earlier lines omitted, -tail {tail})")
        lines = lines[-tail:]
    for line in lines:
        print(line)


def print_log(path, tail):
    """Print a run's run.log (whole thing, or the last `tail` lines)."""
    try:
        with open(path, encoding="utf-8", errors="replace") as f:
            lines = f.read().splitlines()
    except OSError as e:
        print(f"(cannot read {path}: {e})")
        return
    if tail and len(lines) > tail:
        print(f"... ({len(lines) - tail} earlier lines omitted, -tail {tail})")
        lines = lines[-tail:]
    for line in lines:
        print(line)


def main():
    parser = argparse.ArgumentParser(description="Regression runner script by regress list")
    parser.add_argument("top_list", help="Regression list name")
    parser.add_argument("-max_jobs", "-j", "--max_jobs", type=int, default=4,
                        help="How many runs to simulate at the same time (default 4)")
    parser.add_argument("-no_comp", "--no_comp", action="store_true", help="Skip the compile step and run the list against the existing build")
    parser.add_argument("-ropts", "--ropts", default="",
                        help='Extra make variables applied to BOTH the compile and the run jobs, '
                             'e.g. -ropts="VERILATOR=1" (or "VERI=1") to run the list under '
                             'Verilator instead of Questa. UVM plusargs go through RUN_OPTS, '
                             'e.g. -ropts="RUN_OPTS+=+UVM_VERBOSITY=UVM_HIGH"; giving '
                             '+UVM_MAX_QUIT_COUNT there replaces the default '
                             f'"{DEFAULT_PLUSARGS}". Other make variables work too, '
                             'e.g. -ropts="TIMEOUT=30" for a 30-minute cap per run, or '
                             '-ropts="SEED=101" to run the whole list under one seed instead of '
                             'a random seed per run')
    parser.add_argument("-tail", "--tail", type=int, default=0, metavar="LINES",
                        help="Print only the last LINES lines of each log (default: whole log)")
    parser.add_argument("-quiet", "-q", "--quiet", action="store_true",
                        help="Print only the status line per run, not its run.log")
    parser.add_argument("-cov", "--cov", action="store_true",
                        help="Functional coverage: build and run with FCOV=1, then merge every run's dump and "
                             "write cov/index.html (cov.html, cov.txt, cov.xml ...) next to the run dirs")
    parser.add_argument("-ccov", "--ccov", action="store_true",
                        help="Code coverage: build and run with CCOV=1 (Verilator: coverage.dat per run, "
                             "reported into cov/code/; Questa needs a licensed edition)")
    parser.add_argument("-exer", "--exer", action="store_true",
                        help="Extract errors: after the summary, re-read every failed run's "
                             "run.log and print its test name, error message and make command")

    args = parser.parse_args()
    maxj = args.max_jobs
    if args.cov:
        args.ropts = (args.ropts + " FCOV=1").strip()
    if args.ccov:
        args.ropts = (args.ropts + " CCOV=1").strip()

    tlist=f"{cwd}/../rlist/{args.top_list}.list"
    print (f"file.list is : {tlist}")

    rf = readlist(f"{tlist}")
    rf.readfile()
    rf.printline()

    l2j = list2json ()
    try:
        cmdsj = l2j.convert2j(rf.getlines())
    except ValueError as e:
        print(f"Bad regression list {tlist}: {e}")
        exit(1)
    if not cmdsj:
        print(f"Regression list {tlist} has no runs.")
        exit(1)
    print(json.dumps(cmdsj, indent=4))

    try:
        run_dirs = l2j.resolve(cmdsj, args.ropts)
    except ValueError as e:
        print(f"Bad regression list {tlist} (with -ropts {args.ropts!r}): {e}")
        exit(1)
    cmdsl = l2j.gencmd(cmdsj, args.ropts, DEFAULT_PLUSARGS)
    names = list(cmdsj)
    jobs = list(zip(names, cmdsl))
    for name, cmd in jobs:
        print(f"{name}: {cmd}")

    exec_id = mf.new_exec_id(args.top_list)
    os.environ["ODVE_EXEC_ID"] = exec_id
    sim = mf.simulator(args.ropts)
    manifest_path = os.path.join(cwd, f"regress_{args.top_list}.manifest.json")
    junit_path = os.path.join(cwd, f"regress_{args.top_list}.junit.xml")
    manifest = {
        "format": mf.FORMAT, "exec_id": exec_id, "status": "running",
        "started": time.strftime("%Y-%m-%dT%H:%M:%S%z"), "finished": None,
        "host": os.uname().nodename if hasattr(os, "uname") else None,
        "work_dir": cwd, "list": args.top_list, "list_file": tlist,
        "ropts": args.ropts, "max_jobs": maxj, "no_comp": args.no_comp,
        "cov": args.cov, "ccov": args.ccov, "default_plusargs": DEFAULT_PLUSARGS,
        "simulator": sim, "simulator_version": mf.simulator_version(sim),
        "git": mf.git_info(odve), "compile": None, "jobs": [],
    }
    mf.write_json(manifest_path, manifest)
    print(f"execution id: {exec_id} ({sim}: {manifest['simulator_version']}; "
          f"git {manifest['git']['rev'] or '?'}{' dirty' if manifest['git']['dirty'] else ''})")

    if args.ropts:
        print(f"extra make args (-ropts): {args.ropts}")
    print(f"max parallel runs: {maxj}; default plusargs: {DEFAULT_PLUSARGS} (RUN_OPTS+=; override via -ropts)")

    if not args.no_comp:
        # -ropts must reach the compile too, otherwise the list would be built
        # with one simulator and run with another.
        comp_cmd = f"make clean all {args.ropts}".rstrip()
        print(f"\n{RULE}\ncompile: {comp_cmd}")
        result = JobRunner(1).run_jobs([("compile", comp_cmd)])[0]
        print_output(result, args.tail)
        print(f"{THIN}\ncompile: {'OK' if result.returncode == 0 else 'FAIL'} "
              f"(exit {result.returncode}, {result.seconds:.1f}s)")
        manifest["compile"] = {"cmd": comp_cmd, "returncode": result.returncode,
                               "seconds": round(result.seconds, 3)}
        if result.returncode != 0:
            manifest.update(status="compile failed", finished=time.strftime("%Y-%m-%dT%H:%M:%S%z"))
            mf.write_json(manifest_path, manifest)
            compile_job = {"name": "compile", "test": "compile", "verdict": "FAIL",
                           "reason": f"compile failed (exit {result.returncode})",
                           "seconds": result.seconds, "cmd": comp_cmd}
            mf.write_junit(junit_path, args.top_list, exec_id, [compile_job],
                           {"simulator": sim, "git_rev": manifest["git"]["rev"]}, manifest["started"])
            print("Compile failed (see output above) -- aborting regression run.")
            exit(1)

    # What a run dir may hold from an earlier regression: the verdict is read
    # from run.log and the coverage report takes every dump it finds, so a run
    # that dies before writing its own must not leave the old ones standing in.
    for name in names:
        clear_outputs(os.path.join(cwd, run_dirs[name]))

    statuses = {}

    def on_done(result, done, total):
        """Called as each run finishes: judge it from its log, print the status
        line and (unless -quiet) the log itself, then let the others continue."""
        log = os.path.join(cwd, run_dirs[result.name], "run.log")
        status = parse_run_log(log, result.returncode)
        statuses[result.name] = (status, result, log)
        print(f"\n{RULE}")
        print(f"[{done}/{total}] {result.name}: {status.verdict}  ({result.seconds:.1f}s)  {status.reason}{seed_tag(status)}")
        if status.last_error:
            print(f"  last: {status.last_error}")
        print(f"  log : {log}")
        if not args.quiet:
            print(THIN)
            if os.path.isfile(log):
                print_log(log, args.tail)
            else:
                # No log to show -- fall back to what make itself printed.
                print_output(result, args.tail)
        sys.stdout.flush()

    started = time.monotonic()
    JobRunner(maxj).run_jobs(jobs, on_done)
    elapsed = time.monotonic() - started

    # Summary table in list order, once everything has finished.
    failed = [n for n in names if not statuses[n][0].passed]
    print(f"\n{RULE}")
    print(f"Regression {args.top_list}: {len(names)} run(s), {len(names) - len(failed)} passed, "
          f"{len(failed)} failed, {elapsed:.1f}s")
    print(THIN)
    width = max(len(n) for n in names)
    for name in names:
        status, result, log = statuses[name]
        line = f"{status.verdict}  {name:<{width}}  {result.seconds:7.1f}s  {status.reason}{seed_tag(status)}"
        if not status.passed and status.last_error:
            line += f"\n      last: {status.last_error}"
        print(line)
    print(RULE)

    # -exer: one block per failed run, read back from its own log so it also
    # picks up a reason the log only got at the end (e.g. the TIMEOUT marker).
    if args.exer:
        if failed:
            print(f"\nExtracted errors (-exer): {len(failed)} failed run(s)")
            print(RULE)
            for name in failed:
                status, result, log = statuses[name]
                test = test_name(cmdsj[name]["cmd"])
                print(f"TestName: {name}" + (f" ({test})" if test else ""))
                print(f"ErrorMsg: {extract_error(log, status.reason)}")
                print(f"Seed    : {status.seed or 'not recorded (no ODVE_SEED marker in the log)'}")
                print(f"Cmd     : {result.command}")
                print(f"Repro   : {repro_cmd(result, status)}")
                print(f"Log     : {log}")
                print(THIN)
        else:
            print("-exer: every run passed, no errors to extract.")

    # The record of this execution: manifest + JUnit, before coverage (which
    # never changes the verdict) so a coverage crash cannot lose them.
    jobs_rec = []
    for name in names:
        status, result, log = statuses[name]
        jobs_rec.append({
            "name": name, "test": mf.make_var(cmdsj[name]["cmd"] + " " + args.ropts, "TESTNAME"),
            "seed": status.seed, "run_dir": os.path.join(cwd, run_dirs[name]), "log": log,
            "verdict": status.verdict, "reason": status.reason,
            "error": None if status.passed else extract_error(log, status.reason),
            "timed_out": status.timed_out, "seconds": round(result.seconds, 3),
            "returncode": result.returncode, "cmd": result.command,
            "repro": repro_cmd(result, status)})
    manifest.update(status="failed" if failed else "passed", jobs=jobs_rec,
                    finished=time.strftime("%Y-%m-%dT%H:%M:%S%z"), seconds=round(elapsed, 3),
                    passed=len(names) - len(failed), failed=len(failed))
    mf.write_json(manifest_path, manifest)
    mf.write_junit(junit_path, args.top_list, exec_id, jobs_rec,
                   {"simulator": sim, "simulator_version": manifest["simulator_version"],
                    "git_rev": manifest["git"]["rev"], "git_dirty": manifest["git"]["dirty"],
                    "ropts": args.ropts, "work_dir": cwd}, manifest["started"])
    print(f"manifest: {manifest_path}\njunit   : {junit_path}")

    if args.cov or args.ccov:
        coverage_report(args, names, run_dirs, exec_id)

    if failed:
        print("One or more regression runs failed: " + ", ".join(failed))
        exit(1)


# Files a run leaves in its directory that a later regression must not
# mistake for its own: the log the verdict comes from, the functional-coverage
# dump and its checkpoints (cov.dump.0/1), the code-coverage databases.
STALE_OUTPUTS = ("run.log", "cov.dump", "cov.dump.*", "coverage.dat", "cov.ucdb")


def clear_outputs(run_dir):
    """Remove an earlier run's outputs (STALE_OUTPUTS) from run_dir, if any."""
    for pat in STALE_OUTPUTS:
        for path in glob.glob(os.path.join(run_dir, pat)):
            try:
                os.remove(path)
            except OSError as e:
                print(f"warning: cannot remove stale {path}: {e}")


def coverage_report(args, names, run_dirs, exec_id=None):
    """After the runs: merge the dumps (and the Verilator coverage.dat files)
    into cov/ and print one line. Coverage trouble never changes the exit
    code - the tests decide that - but it is said out loud."""
    covgen = os.path.join(odve, "script", "cov", "covgen.py")
    out = os.path.join(cwd, "cov")
    run_dirs = [os.path.join(cwd, run_dirs[n]) for n in names]
    print(f"\n{RULE}")
    if args.cov:
        # where cov.mk's acov wrote the model: $(COMP_DIR)/cov, COMP_DIR=build
        # unless -ropts moved it
        comp_dir = list2json.last_var(args.ropts, "COMP_DIR") or "build"
        covmap = os.path.join(cwd, comp_dir, "cov", "covmap.json")
        dbfile = os.path.join(out, "cov.db.json")
        os.makedirs(out, exist_ok=True)
        # a database from an earlier regression must not pass for this one's
        if os.path.exists(dbfile):
            os.remove(dbfile)
        # --exec: a dump an earlier execution left in a run dir is not ours
        r = subprocess.run([sys.executable, covgen, "merge", covmap] + run_dirs + ["-o", dbfile]
                           + (["--exec", exec_id] if exec_id else []),
                           capture_output=True, text=True)
        for line in (r.stdout + r.stderr).splitlines():
            if "skipped" in line:
                print(line)
        if not os.path.isfile(dbfile):
            print("coverage: merge failed:\n" + (r.stdout + r.stderr).strip())
            return
        if r.returncode != 0:
            # merge still writes what it could: report it, but say it is partial
            print(f"coverage: merge exited {r.returncode} - some dumps were not merged (see 'skipped' above)")
        cmd = [sys.executable, covgen, "report", dbfile, "-o", out, "-q"]
        if args.ccov:
            dats = [d for d in run_dirs if os.path.isfile(os.path.join(d, "coverage.dat"))]
            if dats:
                cmd += ["--code-cov"] + dats
        r = subprocess.run(cmd, capture_output=True, text=True)
        for line in (r.stdout + r.stderr).splitlines():
            if line.startswith("[ODVE_COV]") or "code coverage" in line:
                print(line)
        try:
            d = json.load(open(dbfile))
            print(f"functional cov: {100.0 * d['covered'] / d['n'] if d['n'] else 0.0:.1f}% "
                  f"({d['covered']}/{d['n']} bins" + (f", {len(d['skipped'])} covergroup(s) skipped" if d['skipped'] else "")
                  + f") -> {out}/index.html")
        except (OSError, ValueError, KeyError):
            print("coverage: report failed:\n" + (r.stdout + r.stderr).strip())
    elif args.ccov:
        dats = [d for d in run_dirs if os.path.isfile(os.path.join(d, "coverage.dat"))]
        if not dats:
            print("code coverage: no coverage.dat in any run dir (Verilator writes one with CCOV=1; ModelSim Starter cannot)")
            return
        r = subprocess.run([sys.executable, covgen, "codecov"] + dats + ["-o", out], capture_output=True, text=True)
        text = (r.stdout + r.stderr).strip()
        print(text.splitlines()[-1] if text else "code coverage: no output")


if __name__ == "__main__":
    main()
