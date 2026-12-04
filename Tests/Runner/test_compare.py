import json
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]


class RunnerTests(unittest.TestCase):
    def run_case(self, outcome, oracle, *, status=0, timeout="5"):
        with tempfile.TemporaryDirectory() as directory:
            tmp = Path(directory)
            swift = tmp / "swiftjs"
            swift.write_text(f"#!/bin/sh\ncat >/dev/null\necho '{json.dumps(outcome)}'\nexit {status}\n")
            swift.chmod(0o755)
            jsc = tmp / "jsc"
            jsc.write_text("#!/bin/sh\n" + oracle + "\n")
            jsc.chmod(0o755)
            return subprocess.run(
                [sys.executable, ROOT / "Tools" / "compare.py", "--interpreter", swift,
                 "--jsc", jsc, "--timeout", timeout, "-e", "0"],
                text=True, capture_output=True, check=False,
            )

    def test_matching_and_mismatching_numbers(self):
        zero = {"kind": "return", "value": ["number", "0000000000000000"], "objects": []}
        # The stub also checks the actual argv, so dropping the JIT flag breaks this test.
        oracle = "test \"$1\" = '--useJIT=false' || exit 3\necho '" + json.dumps(zero) + "'"
        self.assertEqual(self.run_case(zero, oracle).returncode, 0)
        negative = dict(zero, value=["number", "8000000000000000"])
        mismatch = self.run_case(negative, oracle)
        self.assertEqual(mismatch.returncode, 1)
        self.assertIn("0/1 matched", mismatch.stdout)

    def test_failure_timeout_and_unsupported_never_pass(self):
        implicit = {"kind": "error", "name": "ReferenceError"}
        for oracle in ["exit 7", "echo 'garbage'", "exec sleep 2"]:
            with self.subTest(oracle=oracle):
                result = self.run_case(implicit, oracle, timeout="0.3")
                self.assertEqual(result.returncode, 1)
                self.assertIn("0/1 matched", result.stdout)
        result = self.run_case({"kind": "unsupported"}, "exit 0", status=2)
        self.assertEqual(result.returncode, 1)

    def test_throw_and_return_are_distinct(self):
        result = {"kind": "return", "value": ["undefined"], "objects": []}
        oracle = "echo '" + json.dumps(dict(result, kind="throw")) + "'"
        self.assertEqual(self.run_case(result, oracle).returncode, 1)
