"""Check passive device reporting on the current host with a fresh, empty profile.

This test touches system GPU APIs. No prompts, workloads or background sampler
are started. Output summarizes sensor availability, without values or paths.
"""
import json
import math
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import time


FIELDS = ("busyPct", "vramUsedBytes", "vramTotalBytes", "temperatureC", "powerW")
STATES = {"reported", "denied", "unavailable", "driver-error"}
SOURCES = {"IOKit": "IOKit", "amdgpu sysfs": "amdgpu", "NVML": "NVML"}


def check_device(row):
    assert row["scope"] == "device" and row["source"] in SOURCES
    available = {name for name in FIELDS if row[name] is not None}
    assert row["availableCounters"] == len(available)
    for name in available:
        value = row[name]
        assert type(value) in (int, float) and math.isfinite(value)
        if name == "busyPct":
            assert 0 <= value <= 100
        elif name == "temperatureC":
            assert -100 <= value <= 250
        else:
            assert value >= 0
    if row["vramTotalBytes"] is not None:
        assert row["vramTotalBytes"] > 0
        if row["vramUsedBytes"] is not None:
            assert row["vramUsedBytes"] <= row["vramTotalBytes"]
    assert (row["powerW"] is None) == (row["powerScope"] is None)
    state = ("reported" if len(available) == len(FIELDS) else "partial" if available
             else "denied" if row["denied"] else "unavailable")
    assert row["state"] == state
    # The test profile has no process cache. A device measurement must never
    # be converted to an attributable worker sample.
    if row["workerMemory"] is not None:
        assert row["workerMemory"]["eligible"] == row["workerMemory"]["measured"] == 0
        assert row["workerMemory"]["bytes"] is None
    return available


def check(binary):
    with tempfile.TemporaryDirectory(prefix="AgentMeter device ") as tmp:
        root = Path(tmp).resolve()
        (root / ".agentmeter-test").touch()
        env = dict(os.environ, HOME=str(root), CFFIXED_USER_HOME=str(root),
                   XDG_CONFIG_HOME=str(root), XDG_DATA_HOME=str(root),
                   AGENTMETER_TEST_HOME=str(root))
        for name in ("CODEX_HOME", "CLAUDE_CONFIG_DIR"):
            env.pop(name, None)

        def query(*args):
            out = subprocess.run([binary, *args, "--json"], env=env, capture_output=True,
                                 stdin=subprocess.DEVNULL, timeout=20, cwd=root)
            if out.returncode:
                raise RuntimeError(f"{binary.name} {args[0]} returned {out.returncode}")
            return json.loads(out.stdout)

        assert query("index", "status").get("testProfile") is True
        version = query("--version")
        summary = {}
        for _ in range(3):
            before = int(time.time())
            result = query("lab", "devices")
            assert result["schema"] == 1 and result["scope"] == "device"
            assert before - 2 <= result["sampledAt"] <= int(time.time()) + 2
            assert result["processes"] == {"state": "missing"}
            assert not result["truncated"], "Device list exceeded the supported limit"
            adapters = result["adapters"]
            assert adapters and set(adapters) <= set(SOURCES.values())
            for name, status in adapters.items():
                assert status in STATES
                group = summary.setdefault(name, {"samples": 0, "devices": 0, "availability": {}, "status": {}})
                group["samples"] += 1
                group["status"][status] = group["status"].get(status, 0) + 1
                rows = [r for r in result["devices"] if SOURCES[r["source"]] == name]
                assert bool(rows) == (status == "reported")
                group["devices"] += len(rows)
                for row in rows:
                    for field in check_device(row):
                        counts = group["availability"]
                        counts[field] = counts.get(field, 0) + 1
            assert all(SOURCES.get(r["source"]) in adapters for r in result["devices"])
        assert not (root / "data/activity.sqlite").exists()
        print(json.dumps({"client": version["client"], "version": version["version"],
                          "platform": sys.platform, "adapters": summary}, sort_keys=True))


if __name__ == "__main__":
    if len(sys.argv) < 2:
        sys.exit("Usage: python3 Tests/devices.py CLI [CLI ...]")
    if not __debug__:
        sys.exit("Requires Python assertions")
    for item in sys.argv[1:]:
        check(Path(item).resolve())
