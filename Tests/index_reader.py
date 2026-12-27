#!/usr/bin/env python3
"""Time Qt Reader.scan across many synthetic files, including the Swift projection."""
import argparse
from contextlib import contextmanager
from datetime import datetime, timezone
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import threading
import time

from benchmark import IO_BASIS, machine, summarize


@contextmanager
def reader(binary, home, duration):
    env = {k: v for k, v in os.environ.items() if not k.startswith("AGENTMETER_")}
    env.update(HOME=str(home), CFFIXED_USER_HOME=str(home), XDG_CONFIG_HOME=str(home),
               XDG_DATA_HOME=str(home), AGENTMETER_TEST_HOME=str(home),
               CODEX_HOME=str(home / ".codex"), CLAUDE_CONFIG_DIR=str(home / ".claude"))
    with subprocess.Popen([binary], cwd=home, env=env, stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                          stderr=subprocess.DEVNULL) as process:
        timer = threading.Timer(duration + 180, process.kill)
        timer.start()
        try:
            def read_result():
                line = process.stdout.readline(4096)
                if not line:
                    raise RuntimeError("Reader failed to return a result before exit or timeout")
                return json.loads(line)

            hello = read_result()
            if hello.get("ready") is not True:
                raise RuntimeError("Reader did not accept a disposable profile")

            def scan(command=b"s"):
                process.stdin.write(command + b"\n")
                process.stdin.flush()
                result = read_result()
                if result.pop("from") != hello["dayStart"]:
                    raise RuntimeError("Local midnight crossed during benchmark. Repeat on a stable day.")
                return result

            yield hello["dayStart"], hello["now"], scan
            process.stdin.write(b"q\n")
            process.stdin.flush()
            if process.wait(timeout=10) != 0:
                raise RuntimeError("Reader exited with an error")
        finally:
            timer.cancel()
            timer.join()
            if process.poll() is None:
                process.kill()
                process.wait()


def event(number, when):
    record = {"type": "token_usage_record", "timestamp": datetime.fromtimestamp(when, timezone.utc).isoformat(),
              "payload": {"response_id": str(number), "turn_id": f"turn-{number}", "model": "example",
                          "usage": {"input_tokens": 9, "cached_input_tokens": 3, "output_tokens": 2}}}
    return json.dumps(record, separators=(",", ":")).encode() + b"\n"


def feed_event(number, when, session):
    record = {"id": str(number), "timestamp": datetime.fromtimestamp(when, timezone.utc).isoformat(),
              "session": str(session), "model": "test", "input": 6, "cached": 3, "output": 2}
    return json.dumps(record, separators=(",", ":")).encode() + b"\n"


def scan_pass(scan, expected, *, offline=False, prior=None, limit=8):
    rows = []
    low = expected if prior is None else prior
    for attempt in range(1, limit + 1):
        row = scan()
        rows.append(row)
        info = row["coverage"]
        reasons = {k: info[k] for k in ("budgetExhausted", "busy", "unreadable", "unfinished",
                                        "oversized", "offline", "truncated", "cacheError") if info.get(k)}
        if not low <= row["records"] <= expected or row["total"] != 11 * row["records"]:
            raise RuntimeError(f"Expected {low}..{expected} records, got {row['records']} and {row['total']} tokens")
        low = row["records"]
        if row["partial"] and set(reasons) == {"budgetExhausted"}:
            # Keep every partial attempt in the reported timings and I/O.
            continue
        if row["partial"] != offline or set(reasons) != ({"offline"} if offline else set()):
            raise RuntimeError(f"Unexpected coverage on attempt {attempt}, partial={row['partial']}, {reasons}")
        if row["records"] != expected:
            raise RuntimeError(f"Expected {expected} records after collection, got {row['records']}")
        return rows
    raise RuntimeError(f"Collection exceeded its budget on all {limit} attempts")


def summarize_calls(samples):
    metrics = ("elapsedMs", "cpuMs", "readBytes", "writtenBytes", "residentBytes", "peakMemoryBytes")
    result = summarize([{key: row[key] for key in metrics} for row in samples])

    def complete_sum(key):
        if any(s[key] is None for s in samples):
            return None
        return sum(s[key] for s in samples)

    residents = [s["residentBytes"] for s in samples if s["residentBytes"] is not None]
    result.update(partialPolls=sum(row["partial"] for row in samples),
                  budgetOverruns=sum(bool(row["coverage"].get("budgetExhausted")) for row in samples),
                  filesExamined=sum(row["files"] for row in samples),
                  finalRecords=samples[-1]["records"], finalTokens=samples[-1]["total"],
                  totalMs=complete_sum("elapsedMs"), totalCpuMs=complete_sum("cpuMs"),
                  totalReadBytes=complete_sum("readBytes"), totalWrittenBytes=complete_sum("writtenBytes"),
                  maxResidentBytes=max(residents, default=None), firstResidentBytes=samples[0]["residentBytes"],
                  lastResidentBytes=samples[-1]["residentBytes"])
    return result


def exercise(args):
    binary = args.executable.resolve(strict=True)
    with tempfile.TemporaryDirectory(prefix="agentmeter projection ") as name:
        profile = Path(name).resolve()
        (profile / ".agentmeter-test").touch()
        with reader(binary, profile, 0) as (_, _, check):
            failure = check(b"t").get("failure")
            if failure != 0:
                raise RuntimeError(f"Incremental projection did not reconcile at IndexReader.cpp line {failure}")
    with tempfile.TemporaryDirectory(prefix="agentmeter reader ") as name:
        home = Path(name).resolve()
        (home / ".agentmeter-test").touch()
        feed = args.feed_sessions is not None
        count = args.feed_sessions if feed else args.files
        logs = home / (".agentmeter/feeds/Example" if feed else ".codex/sessions")
        active = logs / ("usage.jsonl" if feed else "0/0.jsonl")
        moved = home / "offline"
        phases = {}
        with reader(binary, home, args.repeat * args.interval) as (midnight, now, call):
            def scan():
                return call(b"d" if args.release_previous else b"s")

            old = max(midnight, now - 7200)
            recent = max(midnight, now - 5)
            size = 0
            if feed:
                # Isolate the cost of a small dirty suffix from a large
                # directory walk. Only session zero receives recent events.
                logs.mkdir(parents=True)
                with active.open("xb") as stream:
                    for n in range(count):
                        size += stream.write(feed_event(n, recent if n == 0 else old, n))
            else:
                for n in range(count):
                    folder = logs / str(n // 500)
                    if n % 500 == 0:
                        folder.mkdir(parents=True)
                    size += (folder / f"{n}.jsonl").write_bytes(event(n, recent if n % 100 == 0 else old))

            # Use the ordinary GUI time budget. Finish a cold backfill in
            # as many passes as necessary before timing steady-state scans.
            phases["backfill"] = summarize_calls(scan_pass(scan, count, prior=0, limit=256))
            warm = []
            for _ in range(args.repeat):
                if args.interval:
                    time.sleep(args.interval)
                warm.extend(scan_pass(scan, count))
            phases["warm"] = summarize_calls(warm)

            appended = []
            for n in range(args.append):
                with active.open("ab") as stream:
                    stream.write(feed_event(count + n, recent, 0) if feed else event(count + n, recent))
                appended.extend(scan_pass(scan, count + n + 1, prior=count + n))
            phases["append"] = summarize_calls(appended)
            logs.rename(moved)
            expected = count + args.append
            phases["offline"] = summarize_calls(scan_pass(scan, expected, offline=True))

        # No source logs are available to the second process. Its first
        # projection must be sufficient to recover every committed record.
        with reader(binary, home, 0) as (next_day, _, call):
            if next_day != midnight:
                raise RuntimeError("Local day changed before restart")
            phases["restartOffline"] = summarize_calls(scan_pass(scan, expected, offline=True))
            moved.rename(logs)
            phases["reconnected"] = summarize_calls(scan_pass(scan, expected, limit=256))

        return {
            "schema": 1, "machine": machine(), "at": datetime.now(timezone.utc).isoformat(),
            "workload": {"files": 1 if feed else count, "sessions": count, "initialBytes": size,
                         "layout": "single-api-log" if feed else "codex-files", "warmPolls": args.repeat,
                         "appends": args.append, "retainedSnapshot": not args.release_previous,
                         "intervalSeconds": args.interval, "oldAgeSeconds": now - old,
                         "recentAgeSeconds": now - recent, "recentEvery": count if feed else 100,
                         "tokensPerRecord": 11},
            "methods": {"reader": "Qt Reader.scan including OS sampling, Swift indexing, projection and Qt buckets",
                        "timing": "Per call, excludes fixture setup, process launch and time between calls",
                        "memory": "Resident memory after scan and process high-water mark where available",
                        "io": ("/proc/self/io read_bytes and write_bytes measured around each scan"
                               if sys.platform == "linux" else IO_BASIS.get(sys.platform, "unavailable")),
                        "stats": "Median and nearest-rank p95 of available samples. Totals require all counters.",
                        "coverage": "All attempts count. Retry only budget overruns up to 8 attempts, 256 on bulk scans."},
            "phases": phases,
        }


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("executable", type=Path)
    layout = parser.add_mutually_exclusive_group()
    layout.add_argument("--files", type=int, default=10000)
    layout.add_argument("--feed-sessions", type=int, help="Use one API log with 1..25000 synthetic sessions")
    parser.add_argument("--repeat", type=int, default=8)
    parser.add_argument("--interval", type=int, default=0)
    parser.add_argument("--append", type=int, default=1, help="Append and rescan 1..100 times")
    parser.add_argument("--release-previous", action="store_true", help="Drop the prior GUI snapshot before each scan")
    parser.add_argument("--output", type=Path)
    args = parser.parse_args()
    if not (1 <= args.files <= 25000 and 1 <= args.repeat <= 100 and 0 <= args.interval <= 5):
        parser.error("Use 1..25000 files, 1..100 repetitions and 0..5 seconds between calls")
    if not 1 <= args.append <= 100:
        parser.error("Use 1..100 append operations")
    if args.feed_sessions is not None and not 1 <= args.feed_sessions <= 25000:
        parser.error("Use 1..25000 sessions in the single-feed fixture")
    if args.output and args.output.exists():
        parser.error("Choose a new output path to preserve earlier results")
    text = json.dumps(exercise(args), allow_nan=False, indent=2) + "\n"
    if args.output:
        with args.output.open("x", encoding="utf-8") as handle:
            handle.write(text)
    else:
        sys.stdout.write(text)


if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError, RuntimeError, subprocess.SubprocessError) as error:
        raise SystemExit(f"Reader benchmark failed. {error}")
