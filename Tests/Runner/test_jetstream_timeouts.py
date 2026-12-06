import sys
import unittest
from pathlib import Path
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "Tools"))
import verify_jetstream_timeouts as verify


class TimeoutVerificationTests(unittest.TestCase):
    def test_inventory_uses_only_swift_timeouts_and_requires_both_engines(self):
        inventory = {"iteration_override": None, "shell_flags": verify.FLAGS,
                     "jetstream": {"revision": "abc"}, "profile": "isolated",
                     "results": {"a": {"swift": {"status": "complete"}, "jsc": {"status": "timeout"}},
                                 "b": {"swift": {"status": "timeout"}, "jsc": {"status": "timeout"}}}}
        self.assertEqual(verify.timeout_workloads(inventory, ["a", "b"], "abc"), ["b"])
        inventory["results"]["b"]["jsc"]["status"] = "running"
        with self.assertRaises(ValueError):
            verify.timeout_workloads(inventory, ["a", "b"], "abc")
        del inventory["results"]["b"]["jsc"]
        with self.assertRaises(ValueError):
            verify.timeout_workloads(inventory, ["a", "b"], "abc")

    def test_medians_threshold_and_invalid_scores(self):
        trials = []
        for jsc, swift, rss in ((1, 2, 30), (4, 5, 10), (20, 200, 999)):
            for engine, elapsed in (("jsc", jsc), ("swift", swift)):
                run = {"status": "complete", "started_workloads": ["a"], "workload_scores": {"a": 5},
                       "score": 5, "exit_code": 0, "wall_seconds": elapsed, "peak_rss_bytes": rss}
                trials.append({"engine": engine, "attempts": [run]})
        self.assertEqual(verify.summarize("a", trials)["status"], "pass")
        trials[0]["attempts"].insert(0, {"status": "incomplete"})
        self.assertEqual(verify.summarize("a", trials)["status"], "incomplete")
        trials[0]["attempts"][0]["status"] = "timeout"
        self.assertEqual(verify.summarize("a", trials)["status"], "pass")
        grouped = sorted(trials,key=lambda trial: trial["engine"])
        self.assertEqual(verify.summarize("a", grouped)["status"], "incomplete")
        self.assertEqual(verify.summarize("a", trials)["swift"]["median_peak_rss_bytes"], 30)
        trials[3]["attempts"][0]["wall_seconds"] += 0.0001
        self.assertEqual(verify.summarize("a", trials)["status"], "over_target")
        self.assertEqual(verify.summarize("a", trials[:-1])["status"], "incomplete")
        trials[3]["attempts"][0]["score"] = float("nan")
        self.assertEqual(verify.summarize("a", trials)["status"], "incomplete")

    def test_completed_long_run_retains_timeout_as_lower_bound(self):
        attempts, saved = [], []
        with patch.object(verify, "run", side_effect=[{"status": "timeout"}, {"status": "complete"}]) as run:
            verify.collect(None, None, {}, "long", 90, Path("unused"), attempts,
                           lambda: saved.append(len(attempts)))
        self.assertEqual(saved, [1, 2])
        self.assertEqual([r["deadline_seconds"] for r in attempts], [90, 360])
        self.assertTrue(all(call.args[-1] is None for call in run.call_args_list))

    def test_before_and_after_use_the_same_three_interleaved_references(self):
        values = {"jsc": (1, 4, 20), "swift": (2, 5, 200), "baseline": (7, 10, 8)}
        for order in (("jsc", "baseline", "swift"), ("jsc", "swift", "baseline")):
            trials = []
            for i in range(3):
                for engine in order:
                    result = {"status": "complete", "started_workloads": ["a"], "workload_scores": {"a": 1},
                              "score": 1, "exit_code": 0, "wall_seconds": values[engine][i], "peak_rss_bytes": 123}
                    trials.append({"engine": engine, "attempts": [result]})
            summary = verify.summarize_builds("a", trials, order)
            self.assertEqual(summary["status"], "pass")
            self.assertEqual(summary["baseline_over_swift"], 8/5)
            self.assertEqual(summary["baseline_over_jsc"], 2)
            self.assertEqual(summary["baseline"]["median_peak_rss_bytes"], 123)
            self.assertEqual(verify.summarize_builds("a", trials[::-1], order)["status"], "incomplete")
            next(t for t in trials if t["engine"] == "baseline")["attempts"][0]["score"] = 0
            self.assertEqual(verify.summarize_builds("a", trials, order)["status"], "incomplete")
