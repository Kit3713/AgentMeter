"""Replay a sleep gap through two installed CLI profiles with no network.

The fixture transports synthetic v1 reports through a disposable cache. Real
sync, watch and SSH are deliberately disabled in these profiles. The separate
FleetSleepTests exercise serialized, authorized multi-page synchronization.
"""
import csv
import io
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import time


class Profile:
    def __init__(self, cli, root):
        self.cli = cli
        self.root = root
        root.mkdir(mode=0o700)
        (root / ".agentmeter-test").touch()
        self.data = root / "data"
        self.env = dict(os.environ, HOME=str(root), CFFIXED_USER_HOME=str(root),
                        AGENTMETER_TEST_HOME=str(root), XDG_DATA_HOME=str(root),
                        XDG_CONFIG_HOME=str(root), TZ="UTC")
        for key in ("CODEX_HOME", "CLAUDE_CONFIG_DIR", "DISPLAY", "WAYLAND_DISPLAY",
                    "SSH_CONNECTION", "SSH_ORIGINAL_COMMAND"):
            self.env.pop(key, None)
        status = self.call("index", "status")
        if status.get("testProfile") is not True or status.get("exists") is not False:
            raise RuntimeError("Expected a fresh isolated profile")
        self.identity = self.call("manage", "identity", "--apply")
        assert (self.data / "fleet-policy.json").is_file()
        self.machine = self.identity["machineID"]

    def call(self, *args, denied=False):
        flags = [] if "--csv" in args else ["--json"]
        proc = subprocess.run([self.cli, *args, *flags], cwd=self.root, env=self.env,
                              stdin=subprocess.DEVNULL, capture_output=True, timeout=30)
        if denied:
            assert proc.returncode in (1, 2) and not proc.stdout, args[:2]
            return
        assert proc.returncode == 0, (args[:2], proc.returncode)
        return json.loads(proc.stdout) if flags else proc.stdout.decode("utf-8")


def check(controller, reporter):
    with tempfile.TemporaryDirectory(prefix="AgentMeter wake ") as folder:
        root = Path(folder).resolve()
        hub = Profile(controller, root / "controller")
        laptop = Profile(reporter, root / "reporter")
        assert laptop.machine != hub.machine
        grant = laptop.call("manage", "grant", hub.machine, "--role", "observer",
                            "--allow", "history,usage,details", "--hours", "1", "--apply")
        assert grant["applied"]
        platform = {"win32": "Windows", "darwin": "macOS", "linux": "Linux"}[sys.platform]
        direct = hub.data / "DirectFleet"
        peers = hub.data / "FleetConnections"
        direct.mkdir()
        peers.mkdir()
        peer = dict(host="laptop", windows=platform == "Windows", models=False)
        (peers / "laptop.json").write_text(json.dumps(peer), encoding="utf-8")
        target = direct / "laptop.agentmeter.json"
        report = dict(version=1, id="laptop", machineID=laptop.machine, platform=platform,
                      agentMeterVersion=laptop.identity["version"], cores=8, linked=1,
                      measured=1, sampleSeconds=5, runtimes=[], tools=[])
        end = int(time.time()) // 60 * 60
        start, wake = end - 1800, end - 120
        before = [[start, 0, 0, 0, -1], [start+60, 250, 200, 800, -1]]
        target.write_text(json.dumps(dict(report, timestamp=start+60, aiCPUPercent=25,
                                          aiMemoryBytes=200, writeBytesPerSecond=800,
                                          history=before)), encoding="utf-8")
        enroll = ("manage", "enroll", "laptop", "--id", laptop.machine, "--role", "observer",
                  "--channel", "control", "--sync", "manual-details", "--apply")
        args = ("--fleet", "--by", "machine", "--metric", "write-bps",
                "--since", str(start), "--until", str(end), "--timezone", "UTC")
        stale, = hub.call("manage", "list")["rows"]
        assert stale["state"] == "stale" and not stale["controlRoute"]
        hub.call(*enroll, denied=True)
        pre = hub.call("analytics", *args)
        assert pre["overall"]["value"] == 400 and pre["overall"]["state"] == "partial"
        assert pre["coverage"]["resources"]["missingHostMinutes"] == 28

        # Headless reporter after wake. Read an isolated cached process sample,
        # without starting an OS collector or contacting another installation.
        load = dict(t=end, seconds=5, cores=8, physical=4096, thermal="Unknown", cpu=160,
                    written=1000, direct=0, children=1000, memory=300, visible=1, sampled=1)
        child = dict(id=21, parent=20, root=20, name="make", provider="Codex",
                     child=True, cpu=160, memory=300, written=1000)
        (laptop.data / "impact.json").write_text(
            json.dumps(dict(load=load, rows=[child], notes=[], includeChildren=True)), encoding="utf-8")
        snapshot = laptop.call("impact")
        bps = snapshot["impact"]["childWriteBps"]
        cpu = snapshot["load"]["cpuPercent"]
        assert bps == 200 and cpu == 20
        after = before + [[wake, 110, 200, -1, -1], [end-60, 150, 200, 400, -1],
                          [end, int(cpu*10), 300, bps, -1]]
        target.write_text(json.dumps(dict(report, timestamp=end, aiCPUPercent=cpu,
                                          aiMemoryBytes=300, writeBytesPerSecond=bps,
                                          history=after)), encoding="utf-8")
        assert hub.call(*enroll)["applied"]
        fresh, = hub.call("manage", "list")["rows"]
        assert fresh["state"] == "fresh" and fresh["controlRoute"] and fresh["detailAccess"] == "needs-sync"
        for _ in range(2):
            history = hub.call("manage", "history", laptop.machine)
            assert [row["timestamp"] for row in history["rows"]] == [p[0] for p in after]
            assert [row["writeBps"] for row in history["rows"]] == [0, 800, None, 400, 200]
            assert history["writeBasis"] == ("process transfers" if platform == "Windows" else "process storage")
        gap = hub.call("analytics", "--fleet", "--metric", "write-bps", "--since", str(start+120),
                       "--until", str(wake))["overall"]
        assert gap["records"] == 0 and gap["value"] is None and gap["missingHostMinutes"] == 26
        read = hub.call("analytics", *args, "--heatmap")
        assert read["overall"]["value"] == 400 and read["overall"]["state"] == "partial"
        assert read["coverage"]["resources"] == dict(selectedHostMinutes=30, sampledHostMinutes=4,
            measuredHostMinutes=3, missingHostMinutes=26, unknownHostMinutes=1)
        exported, = csv.DictReader(io.StringIO(hub.call("analytics", *args, "--csv")))
        assert float(exported["value"]) == 400 and exported["missingHostMinutes"] == "26"
        assert exported["unknownHostMinutes"] == "1" and laptop.machine not in json.dumps(exported)
        panel = hub.call("analytics", "workspace", *args, "--labels")
        assert panel["overall"]["reporting"] == "3 / 30" and panel["overall"]["reading"].endswith("*")
        assert panel["coverage"] == read["coverage"]
        assert len(read["heatmap"]) == len(panel["heatmap"])
        for point, cell in zip(read["heatmap"], panel["heatmap"]):
            assert all(cell[key] == value for key, value in point.items())
        print("PASS", controller.name, "simulated Fleet wake, 26 missing minutes, zero, unknown and coverage")


if __name__ == "__main__":
    binaries = [Path(arg).resolve(strict=True) for arg in sys.argv[1:]]
    if not binaries:
        sys.exit("Usage: python3 Tests/fleet_sleep.py CLI [CLI ...]")
    for i, cli in enumerate(binaries):
        check(cli, binaries[(i + 1) % len(binaries)])
