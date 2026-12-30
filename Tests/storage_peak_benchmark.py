"""Compare the 0.8.0 and 0.8.1 Storage overview on a single disposable week.

Both CLI paths must point to trusted release builds. No provider, device scan
or network service is needed. The commands run against a synthetic profile.
"""
import argparse
from contextlib import closing
import hashlib
import json
from pathlib import Path
import sqlite3
import statistics
import sys
import tempfile
import time

from benchmark import measure
from storage_benchmark import record


def run(prior, current, pairs):
    end = int(time.time()) // 3600 * 3600
    start = end - 7 * 86400
    transfer = sys.platform == "win32"
    clients = {"0.8.0": prior, "0.8.1": current}
    samples = {name: [] for name in (*clients, "writers")}
    with tempfile.TemporaryDirectory(prefix="AgentMeter peak timing ") as folder:
        root = Path(folder).resolve()
        (root / ".agentmeter-test").touch()

        def call(binary, *args):
            return measure(binary, [*args, "--json"], root, 90)

        for version, cli in clients.items():
            status, _ = call(cli, "index", "status")
            if status.get("testProfile") is not True or status.get("exists") is not False:
                raise RuntimeError("Expected a fresh isolated profile")
            if call(cli, "--version")[0]["version"] != version:
                raise RuntimeError(f"Expected {version} CLI")
        call(prior, "index", "update")
        path = root / "data/activity.sqlite"
        assert path.is_file() and not path.is_symlink()
        with closing(sqlite3.connect(path.as_uri() + "?mode=rw", uri=True)) as db, db:
            db.executemany("INSERT INTO machine(t,data) VALUES (?,?)",
                           (record(start + i * 60 + 59, i, transfer) for i in range(10080)))
        digest = hashlib.sha256(path.read_bytes()).digest()
        footprint = dict(schema=1, at=end - 1, rows=[], used=9_000_000_000, allocated=3_100_000_000,
                         partial=False, durationMs=9,
                         history=[dict(at=start - 1, allocated=2_000_000_000, used=3_000_000_000)])
        (path.parent / "storage-footprint.json").write_text(json.dumps(footprint), encoding="utf8")
        for index in range(pairs):
            expected = None
            for name in (clients if index % 2 == 0 else reversed(clients)):
                page, metrics = call(clients[name], "storage", "--since", str(start - 1),
                                     "--until", str(end), "--timezone", "UTC")
                summary = page["summary"]
                assert summary["samples"] == 10080
                assert summary["aiWriteBytes"] == 2_016_000_000_000
                assert summary["aiSharePct"] == (None if transfer else 50)
                if name == "0.8.1":
                    peak = page["footprint"]["balance"]["peak"]
                    assert peak["gapBytes"] == 4_900_000_000
                    expected = peak["observed"]
                    assert (expected["from"], expected["until"]) == (start, end)
                    assert expected["coveragePct"] == 100 and expected["samples"] == 10080
                    assert expected["childWriteBytes"] == 1_975_680_000_000
                samples[name].append(metrics)
            chains, metrics = call(current, "storage", "writers", "--since", str(expected["from"]),
                                   "--until", str(expected["until"]), "--whole-samples", "--by", "chain")
            for field in ("samples", "hostWriteBytes", "aiWriteBytes", "directWriteBytes",
                          "childWriteBytes", "coveragePct", "observerCoveragePct"):
                assert chains["summary"][field] == expected[field], field
            assert chains["rows"][0]["runs"] == 168
            samples["writers"].append(metrics)
        assert digest == hashlib.sha256(path.read_bytes()).digest()

    result = {}
    for name, rows in samples.items():
        result[name] = {}
        for field in ("elapsedMs", "cpuMs", "peakMemoryBytes", "writtenBytes"):
            values = [r[field] for r in rows]
            result[name][field] = statistics.median(values) if None not in values else None
    return dict(pairs=pairs, platform=sys.platform, processTransfers=transfer, medians=result)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("prior", type=Path, help="Path to the 0.8.0 CLI")
    parser.add_argument("current", type=Path, help="Path to the 0.8.1 CLI")
    parser.add_argument("--pairs", type=int, choices=(2, 4, 6, 8, 10), default=6)
    args = parser.parse_args()
    if not __debug__:
        parser.error("Run with Python assertions enabled")
    print(json.dumps(run(args.prior.resolve(strict=True), args.current.resolve(strict=True), args.pairs),
                     allow_nan=False))
