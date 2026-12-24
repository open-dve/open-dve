import json
import os
import re

class list2json:
    def __init__(self):
        self.data = {}

    def convert2j (self, list):
        """`run_name : make vars...` per line, in list order. A name may appear
        only once: it becomes RUN_DIR, so two entries sharing it would write
        the same run.log."""
        for line in list :
            name, sep, opts = line.partition(":")
            name = name.strip()
            if not sep or not name:
                raise ValueError(f"malformed list entry (expected 'name : opts'): {line!r}")
            if name in self.data:
                raise ValueError(f"duplicate run name {name!r} in list")
            self.data[name] = {"cmd" : opts.strip()}
        return self.data

    @staticmethod
    def last_var(opts, var):
        """Value of the last plain `VAR=value` in a make argument string, or
        None: make keeps the last assignment of a command-line variable."""
        vals = re.findall(r"(?:^|\s)" + re.escape(var) + r"=(\S+)", opts or "")
        return vals[-1].strip("'\"") if vals else None

    @staticmethod
    def run_dir(name, opts, ropts=""):
        """Directory a run writes its run.log to, as its make command
        (gencmd) resolves it: RUN_DIR=<name>, then the entry's opts, then
        -ropts - the last RUN_DIR= on that line wins."""
        return list2json.last_var(f"RUN_DIR={name} {opts} {ropts or ''}", "RUN_DIR")

    def resolve(self, data, ropts=""):
        """The effective run directory of every entry ({name: dir}), checked
        for what the single compile and the parallel runs cannot handle:
        two entries resolving to one directory (they would overwrite each
        other's run.log), and a per-entry COMP_DIR (regress.py compiles once,
        `make clean all <ropts>`, so such an entry would run a build that
        was never made - move the whole regression with -ropts instead).
        Raises ValueError naming the entries."""
        dirs, errors = {}, []
        comp_dir = self.last_var(ropts, "COMP_DIR")
        for name in data:
            opts = data[name]["cmd"]
            dirs[name] = self.run_dir(name, opts, ropts)
            own = self.last_var(opts, "COMP_DIR")
            if own is not None and comp_dir is None:
                errors.append(f"entry {name!r} sets COMP_DIR={own}: per-entry COMP_DIR is not "
                              f"supported, the regression compiles once (give COMP_DIR in -ropts "
                              f"to move the whole build)")
        by_dir = {}
        for name, d in dirs.items():
            by_dir.setdefault(os.path.normpath(d), []).append(name)
        for d, names in by_dir.items():
            if len(names) > 1:
                errors.append(f"entries {', '.join(repr(n) for n in names)} all run in RUN_DIR={d} "
                              f"(they would overwrite each other's run.log)")
        if errors:
            raise ValueError("; ".join(errors))
        return dirs

    def gencmd (self, data, ropts="", default_plusargs=""):
        """Build one `make run` command per run in the list. `ropts` holds extra
        make variables applied to every job (e.g. "VERILATOR=1" to drive the
        list against Verilator instead of Questa). `default_plusargs` are
        appended as RUN_OPTS+=... -- the Makefiles' run-switch variable, which
        reaches vsim and the Verilator binary alike -- but only those whose
        +KEY the entry's own opts and `ropts` don't already carry, so a user's
        setting replaces the default instead of sitting next to it."""
        cmds = []
        ropts = (ropts or "").strip()
        for run in data :
            cmd=f'make run RUN_DIR={run} {data[run]["cmd"]}'
            given = data[run]["cmd"] + " " + ropts
            for plusarg in (default_plusargs or "").split():
                key = plusarg.split("=", 1)[0]
                if key not in given:
                    cmd=f'{cmd} RUN_OPTS+={plusarg}'
            if ropts:
                cmd=f'{cmd} {ropts}'
            cmds.append(cmd)
        return cmds
