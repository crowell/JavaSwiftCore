#!/usr/bin/env python3
"""Run the upstream JetStream 2.2 CLI with JIT-disabled JSC and the Swift shell."""
import argparse
from datetime import datetime, timezone
import hashlib
import json
import math
import os
from pathlib import Path
import platform
import plistlib
import re
import signal
import subprocess
import sys
import time

from compare import SYSTEM_JSC

FLAGS = ["--useJIT=false", "--watchdog=0"]
NUMBER = r"[0-9]+(?:\.[0-9]+)?(?:[eE][+-]?[0-9]+)?"
RUNNING = re.compile(r"^Running (.+):$")
SCORE = re.compile(rf"^\s+Score:\s*({NUMBER})\s*$")
TOTAL = re.compile(rf"^Total Score:\s*({NUMBER})\s*$")
SUITE_VARIABLES = "const isInBrowser = false, isD8 = false, isSpiderMonkey = false; var testList;"
JIT_OPTIONS = ["useJIT", "useBaselineJIT", "useDFGJIT", "useFTLJIT", "useRegExpJIT", "useBBQJIT", "useOMGJIT"]


class Deadline(Exception):
    pass


def on_alarm(_number, _frame):
    raise Deadline


def git(suite, *args):
    return subprocess.check_output(["git", "-C", suite, *args], text=True).strip()


def benchmark_names(suite, env):
    list_names = "print(JSON.stringify(JetStream.benchmarks.map(b => b.name)));"
    command = [SYSTEM_JSC, *FLAGS, "-e", SUITE_VARIABLES, "JetStreamDriver.js", "-e", list_names]
    names = json.loads(subprocess.check_output(command, cwd=suite, env=env, timeout=30))
    if not names or len(set(names)) != len(names):
        raise ValueError("JetStream driver returned an empty or duplicate benchmark list")
    return names


def probe_jit(env):
    script = ("const options = jscOptions();"
              f"print(JSON.stringify(Object.fromEntries({json.dumps(JIT_OPTIONS)}"
              ".map(name => [name, options[name]]))));")
    options = json.loads(subprocess.check_output([SYSTEM_JSC, *FLAGS, "-e", script],
                                                 env=env, timeout=10))
    if options.get("useJIT") not in (0, False) or any(options.values()):
        raise RuntimeError("JSC did not confirm the JIT was disabled")
    return options


def read_scores(output):
    scores = {}
    score = None
    active = None
    started = []
    for line in output.splitlines():
        if match := RUNNING.fullmatch(line):
            active = match[1]
            started.append(active)
        elif active is not None and (match := SCORE.fullmatch(line)):
            value = float(match[1])
            if math.isfinite(value) and value > 0:
                scores[active] = value
            active = None
        elif match := TOTAL.fullmatch(line):
            value = float(match[1])
            if math.isfinite(value) and value > 0:
                score = value
    return score, scores, started


def run(shell, suite, env, expected, timeout, directory, workload, iterations):
    command = [shell, *FLAGS]
    if workload is not None:
        settings = "testList = " + json.dumps([workload]) + ";"
        if iterations is not None:
            settings += f"testIterationCount = {iterations};"
        command += ["-e", settings]
    command.append("cli.js")
    output_path, error_path = directory / "stdout.log", directory / "stderr.log"
    directory.mkdir(parents=True, exist_ok=False)
    timed_out = False
    with output_path.open("wb") as output, error_path.open("wb") as error:
        started = time.perf_counter()
        process = subprocess.Popen(command, cwd=suite, env=env, stdin=subprocess.DEVNULL,
                                   stdout=output, stderr=error)
        signal.setitimer(signal.ITIMER_REAL, timeout)
        try:
            try:
                _, status, usage = os.wait4(process.pid, 0)
            except Deadline:
                timed_out = True
                try:
                    os.kill(process.pid, signal.SIGKILL)
                except ProcessLookupError:
                    pass
                _, status, usage = os.wait4(process.pid, 0)
        except BaseException:
            process.kill()
            process.wait()
            raise
        finally:
            signal.setitimer(signal.ITIMER_REAL, 0)
        wall_seconds = time.perf_counter() - started
        process.returncode = os.waitstatus_to_exitcode(status)

    text = output_path.read_text(encoding="utf-8", errors="replace")
    errors = error_path.read_text(encoding="utf-8", errors="replace")
    score, scores, started_plans = read_scores(text)
    lines = [line for line in (text + "\n" + errors).splitlines() if line.strip()]
    complete = score is not None and set(scores) == set(expected)
    complete = complete and sorted(started_plans) == sorted(expected)
    has_reported_error = any(line.startswith(("JetStream2 failed:", "Error in runCode:")) for line in lines)
    if timed_out:
        outcome = "timeout"
    elif process.returncode or has_reported_error or not complete:
        outcome = "incomplete"
    else:
        outcome = "complete"
    return {
        "status": outcome, "exit_code": process.returncode,
        "wall_seconds": wall_seconds, "peak_rss_bytes": usage.ru_maxrss,
        "cpu_seconds": usage.ru_utime + usage.ru_stime,
        "score": score if outcome == "complete" else None,
        "workload_scores": scores, "started_workloads": started_plans,
        "diagnostic": lines[-1] if lines and outcome != "complete" else None,
    }


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--suite", type=Path, required=True, help="clean WebKit/JetStream 2.2 checkout")
    parser.add_argument("--swift-shell", type=Path, required=True, help="path to a release swiftjs-jsc")
    parser.add_argument("--revision", help="Git revision of the Swift executable's sources")
    parser.add_argument("--output", type=Path, required=True, help="new directory for logs and report.json")
    parser.add_argument("--isolated", action="store_true", help="run the CLI in a fresh process for each workload")
    parser.add_argument("--test", action="append", help="select a workload with --isolated (default runs all)")
    parser.add_argument("--iterations", type=int, help="override JetStream's iteration count with --isolated")
    parser.add_argument("--timeout", type=float, help="wall seconds per process (default 90 isolated or 900 suite)")
    args = parser.parse_args()
    if sys.platform != "darwin":
        parser.error("this runner uses macOS wait4 peak RSS units and the macOS system JSC")
    if (args.test or args.iterations is not None) and not args.isolated:
        parser.error("--test and --iterations require --isolated")
    if args.iterations is not None and args.iterations < 5:
        parser.error("--iterations must allow a startup run and at least four follow-up iterations")
    timeout = args.timeout if args.timeout is not None else (90 if args.isolated else 900)
    if not math.isfinite(timeout) or timeout <= 0:
        parser.error("--timeout must be finite and positive")

    suite, swift = args.suite.resolve(strict=True), args.swift_shell.resolve(strict=True)
    if git(suite, "status", "--porcelain") or "JetStream 2.2" not in (suite / "index.html").read_text():
        parser.error("provide an unmodified JetStream 2.2 checkout")
    env = {key: value for key, value in os.environ.items() if not key.startswith(("DYLD_", "JSC_", "SWIFTJS_"))}
    signal.signal(signal.SIGALRM, on_alarm)
    jit_options = probe_jit(env)
    names = benchmark_names(suite, env)
    selection = args.test or names
    if len(set(selection)) != len(selection) or set(selection) - set(names):
        parser.error("provide unique names from the JetStream shell workload list")

    def sha256(path):
        return hashlib.sha256(path.read_bytes()).hexdigest()

    with (SYSTEM_JSC.parent.parent / "Resources" / "Info.plist").open("rb") as stream:
        jsc_version = plistlib.load(stream)["CFBundleVersion"]
    chip, ram = subprocess.check_output(["sysctl", "-n", "machdep.cpu.brand_string", "hw.memsize"],
                                        text=True).splitlines()
    report = {
        "start_time_utc": datetime.now(timezone.utc).isoformat(timespec="seconds"),
        "host": {"architecture": platform.machine(), "macos": platform.mac_ver()[0],
                 "chip": chip, "ram_bytes": int(ram)},
        "swift": {"revision": args.revision, "sha256": sha256(swift)},
        "jsc": {"framework_version": jsc_version, "shell_sha256": sha256(SYSTEM_JSC),
                "jit_options": jit_options},
        "jetstream": {"revision": git(suite, "rev-parse", "HEAD"), "default_workloads": names,
                      "selected_workloads": selection if args.isolated else names},
        "profile": "isolated" if args.isolated else "default-suite",
        "iteration_override": args.iterations,
        "process_timeout_seconds": timeout, "shell_flags": FLAGS, "results": {},
    }
    args.output.mkdir(parents=True, exist_ok=False)
    report_path = args.output / "report.json"
    shells = {"swift": swift, "jsc": SYSTEM_JSC}
    for i, workload in enumerate(selection if args.isolated else [None]):
        name = workload if workload is not None else "suite"
        order = ("jsc", "swift") if i % 2 == 0 else ("swift", "jsc")
        results = report["results"][name] = {}
        for engine in order:
            result = run(shells[engine], suite, env, [workload] if workload else names,
                         timeout, args.output / name / engine, workload, args.iterations)
            results[engine] = result
            print(f"{name} {engine}. {result['status']}, {result['wall_seconds']:.2f} s, "
                  f"{result['peak_rss_bytes'] / 2**20:.1f} MiB", flush=True)
            staged = report_path.with_suffix(".tmp")
            staged.write_text(json.dumps(report, indent=2) + "\n", encoding="utf-8")
            staged.replace(report_path)


if __name__ == "__main__":
    main()
