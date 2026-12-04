import contextlib
import io
import json
from pathlib import Path
import sys
import tempfile
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "Tools"))
from pinned_corpus import RunError, check, load_reference


class PinnedCorpusTests(unittest.TestCase):
    header = {"webkit_revision": "test"}
    outcome = {"kind": "return", "value": ["undefined"], "objects": []}

    def read_fixture(self, rows, *, names=("first",), header=None):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "reference.jsonl"
            lines = [self.header] + [{"name": name, "outcome": result} for name, result in rows]
            path.write_text("".join(json.dumps(row) + "\n" for row in lines), encoding="ascii")
            return load_reference(path, self.header if header is None else header, names)

    def test_provenance_and_complete_unique_case_inventory(self):
        row = ("first", self.outcome)
        self.assertEqual(self.read_fixture([row]), dict([row]))
        for rows, names, header in [([row], ["first"], {}), ([], ["first"], self.header),
                                    ([row, row], ["first"], self.header), ([row], [], self.header),
                                    ([row], ["first", "first"], self.header),
                                    ([("first", {"kind": "unsupported"})], ["first"], self.header)]:
            with self.subTest(rows=rows, names=names, header=header), self.assertRaises(RunError):
                self.read_fixture(rows, names=names, header=header)

    def test_verdict_and_host_version_reporting(self):
        cases = [("first", "0", None), ("second", "1", "seen")]
        expected = {name: self.outcome for name, _, _ in cases}
        def different(source, after_jobs):
            return dict(self.outcome, value=["null"]) if after_jobs else self.outcome
        for report_only, code in [(False, 1), (True, 0)]:
            output = io.StringIO()
            with contextlib.redirect_stdout(output):
                self.assertEqual(check(cases, expected, different, engine="test",
                                       informational=report_only), code)
            self.assertIn("1/2", output.getvalue())
            self.assertIn("DIFFERENCE second", output.getvalue())

    def test_host_execution_error_fails_even_in_report_mode(self):
        def timed_out(source, after_jobs):
            raise RunError("timed out")
        with self.assertRaisesRegex(RunError, "timed out"):
            check([("first", "0", None)], {"first": self.outcome}, timed_out,
                  engine="host", informational=True)
