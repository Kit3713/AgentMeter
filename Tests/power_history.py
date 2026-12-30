"""Check a synthetic week of power readings in an empty, marked CLI profile.

Every hour has 40 minutes of machine and process coverage, ten minutes with
only machine power and ten without any power counter. The clock and readings
are synthetic. No benchmark workload, hardware access or login is needed.
"""
from contextlib import closing
import hashlib
import json
import math
import os
from pathlib import Path
import sqlite3
import subprocess
import sys
import tempfile
import time


def reading(start, minute):
    end = start + minute * 60 + 59
    sample = dict(t=end, seconds=60, cores=8, physical=16_000_000_000, thermal="Unknown",
                  cpu=180, systemCPU=50, memory=2048, diskRead=0, diskWrite=0,
                  monitorWrites=0, linked=2, visible=8, sampled=2)
    power = dict(systemW=60, source="calibrated", coverage=1, serviceOnly=False,
                 gpuLinked=False, gpuActive=False, partial=minute % 60 >= 40)
    if minute % 60 < 40:
        power.update(localW=12, clientW=6, localChildW=3, clientChildW=9)
    if minute % 60 < 50:
        sample["power"] = power
    return end, json.dumps(sample, separators=(",", ":"))


def check(binary):
    with tempfile.TemporaryDirectory(prefix="AgentMeter power ") as directory:
        root = Path(directory).resolve()
        (root / ".agentmeter-test").touch(mode=0o600)
        keep = {"PATH", "PATHEXT", "SYSTEMROOT", "WINDIR", "COMSPEC", "LANG",
                "LD_LIBRARY_PATH", "DYLD_LIBRARY_PATH", "DYLD_FRAMEWORK_PATH"}
        env = {k: v for k, v in os.environ.items() if k.upper() in keep}
        for key in ("HOME", "AGENTMETER_TEST_HOME", "CFFIXED_USER_HOME", "TMPDIR", "TMP", "TEMP",
                    "USERPROFILE", "APPDATA", "LOCALAPPDATA", "XDG_CONFIG_HOME", "XDG_DATA_HOME",
                    "XDG_CACHE_HOME"):
            env[key] = str(root)

        def call(*args):
            proc = subprocess.run([binary, *args, "--json"], cwd=root, env=env,
                                  stdin=subprocess.DEVNULL, capture_output=True, timeout=80)
            if proc.returncode:
                raise RuntimeError((args[0], proc.returncode, proc.stderr[:150]))
            return json.loads(proc.stdout)

        status = call("index", "status")
        if not status.get("testProfile") or status.get("exists") is not False:
            raise RuntimeError("Refusing to write outside a new test profile")
        call("index", "update")
        path = root / "data/activity.sqlite"
        assert path.resolve(strict=True) == path and path.is_file()
        end = int(time.time()) // 3600 * 3600
        start = end - 7 * 86400
        with closing(sqlite3.connect(path.as_uri() + "?mode=rw", uri=True)) as db, db:
            db.executemany("INSERT INTO machine(t,data) VALUES(?,?)",
                           (reading(start, i) for i in range(7 * 1440)))
        before = hashlib.sha256(path.read_bytes()).digest()

        def iso(stamp):
            return time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(stamp))

        def history(verb, lower, upper):
            return call(verb, "--since", iso(lower), "--until", iso(upper), "--details")

        result = history("power", start, end)
        raw = result["powerEnergy"]
        assert raw["samples"] == 8400 and raw["seconds"] == 504000 and raw["localSeconds"] == 403200
        assert result["partial"] and raw["limited"] and raw["partial"]
        # Local includes local children. The child subtotal spans both
        # classes of client and must never be added to the local subtotal.
        expected = {"systemWh": 8400, "aiWh": 3360, "localWh": 1680, "childrenWh": 1344, "otherWh": 5040}
        for key, value in expected.items():
            assert math.isclose(result[key], value, rel_tol=1e-9), (key, result[key], value)
        assert history("impact", start, end)["powerEnergy"] == raw
        assert 0 < len(result["series"]) <= 120

        # Clip both sides of the interval, even when the final sample's
        # timestamp falls outside the requested period.
        cut = history("power", start + 30, start + 90)
        assert math.isclose(cut["systemWh"], 1) and math.isclose(cut["aiWh"], 0.5)
        assert cut["powerEnergy"]["seconds"] == 60 and not cut["partial"]
        assert hashlib.sha256(path.read_bytes()).digest() == before
        print("PASS", binary.name, "10080 minutes, 8400 Wh system, 3360 Wh AI, 1680 Wh local,",
              "1344 Wh children, missing intervals, split minute and unchanged archive")


if __name__ == "__main__":
    if not __debug__ or len(sys.argv) < 2:
        raise SystemExit("Run python3 Tests/power_history.py CLI [CLI ...] with assertions enabled")
    for name in sys.argv[1:]:
        check(Path(name).resolve(strict=True))
