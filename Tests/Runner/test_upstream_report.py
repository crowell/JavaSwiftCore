import gzip
import json
from pathlib import Path
import subprocess
import tempfile
import unittest

TOOL = Path(__file__).resolve().parents[2] / "Tools" / "compare_test262.rb"


class UpstreamReport(unittest.TestCase):
    def test_pairs_cases_across_reordered_results_and_checks_negative_metadata(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            tests = root / "JSTests/test262/test"
            tests.mkdir(parents=True)
            (tests / "a.js").write_text("/*---\ndescription: example\n---*/\ntrue;")
            (tests / "b.js").write_text("/*---\nnegative:\n  phase: parse\n  type: SyntaxError\n---*/\n(")
            def row(name, verdict):
                return {"path": "test/" + name, "mode": "default", "result": verdict}
            good = row("a.js", "expected_pass")
            negative = row("b.js", "expected_pass")
            failed = row("a.js", "unexpected_fail")
            native = root / "jsc.yaml"
            swift = root / "swift.yaml"
            # JSON documents are valid YAML.
            native.write_text(json.dumps([negative, good]))
            swift.write_text(json.dumps([failed, negative]))
            command = ["ruby", str(TOOL), "--webkit", str(root), "--output", str(root / "report"),
                       "--jsc-results", str(native), "--swift-results", str(swift)]
            result = subprocess.run(command, capture_output=True, text=True)
            self.assertEqual(result.returncode, 1, result.stderr)
            data = json.loads(result.stdout)
            self.assertEqual(data["verdict_pairs"], {"jsc_only_pass": 1, "both_pass": 1})
            self.assertFalse(data["all_verdicts_match"])
            self.assertEqual(subprocess.run(command + ["--match-verdicts"], capture_output=True).returncode, 1)
            self.assertEqual(data["verdict_pairs_by_test_phase"]["parse"], {"both_pass": 1})
            with gzip.open(root / "report/test262-cases.jsonl.gz", "rt") as f:
                self.assertEqual(len(f.readlines()), 2)
            swift.write_text(json.dumps([good, negative]))
            self.assertEqual(subprocess.run(command, capture_output=True).returncode, 0)
            native.write_text(json.dumps([negative, failed]))
            self.assertEqual(subprocess.run(command + ["--match-verdicts"], capture_output=True).returncode, 1)
            swift.write_text(json.dumps([failed, negative]))
            self.assertEqual(subprocess.run(command, capture_output=True).returncode, 1)
            paired = subprocess.run(command + ["--match-verdicts"], capture_output=True, check=True)
            shared = json.loads(paired.stdout)
            self.assertEqual(shared["matching_verdicts"], 2)
            self.assertTrue(shared["all_verdicts_match"])
            self.assertFalse(shared["all_scenarios_passed"])
            swift.write_text(json.dumps([negative, negative]))
            bad = subprocess.run(command, capture_output=True, text=True)
            self.assertEqual(bad.returncode, 2)
            self.assertIn("Duplicate", bad.stderr)

    def test_driver_receives_its_own_output_directory(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            cases = root / "JSTests/test262/test"
            cases.mkdir(parents=True)
            (cases / "a.js").write_text("/*---\ndescription: directory fixture\n---*/\ntrue;")
            record = [{"path": "test/a.js", "mode": "default", "result": "expected_pass"}]
            driver = root / "Tools/Scripts/test262-runner"
            driver.parent.mkdir(parents=True)
            driver.write_text(
                "#!/usr/bin/env python3\n"
                "import os, pathlib, subprocess, sys\n"
                "assert pathlib.Path(os.environ['PWD']).samefile(pathlib.Path.cwd())\n"
                "assert sys.argv[sys.argv.index('--test-only') + 1] == 'test/a.js'\n"
                "assert subprocess.check_output(['./jsc', '-e', '0'], text=True).strip() == 'true'\n"
                "dest = pathlib.Path(os.environ['PWD']) / 'test262-results'\n"
                "dest.mkdir()\n"
                f"(dest / 'results.yaml').write_text({json.dumps(record)!r})\n"
                "print('1 tests run\\n0 test files skipped')\n"
            )
            driver.chmod(0o755)
            native = root / "reference-shell"
            native.write_text('#!/bin/sh\n[ "$1" = "--useJIT=false" ] && { [ "$2" = "--watchdog=10000" ] || [ "$2" = "--watchdog=0" ]; } && [ "$3" = "--useTemporal=1" ] && echo true\n')
            native.chmod(0o755)
            framework = root / "WebKit build/JavaScriptCore.framework/Versions/A/JavaScriptCore"
            framework.parent.mkdir(parents=True)
            framework.write_bytes(b"local JSC fixture")
            library_dir = root / "WebKit build"
            run = subprocess.run(
                ["ruby", str(TOOL), "--webkit", str(root), "--output", str(root / "out"),
                 "--swift-shell", str(native), "--jsc", str(native), "--jsc-library-dir", str(library_dir),
                 "--feature", "Temporal", "--test-only", "test/a.js"],
                capture_output=True, text=True,
            )
            self.assertEqual(run.returncode, 0, run.stderr)
            summary = json.loads(run.stdout)
            self.assertEqual(summary["verdict_pairs"], {"both_pass": 1})
            self.assertEqual(summary["test_only"], ["test/a.js"])
            jsc_receipt = summary["launcher_provenance"]["jsc"]
            self.assertEqual(jsc_receipt["framework"]["path"], str(framework.resolve()))
            self.assertIn("DYLD_FRAMEWORK_PATH=" + str(library_dir.resolve()), jsc_receipt["argv"])
            self.assertNotIn("framework", summary["launcher_provenance"]["swift"])
            self.assertEqual(summary["launcher_watchdog_ms"], {"swift": 10000, "jsc": 10000})
            uncapped = subprocess.run(
                ["ruby", str(TOOL), "--webkit", str(root), "--output", str(root / "uncapped"),
                 "--swift-shell", str(native), "--jsc", str(native), "--jsc-library-dir", str(library_dir),
                 "--feature", "Temporal", "--test-only", "test/a.js", "--watchdog-ms", "0"],
                capture_output=True, text=True, check=True,
            )
            for receipt in json.loads(uncapped.stdout)["launcher_provenance"].values():
                self.assertEqual(receipt["watchdog_ms"], 0)
                self.assertIn("--watchdog=0", receipt["argv"])
            self.assertEqual(summary["launcher_features"], {"swift": ["Temporal"], "jsc": ["Temporal"]})
            self.assertTrue((root / "out/swift/test262-results/results.yaml").is_file())
            self.assertTrue((root / "out/jsc/test262-results/results.yaml").is_file())
            native_results = root / "out/jsc/test262-results/results.yaml"
            cached = ["ruby", str(TOOL), "--webkit", str(root), "--output", str(root / "cached"),
                      "--swift-results", str(root / "out/swift/test262-results/results.yaml"),
                      "--jsc-results", str(native_results)]
            mismatch = subprocess.run(cached, capture_output=True, text=True)
            self.assertEqual(mismatch.returncode, 2)
            self.assertIn("Incompatible swift launcher settings", mismatch.stderr)
            cached.extend(["--feature", "Temporal", "--jsc-library-dir", str(library_dir)])
            framework.write_bytes(b"different build")
            mismatch = subprocess.run(cached, capture_output=True, text=True)
            self.assertEqual(mismatch.returncode, 2)
            self.assertIn("Incompatible native JSC framework", mismatch.stderr)
            framework.write_bytes(b"local JSC fixture")
            subprocess.run(cached, check=True, capture_output=True)
            provenance = json.loads((root / "cached/test262-summary.json").read_text())["launcher_provenance"]
            self.assertEqual(provenance["jsc"]["source"], "cached_with_launcher_record")
            self.assertTrue(provenance["jsc"]["jit_disabled_probe"])
            native_results.write_text(native_results.read_text() + "\n")
            stale = subprocess.run(cached, capture_output=True, text=True)
            self.assertEqual(stale.returncode, 2)
            self.assertIn("different content hash", stale.stderr)
