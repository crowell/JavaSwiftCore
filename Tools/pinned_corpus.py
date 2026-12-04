#!/usr/bin/env python3
"""Record the pinned JSC corpus, verify Swift against it, or report host JSC differences."""
import argparse
import json
import os
from pathlib import Path
import plistlib
import sys
import tempfile

from compare import (CORPUS, ORACLE, ROOT, SYSTEM_JSC, RunError, bundled_cases,
                     jsc_outcome, locate_jsc, outcomes_match, swift_outcome, validate)
from compare_stress import file_digest, native_command, native_identity

VERSION = "WebKit-7625.2.8.11.9"
TIME_ZONE = "America/Los_Angeles"
FIXTURE = CORPUS.with_name(VERSION + ".jsonl")
RECEIPT = ROOT / "TestResults" / VERSION / "standalone-runs/cfeef638430a/test262/test262-summary.json"


def metadata():
    receipt = json.loads(RECEIPT.read_text(encoding="utf-8"))
    native = receipt["launcher_provenance"]["jsc"]
    if native["jit_disabled_probe"] is not True or native["source"] != "launched":
        raise RunError("expected a live no-JIT JSC release receipt")
    return {"corpus_sha256": file_digest(CORPUS), "oracle_sha256": file_digest(ORACLE),
            "webkit_revision": receipt["webkit_revision"], "jit_disabled": True, "time_zone": TIME_ZONE,
            "jsc_sha256": native["binary_sha256"], "framework_sha256": native["framework"]["sha256"]}


def load_reference(path, header, names):
    with path.open(encoding="utf-8") as stream:
        if json.loads(stream.readline()) != header:
            raise RunError("reference provenance differs from the corpus, oracle or pinned JSC")
        expected = {}
        for line in stream:
            row = json.loads(line)
            name = row["name"]
            if name in expected:
                raise RunError(f"duplicate reference case: {name}")
            validate(row["outcome"])
            expected[name] = row["outcome"]
    if set(expected) != set(names) or len(names) != len(expected):
        raise RunError("reference case names differ from the bundled corpus")
    return expected


def record(cases, header, library_dir, source_path):
    library_dir = library_dir.resolve(strict=True)
    shell = library_dir / "jsc"
    identity = native_identity(shell, library_dir)
    if (identity["executable"] != header["jsc_sha256"]
            or identity.get("JavaScriptCore.framework") != header["framework_sha256"]):
        raise RunError("recording requires the JSC shell and framework from the release receipt")
    command = native_command(shell, library_dir)
    # The oracle checks jscOptions().useJIT before evaluating every case.
    with tempfile.TemporaryDirectory(dir=FIXTURE.parent) as directory:
        staged = Path(directory) / FIXTURE.name
        with staged.open("w", encoding="ascii") as stream:
            print(json.dumps(header, sort_keys=True), file=stream)
            for name, source, after_jobs in cases:
                outcome = jsc_outcome(command, source, after_jobs, source_path, 60)
                row = {"name": name, "outcome": outcome}
                print(json.dumps(row, ensure_ascii=True, sort_keys=True, separators=(",", ":")), file=stream)
        load_reference(staged, header, [case[0] for case in cases])
        staged.replace(FIXTURE)
    print(f"Recorded {len(cases)} native outcomes in {FIXTURE}")


def check(cases, expected, evaluate, *, engine, informational=False):
    differences = 0
    for name, source, after_jobs in cases:
        actual = evaluate(source, after_jobs)
        if not outcomes_match(actual, expected[name]):
            differences += 1
            print(f"DIFFERENCE {name}\n  {engine}: {json.dumps(actual)}\n  Pinned JSC: {json.dumps(expected[name])}")
    summary = f"{engine} matched pinned JIT-disabled JSC on {len(cases) - differences}/{len(cases)} corpus scripts."
    print(summary)
    if os.environ.get("GITHUB_STEP_SUMMARY"):
        with open(os.environ["GITHUB_STEP_SUMMARY"], "a", encoding="utf-8") as stream:
            print(summary, file=stream)
    return int(differences != 0 and not informational)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    modes = parser.add_subparsers(dest="mode", required=True)
    modes.add_parser("record").add_argument("--jsc-library-dir", type=Path, required=True)
    modes.add_parser("check-swift").add_argument("--interpreter", type=Path, required=True)
    modes.add_parser("report-system-jsc").add_argument("--jsc", default=os.environ.get("JSC"))
    args = parser.parse_args()
    # The corpus constructs local dates within both 2024 daylight-saving transitions.
    os.environ["TZ"] = TIME_ZONE
    try:
        cases = bundled_cases()
        header = metadata()
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "source.json"
            if args.mode == "record":
                record(cases, header, args.jsc_library_dir, path)
                return 0
            expected = load_reference(FIXTURE, header, [case[0] for case in cases])
            if args.mode == "check-swift":
                binary = args.interpreter.resolve(strict=True)
                return check(cases, expected, lambda s, a: swift_outcome(binary, s, a, 60), engine="Swift")
            shell = Path(locate_jsc(args.jsc)).resolve(strict=True)
            label = f"JSC at {shell}"
            if SYSTEM_JSC.is_file() and shell.samefile(SYSTEM_JSC):
                with (SYSTEM_JSC.parent.parent / "Resources/Info.plist").open("rb") as stream:
                    label = "System JSC " + plistlib.load(stream)["CFBundleVersion"]
            return check(cases, expected, lambda s, a: jsc_outcome([shell], s, a, path, 60),
                         engine=label, informational=True)
    except (KeyError, TypeError, ValueError, OSError, RunError) as exc:
        print(f"pinned corpus: {exc}", file=sys.stderr)
        return 2


if __name__ == "__main__":
    sys.exit(main())
