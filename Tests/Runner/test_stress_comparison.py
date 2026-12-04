import csv
import gzip
import importlib.util
import json
from pathlib import Path
import shlex
import subprocess
import sys
import tempfile
from types import SimpleNamespace
import unittest
from unittest import mock

PATH = Path(__file__).resolve().parents[2] / "Tools/report_jsc_stress.py"
SPEC = importlib.util.spec_from_file_location("stress_report", PATH)
REPORT = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(REPORT)
SPEC = importlib.util.spec_from_file_location("stress_runner", PATH.with_name("compare_stress.py"))
RUNNER = importlib.util.module_from_spec(SPEC)
with mock.patch.dict(sys.modules, {"report_jsc_stress": REPORT}):
    SPEC.loader.exec_module(RUNNER)


class StressComparison(unittest.TestCase):
    def test_complete_comparison_requires_matching_exits_and_captured_output(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            (root / "jsc").mkdir()
            header = ["plan", "case", "upstream_verdict", "process_exit", "plan_sha256", "output_sha256"]

            def record(folder, code, digest):
                with gzip.open(folder / "stress-cases.tsv.gz", "wt", newline="") as data:
                    writer = csv.writer(data, delimiter="\t")
                    writer.writerow(header)
                    writer.writerow([1, "expected-error", "PASS", code, "same plan", digest])

            record(root / "jsc", 3, "same bytes")
            for code, digest, exact in [(3, "same bytes", True), (0, "same bytes", False),
                                        (3, "different bytes", False), (3, "", False)]:
                record(root, code, digest)
                summary = REPORT.compare_reference(root)
                self.assertEqual(summary["verdict_pairs"], {"both_pass": 1})
                self.assertEqual(summary["passes_with_same_exit_and_output"], int(exact))
                self.assertEqual(summary["all_plans_passed_with_same_exit_and_output"], exact)

    def test_native_build_marker_is_read_from_the_real_binary(self):
        enabled = b"0000 S __ZN3JSC16SecAccel3EnabledE\n"
        disabled = b"0000 S __ZN3JSC17SecAccel3DisabledE\n"
        with mock.patch.object(RUNNER.shutil, "which", return_value="/usr/bin/nm"), mock.patch.object(subprocess, "run") as nm:
            for symbols, status, expected in [(enabled, 0, "enabled"), (disabled, 0, "disabled"),
                                               (b"", 0, "undetermined"), (enabled, 1, "undetermined")]:
                nm.return_value = subprocess.CompletedProcess([], status, stdout=symbols)
                self.assertEqual(RUNNER.native_build_marker("/native/oracle"), expected)
                self.assertEqual(nm.call_args.args[0], ["nm", "/native/oracle"])
            nm.return_value = subprocess.CompletedProcess([], 0, stdout=enabled + disabled)
            with self.assertRaisesRegex(ValueError, "Conflicting"):
                RUNNER.native_build_marker("/native/oracle")

    def test_both_shells_receive_the_native_selection_and_same_timeouts(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            args = SimpleNamespace(output=root, webkit=root, jobs=2, timeout=120, watchdog_ms=120000,
                                   jsc=root / "native shell", jsc_library_dir=root / "native libraries")
            args.jsc.write_bytes(b"reference binary")
            for role, shell in [("candidate", root / "swift shell"), ("reference", args.jsc)]:
                if role == "candidate":
                    shell.write_bytes(b"candidate binary")
                work = root / role
                def driver(argv, **kwargs):
                    self.assertEqual(kwargs["env"]["SWIFT_TEST_SEC_ACCEL_3"], "enabled")
                    self.assertEqual(kwargs["env"]["JSC_useJIT"], "false")
                    (work / "driver.json").write_text("{}")
                    return subprocess.CompletedProcess(argv, 1)
                with mock.patch.object(RUNNER, "native_build_marker", return_value="enabled") as marker, \
                     mock.patch.object(subprocess, "run", side_effect=driver), mock.patch.object(RUNNER, "report"):
                    RUNNER.run_profile(args, role, shell, "/bin/timeout")
                    marker.assert_called_once_with(args.jsc)
                receipt = json.loads((work / "profile-settings.json").read_text())
                launcher = shlex.split(next(line for line in (work / "product/jsc").read_text().splitlines()
                                            if line.startswith("exec ")))
                self.assertEqual(launcher, ["exec", *receipt["argv"], "$@"])
                self.assertEqual(receipt["argv"][:4], ["/bin/timeout", "-k", "2", "120"])
                self.assertEqual(receipt["argv"][-3:], [str(shell), "--useJIT=false", "--watchdog=120000"])
                self.assertIn("/usr/bin/env", receipt["argv"])
                self.assertEqual("SWIFTJS_AGENT_WAIT_MS=120000" in receipt["argv"], role == "candidate")
                self.assertEqual(receipt["agent_wait_ms"], 120000 if role == "candidate" else None)
                self.assertEqual(receipt["sec_accel_3_marker"], "enabled")
                self.assertEqual(receipt["native_identity_sha256"], {"executable": RUNNER.file_digest(args.jsc)})
                self.assertEqual(receipt["engine_sha256"], RUNNER.file_digest(shell))

    def test_output_hash_covers_the_full_stream_and_distinguishes_missing_capture(self):
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "a.lockdown.out"
            name = "a.lockdown"
            script = "run | { tee ../a.lockdown.out | awk"
            empty = REPORT.captured_output(path, name, script, True)[1]
            self.assertTrue(empty)
            self.assertEqual(REPORT.captured_output(path, "a=1", r"run | { cat > ../a\=1.out ;}", True)[1], empty)
            self.assertEqual(REPORT.captured_output(path, name, "exit 0", True)[1], "")
            path.write_bytes(b"x" * 4096 + b"1")
            prefix, first = REPORT.captured_output(path, name, script, True)
            path.write_bytes(b"x" * 4096 + b"2")
            self.assertEqual(prefix, "x" * 4096)
            self.assertNotEqual(first, REPORT.captured_output(path, name, script, True)[1])
            self.assertEqual(REPORT.captured_output(path, name, script, False)[1], "")

    def test_pairs_plan_ids_and_preserves_expected_nonzero_exits(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            (root / "jsc").mkdir()

            def write(folder, rows):
                with gzip.open(folder / "stress-cases.tsv.gz", "wt", newline="") as data:
                    table = csv.writer(data, delimiter="\t")
                    table.writerow(["plan", "case", "upstream_verdict", "process_exit", "plan_sha256"])
                    table.writerows(rows)

            write(root, [(1, "a.lockdown", "PASS", 124), (2, "a.lockdown", "FAIL", 3)])
            write(root / "jsc", [(2, "a.lockdown", "PASS", 0), (1, "a.lockdown", "PASS", 3)])
            result = REPORT.compare_reference(root)
            self.assertEqual(result["lockdown_verdict_pairs"], {"both_pass": 1, "jsc_only_pass": 1})
            with gzip.open(root / "stress-comparison.tsv.gz", "rt") as data:
                rows = list(csv.DictReader(data, delimiter="\t"))
            self.assertEqual((rows[0]["swift_exit"], rows[0]["jsc_exit"]), ("124", "3"))
            write(root / "jsc", [(2, "a.lockdown", "PASS", 0, "different-options"), (1, "a.lockdown", "PASS", 3)])
            with self.assertRaisesRegex(ValueError, "different launch options"):
                REPORT.compare_reference(root)
            write(root / "jsc", [(2, "different", "PASS", 0), (1, "a.lockdown", "PASS", 3)])
            with self.assertRaisesRegex(ValueError, "different tests"):
                REPORT.compare_reference(root)
