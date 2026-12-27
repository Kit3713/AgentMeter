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

            def scan():
                process.stdin.write(b"s\n")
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


def verify(row, expected, offline=False):
    if row["records"] != expected or row["total"] != 11 * expected:
        raise RuntimeError(f"Expected {expected} records. Projected totals failed to reconcile.")
    if row["partial"] != offline:
        raise RuntimeError("Reader coverage does not reflect synthetic source availability")


def summarize_calls(samples):
    metrics = ("elapsedMs", "cpuMs", "readBytes", "writtenBytes", "residentBytes", "peakMemoryBytes")
    result = summarize([{key: row[key] for key in metrics} for row in samples])
    result.update(partialPolls=sum(row["partial"] for row in samples),
                  filesExamined=sum(row["files"] for row in samples),
                  finalRecords=samples[-1]["records"], finalTokens=samples[-1]["total"])
    return result


def exercise(args):
    binary = args.executable.resolve(strict=True)
    with tempfile.TemporaryDirectory(prefix="agentmeter reader ") as name:
        home = Path(name).resolve()
        (home / ".agentmeter-test").touch()
        logs = home / ".codex/sessions"
        moved = home / "offline"
        phases = {}
        with reader(binary, home, args.repeat * args.interval) as (midnight, now, scan):
            old = max(midnight, now - 7200)
            recent = max(midnight, now - 5)
            size = 0
            for n in range(args.files):
                folder = logs / str(n // 500)
                if n % 500 == 0:
                    folder.mkdir(parents=True)
                size += (folder / f"{n}.jsonl").write_bytes(event(n, recent if n % 100 == 0 else old))

            # Use the ordinary GUI time budget. Finish a cold backfill in
            # as many passes as necessary before timing steady-state scans.
            passes = []
            for _ in range(256):
                row = scan()
                passes.append(row)
                if not row["partial"]:
                    break
            verify(passes[-1], args.files)
            phases["backfill"] = summarize_calls(passes)
            phases["backfill"]["totalMs"] = sum(s["elapsedMs"] for s in passes)
            warm = []
            for _ in range(args.repeat):
                if args.interval:
                    time.sleep(args.interval)
                row = scan()
                verify(row, args.files)
                warm.append(row)
            phases["warm"] = summarize_calls(warm)

            with (logs / "0/0.jsonl").open("ab") as stream:
                stream.write(event(args.files, recent))
            added = scan()
            verify(added, args.files + 1)
            phases["append"] = summarize_calls([added])
            logs.rename(moved)
            offline = scan()
            verify(offline, args.files + 1, offline=True)
            phases["offline"] = summarize_calls([offline])

        # No source logs are available to the second process. Its first
        # projection must be sufficient to recover every committed record.
        with reader(binary, home, 0) as (next_day, _, scan):
            if next_day != midnight:
                raise RuntimeError("Local day changed before restart")
            restarted = scan()
            verify(restarted, args.files + 1, offline=True)
            phases["restartOffline"] = summarize_calls([restarted])
            moved.rename(logs)
            restored = []
            for _ in range(256):
                row = scan()
                restored.append(row)
                if not row["partial"]:
                    break
            verify(restored[-1], args.files + 1)
            phases["reconnected"] = summarize_calls(restored)

        return {
            "schema": 1, "machine": machine(), "at": datetime.now(timezone.utc).isoformat(),
            "workload": {"files": args.files, "initialBytes": size, "warmPolls": args.repeat,
                         "intervalSeconds": args.interval, "oldAgeSeconds": now - old,
                         "recentAgeSeconds": now - recent, "recentEvery": 100, "tokensPerRecord": 11},
            "methods": {"reader": "Qt Reader.scan including OS sampling, Swift indexing, projection and Qt buckets",
                        "timing": "Per call, excludes fixture setup, process launch and time between calls",
                        "memory": "Resident memory after scan and process high-water mark where available",
                        "io": ("/proc/self/io read_bytes and write_bytes measured around each scan"
                               if sys.platform == "linux" else IO_BASIS.get(sys.platform, "unavailable")),
                        "stats": "Median and nearest-rank p95 of available samples. Missing counters are null."},
            "phases": phases,
        }


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("executable", type=Path)
    parser.add_argument("--files", type=int, default=10000)
    parser.add_argument("--repeat", type=int, default=8)
    parser.add_argument("--interval", type=int, default=0)
    parser.add_argument("--output", type=Path)
    args = parser.parse_args()
    if not (1 <= args.files <= 25000 and 1 <= args.repeat <= 100 and 0 <= args.interval <= 5):
        parser.error("Use 1..25000 files, 1..100 repetitions and 0..5 seconds between calls")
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
