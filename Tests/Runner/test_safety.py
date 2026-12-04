import importlib.util
from pathlib import Path
import tempfile
import unittest

PATH = Path(__file__).resolve().parents[2] / "Tools/check_safety.py"
SPEC = importlib.util.spec_from_file_location("check_safety", PATH)
AUDIT = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(AUDIT)


class SafetyAudit(unittest.TestCase):
    def test_literal_text_and_executable_interpolations(self):
        source = r'''let label = "é Builtin"; let action = Builtin.action
let expression = "guest UnsafePointer \(Unmanaged.passRetained(value))"
let raw = #"raw Builtin \#(UnsafePointer.self)"#
@unchecked final class Example {}
'''
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "Fixture.swift"
            path.write_text(source, encoding="utf-8")
            matches = list(AUDIT.FORBIDDEN.finditer(source))
            issues = AUDIT.forbidden_tokens({path: (source, matches)})
        self.assertEqual([(line, token) for _, line, token in issues], [
            (1, "Builtin"), (2, "Unmanaged"), (3, "UnsafePointer"), (4, "@unchecked")
        ])
