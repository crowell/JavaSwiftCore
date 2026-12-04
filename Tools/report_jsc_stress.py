#!/usr/bin/env python3
"""Summarize completed WebKit stress plans, preserving accepted nonzero exits."""
import argparse
from collections import Counter
import csv
import gzip
import hashlib
import json
from pathlib import Path
import shlex


def captured_output(path, name, script, unique):
    if not unique:
        return "", ""
    if not path.is_file():
        # WebKit removes zero-byte .out files after the run. Only infer empty
        # output if this plan actually captured the process stream to that file.
        for line in script.splitlines():
            for marker in ("| { tee ", "| { cat > "):
                _, found, tail = line.partition(marker)
                if found:
                    words = shlex.shlex(tail, posix=True)
                    words.whitespace_split = True
                    words.commenters = ""
                    if next(words, "") == "../" + name + ".out":
                        return "", hashlib.sha256(b"").hexdigest()
        return "", ""
    with path.open("rb") as log:
        first = log.read(4096)
        digest = hashlib.sha256(first)
        for block in iter(lambda: log.read(65536), b""):
            digest.update(block)
    return first.decode("utf-8", errors="replace"), digest.hexdigest()


def report(root, out):
    rows = [line.rsplit(": ", 1) for line in (root / "results").read_text().splitlines()]
    upstream = Counter((name, verdict) for name, verdict in rows)
    names = Counter(name for name, _ in rows)
    seen, status, lockdown = Counter(), Counter(), Counter()
    unsupported = Counter()
    plan_ids = set()
    runner = root / ".runner"
    engine = str((root.parent / "jsc").resolve())
    out.mkdir(parents=True, exist_ok=True)
    table_path = out / "stress-cases.tsv.gz"
    temp = out / "stress-cases.tsv.gz.partial"
    with gzip.open(temp, "wt", encoding="utf-8", newline="") as stream:
        table = csv.writer(stream, delimiter="\t")
        table.writerow(["plan", "case", "upstream_verdict", "process_exit", "first_output_line", "plan_sha256", "output_sha256"])
        for row in (runner / "test_results").read_text().splitlines():
            index, run_id, code, mark = row.split()
            verdict = {"P": "PASS", "F": "FAIL"}[mark]
            if index in plan_ids:
                raise ValueError(f"Duplicate result for plan {index}")
            plan_ids.add(index)
            script = (runner / f"test_script_{index}").read_text()
            head = shlex.split(script.partition("\n")[0])
            # Preserve every launch argument and expectation across the two engine paths.
            normalized = script.replace(engine, "<jsc>").replace(run_id, "<run-id>")
            digest = hashlib.sha256(normalized.encode()).hexdigest()
            if head[:2] != ["echo", "Running"]:
                raise ValueError(f"Unrecognized upstream plan header for {index}")
            name = head[2]
            seen[name, verdict] += 1
            status[verdict, code] += 1
            if name.endswith(".lockdown"):
                lockdown[verdict, code] += 1
            path = root / (name + ".out")
            output, output_digest = captured_output(path, name, script, names[name] == 1)
            if verdict == "PASS":
                if "SwiftHarness:" in output:
                    unsupported["swift_shell_failure_accepted"] += 1
                elif "not supported by jsc binary" in output:
                    unsupported["upstream_reports_unsupported_instrumentation"] += 1
            lines = output.splitlines()
            table.writerow([index, name, verdict, code, lines[0] if lines else "", digest, output_digest])
    plans = sum(1 for _ in runner.glob("test_script_*"))
    if seen != upstream or len(plan_ids) != plans:
        raise ValueError("The driver verdicts and scheduled/completed plan counts disagree")
    temp.replace(table_path)
    compact = lambda counts: {f"{verdict} exit {code}": v for (verdict, code), v in sorted(counts.items())}
    summary = {"configurations": plans, "passes": sum(v for (verdict, _), v in status.items() if verdict == "PASS"),
               "process_exits_by_verdict": compact(status), "lockdown_exits_by_verdict": compact(lockdown),
               "diagnostics_among_upstream_passes": dict(unsupported)}
    (out / "stress-summary.json").write_text(json.dumps(summary, indent=2) + "\n")
    return summary


def compare_reference(out):
    def rows(folder):
        with gzip.open(folder / "stress-cases.tsv.gz", "rt", newline="", encoding="utf-8") as data:
            plans = {}
            for row in csv.DictReader(data, delimiter="\t"):
                index = int(row["plan"])
                if index in plans:
                    raise ValueError(f"Duplicate plan {index} in {folder}")
                plans[index] = row
            return plans

    swift = rows(out)
    native = rows(out / "jsc")
    if not swift or not native:
        raise ValueError("The stress comparison requires completed plans on both engines")
    if swift.keys() != native.keys():
        raise ValueError("The two stress runs scheduled different plan IDs")
    pairs, lockdown = Counter(), Counter()
    passed_output = Counter()
    exact_passes = 0
    tmp = out / "stress-comparison.tsv.gz.partial"
    with gzip.open(tmp, "wt", newline="", encoding="utf-8") as data:
        table = csv.writer(data, delimiter="\t")
        table.writerow(["plan", "case", "swift_verdict", "swift_exit", "jsc_verdict", "jsc_exit", "output_comparison"])
        for plan in sorted(swift):
            s, j = swift[plan], native[plan]
            if s["case"] != j["case"]:
                raise ValueError(f"Plan {plan} names different tests on the two engines")
            if s.get("plan_sha256") != j.get("plan_sha256"):
                raise ValueError(f"Plan {plan} has different launch options or expectations")
            a, b = s.get("output_sha256"), j.get("output_sha256")
            output = ("same" if a == b else "different") if a and b else "unavailable"
            table.writerow([plan, s["case"], s["upstream_verdict"], s["process_exit"],
                            j["upstream_verdict"], j["process_exit"], output])
            key = (s["upstream_verdict"], j["upstream_verdict"])
            label = {("PASS", "PASS"): "both_pass", ("PASS", "FAIL"): "swift_only_pass",
                     ("FAIL", "PASS"): "jsc_only_pass", ("FAIL", "FAIL"): "both_fail"}[key]
            pairs[label] += 1
            if label == "both_pass":
                passed_output[output] += 1
                if s.get("plan_sha256") and output == "same" and s["process_exit"] == j["process_exit"]:
                    exact_passes += 1
            if s["case"].endswith(".lockdown"):
                lockdown[label] += 1
    summary = {"configurations": len(swift), "verdict_pairs": pairs, "lockdown_verdict_pairs": lockdown,
               "output_of_paired_passes": passed_output, "passes_with_same_exit_and_output": exact_passes,
               "all_plans_passed_with_same_exit_and_output": exact_passes == len(swift)}
    tmp.replace(out / "stress-comparison.tsv.gz")
    (out / "stress-comparison.json").write_text(json.dumps(summary, indent=2) + "\n")
    return summary


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("results", type=Path)
    parser.add_argument("output", type=Path)
    parser.add_argument("--reference-results", type=Path, help="completed no-JIT JSC stress run on the same plans")
    args = parser.parse_args()
    print(json.dumps(report(args.results, args.output), indent=2))
    if args.reference_results:
        report(args.reference_results, args.output / "jsc")
        print(json.dumps(compare_reference(args.output), indent=2))
