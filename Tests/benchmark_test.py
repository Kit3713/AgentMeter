"""Regression harness tests use no installed AgentMeter or user data."""
import json
from pathlib import Path
import sqlite3
import tempfile
from types import SimpleNamespace
import unittest
from unittest.mock import patch

import benchmark


class OverheadTests(unittest.TestCase):
    def test_chronological_fixture_keeps_size_and_appends_in_order(self):
        with tempfile.TemporaryDirectory() as tmp:
            home = Path(tmp)
            ordered = home / "ordered"
            now = 1700000000
            count = 4001
            size = benchmark.fixture(ordered, 0, count, now, 1, count)
            self.assertEqual(size, benchmark.fixture(home / "cyclic", 0, count, now))
            benchmark.fixture(ordered, count, 2, now, 1, count)
            for source in benchmark.ROOTS:
                times = [json.loads(line)["timestamp"]
                         for line in (ordered / source / "synthetic.jsonl").read_bytes().splitlines()]
                self.assertEqual(times, sorted(times))
            self.assertEqual(benchmark.event_time(now, 0, 1, count), now - 3600)
            self.assertEqual(benchmark.event_time(now, count + 1, 1, count), now - 1)
            self.assertEqual(benchmark.event_time(now, 3600, 1, None), now - 1)
            current, prior = self.report(10, 0), self.report(10, 0)
            current["workload"]["timeOrder"] = "chronological"
            prior["workload"]["timeOrder"] = "cyclic"
            with self.assertRaisesRegex(RuntimeError, "timeOrder"):
                benchmark.compare(current, prior, 25)

    def test_duplicate_source_isolation_and_append(self):
        with tempfile.TemporaryDirectory() as tmp:
            home = Path(tmp)
            size = benchmark.fixture(home, 0, 101, 1700000000)
            size += benchmark.fixture(home, 101, 2, 1700000000)
            paths = list(home.rglob("*.jsonl"))
            self.assertEqual(len(paths), 2)
            self.assertEqual(sum(p.stat().st_size for p in paths), size)
            self.assertEqual(sum(len(p.read_bytes().splitlines()) for p in paths), 114)
            benchmark.legacy_archive(home, 103, 1700000000)
            db = sqlite3.connect(next(home.rglob("activity.sqlite")))
            try:
                self.assertEqual(db.execute("SELECT count(*), sum(fresh+cached+output) FROM events").fetchone(),
                                 (103, 103 * 29))
            finally:
                db.close()

    def test_measurement_coverage_keeps_zero(self):
        stats = benchmark.summarize([{"readBytes": 0}, {"readBytes": None}, {"readBytes": 1024}])
        self.assertEqual(stats["samples"], 3)
        self.assertEqual(stats["metrics"]["readBytes"], {"median": 512, "known": 2, "p95": 1024})
        self.assertIsNone(benchmark.summarize([{"readBytes": None}])["metrics"]["readBytes"]["median"])

    def test_idle_partial_reports_all_watch_counters_without_raw_output(self):
        report = dict(bytes=0, events=0, samples=5, partial=True, files=9, busy=False,
                      budgetExhausted=True, offline=0, unreadable=2, unfinished=1, oversized=0,
                      interval=1, durationMS=5273, path="private-folder", notes=["private-note"])
        with self.assertRaisesRegex(RuntimeError, r"Idle watcher failed \(partial\)") as error:
            benchmark.check_idle(report, {"elapsedMs": 5390.5, "cpuMs": 31.25}, 5, 1)
        message = str(error.exception)
        for detail in ("Expected bytes=0 events=0 samples=5 partial=false elapsedMs>=3600",
                       "bytes=0 events=0 samples=5 partial=true", "files=9", "busy=false",
                       "budgetExhausted=true", "offline=0", "unreadable=2", "unfinished=1",
                       "oversized=0", "interval=1", "durationMS=5273", "elapsedMs=5390.5", "cpuMs=31.25"):
            self.assertIn(detail, message)
        self.assertNotIn("private", message)

    def test_idle_retains_every_invariant_and_the_exact_elapsed_boundary(self):
        good = dict(bytes=0, events=0, samples=5, partial=False)
        sample = {"elapsedMs": 7200}
        benchmark.check_idle(good, sample, 5, 2)
        for key, value in (("bytes", 42), ("events", 1), ("samples", 4), ("partial", 0), ("partial", None)):
            with self.subTest(key=key, value=value):
                with self.assertRaisesRegex(RuntimeError, rf"failed \({key}\)") as error:
                    benchmark.check_idle({**good, key: value}, sample, 5, 2)
                self.assertIn(f"{key}={json.dumps(value)}", str(error.exception))
        for key in good:
            with self.subTest(missing=key):
                incomplete = good.copy()
                del incomplete[key]
                with self.assertRaisesRegex(RuntimeError, f"{key}=missing"):
                    benchmark.check_idle(incomplete, sample, 5, 2)
        with self.assertRaisesRegex(RuntimeError, r"failed \(elapsedMs\).*elapsedMs>=7200.*elapsedMs=7199.99"):
            benchmark.check_idle(good, {"elapsedMs": 7199.99}, 5, 2)

    def test_idle_distinguishes_concurrent_failures_and_redacts_malformed_fields(self):
        report = dict(bytes=8, events=1, samples=3, partial=True, unreadable="private-path")
        with self.assertRaises(RuntimeError) as error:
            benchmark.check_idle(report, {"elapsedMs": 2000, "cpuMs": ["private-data"]}, 5, 1)
        message = str(error.exception)
        self.assertIn("failed (bytes, events, samples, partial, elapsedMs)", message)
        self.assertIn("unreadable=invalid", message)
        self.assertIn("budgetExhausted=missing", message)
        self.assertIn("cpuMs=invalid", message)
        self.assertNotIn("private", message)

    def test_linux_storage_units_and_missing_accounting(self):
        self.assertEqual(benchmark.linux_io(SimpleNamespace(ru_inblock=3, ru_oublock=19)), (1536, 9728))
        none = SimpleNamespace(ru_inblock=0, ru_oublock=0)
        with patch.object(Path, "read_text", return_value="read_bytes: 0\nwrite_bytes: 0\n"):
            self.assertEqual(benchmark.linux_io(none), (0, 0))
        with patch.object(Path, "read_text", side_effect=PermissionError):
            self.assertEqual(benchmark.linux_io(none), (None, None))

    def test_host_load_distinguishes_idle_and_unsupported(self):
        with patch.object(benchmark.os, "getloadavg", return_value=(0., 1., 2.), create=True):
            self.assertEqual(benchmark.host_load(), [0., 1., 2.])
        with patch.object(benchmark.os, "getloadavg", side_effect=OSError, create=True):
            self.assertIsNone(benchmark.host_load())

    def test_incompatible_report_rejected_before_any_launch(self):
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "baseline.json"
            args = ["benchmark.py", "--baseline", str(path), "--idle-count", "60", "--interval", "60",
                    "unavailable-test-binary"]
            with patch.object(benchmark.sys, "argv", args), patch.object(benchmark, "benchmark") as run:
                for data in ({}, None, []):
                    path.write_text(json.dumps(data))
                    with self.assertRaisesRegex(RuntimeError, "schema"):
                        benchmark.main()
                path.write_text(json.dumps(dict(schema=1, machine=benchmark.machine(), workload={})))
                with self.assertRaisesRegex(RuntimeError, "workload.*idleCount"):
                    benchmark.main()
                run.assert_not_called()

    @staticmethod
    def report(elapsed, written, method="index"):
        metrics = {key: None for key in benchmark.FLOORS}
        metrics.update(elapsedMs=elapsed, writtenBytes=written)
        return dict(schema=1, machine={}, workload={}, clients=[
            dict(client="qt", method=method, phases={"warmQuery": benchmark.summarize([metrics])})])

    def test_regression_thresholds_and_mismatched_baselines(self):
        baseline = self.report(20, 0)
        current = self.report(26, 4096)
        benchmark.compare(current, baseline, 25)
        self.assertEqual(current["comparison"]["regressions"], 1)
        self.assertIsNone(current["comparison"]["measurements"][-1]["changePct"])
        benchmark.compare(current, baseline, 30)
        self.assertEqual(current["comparison"]["regressions"], 0)
        benchmark.compare(current, self.report(10, 0, "legacy-rescan"), 1)
        self.assertTrue(all(not item["comparable"] for item in current["comparison"]["measurements"]))
        for key in ("machine", "workload", "clients"):
            invalid = json.loads(json.dumps(baseline))
            invalid[key] = [] if key == "clients" else {"mismatch": True}
            with self.assertRaises(RuntimeError):
                benchmark.compare(current, invalid, 1)


if __name__ == "__main__":
    unittest.main()
