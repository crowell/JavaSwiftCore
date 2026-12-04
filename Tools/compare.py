#!/usr/bin/env python3
"""Run each script in a fresh Swift interpreter and a verified JIT-disabled JSC realm."""
import argparse
import json
import os
import platform
import plistlib
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parent.parent
ORACLE = ROOT / "Tools" / "oracle.js"
CORPUS = ROOT / "Tests" / "Corpus" / "milestone.json"
SYSTEM_JSC = Path("/System/Library/Frameworks/JavaScriptCore.framework/Versions/A/Helpers/jsc")


class RunError(Exception):
    pass


def run_engine(command, timeout, source=None):
    try:
        run = subprocess.run(command, input=source, stdout=subprocess.PIPE,
                             stderr=subprocess.PIPE, timeout=timeout, check=False)
    except subprocess.TimeoutExpired as exc:
        raise RunError(f"{command[0]} timed out after {timeout:g}s") from exc
    if run.returncode != 0:
        detail = (run.stderr or run.stdout).decode("utf-8", errors="replace").strip()
        raise RunError(f"{command[0]} exited {run.returncode}: {detail[:1000]}")
    try:
        result = json.loads(run.stdout)
    except (ValueError, UnicodeError) as exc:
        raise RunError(f"{command[0]} emitted invalid JSON: {run.stdout[:200]!r}") from exc
    validate(result)
    return result


def validate(result):
    if not isinstance(result, dict) or result.get("kind") not in ("return", "throw", "error"):
        raise RunError(f"invalid engine outcome: {str(result)[:200]}")
    if result["kind"] == "error" and not isinstance(result.get("name"), str):
        raise RunError("missing error class")
    if result["kind"] != "error" or "value" in result:
        if not isinstance(result.get("value"), list) or not isinstance(result.get("objects"), list):
            raise RunError("missing value or object graph")


def swift_outcome(interpreter, source, after_jobs, timeout):
    arguments = [] if after_jobs is None else ["--after-jobs", after_jobs]
    return run_engine([interpreter, *arguments, "-"], timeout, source.encode("utf-8"))


def jsc_outcome(command, source, after_jobs, source_path, timeout):
    # ASCII JSON preserves source code units across the shell's file interface.
    payload = {"source": source, "afterJobs": after_jobs}
    source_path.write_text(json.dumps(payload, ensure_ascii=True), encoding="ascii")
    return run_engine([*command, "--useJIT=false", ORACLE, "--", source_path], timeout)


def outcomes_match(candidate, reference):
    if candidate["kind"] == reference["kind"] == "error" and "value" not in candidate:
        # The Swift shell can report an engine-generated exception by class alone.
        reference = {"kind": "error", "name": reference["name"]}
    # Canonical JSON keeps JSON booleans distinct from numbers, unlike Python equality.
    return json.dumps(candidate, sort_keys=True) == json.dumps(reference, sort_keys=True)


def compare_case(name, source, interpreter, jsc, source_path, timeout, after_jobs=None):
    try:
        swift = swift_outcome(interpreter, source, after_jobs, timeout)
        reference = jsc_outcome([jsc], source, after_jobs, source_path, timeout)
        if not outcomes_match(swift, reference):
            print(f"FAIL {name}\n  Swift: {json.dumps(swift)}\n  JSC:   {json.dumps(reference)}")
            return False
    except (OSError, ValueError, RunError) as exc:
        print(f"FAIL {name}: {exc}")
        return False
    print(f"PASS {name}")
    return True


def locate_jsc(explicit):
    if explicit:
        path = shutil.which(explicit)
    else:
        path = shutil.which("jsc") or (str(SYSTEM_JSC) if SYSTEM_JSC.is_file() else None)
    if not path:
        raise RunError("JSC shell unavailable; supply --jsc PATH or set JSC")
    return path


def bundled_cases():
    cases = json.loads(CORPUS.read_text(encoding="utf-8"))
    if not cases:
        raise RunError("empty corpus")
    return [(case["name"], case["source"], case.get("afterJobs")) for case in cases]


def sources(args):
    if args.expression is not None:
        if args.files:
            raise RunError("select either -e or script files")
        return [("-e", args.expression, args.after_jobs)]
    if args.files:
        return [(str(p), Path(p).read_bytes().decode("utf-8"), args.after_jobs) for p in args.files]
    if args.after_jobs is not None:
        raise RunError("--after-jobs requires an expression or script file")
    return bundled_cases()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("files", nargs="*", help="UTF-8 JavaScript files (default: bundled corpus)")
    parser.add_argument("-e", dest="expression", help="compare one script supplied as an argument")
    parser.add_argument("--after-jobs", help="evaluate an observation in the same realm after draining promise jobs")
    parser.add_argument("--jsc", default=os.environ.get("JSC"), help="path to a WebKit JSC shell")
    parser.add_argument("--interpreter", help="use a prebuilt swiftjs executable")
    parser.add_argument("--timeout", type=float, default=10, help="seconds per engine per case")
    args = parser.parse_args()
    if not 0 < args.timeout < float("inf"):
        parser.error("--timeout must be a finite positive number")
    try:
        cases = sources(args)
        jsc = locate_jsc(args.jsc)
        description = f"JSC {jsc}"
        if SYSTEM_JSC.is_file() and Path(jsc).samefile(SYSTEM_JSC):
            with (SYSTEM_JSC.parent.parent / "Resources" / "Info.plist").open("rb") as info:
                description += " (framework " + plistlib.load(info)["CFBundleVersion"] + ")"
        print(f"{description} | {platform.system()} {platform.release()} {platform.machine()} | --useJIT=false",
              flush=True)
        if args.interpreter:
            interpreter = Path(args.interpreter).resolve(strict=True)
        else:
            subprocess.run(["swift", "build", "--product", "swiftjs"], cwd=ROOT, check=True)
            directory = subprocess.check_output(["swift", "build", "--show-bin-path"], cwd=ROOT, text=True)
            interpreter = Path(directory.strip()) / "swiftjs"
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "source.json"
            passed = sum(compare_case(name, source, interpreter, jsc, path, args.timeout, after_jobs)
                         for name, source, after_jobs in cases)
        print(f"{passed}/{len(cases)} matched")
        return int(passed != len(cases))
    except (OSError, ValueError, RunError, subprocess.CalledProcessError) as exc:
        print(f"compare: {exc}", file=sys.stderr)
        return 2


if __name__ == "__main__":
    sys.exit(main())
