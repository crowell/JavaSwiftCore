#!/usr/bin/env python3
"""Render the README's JetStream graphs from the published Mac measurements."""
from __future__ import annotations

import argparse
import json
import math
from collections import Counter
from dataclasses import dataclass
from pathlib import Path
from statistics import median
from tempfile import NamedTemporaryFile
from xml.etree import ElementTree as ET

ROOT = Path(__file__).resolve().parents[1]
PREFIX = "jetstream-2.2-apple-m5-pro"
MIB = 2**20
INK, MUTED, GRID = "#172e39", "#465d68", "#d4dede"
SWIFT, JSC = "#b94c25", "#2f6685"
STATES = {
    "pass": ("Met target", "#14735a"),
    "over": ("Above target", "#a9571c"),
    "scored": ("Scored, unverified", "#38698b"),
    "timeout": ("Timeout", "#755827"),
    "incomplete": ("Error / no score", "#875264"),
}


@dataclass(frozen=True)
class Measurement:
    seconds: float | None
    mib: float


@dataclass(frozen=True)
class Workload:
    name: str
    swift: Measurement | None
    jsc: Measurement | None
    state: str
    method: str
    revision: str


def measurement(run, name, pauses=()):
    if run["status"] != "complete":
        return None
    scores = run["workload_scores"]
    if (run["exit_code"] != 0 or run["started_workloads"] != [name] or set(scores) != {name}
            or not all(math.isfinite(v) and v > 0 for v in
                       (run["score"], scores[name], run["wall_seconds"], run["peak_rss_bytes"]))):
        raise ValueError(f"Invalid completed run for {name}")
    return Measurement(None if pauses else run["wall_seconds"], run["peak_rss_bytes"] / MIB)


def verified(name, check, target):
    trials = check["trials"]
    engines = [t["engine"] for t in trials]
    if engines not in (["jsc", "swift"] * 3, ["swift", "jsc"] * 3):
        raise ValueError(f"Expected three interleaved pairs for {name}")
    results = {}
    for engine in ("swift", "jsc"):
        samples = [measurement(t["attempts"][-1], name) for t in trials if t["engine"] == engine]
        if any(point is None for point in samples):
            raise ValueError(f"Missing scored trial for {engine} {name}")
        results[engine] = Measurement(median(p.seconds for p in samples), median(p.mib for p in samples))
    swift, jsc = results["swift"], results["jsc"]
    state = "pass" if swift.seconds / jsc.seconds <= target else "over"
    if check["status"] != {"over": "over_target", "pass": "pass"}[state]:
        raise ValueError(f"Verdict disagrees with measured ratio for {name}")
    return swift, jsc, state


def rows_for(inventory, audit):
    if (not audit["inventory_final"] or inventory["profile"] != "isolated"
            or inventory["iteration_override"] is not None or audit["iteration_override"] is not None
            or any(audit["jsc"]["jit_options"].values())
            or inventory["shell_flags"] != audit["shell_flags"]
            or audit["shell_flags"] != ["--useJIT=false", "--watchdog=0"]
            or inventory["jetstream"]["revision"] != audit["jetstream_revision"]
            or inventory["host"] != audit["host"] or inventory["jsc"]["shell_sha256"] != audit["jsc"]["shell_sha256"]
            or inventory["swift"]["sha256"] != audit["inventory_swift"]["sha256"]):
        raise ValueError("Reports must use the same completed inventory, machine, suite and JIT-disabled JSC")
    plans = inventory["workload_plans"]
    names = [p["name"] for p in plans]
    initial = inventory["results"]
    if (len(set(names)) != len(names) or set(names) != set(initial)
            or audit["inventory_runs"] != 2 * len(names)
            or set(audit["workloads"]) != {n for n in names if initial[n]["swift"]["status"] == "timeout"}):
        raise ValueError("Inventory and timeout workload lists disagree")
    # Preserve the original timeout queue. Inventory completions can have
    # later isolated comparisons too, under the same measurement rules.
    followups = audit.get("additional_verifications", {})
    if not set(followups) <= set(initial) - set(audit["workloads"]):
        raise ValueError("Invalid additional verification workload")
    rows = []
    for plan in plans:
        name = plan["name"]
        pair = initial[name]
        sw = measurement(pair["swift"], name)
        jsc = measurement(pair["jsc"], name)
        method, revision = "Inventory", inventory["swift"]["revision"]
        state = "scored" if sw else pair["swift"]["status"]
        case = audit["workloads"].get(name)
        if case:
            ref = case["jsc_reference"]
            jsc = measurement(ref, name, ref.get("suspensions", ()))
            check = next((c for c in reversed([*case["verification_history"], case["verification"]])
                          if c["status"] in ("pass", "over_target")), None)
            if check:
                sw, jsc, state = verified(name, check, audit["target_ratio"])
                method, revision = "3 per engine", check["source_commit"]
            else:
                # Prefer an uninterrupted wall measurement. The completion time
                # breaks ties across candidate builds without selecting by speed.
                candidates = [t for t in case["exploratory_swift"] if t["result"]["status"] == "complete"]
                if candidates:
                    trial = max(candidates, key=lambda t: (not t["suspensions"], t["recorded_utc"], t["build"]))
                    sw = measurement(trial["result"], name, trial["suspensions"])
                    build = audit["swift_builds"][trial["build"]]
                    revision = build.get("source_commit") or "sha256:" + build["source_sha256"]
                    state, method = "scored", "Development"
        elif name in followups:
            check = followups[name]
            sw, jsc, state = verified(name, check, audit["target_ratio"])
            method, revision = "3 per engine", check["source_commit"]
        rows.append(Workload(name, sw, jsc, state, method, revision))
    return rows


def element(parent, tag, **attrs):
    return ET.SubElement(parent, tag, {k.replace("_", "-"): str(v) for k, v in attrs.items()})


def label(parent, x, y, value, size=14, color=INK, **attrs):
    element(parent, "text", x=x, y=y, fill=color, font_size=size, **attrs).text = value


def canvas(height, title, description):
    svg = ET.Element("svg", xmlns="http://www.w3.org/2000/svg", viewBox=f"0 0 960 {height}",
                     width="960", height=str(height), role="img",
                     attrib={"aria-labelledby": "title desc", "font-family": "Helvetica,Arial,sans-serif"})
    element(svg, "title", id="title").text = title
    element(svg, "desc", id="desc").text = description
    element(svg, "rect", width=960, height=height, rx=9, fill="#fafbf9", stroke=GRID)
    label(svg, 22, 34, title, 23, font_weight="bold")
    return svg


def status_mark(group, x, y, state):
    color = STATES[state][1]
    if state == "pass":
        element(group, "circle", cx=x, cy=y, r=6, fill=color)
        element(group, "path", d=f"M{x-3} {y}l2 2 4 -4", fill="none", stroke="white", stroke_width=1.3)
    elif state == "over":
        element(group, "path", d=f"M{x} {y-6}l6 11h-12z", fill=color)
    elif state == "scored":
        element(group, "circle", cx=x, cy=y, r=4.6, fill=color)
    elif state == "timeout":
        element(group, "path", d=f"M{x-5} {y}h10", stroke=color, stroke_width=2)
    else:
        element(group, "path", d=f"M{x-4} {y-4}l8 8m0 -8l-8 8", stroke=color, stroke_width=1.8)


def coverage(rows, target):
    ordered = sorted(rows, key=lambda r: r.name.casefold())
    per_column = math.ceil(len(rows) / 3)
    svg = canvas(144 + per_column * 21, "JetStream 2.2 shell coverage",
                 f"All {len(rows)} shell workloads, with completion and isolated time target status.")
    scored, refs = sum(r.swift is not None for r in rows), sum(r.jsc is not None for r in rows)
    label(svg, 22, 62, f"{scored}/{len(rows)} scored on Swift    ·    {refs}/{len(rows)} scored on JSC (JIT off)"
          f"    ·    Time target ≤ {target:g}× JSC", 16)
    counts = Counter(r.state for r in rows)
    for x, state in zip((28, 190, 366, 600, 747), STATES):
        status_mark(svg, x, 93, state)
        label(svg, x+12, 98, f"{STATES[state][0]} ({counts[state]})", color=MUTED)
    element(svg, "path", d="M22 112H936", stroke=GRID)
    for i, row in enumerate(ordered):
        col, line = divmod(i, per_column)
        x, y = 28 + 312 * col, 133 + 21 * line
        group = element(svg, "g", data_workload=row.name)
        element(group, "title").text = f"{row.name} · {STATES[row.state][0]}"
        status_mark(group, x, y-4, row.state)
        label(group, x+13, y, row.name)
    return svg


def log_axis(svg, x, width, values, y, end, heading):
    low = math.floor(math.log10(min(values)))
    high = max(low + 1, math.ceil(math.log10(max(values))))
    def position(value):
        return round(x + width * (math.log10(value) - low) / (high - low), 2)
    label(svg, x, y-24, heading, 16, font_weight="bold")
    for power in range(low, high+1):
        value = 10**power
        left = position(value)
        label(svg, left, y, f"{value:g}", 12, MUTED, text_anchor="middle")
        element(svg, "line", x1=left, y1=y+6, x2=left, y2=end, stroke=GRID)
    return position


def measurements(rows):
    ordered = sorted((r for r in rows if r.swift), key=lambda r: (r.method != "3 per engine", r.name.casefold()))
    groups = [("Three interleaved runs per engine", [r for r in ordered if r.method == "3 per engine"]),
              ("Single-run measurements", [r for r in ordered if r.method != "3 per engine"])]
    height = 158 + len(ordered)*23 + sum(30 for _, group in groups if group)
    svg = canvas(height, "Wall time and peak resident memory",
                 "Two logarithmic axes. A circle marks Swift and a diamond marks JSC. Exact values accompany the README graphs.")
    label(svg, 22, 62, "Apple M5 Pro  ·  Upstream iterations  ·  Logarithmic scales", 15, MUTED)
    element(svg, "circle", cx=607, cy=56, r=5, fill=SWIFT)
    label(svg, 620, 61, "JavaSwiftCore")
    element(svg, "path", d="M765 50l6 6 -6 6 -6 -6z", fill=JSC)
    label(svg, 778, 61, "JSC (JIT off)")
    points = [point for row in ordered for point in (row.swift, row.jsc) if point]
    axes = [(log_axis(svg, 250, 306, [p.seconds for p in points if p.seconds], 120, height-14, "Wall time (seconds)"), "seconds"),
            (log_axis(svg, 635, 277, [p.mib for p in points], 120, height-14, "Peak RSS (MiB)"), "mib")]
    y = 130
    for title, group in groups:
        if not group:
            continue
        element(svg, "rect", x=1, y=y, width=958, height=25, fill="#e9efed")
        label(svg, 22, y+17, title, 14, font_weight="bold")
        y += 30
        for row in group:
            layer = element(svg, "g", data_workload=row.name)
            label(layer, 22, y+12, row.name, 14)
            for pos, metric in axes:
                dots = []
                for engine, sample in (("Swift", row.swift), ("JSC", row.jsc)):
                    value = getattr(sample, metric) if sample else None
                    if value is not None:
                        dots.append((engine, pos(value), value))
                if len(dots) == 2:
                    element(layer, "line", x1=dots[0][1], y1=y+6, x2=dots[1][1], y2=y+12, stroke="#99a8ae")
                for engine, x, value in dots:
                    mark = (element(layer, "circle", cx=x, cy=y+6, r=4, fill=SWIFT) if engine == "Swift" else
                            element(layer, "path", d=f"M{x} {y+7}l5 5 -5 5 -5 -5z", fill=JSC))
                    element(mark, "title").text = f"{row.name} · {engine} · {value:.3f} {'s' if metric == 'seconds' else 'MiB'}"
            y += 23
    return svg


def svg_text(svg):
    ET.indent(svg)
    return ET.tostring(svg, encoding="unicode") + "\n"


def table(rows, target):
    lines = ["# JetStream 2.2 measurements on Apple M5 Pro", "",
             "Each row gives the source revision or SHA-256 source fingerprint of the Swift build. "
             "The inventory used a 90-second deadline per process. Development runs used extended deadlines and shared the machine with other work. "
             "A paused run supplies peak RSS only. An em dash means no measurement was plotted.", "",
             f"The {target:g}× target uses the median wall time of three interleaved fresh processes per engine, including follow-up trials for workloads that completed in the inventory. "
             "For the remaining workloads, the graphs use the inventory or the most recently completed scored development run, preferring an uninterrupted run.", "",
             f"[Inventory measurements]({PREFIX}-c7b1632.json) · [Development and verification trials]({PREFIX}-timeout-workloads.json)", "",
             "| Workload | Swift s | JSC s | Swift peak MiB | JSC peak MiB | Swift/JSC | Outcome | Method | Swift revision or fingerprint |",
             "|---|---:|---:|---:|---:|---:|---|---|---|"]
    for r in rows:
        def number(point, attr, digits):
            value = getattr(point, attr) if point else None
            return f"{value:.{digits}f}" if value is not None else "—"
        ratio = f"{r.swift.seconds / r.jsc.seconds:.3f}×" if r.method == "3 per engine" else "—"
        revision = r.revision[:19] if r.revision.startswith("sha256:") else r.revision[:12]
        lines.append(f"| {r.name} | {number(r.swift,'seconds',3)} | {number(r.jsc,'seconds',3)} | "
                     f"{number(r.swift,'mib',1)} | {number(r.jsc,'mib',1)} | {ratio} | {STATES[r.state][0]} | {r.method} | `{revision}` |")
    return "\n".join(lines) + "\n"


def render(root, check=False):
    root = Path(root)
    data = root / "TestResults/benchmarks"
    inventory = json.loads((data / f"{PREFIX}-c7b1632.json").read_text())
    audit = json.loads((data / f"{PREFIX}-timeout-workloads.json").read_text())
    rows = rows_for(inventory, audit)
    target = audit["target_ratio"]
    outputs = {root / "docs/images/jetstream-shell-coverage.svg": svg_text(coverage(rows, target)),
               root / "docs/images/jetstream-shell-measurements.svg": svg_text(measurements(rows)),
               data / f"{PREFIX}-measurements.md": table(rows, target)}
    for path, contents in outputs.items():
        if path.exists() and contents == path.read_text():
            continue
        if check:
            raise SystemExit(f"{path.relative_to(root)} is stale. Run python3 Tools/render_jetstream_graphs.py")
        with NamedTemporaryFile(mode="w", dir=path.parent, delete=False, encoding="utf-8") as f:
            f.write(contents)
            staged = Path(f.name)
        staged.chmod(0o644)
        staged.replace(path)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--check", action="store_true", help="verify that the committed graphs match the reports")
    render(ROOT, parser.parse_args().check)
