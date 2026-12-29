"""Exercise a week of stored process evidence with no real disk workload or device queries.

Use a release CLI and Python 3.10 or newer. This writes about 10 MiB of
synthetic rows once in a private test database. Each measured process runs
a read-only query over the same fixed interval. Query counters exclude setup.
"""
import argparse
from contextlib import closing
import json
from pathlib import Path
import sqlite3
import sys
import tempfile
import time

from benchmark import measure, summarize, machine, IO_BASIS


def record(t, i, transfer):
    direct, child, host = 4_000_000, 196_000_000, 400_000_000
    # Match the compact keys stored in one collector minute. The agent lives
    # throughout the week. A different compiler process runs each hour.
    writers, work = [], []
    for chain, run, amount, anchor in (
            (["codex"], 1, direct, 0),
            (["codex", "sh", "cargo", "rustc"], 2 + i // 60, child, 2)):
        key = dict(p="Codex", c=chain, r=f"{run:016x}", a=anchor)
        work.append(dict(k=key, f=t, l=t, w=amount, r=0, n=1, p=amount / 60, t=t))
        writers.append(dict(p="Codex", n=chain[-1], c=len(chain) > 1, w=amount, r=0, s=1))
    detail = dict(basis="transfer" if transfer else "storage", host=60, observed=60,
                  matched=0 if transfer else 60, sampled=2, missing=0, directOnly=False,
                  truncated=False, peak=(direct + child) / 60, peakAt=t, writers=writers, work=work)
    if not transfer:
        detail.update(matchedHost=host, matchedProcess=direct + child, linuxTaskIO=True)
    load = dict(t=t, seconds=60, cores=4, physical=16_000_000_000, thermal="Unknown",
                written=direct + child, direct=direct, children=child, diskWrite=host, diskRead=0,
                monitorWrites=0, visible=2, sampled=2, linked=2, storage=detail)
    return t, json.dumps(load, separators=(",", ":"))


def run(binary, repeat):
    end = int(time.time()) // 3600 * 3600
    start, count = end - 7 * 86400, 7 * 1440
    transfer = sys.platform == "win32"
    with tempfile.TemporaryDirectory(prefix="AgentMeter storage timing ") as name:
        root = Path(name).resolve()
        (root / ".agentmeter-test").touch()

        def call(*args):
            return measure(binary, [*args, "--json"], root, 90)

        status, _ = call("index", "status")
        if status.get("testProfile") is not True or status.get("exists") is not False:
            raise RuntimeError("Not a fresh isolated profile")
        version, _ = call("--version")
        call("index", "update")
        path = root / "data/activity.sqlite"
        assert path.is_file() and not path.is_symlink()
        with closing(sqlite3.connect(path.as_uri() + "?mode=rw", uri=True)) as db, db:
            db.executemany("INSERT INTO machine(t,data) VALUES (?,?)",
                           (record(start + i * 60 + 59, i, transfer) for i in range(count)))
        size = path.stat().st_size
        flags = ["--since", str(start), "--until", str(end), "--timezone", "UTC"]
        variants = {"compact": ["--compact"], "overview": [], "chains": ["writers", "--by", "chain"],
                    "runs": ["writers", "--by", "run", "--limit", "100"]}
        phases = {}
        for phase, options in variants.items():
            samples = []
            for _ in range(repeat):
                page, sample = call("storage", *options, *flags)
                summary = page["summary"]
                assert summary["samples"] == count
                assert summary["aiWriteBytes"] == 200_000_000 * count
                assert summary["directWriteBytes"] == 4_000_000 * count
                assert summary["childWriteBytes"] == 196_000_000 * count
                assert summary["hostWriteBytes"] == 400_000_000 * count
                assert summary["indirectPct"] == 98
                assert summary["aiSharePct"] == (None if transfer else 50)
                assert summary["coveragePct"] == 100
                if phase == "chains":
                    assert len(page["rows"]) == 2 and page["rows"][0]["runs"] == 168
                    assert page["rows"][0]["writeBytes"] == 196_000_000 * count
                if phase == "runs":
                    assert len(page["rows"]) == 100 and page["matches"] == 169 and page["limited"]
                    assert summary["selectedWriteBytes"] == summary["aiWriteBytes"]
                samples.append(sample)
            phases[phase] = summarize(samples)
        with closing(sqlite3.connect(path.as_uri() + "?mode=ro", uri=True)) as db:
            assert db.execute("SELECT count(*) FROM machine").fetchone()[0] == count
        assert size == path.stat().st_size
    return dict(schema=1, machine=machine(), client=version["client"], version=version["version"],
                records=count, repeats=repeat, databaseBytes=size, io=IO_BASIS.get(sys.platform, "unavailable"),
                phases=phases)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("binary", type=Path)
    parser.add_argument("--repeat", type=int, default=3, choices=range(1, 11))
    args = parser.parse_args()
    if not __debug__:
        parser.error("Run with Python assertions enabled")
    print(json.dumps(run(args.binary.resolve(strict=True), args.repeat), allow_nan=False))
