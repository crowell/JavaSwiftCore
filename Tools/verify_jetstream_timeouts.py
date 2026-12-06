#!/usr/bin/env python3
"""Verify the default-iteration Swift timeouts from a completed JetStream 2.2 inventory on macOS."""
import argparse
from datetime import datetime, timezone
import hashlib
import json
import math
import os
from pathlib import Path
import platform
import signal
from statistics import median
import sys

from benchmark_jetstream import FLAGS, SYSTEM_JSC, benchmark_names, git, on_alarm, probe_jit, run


def timeout_workloads(inventory, names, suite_revision):
    if (inventory["iteration_override"] is not None or inventory["shell_flags"] != FLAGS
            or inventory["jetstream"]["revision"] != suite_revision or inventory["profile"] != "isolated"):
        raise ValueError("inventory must use the same upstream revision, shell flags and default iterations")
    rows = inventory["results"]
    if set(rows) != set(names) or any(
        set(row) != {"swift", "jsc"} or any(
            not isinstance(run, dict) or run.get("status") not in {"complete", "timeout", "incomplete"}
            for run in row.values()
        ) for row in rows.values()
    ):
        raise ValueError("inventory is still missing engine results")
    return [name for name in names if rows[name]["swift"]["status"] == "timeout"]


def collect(shell, suite, env, name, deadline, directory, attempts, save):
    while True:
        result = run(shell, suite, env, [name], deadline, directory / str(len(attempts) + 1), name, None)
        result["deadline_seconds"] = deadline
        attempts.append(result)
        save()
        if result["status"] != "timeout":
            return result
        deadline *= 4


def summarize(name, trials):
    order = [trial["engine"] for trial in trials]
    if order not in (["swift", "jsc"] * 3, ["jsc", "swift"] * 3) or any(
        not t["attempts"] or any(attempt["status"] != "timeout" for attempt in t["attempts"][:-1])
        for t in trials
    ):
        return {"status": "incomplete"}
    summary = {}
    for engine in ("swift", "jsc"):
        runs = [trial["attempts"][-1] for trial in trials if trial["engine"] == engine]
        if len(runs) != 3 or any(
            run["status"] != "complete" or run["started_workloads"] != [name]
            or set(run["workload_scores"]) != {name} or run["exit_code"] != 0
            or any(v is None or not math.isfinite(v) or v <= 0 for v in
                   (run["score"], run["workload_scores"][name], run["wall_seconds"], run["peak_rss_bytes"]))
            for run in runs
        ):
            return {"status": "incomplete"}
        summary[engine] = {"median_wall_seconds": median(run["wall_seconds"] for run in runs),
                           "median_peak_rss_bytes": median(run["peak_rss_bytes"] for run in runs)}
    ratio = summary["swift"]["median_wall_seconds"] / summary["jsc"]["median_wall_seconds"]
    return dict(summary, swift_over_jsc=ratio, status="pass" if ratio <= 1.25 else "over_target")


def summarize_builds(name, trials, order):
    if "baseline" not in order:
        return summarize(name, trials)
    if [trial["engine"] for trial in trials] != list(order) * 3:
        return {"status": "incomplete"}
    current = summarize(name, [trial for trial in trials if trial["engine"] != "baseline"])
    previous = summarize(name, [
        dict(trial, engine="swift") if trial["engine"] == "baseline" else trial
        for trial in trials if trial["engine"] != "swift"
    ])
    if current["status"] == "incomplete" or previous["status"] == "incomplete":
        return {"status": "incomplete"}
    before = previous["swift"]
    return dict(current, baseline=before, baseline_over_jsc=previous["swift_over_jsc"],
                baseline_over_swift=before["median_wall_seconds"] / current["swift"]["median_wall_seconds"])


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--inventory", type=Path, required=True)
    parser.add_argument("--suite", type=Path, required=True)
    parser.add_argument("--swift-shell", type=Path, required=True)
    parser.add_argument("--revision", required=True, help="tested Swift source revision")
    parser.add_argument("--baseline-shell", type=Path, help="additional release shell to measure in each round")
    parser.add_argument("--baseline-revision", help="source revision of the baseline shell")
    parser.add_argument("--output", type=Path, required=True)
    parser.add_argument("--test", action="append", help="select a subset of the inventory's Swift timeouts")
    parser.add_argument("--initial-deadline", type=int, default=900, help="initial wall seconds per fresh process")
    args = parser.parse_args()
    if sys.platform != "darwin" or args.initial_deadline <= 0:
        parser.error("verification requires macOS and a positive initial deadline")
    if (args.baseline_shell is None) != (args.baseline_revision is None):
        parser.error("--baseline-shell and --baseline-revision go together")
    suite = args.suite.resolve(strict=True)
    if git(suite, "status", "--porcelain") or "JetStream 2.2" not in (suite / "index.html").read_text():
        parser.error("provide an unmodified JetStream 2.2 checkout")
    env = {k: v for k, v in os.environ.items() if not k.startswith(("DYLD_", "JSC_", "SWIFTJS_"))}
    signal.signal(signal.SIGALRM, on_alarm)
    suite_revision = git(suite, "rev-parse", "HEAD")
    inventory = json.loads(args.inventory.read_text())
    names = benchmark_names(suite, env)
    queue = timeout_workloads(inventory, names, suite_revision)
    selected = queue if args.test is None else list(dict.fromkeys(args.test))
    if set(selected) - set(queue):
        parser.error("requested workload did not time out on Swift in the inventory")
    shells = {"swift": args.swift_shell.resolve(strict=True), "jsc": SYSTEM_JSC}
    if args.baseline_shell is not None:
        shells["baseline"] = args.baseline_shell.resolve(strict=True)
    args.output.mkdir(parents=True, exist_ok=False)
    report = {"jetstream_revision": suite_revision, "swift_revision": args.revision, "shell_flags": FLAGS,
              "iteration_override": None, "inventory_sha256": hashlib.sha256(args.inventory.read_bytes()).hexdigest(),
              "inventory_processes": len(names) * 2, "timeout_workloads": queue, "selected_workloads": selected,
              "engine_sha256": {k: hashlib.sha256(v.read_bytes()).hexdigest() for k, v in shells.items()},
              "architecture": platform.machine(), "macos": platform.mac_ver()[0], "jit_options": probe_jit(env),
              "started_utc": datetime.now(timezone.utc).isoformat(), "results": {}}
    if "baseline" in shells:
        report["baseline_revision"] = args.baseline_revision

    def save():
        temporary = args.output / "report.tmp"
        temporary.write_text(json.dumps(report, indent=2) + "\n")
        temporary.replace(args.output / "report.json")

    save()
    for index, name in enumerate(selected):
        row = report["results"][name] = {"status": "running", "trials": []}
        order = ("jsc", "swift") if index % 2 == 0 else ("swift", "jsc")
        if "baseline" in shells:
            order = ("jsc", "baseline", "swift") if index % 2 == 0 else ("jsc", "swift", "baseline")
        deadlines = dict.fromkeys(shells, args.initial_deadline)
        for i, engine in enumerate(order * 3):
            attempts = []
            row["trials"].append({"engine": engine, "attempts": attempts})
            save()
            last = collect(shells[engine], suite, env, name, deadlines[engine],
                           args.output / name / f"{i + 1}-{engine}", attempts, save)
            deadlines[engine] = last["deadline_seconds"]
            print(f"{name} {engine} {i // len(order) + 1}: {last['status']}, {last['wall_seconds']:.3f} s", flush=True)
            save()
            if last["status"] != "complete":
                break
        row.update(summarize_builds(name, row["trials"], order))
        save()
    return int(any(row["status"] != "pass" for row in report["results"].values()))


if __name__ == "__main__":
    sys.exit(main())
