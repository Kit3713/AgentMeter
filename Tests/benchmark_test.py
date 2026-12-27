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
