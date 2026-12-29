#!/usr/bin/env python3
"""Measure isolated AgentMeter processes. No live profiles, model calls or disk-cache flushing."""
import argparse
import ctypes
import datetime
import hashlib
import json
import math
import os
from pathlib import Path
import platform
import sqlite3
import statistics
import subprocess
import sys
import tempfile
import threading
import time


# Require both an absolute and a relative increase to avoid flagging e.g. one
# extra block on a zero-write query. Invariant failures are always fatal.
FLOORS = dict(elapsedMs=2, cpuMs=2, peakMemoryBytes=1024**2, readBytes=65536, writtenBytes=65536)
IO_BASIS = {
    "darwin": "proc_pid_rusage v2 disk I/O bytes charged to the process",
    "linux": "wait4 storage I/O in 512-byte units, without subtracting cancelled writes",
    "win32": "GetProcessIoCounters transfer bytes, including pipes and non-storage I/O",
}
MODELS = ("gpt-6.3-astra", "claude-opus-5-6")
ROOTS = (".codex/sessions", ".claude/projects")


def machine():
    # No host names, file paths, process names, account IDs or hardware serials.
    cpu = platform.machine()
    if sys.platform == "darwin":
        model = subprocess.run(["/usr/sbin/sysctl", "-n", "machdep.cpu.brand_string"],
                               text=True, capture_output=True)
        if model.returncode == 0:
            cpu = model.stdout.strip()
    if sys.platform == "linux" and Path("/proc/cpuinfo").is_file():
        for line in Path("/proc/cpuinfo").read_text().splitlines():
            if line.startswith("model name"):
                cpu = line.partition(":")[2].strip()
                break
    if sys.platform == "win32":
        cpu = os.environ.get("PROCESSOR_IDENTIFIER", cpu)
    return dict(os=platform.system(), release=platform.release(), arch=platform.machine(),
                cpu=cpu, logicalCPUs=os.cpu_count())


def host_load():
    # Aggregate load only. Do not collect process names or PIDs. The load is
    # context for timing variation, not part of the hardware identity.
    try:
        return [round(v, 2) for v in os.getloadavg()]
    except (AttributeError, OSError):
        return None


def mac_io(pid):
    # Query the exited child while it is still waitable. After wait4() the
    # counters disappear and a reused PID could refer to a different task.
    from ctypes import c_uint64, c_uint8

    class UsageV2(ctypes.Structure):
        # <sys/resource.h>, rusage_info_v2
        _fields_ = [("uuid", c_uint8 * 16), ("prior", c_uint64 * 16),
                    ("read", c_uint64), ("written", c_uint64)]

    usage = UsageV2()
    if ctypes.CDLL("/usr/lib/libproc.dylib").proc_pid_rusage(pid, 2, ctypes.byref(usage)) == 0:
        return usage.read, usage.written
    return None, None


def linux_io(info):
    # Linux task_io_get_{in,ou}block shift read_bytes and write_bytes right
    # by 9. /proc/PID/io can be inaccessible when the child has just exited.
    # Check local support before interpreting two zeros as measured zero.
    if not info.ru_inblock and not info.ru_oublock:
        try:
            counters = Path("/proc/self/io").read_text()
            if "read_bytes:" not in counters or "write_bytes:" not in counters:
                return None, None
        except OSError:
            return None, None
    return info.ru_inblock * 512, info.ru_oublock * 512


def windows_usage(process):
    # The process's own handle remains valid after WaitForSingleObject.
    from ctypes.wintypes import DWORD, HANDLE
    kernel = ctypes.windll.kernel32
    handle = HANDLE(int(process._handle))
    times = (ctypes.c_uint64 * 4)()
    io = (ctypes.c_uint64 * 6)()
    cpu = memory = read = written = None
    if kernel.GetProcessTimes(handle, *(ctypes.byref(times, i * 8) for i in range(4))):
        cpu = (times[2] + times[3]) / 10000  # 100 ns units to milliseconds
    if kernel.GetProcessIoCounters(handle, ctypes.byref(io)):
        read, written = io[3], io[4]

    class Counters(ctypes.Structure):
        _fields_ = [("size", DWORD), ("faults", DWORD), ("peak", ctypes.c_size_t),
                    ("rest", ctypes.c_size_t * 7)]

    counters = Counters()
    counters.size = ctypes.sizeof(counters)
    if ctypes.windll.psapi.GetProcessMemoryInfo(handle, ctypes.byref(counters), counters.size):
        memory = counters.peak
    return cpu, memory, read, written


def measure(binary, args, home, timeout):
    root = str(home)
    env = {k: v for k, v in os.environ.items() if not k.startswith("AGENTMETER_")}
    env.update(HOME=root, CFFIXED_USER_HOME=root, XDG_CONFIG_HOME=root, XDG_DATA_HOME=root,
               CODEX_HOME=str(home / ".codex"), CLAUDE_CONFIG_DIR=str(home / ".claude"),
               AGENTMETER_TEST_HOME=root, TZ="UTC")
    # Pipe the reply to memory. Redirecting it to a regular file would add the
    # JSON response to the storage writes we are trying to measure.
    start = time.perf_counter()
    with subprocess.Popen([binary, *args], cwd=home, env=env, stdin=subprocess.DEVNULL,
                          stdout=subprocess.PIPE, stderr=subprocess.DEVNULL) as process:
        if sys.platform == "win32":
            try:
                data, _ = process.communicate(timeout=timeout)
            except subprocess.TimeoutExpired:
                process.kill()
                process.wait()
                raise RuntimeError(f"{args[0]} timed out") from None
            elapsed = time.perf_counter() - start
            cpu, memory, read, written = windows_usage(process)
        else:
            timer = threading.Timer(timeout, process.kill)
            timer.start()
            try:
                data = process.stdout.read()
                if sys.platform == "darwin" and hasattr(os, "waitid") and hasattr(os, "WNOWAIT"):
                    os.waitid(os.P_PID, process.pid, os.WEXITED | os.WNOWAIT)
                    elapsed = time.perf_counter() - start
                    read, written = mac_io(process.pid)
                else:
                    read = written = None
                    elapsed = None
                _, status, info = os.wait4(process.pid, 0)
                process.returncode = os.waitstatus_to_exitcode(status)
                if elapsed is None:
                    elapsed = time.perf_counter() - start
                if sys.platform == "linux":
                    read, written = linux_io(info)
                cpu = (info.ru_utime + info.ru_stime) * 1000
                memory = info.ru_maxrss * (1 if sys.platform == "darwin" else 1024)
            finally:
                timer.cancel()
                timer.join()
    if process.returncode:
        raise RuntimeError(f"{args[0]} exited {process.returncode} (timeout {timeout}s)")
    try:
        result = json.loads(data)
    except (UnicodeError, ValueError):
        raise RuntimeError(f"{args[0]} did not return a single JSON document") from None
    if not isinstance(result, dict):
        raise RuntimeError(f"{args[0]} did not return an object")
    sample = dict(elapsedMs=round(elapsed * 1000, 3), cpuMs=round(cpu, 3) if cpu is not None else None,
                  peakMemoryBytes=memory, readBytes=read, writtenBytes=written)
    if cpu is not None and elapsed > 0:
        sample["cpuCorePct"] = round(cpu / (10 * elapsed), 4)
        sample["cpuMachinePct"] = round(cpu / (10 * elapsed * os.cpu_count()), 4) if os.cpu_count() else None
    return result, sample


def event_time(now, index, hours, chronological_count):
    span = 3600 * hours
    if chronological_count is None:
        return now - 1 - index % span
    # Spread the initial import across the requested range in ascending
    # order. The two later appends belong at the end of that range.
    return min(now - 1, now - span + index * span // chronological_count)


def fixture(home, start, count, now, hours=1, chronological_count=None):
    # One duplicate every ten records. Each unique record has 16 fresh, 8
    # cached and 5 output tokens. Both providers reuse the same response IDs.
    size = 0
    for i, root in enumerate(ROOTS):
        path = home / root / "synthetic.jsonl"
        path.parent.mkdir(parents=True, exist_ok=True)
        with path.open("ab") as handle:
            for n in range(start + (i - start) % 2, start + count, 2):
                second = event_time(now, n, hours, chronological_count)
                when = datetime.datetime.fromtimestamp(second, datetime.timezone.utc)
                event = {"timestamp": when.isoformat(), "type": "assistant" if i else "token_usage_record"}
                if i:
                    event["message"] = {"model": MODELS[i], "id": str(n // 2),
                                        "usage": {"input_tokens": 16, "cache_read_input_tokens": 8,
                                                  "output_tokens": 5}}
                else:
                    event["payload"] = {"model": MODELS[i], "response_id": str(n // 2),
                                        "usage": {"input_tokens": 24, "cached_input_tokens": 8,
                                                  "output_tokens": 5}}
                line = json.dumps(event, separators=(",", ":")).encode() + b"\n"
                size += handle.write(line * (2 if n % 10 == 0 else 1))
    return size


def legacy_archive(home, records, now, hours=1, chronological_count=None):
    # Pre-bridge native helpers require both a v0.6.1 snapshot and SQLite
    # archive. Seed the same normalized rows outside of all timed processes.
    folder = home / ("Library/Application Support" if sys.platform == "darwin" else ".local/share") / "AgentMeter"
    folder.mkdir(parents=True)
    db = sqlite3.connect(folder / "activity.sqlite")
    try:
        db.executescript("""
            CREATE TABLE profiles(id INTEGER PRIMARY KEY,identity TEXT UNIQUE);
            CREATE TABLE events(src INTEGER,eid TEXT,t INTEGER,model TEXT,session TEXT,
                                fresh INTEGER,cached INTEGER,output INTEGER,w INTEGER,r INTEGER,UNIQUE(src,eid));
            CREATE TABLE telemetry(src INTEGER,eid TEXT,data TEXT,PRIMARY KEY(src,eid)) WITHOUT ROWID;
            CREATE INDEX eventTime ON events(t);
        """)
        db.executemany("INSERT INTO profiles VALUES(?,?)", ((i + 1, f"{i}|~/{p}") for i, p in enumerate(ROOTS)))
        db.executemany("INSERT INTO events VALUES(?,?,?,?,'synthetic',16,8,5,NULL,NULL)",
                       ((n % 2 + 1, str(n // 2), event_time(now, n, hours, chronological_count), MODELS[n % 2])
                        for n in range(records)))
        db.commit()
    finally:
        db.close()
    counts = [{"fresh": 0, "cached": 0, "output": 0}] * 5
    snapshot = dict(updated=int(time.time()), today=counts, week=counts, recent=[], perMinute=0,
                    projectedHour=0, limits=[], exhaust={}, days={}, models={}, problems=[])
    (folder / "snapshot.json").write_text(json.dumps(snapshot))


def summarize(samples):
    fields = {}
    for key in samples[0]:
        values = sorted(s[key] for s in samples if s.get(key) is not None)
        fields[key] = dict(known=len(values),
                           median=statistics.median(values) if values else None,
                           p95=values[math.ceil(0.95 * len(values)) - 1] if values else None)
    return dict(samples=len(samples), metrics=fields)


def check_idle(report, sample, count, interval):
    expected = {"bytes": 0, "events": 0, "samples": count}
    failed = [key for key, value in expected.items() if report.get(key) != value]
    if report.get("partial") is not False:
        failed.append("partial")
    minimum_ms = (count - 1) * interval * 900
    if sample["elapsedMs"] < minimum_ms:
        failed.append("elapsedMs")
    if not failed:
        return

    # Index watch aggregates all polls. A partial pass can coexist with
    # zero new bytes and the requested sample count. Keep the reason counters
    # but never echo paths or arbitrary CLI output into a benchmark log.
    def counter(values, key):
        if key not in values:
            return f"{key}=missing"
        value = values[key]
        if value is not None and type(value) not in (bool, int, float):
            return f"{key}=invalid"
        return f"{key}={json.dumps(value)}"

    keys = (*expected, "partial", "files", "busy", "budgetExhausted", "offline",
            "unreadable", "unfinished", "oversized", "interval", "durationMS")
    observed = " ".join(counter(report, key) for key in keys)
    measured = " ".join(counter(sample, key) for key in ("elapsedMs", "cpuMs"))
    raise RuntimeError(
        f"Idle watcher failed ({', '.join(failed)}). Expected bytes=0 events=0 samples={count} "
        f"partial=false elapsedMs>={minimum_ms} at {interval}s intervals. "
        f"Watcher reported {observed}. Process {measured}"
    )


def benchmark(binary, options):
    with tempfile.TemporaryDirectory(prefix="agentmeter benchmark ") as tmp:
        home = Path(tmp).resolve()
        (home / ".agentmeter-test").touch()
        phases = {}

        def run(phase, *args, timeout=600):
            data, sample = measure(binary, args, home, timeout)
            phases.setdefault(phase, []).append(sample)
            return data

        version = run("firstLaunch", "--version", "--json")
        client = version.get("client")
        if client not in ("qt", "native"):
            raise RuntimeError("Expected a native or Qt AgentMeter binary")
        for _ in range(options.repeat):
            run("warmLaunch", "--version", "--json")
        now = int(time.time())
        ordered = options.records if options.chronological else None
        size = fixture(home, 0, options.records, now, options.hours, ordered)

        def update(phase, expected, byte_count):
            result = run(phase, "index", "update", "--budget-ms", "600000", "--json")
            if result.get("partial") is not False or result.get("events") != expected or result.get("bytes") != byte_count:
                raise RuntimeError(f"{phase} did not process exactly the expected new records and bytes")
            phases[phase][-1].update(consumedBytes=byte_count, insertedEvents=expected)

        def query(phase, records):
            if options.legacy and client == "qt":
                # --from forces a file scan instead of trying the live dashboard.
                result = run(phase, "--scan", "--by", "models", "--from", "1970-01-01", "--json")
                total = result["period"]
            else:
                result = run(phase, "query", "--by", "model", "--details", "--since", "all", "--json")
                total = result["overall"]
            if total["total"] != 29 * records or total["records"] != records:
                raise RuntimeError(f"{phase} did not reconcile the synthetic workload")

        if options.legacy:
            if sys.platform == "win32":
                raise RuntimeError("The legacy Windows build cannot isolate its settings")
            if client == "native":
                legacy_archive(home, options.records, now, options.hours, ordered)
        else:
            status, _ = measure(binary, ("index", "status", "--json"), home, 30)
            if status.get("testProfile") is not True or status.get("exists") is not False:
                raise RuntimeError("The CLI did not confirm a new isolated test profile. No update attempted.")
            update("coldIndex", options.records, size)
        query("firstQuery", options.records)
        for _ in range(options.repeat):
            query("warmQuery", options.records)
        if not options.legacy:
            for _ in range(options.repeat):
                review = run("incidents", "incidents", "--json")
                if (review.get("active") != 0 or review.get("matches") != 0
                        or review.get("coverage", {}).get("archive") != "available"):
                    raise RuntimeError("Unexpected alert or missing archive on the uniform workload")
                phases["incidents"][-1].update(assessed=review.get("assessed"))
            for _ in range(options.repeat):
                update("warmIndex", 0, 0)
            increment = fixture(home, options.records, 2, now, options.hours, ordered)
            update("append", 2, increment)
            query("afterAppend", options.records + 2)
            if options.idle_count:
                report = run("idle", "index", "watch", "--count", str(options.idle_count), "--interval",
                             str(options.interval), "--json", timeout=60 + options.idle_count * options.interval)
                check_idle(report, phases["idle"][0], options.idle_count, options.interval)
                phases["idle"][0].update(consumedBytes=0, insertedEvents=0, polls=options.idle_count)
        method = "index"
        if options.legacy:
            method = "legacy-rescan" if client == "qt" else "legacy-seeded-index"
        return dict(client=client, version=version["version"], method=method, sourceBytes=size,
                    executableSHA256=hashlib.sha256(binary.read_bytes()).hexdigest(),
                    phases={key: summarize(samples) for key, samples in phases.items()})


def check_baseline(report, baseline, count):
    if not isinstance(baseline, dict) or report["schema"] != baseline.get("schema"):
        raise RuntimeError("Invalid or incompatible baseline schema")
    for key in ("machine", "workload"):
        prior = baseline.get(key)
        if not isinstance(prior, dict) or report[key] != prior:
            fields = [k for k, v in report[key].items() if not isinstance(prior, dict) or prior.get(k) != v]
            label = " (" + ", ".join(fields) + ")" if fields else ""
            raise RuntimeError(f"Baseline {key} differs{label}")
    if not isinstance(baseline.get("clients"), list) or len(baseline["clients"]) != count:
        raise RuntimeError("Baseline client count differs. Match executable order.")


def compare(report, baseline, threshold):
    check_baseline(report, baseline, len(report["clients"]))
    comparisons = []
    for client, previous in zip(report["clients"], baseline["clients"]):
        if client["client"] != previous["client"]:
            raise RuntimeError("Baseline client differs. Match executable order.")
        for phase, current in client["phases"].items():
            if phase not in previous["phases"]:
                continue
            comparable = client["method"] == previous["method"] or phase.endswith("Launch")
            for field, floor in FLOORS.items():
                before = previous["phases"][phase]["metrics"][field]["median"]
                after = current["metrics"][field]["median"]
                if before is None or after is None:
                    continue
                increase = after - before
                comparisons.append(dict(client=client["client"], phase=phase, metric=field,
                                        previousMethod=previous["method"], comparable=comparable,
                                        previous=before, current=after, delta=round(increase, 4),
                                        changePct=round(100 * increase / before, 2) if before else None,
                                        regression=comparable and increase > max(floor, before * threshold / 100)))
    report["comparison"] = dict(thresholdPct=threshold, noiseFloors=FLOORS, measurements=comparisons,
                                regressions=sum(c["regression"] for c in comparisons))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("executables", nargs="+", type=Path)
    parser.add_argument("--records", type=int, default=2000, help="2..1000000 unique events")
    parser.add_argument("--hours", type=int, default=1, help="timestamp span of 1..24 hours (default 1)")
    parser.add_argument("--chronological", action="store_true",
                        help="spread records in ascending order instead of cycling backward over the time span")
    parser.add_argument("--repeat", type=int, default=5, help="1..100 warm launches per phase")
    parser.add_argument("--idle-count", type=int, default=5, help="number of no-change index polls, 0 disables")
    parser.add_argument("--interval", type=int, default=1, help="seconds between no-change polls")
    parser.add_argument("--legacy", action="store_true", help="read pre-bridge artifacts, with no index/watch phases")
    parser.add_argument("--baseline", type=Path, help="earlier JSON output for the same machine and workload")
    parser.add_argument("--max-regression-pct", type=float, default=25.0, help="allowed median increase above noise floors")
    parser.add_argument("--output", type=Path, help="new report file instead of stdout")
    args = parser.parse_args()
    if not (2 <= args.records <= 1000000 and 1 <= args.hours <= 24 and 1 <= args.repeat <= 100
            and (args.idle_count == 0 or 2 <= args.idle_count <= 3600) and 1 <= args.interval <= 3600
            and args.idle_count * args.interval <= 3600
            and math.isfinite(args.max_regression_pct) and args.max_regression_pct >= 0):
        parser.error("Invalid record count, time span, sample count, interval or threshold")
    if args.output and args.output.exists():
        parser.error("Choose a new output path to preserve previous results")
    baseline = json.loads(args.baseline.read_text(encoding="utf-8")) if args.baseline else None
    if isinstance(baseline, dict) and isinstance(baseline.get("workload"), dict):
        # The first schema-1 reports always cycled backward over one hour.
        baseline["workload"].setdefault("hours", 1)
        baseline["workload"].setdefault("timeOrder", "cyclic")
    report = dict(schema=1, at=datetime.datetime.now(datetime.timezone.utc).isoformat(), machine=machine(),
                  workload=dict(records=args.records, hours=args.hours, warmRepeats=args.repeat,
                                timeOrder="chronological" if args.chronological else "cyclic",
                                idleCount=args.idle_count, intervalSeconds=args.interval),
                  methods=dict(launch="New CLI process, no OS cache flush",
                               idle="No-change index watcher including one process launch and exit",
                               io=IO_BASIS.get(sys.platform, "unavailable"),
                               memory="Peak working set" if sys.platform == "win32" else "Peak RSS",
                               stats="Median and nearest-rank p95 of reporting processes. Null means unavailable."),
                  clients=[])
    if args.baseline:
        check_baseline(report, baseline, len(args.executables))
    binaries = [path.resolve(strict=True) for path in args.executables]
    report["loadAverageBefore"] = host_load()
    report["clients"] = [benchmark(binary, args) for binary in binaries]
    report["loadAverageAfter"] = host_load()
    if args.baseline:
        compare(report, baseline, args.max_regression_pct)
    text = json.dumps(report, indent=2, allow_nan=False) + "\n"
    if args.output:
        with args.output.open("x", encoding="utf-8") as handle:
            handle.write(text)
    else:
        sys.stdout.write(text)
    return 2 if report.get("comparison", {}).get("regressions", 0) else 0


if __name__ == "__main__":
    try:
        sys.exit(main())
    except (OSError, RuntimeError, ValueError, KeyError, sqlite3.Error, subprocess.SubprocessError) as error:
        sys.exit(f"Benchmark failed. {error}")
