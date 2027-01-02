"""Check one or more packaged CLIs against the same synthetic Glance inputs.

Run python3 -B Tests/glance.py PATH_TO_AGENTMETER [OTHER_CLI ...].
The fixture has no usage log, provider, background collector or live Fleet route.
"""
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import time
import xml.etree.ElementTree as XML


PRIVATE = "private-probe-canary"
MACHINE = "11223344" * 4
LINK = "99887766" * 2


def fixture(profile, stamp):
    data = profile / "data"
    direct = data / "DirectFleet"
    direct.mkdir(parents=True, exist_ok=True, mode=0o700)
    counts = dict(fresh=0, cached=0, output=0)
    keys = ["CX", "CC", "AGG", "AGC", "GR", "LOCAL"]
    limits = [dict(provider=i, minutes=minutes, time=stamp - 5, reset=stamp + 900,
                   used=used, profileKey=keys[i], feed=PRIVATE)
              for i, minutes, used in [(0, 300, 61.8), (3, 10080, 95)]]
    meter = dict(updated=stamp, today=[counts] * 5 + [dict(fresh=50, cached=12, output=20)],
                 week=[counts] * 6, perMinute=0, projectedHour=0, limits=limits, exhaust={}, days={},
                 models={PRIVATE: counts}, problems=[], profileKeys=keys, waiting=[],
                 recent=[dict(id="CX-" + PRIVATE, provider=0, model=PRIVATE, last=stamp,
                              counts=counts, running=True)])
    impact = dict(load=dict(t=stamp, seconds=5, cores=4, physical=1000000000, thermal="Unknown",
                            cpu=120, memory=100000000, written=5000000, children=1500000, linked=1,
                            visible=1, sampled=1, processScopeComplete=True),
                  rows=[dict(id=11, parent=1, root=11, name=PRIVATE, provider="Ollama",
                             child=False, cpu=120, memory=100000000)], notes=[PRIVATE])
    remote = dict(version=1, id="builder", machineID=MACHINE, platform="Windows", timestamp=stamp,
                  cores=8, sampleSeconds=5, linked=1, measured=1, runtimes=[], tools=[],
                  aiCPUPercent=45, aiMemoryBytes=25000000, writeBytesPerSecond=600,
                  childWriteBytesPerSecond=340, busy=2,
                  waiting=dict(observed=stamp, tools=[dict(tool="Claude", count=1, oldestWaitSince=stamp - 20)]),
                  timers=dict(asOf=stamp, active=1, expired=1, nextDeadline=stamp + 55,
                              earliestExpired=stamp - 1),
                  readings=dict(quotas=[dict(tool="Codex", account=LINK, values=dict(
                      sourceIndex=0, usedPct=80, remainingPct=20, observed=stamp - 10,
                      minutes=300, reset=stamp + 500))]))
    for filename, value in [("snapshot.json", meter), ("impact.json", impact),
                            ("DirectFleet/builder.agentmeter.json", remote)]:
        (data / filename).write_text(json.dumps(value), encoding="utf-8")


def verify(binary, stamp):
    with tempfile.TemporaryDirectory(prefix="glance-fixture-") as tmp:
        home = Path(tmp).resolve()
        keep = {"PATH", "PATHEXT", "SYSTEMROOT", "WINDIR", "COMSPEC", "LANG",
                "LD_LIBRARY_PATH", "DYLD_LIBRARY_PATH", "DYLD_FRAMEWORK_PATH"}
        env = {k: v for k, v in os.environ.items() if k.upper() in keep}
        for key in ("HOME", "CFFIXED_USER_HOME", "USERPROFILE", "LOCALAPPDATA", "APPDATA",
                    "XDG_CONFIG_HOME", "XDG_DATA_HOME", "XDG_CACHE_HOME", "TMPDIR", "TMP", "TEMP",
                    "AGENTMETER_TEST_HOME"):
            env[key] = str(home)
        env["TZ"] = "UTC"

        def run(*args, status=0):
            reply = subprocess.run([str(binary), *args], cwd=home, stdin=subprocess.DEVNULL,
                                   capture_output=True, env=env, timeout=20)
            assert reply.returncode == status, (binary.name, args[0], reply.returncode, status)
            for private in (home.name, PRIVATE, MACHINE, LINK):
                assert private.encode() not in reply.stdout + reply.stderr
            if status:
                assert not reply.stdout and reply.stderr.strip()
                return ""
            assert reply.stdout.endswith(b"\n")
            return reply.stdout.decode("utf-8").strip()

        def read(*args):
            line = run("glance", *args, "--json")
            assert len(line.encode()) <= 16384 and len(line.splitlines()) == 1
            doc = json.loads(line)
            assert doc["schema"] == 1 and doc["source"] == "cached"
            assert len(doc["metrics"]) <= 8 and len(doc["quotas"]) <= 32
            if doc["state"] in {"unavailable", "stale", "denied"}:
                assert not doc["metrics"] and not doc["quotas"]
                assert all(doc[k] is None for k in ("waiting", "busy", "expired"))
            return doc

        run("glance", "--json", status=2)
        (home / ".agentmeter-test").touch(mode=0o600, exist_ok=False)
        assert read()["state"] == "unavailable"
        if sys.platform.startswith("linux"):
            # A systemd service or a non-interactive SSH shell may have no
            # locale variables at all. A quiet read should use stdout only.
            minimal = {k: v for k, v in env.items() if k not in {"LANG", "LC_ALL", "LC_CTYPE"}}
            probe = subprocess.run([str(binary), "glance", "--json"], cwd=home, env=minimal,
                                   capture_output=True, timeout=20, stdin=subprocess.DEVNULL, check=True)
            assert not probe.stderr and json.loads(probe.stdout)["state"] == "unavailable"
        assert read("--machine", "nobody")["state"] == "unavailable"
        assert "glance" in json.loads(run("help", "--compact", "--json"))["commands"]
        assert "--watch" in run("glance", "--help")
        catalog = json.loads(run("glance", "--catalog", "--json"))
        assert set(catalog["presets"]) == {"attention", "build", "quota", "local", "fleet"}
        assert {"agents.waiting", "quota.left", "children.transfers"} <= {m["id"] for m in catalog["metrics"]}
        for flags in [("--fleet", "--machine", "builder"), ("--machine", "../bad"), ("--watch", "--interval", "0"),
                      ("--samples", "1"), ("--json", "--format", "waybar")]:
            run("glance", *flags, status=1)

        fixture(home, stamp)
        before = {p: p.read_bytes() for p in (home / "data").rglob("*") if p.is_file()}
        local = read("--preset", "local")
        assert local["host"] == "@local" and local["waiting"] == 0 and local["busy"] == 1
        assert {q["provider"] for q in local["quotas"]} == {0, 3}
        assert [q["leftPct"] for q in local["quotas"]] == [5, 38.2]
        assert {m["id"]: m["value"] for m in local["metrics"]}["local.tokens"] == 82
        host = read("--machine", "id:" + MACHINE, "--preset", "build")
        assert (host["host"], host["scope"], host["waiting"], host["busy"], host["expired"]) == (
            "builder", "machine", 1, 2, 1)
        measurements = {m["id"]: m["value"] for m in host["metrics"]}
        assert measurements["children.transfers"] == 340 and measurements["ai.transfers"] == 600
        assert not {"ai.writes", "children.writes"}.intersection(measurements)
        assert host["validUntil"] == stamp + 55
        fleet = read("--fleet", "--preset", "fleet")
        assert (fleet["host"], fleet["scope"], fleet["busy"], fleet["waiting"]) == ("@fleet", "fleet", 3, 1)
        assert fleet["waitingComplete"] is True
        assert len(fleet["quotas"]) == 3
        assert "builder" in run("glance", "--machine", "builder", "--format", "text")
        waybar = json.loads(run("glance", "--format", "waybar", "--preset", "quota"))
        assert waybar["percentage"] == 5 and "quota" in waybar["class"]
        genmon = XML.fromstring("<root>" + run("glance", "--format", "genmon") + "</root>")
        assert [x.tag for x in genmon] == ["txt", "tool"]
        assert len(run("glance", "--format", "polybar").splitlines()) == 1
        stream = run("glance", "--watch", "--interval", "1", "--samples", "2", "--json")
        assert [json.loads(line)["busy"] for line in stream.splitlines()] == [1, 1]
        header, updates = run("glance", "--watch", "--samples", "1", "--format", "i3bar").split("\n", 1)
        assert json.loads(header)["version"] == 1 and json.loads(updates)[0][0]["name"] == "agentmeter"
        assert {p: p.read_bytes() for p in (home / "data").rglob("*") if p.is_file()} == before
        fixture(home, stamp - 200)
        assert read()["state"] == read("--machine", "builder")["state"] == "stale"
        return (local["quotas"], host["quotas"], measurements, fleet["busy"])


if __name__ == "__main__":
    if not __debug__ or not sys.argv[1:]:
        raise SystemExit(__doc__)
    start = int(time.time())
    results = [verify(Path(path).resolve(strict=True), start) for path in sys.argv[1:]]
    assert all(result == results[0] for result in results)
    print("PASS glance local, Fleet, pinned reporter, cached-only reads, redaction, five formats and streams")
