#!/usr/bin/env python3
"""Check SwiftPM settings, source safety and imports in the interpreter and WebCore adapter."""
import json
from pathlib import Path
import re
import subprocess
import sys

ROOT = Path(__file__).resolve().parent.parent
FORBIDDEN = re.compile(
    r"\b(?:unsafe\w*|\w*Unsafe\w*|Unmanaged|OpaquePointer|Builtin)\b|"
    r"@\s*(?:safe|unchecked|preconcurrency|_\w+)\b|\bnonisolated\s*\(\s*unsafe\s*\)|"
    r"#(?:externalMacro|sourceLocation)\b"
)
IMPORT = re.compile(r"(?:^|;)\s*(?:@testable\s+)?import\s+(\w+)", re.MULTILINE)
MODULES = {"Interpreter": set(), "swiftjs": {"Foundation", "Interpreter"},
           "swiftjs-jsc": {"Foundation", "Interpreter"},
           "InterpreterTests": {"Interpreter", "Testing"}}


def forbidden_tokens(candidates):
    if not candidates:
        return []
    # SwiftSyntax and SwiftParser ship in the compiler's host library directory.
    paths = list(candidates)
    target_info = json.loads(subprocess.check_output(["swiftc", "-print-target-info"]))
    host = Path(target_info["paths"]["runtimeResourcePath"]) / "host"
    output = subprocess.check_output([
        "swift", "-strict-memory-safety", "-warnings-as-errors", "-I", host, "-L", host,
        "-Xlinker", "-rpath", "-Xlinker", host, ROOT / "Tools/string_literal_ranges.swift", *paths
    ], text=True)
    ranges = {path: [] for path in paths}
    for row in output.splitlines():
        index, start, end = map(int, row.split())
        ranges[paths[index]].append((start, end))
    issues = []
    for path, (source, matches) in candidates.items():
        for match in matches:
            start = len(source[:match.start()].encode("utf-8"))
            end = start + len(match.group().encode("utf-8"))
            if any(lo <= start and end <= hi for lo, hi in ranges[path]):
                continue
            line = source.count("\n", 0, match.start()) + 1
            issues.append((path, line, match.group()))
    return issues


def check():
    manifest = json.loads(subprocess.check_output(["swift", "package", "dump-package"], cwd=ROOT))
    issues = []
    candidates = {}

    def check_source(path, allowed):
        source = path.read_text(encoding="utf-8")
        matches = list(FORBIDDEN.finditer(source))
        if matches:
            candidates[path] = (source, matches)
        for module in IMPORT.findall(source):
            if module not in allowed:
                issues.append(f"{path.relative_to(ROOT)}: unreviewed import {module}")

    for path in (ROOT / "Integration/WebKit/DOM").rglob("*.swift"):
        check_source(path, {"Interpreter", "Foundation", "WebCoreDOM"})
    if manifest["dependencies"]:
        issues.append("review dependencies before adding them to the safety boundary")
    for target in manifest["targets"]:
        name = target["name"]
        if name not in MODULES or target["type"] not in {"regular", "executable", "test"}:
            issues.append(f"{name}: unreviewed target")
            continue
        settings = [s["kind"] for s in target["settings"] if s["tool"] == "swift" and not s.get("condition")]
        if {"strictMemorySafety": {}} not in settings or {"treatAllWarnings": {"_0": "error"}} not in settings:
            issues.append(f"{name}: missing unconditional compiler safety settings")
        if any("unsafeFlags" in s["kind"] for s in target["settings"]) or target.get("pluginUsages"):
            issues.append(f"{name}: unreviewed flags or build plugin")
        base = "Tests" if target["type"] == "test" else "Sources"
        directory = ROOT / target.get("path", f"{base}/{name}")
        for path in sorted(directory.rglob("*")):
            if not path.is_file():
                continue
            if path.suffix != ".swift":
                issues.append(f"{path.relative_to(ROOT)}: expected Swift source")
                continue
            allowed = MODULES[name]
            if path in {ROOT / "Sources/Interpreter/NumberMath.swift", ROOT / "Sources/Interpreter/DateHost.swift",
                        ROOT / "Sources/Interpreter/LunarCalendar.swift", ROOT / "Sources/Interpreter/HostText.swift",
                        ROOT / "Sources/Interpreter/HostNumber.swift"}:
                allowed = allowed | {"Foundation"}
            if path in {ROOT / "Sources/Interpreter/SharedMemory.swift", ROOT / "Sources/Interpreter/TestAgents.swift"}:
                allowed = allowed | {"Dispatch", "Synchronization"}
            if path == ROOT / "Sources/Interpreter/CommandLineHost.swift":
                allowed = allowed | {"Foundation", "Dispatch"}
            if path in {ROOT / "Sources/Interpreter/WebKitDocumentRealm.swift", ROOT / "Sources/Interpreter/WebKitResultGraph.swift",
                        ROOT / "Sources/Interpreter/WebKitMediaMetadata.swift", ROOT / "Sources/Interpreter/WebKitMessageHandlers.swift",
                        ROOT / "Tests/InterpreterTests/WebKitDocumentRealmTests.swift"}:
                allowed = allowed | {"Foundation"}
            check_source(path, allowed)
    for path, line, token in forbidden_tokens(candidates):
        issues.append(f"{path.relative_to(ROOT)}:{line}: {token}")
    return issues


if __name__ == "__main__":
    problems = check()
    if problems:
        print("\n".join(problems), file=sys.stderr)
        sys.exit(1)
    print("Swift safety checks passed")
