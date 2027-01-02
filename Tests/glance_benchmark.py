"""Compare one-shot CLI and one persistent reader against identical synthetic data.
Run with python3 -IB Tests/glance_benchmark.py PATH_TO_CLI on macOS or Linux.
This is an informational measurement, not a performance assertion for other systems.
"""
import json
import os
from pathlib import Path
import resource
import statistics
import subprocess
import sys
import tempfile
import time

sys.path.insert(0, str(Path(__file__).resolve().parent))
from glance import fixture


def measure(binary, rounds=20):
    with tempfile.TemporaryDirectory(prefix="agentmeter-cache-read-") as folder:
        home = Path(folder).resolve()
        env = {k: v for k, v in os.environ.items() if k in {"PATH", "LD_LIBRARY_PATH", "DYLD_LIBRARY_PATH",
                                                          "DYLD_FRAMEWORK_PATH"}}
        for key in ("HOME", "TMPDIR", "CFFIXED_USER_HOME", "XDG_DATA_HOME", "XDG_CACHE_HOME",
                    "XDG_CONFIG_HOME", "AGENTMETER_TEST_HOME"):
            env[key] = str(home)
        env.update({"TZ": "UTC", "LANG": "C"})
        (home / ".agentmeter-test").touch(mode=0o600)
        fixture(home, int(time.time()))

        def saved():
            return {p.relative_to(home): (p.read_bytes(), p.stat().st_mtime_ns)
                    for p in (home / "data").rglob("*") if p.is_file()}

        def call(*extra):
            before = resource.getrusage(resource.RUSAGE_CHILDREN)
            start = time.monotonic_ns()
            result = subprocess.run([str(binary), "glance", "--fleet", "--preset", "fleet", "--json", *extra],
                                    cwd=home, env=env, capture_output=True, check=True,
                                    stdin=subprocess.DEVNULL, timeout=rounds + 12)
            duration = time.monotonic_ns() - start
            after = resource.getrusage(resource.RUSAGE_CHILDREN)
            cpu = (after.ru_utime - before.ru_utime) + (after.ru_stime - before.ru_stime)
            rows = [json.loads(line) for line in result.stdout.splitlines()]
            assert len(rows) == (rounds if extra else 1)
            assert all((r["scope"], r["busy"], r["waiting"]) == ("fleet", 3, 1) for r in rows)
            return (cpu * 1000, duration / 1e6)

        original = saved()
        call()  # Warm code and data pages, excluded from comparison.
        singles = [call() for _ in range(rounds)]
        stream, elapsed = call("--watch", "--interval", "1", "--samples", str(rounds))
        assert saved() == original
        once = sum(cpu for cpu, _ in singles)
        return dict(samples=rounds, oneShotCPUMs=once, streamCPUMs=stream, streamElapsedMs=elapsed,
                    oneShotMedianMs=statistics.median(wall for _, wall in singles),
                    cpuReductionPercent=100 * (1 - stream / once) if once else None,
                    dataFilesChanged=0)


if __name__ == "__main__":
    if not __debug__ or len(sys.argv) != 2:
        raise SystemExit(__doc__)
    print(json.dumps(measure(Path(sys.argv[1]).resolve(strict=True)), sort_keys=True))
