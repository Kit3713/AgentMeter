"""Opt-in paired package check for a Mac and a Linux system.

    python3 Tests/fleet_pair.py --controller-cli /path/to/agentmeter \
        --target-cli /path/on/target/agentmeter --ssh TRUSTED_ALIAS --run

Use --local-pair instead of --ssh for an offline rehearsal. Only the explicit
--ssh mode opens a connection. The authenticated SSH session runs one fixed
Python worker from stdin. Both packages keep their fixture restrictions and
exercise local management only. The exchanged v1 reports contain synthetic
data and disposable IDs. No SSH keys, listeners or installed settings change.

Run swift test --filter FleetManagementTests.testPairedInterval for the
controller protocol with an injected transport. Neither check certifies
an SSH server's production forced-command key binding.
"""
import argparse
import datetime
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile
import time


class Failed(Exception):
    """Messages must not contain profile paths, command output or IDs."""


def require(value, message):
    if not value:
        raise Failed(message)


def checked_cli(path):
    require(isinstance(path, str) and path.startswith("/") and len(path) < 4096
            and all(c.isprintable() for c in path), "Expected an absolute packaged CLI path")
    return path


def report(machine, version, platform, at):
    """Format the verified fixture totals and a known sparse resource history."""
    require(re.fullmatch("[a-f0-9]{32}", machine), "Missing disposable identity")
    require(re.fullmatch(r"[0-9]+\.[0-9]+\.[0-9]+(?:[-+][A-Za-z0-9.+-]+)?", version)
            and len(version) <= 64, "Unsupported package version")
    require(platform in ("macOS", "Linux"), "Expected a Mac or Linux package")
    require(type(at) is int and 0 <= time.time() - at < 135, "Expired fixture or unsynchronized clocks")
    return dict(version=1, id="fixture", timestamp=at, machineID=machine,
                agentMeterVersion=version, platform=platform, cores=8,
                linked=1, measured=1, sampleSeconds=5, runtimes=[],
                aiCPUPercent=24, aiMemoryBytes=1024, writeBytesPerSecond=0,
                history=[[at-180, 0, -1, 0, -1], [at-60, 180, 512, 10, 12],
                         [at, 240, 1024, 0, -1]],
                tools=[dict(id="Codex", input=20, cached=10, output=5, records=1,
                            priced=0, agents=1, processes=1, children=0)])


class Profile:
    def __init__(self, binary, directory):
        self.binary = checked_cli(binary)
        require(Path(binary).is_file() and os.access(binary, os.X_OK), "Packaged CLI is not executable")
        self.home = Path(directory).resolve()
        self.data = self.home / "data"
        self.deadline = time.monotonic() + 90
        require(self.home.stat().st_mode & 0o077 == 0, "Test directory is not private")
        (self.home / ".agentmeter-test").touch(mode=0o600)
        self.env = dict(HOME=directory, CFFIXED_USER_HOME=directory, TMPDIR=directory,
                        XDG_CONFIG_HOME=directory, XDG_DATA_HOME=directory,
                        XDG_CACHE_HOME=directory, AGENTMETER_TEST_HOME=directory,
                        TZ="UTC", LANG="C", PATH="/usr/bin:/bin")
        status = self.call("index", "status")
        require(status.get("testProfile") is True and status.get("exists") is False,
                "CLI did not confirm a fresh isolated profile")
        version = self.call("--version")
        self.platform = {"darwin": "macOS", "linux": "Linux"}.get(sys.platform)
        self.client = version["client"]
        require(self.client in ("qt", "native"), "Unknown package client")
        self.version = version["version"]
        require(self.manage("identity")["machineID"] is None, "Expected no existing Fleet identity")
        self.machine = self.manage("identity", "--apply")["machineID"]
        require((self.data / "fleet-policy.json").is_file()
                and self.manage("identity")["machineID"] == self.machine, "Identity storage mismatch")

    def call(self, *args, denial=None):
        remaining = self.deadline - time.monotonic()
        require(remaining > 0, "Fixture time budget exceeded")
        result = subprocess.run([self.binary, *args, "--json"], cwd=self.home,
                                env=self.env, stdin=subprocess.DEVNULL, capture_output=True,
                                timeout=min(remaining, 15))
        label = " ".join(args[:2])
        if denial:
            require(result.returncode in (1, 2) and not result.stdout and
                    denial.lower() in result.stderr.decode("utf-8", "replace").lower(),
                    "Unexpected denial result for " + label)
            return
        require(result.returncode == 0 and len(result.stdout) <= 1_048_576,
                "CLI failure for " + label)
        return json.loads(result.stdout)

    def manage(self, *args, denial=None):
        return self.call("manage", *args, denial=denial)

    def local_cycle(self):
        do = self.manage
        require(do("identity")["intervalSeconds"] == 60, "Unexpected initial interval")
        do("preview", "@local", "interval", "120", denial="no current grant")
        do("grant", "self", "--role", "observer", "--allow", "configuration", "--apply",
           denial="exceed the role")
        grant = ("grant", "self", "--role", "operator", "--allow", "configuration", "--hours", "1")
        require(not do(*grant)["applied"] and not do("grants")["rows"], "Grant preview changed access")
        require(do(*grant, "--apply")["applied"], "Explicit grant failed")
        do("preview", "@local", "suspend", denial="no current grant")
        original = None
        for before, after in [(60, 120), (120, 60)]:
            plan = (do("preview", "@local", "interval", "120") if original is None
                    else do("recover", "@local", original))
            ticket = plan["request"]
            require(plan["target"] == self.machine and plan["phase"] == "prepared"
                    and plan["required"] == "configuration" and plan["before"] == str(before)
                    and plan["after"] == str(after) and ticket != original
                    and do("identity")["intervalSeconds"] == before, "Invalid interval preview")
            require(do("apply", "@local", ticket, "--apply")["phase"] == "verified"
                    and do("status", "@local", ticket)["phase"] == "verified"
                    and do("identity")["intervalSeconds"] == after, "Interval readback failed")
            do("apply", "@local", ticket, "--apply", denial="expired or the target changed")
            rows = do("audit", "--request", ticket)["rows"]
            require([r["outcome"] for r in rows] == ["verified", "executing", "prepared"] and
                    all(r["actor"] == r["target"] == self.machine and r["operation"] == "interval"
                        for r in rows), "Interval audit mismatch")
            original = ticket
        pending = do("preview", "@local", "interval", "120")["request"]
        do("deny", "self", "--apply")
        do("apply", "@local", pending, "--apply", denial="no current grant")
        require(not do("grants")["rows"] and do("identity")["intervalSeconds"] == 60,
                "Revoked change escaped or recovery failed")

    def make_report(self):
        # A duplicate provider event must be counted once by the installed package.
        stamp = datetime.datetime.fromtimestamp(int(time.time())-60, datetime.timezone.utc).isoformat()
        event = dict(type="token_usage_record", timestamp=stamp, payload=dict(
            model="synthetic-model", response_id="fixture", turn_id="turn",
            usage=dict(input_tokens=30, cached_input_tokens=10, output_tokens=5)))
        sessions = self.home / ".codex/sessions"
        sessions.mkdir(parents=True, exist_ok=True)
        (sessions / "fixture.jsonl").write_text((json.dumps(event)+"\n")*2, encoding="utf-8")
        first = self.call("index", "update")
        require(first["events"] == 1 and self.call("index", "update")["events"] == 0,
                "Usage replay mismatch")
        totals = self.call("query", "--since", "all", "--by", "model", "--details")["overall"]
        require(totals["records"] == 1 and totals["total"] == 35 and totals["output"] == 5
                and totals["cached"] == 10,
                "Synthetic token totals mismatch")
        return report(self.machine, self.version, self.platform, int(time.time()) - 12)

    def verify_peer(self, incoming):
        machine, at = incoming["machineID"], incoming["timestamp"]
        require(incoming == report(machine, incoming["agentMeterVersion"], incoming["platform"], at)
                and machine != self.machine, "Invalid synthetic peer report")
        direct = self.data / "DirectFleet"
        peers = self.data / "FleetConnections"
        direct.mkdir(mode=0o700)
        peers.mkdir(mode=0o700)
        # Only fixture registrations. No refresh, watcher, serve or live sync.
        (peers / "fixture.json").write_text(json.dumps(dict(host="fixture", windows=False, models=False)))
        for alias in ("fixture", "replica"):
            (direct / (alias + ".agentmeter.json")).write_text(json.dumps(dict(incoming, id=alias)))
        do = self.manage
        for _ in range(2):
            hosts = do("list")["rows"]
            require(len(hosts) == 1 and hosts[0]["host"] == "fixture" and hosts[0]["state"] == "fresh"
                    and hosts[0]["platform"] == incoming["platform"]
                    and hosts[0]["version"] == incoming["agentMeterVersion"]
                    and hosts[0]["machineID"] == machine and not hosts[0]["controlRoute"],
                    "Identity deduplication mismatch")
            rows = do("history", machine)["rows"]
            require([r["timestamp"] for r in rows] == [at-180, at-60, at] and rows[0]["cpuPct"] == 0
                    and rows[0]["memoryBytes"] is None and rows[1]["runtimeCPUPercent"] == 1.2
                    and rows[2]["cpuPct"] == 24 and rows[2]["writeBps"] == 0,
                    "Sparse history mismatch")
        enroll = ("enroll", "fixture", "--role", "observer", "--channel", "fixture-control",
                  "--id", machine, "--group", "verification", "--tags", "pair", "--sync", "off")
        require(not do(*enroll)["applied"] and do(*enroll, "--apply")["applied"], "Enrollment failed")
        managed = do("list", "--group", "verification", "--tag", "pair")["rows"]
        require(len(managed) == 1 and managed[0]["enrolled"] and managed[0]["role"] == "observer"
                and managed[0]["sync"] == "off", "Observer role mismatch")
        do("grant", machine, "--role", "observer", "--allow", "history", "--hours", "1", "--apply")
        grants = do("grants")["rows"]
        require(len(grants) == 1 and grants[0]["controller"] == machine
                and grants[0]["allow"] == ["history"], "Wrong peer grant")
        do("deny", machine, "--apply")
        do("revoke", "fixture", "--apply")
        final = do("list")["rows"]
        require(not do("grants")["rows"] and len(final) == 1 and final[0]["state"] == "revoked"
                and not final[0]["controlRoute"], "Alternate route survived revocation")
        audit = do("audit", "--limit", "64")["rows"]
        verified = {(r["operation"], r.get("subject", r["target"])) for r in audit if r["outcome"] == "verified"}
        require(all((op, machine) in verified for op in ["grant", "deny", "enroll", "revoke"]),
                "Peer access audit mismatch")
        return dict(client=self.client, version=self.version, platform=self.platform,
                    interval=[60, 120, 60], auditEvents=len(audit), syntheticTokens=35,
                    duplicateRoutes=2, historyReads=2, measuredMinutes=3, peerRevoked=True)


def worker(request):
    try:
        with tempfile.TemporaryDirectory(prefix="agentmeter-pair-", dir="/tmp") as directory:
            target = Profile(request["binary"], directory)
            target.local_cycle()
            result = target.verify_peer(request["report"])
            response = dict(summary=result, report=target.make_report())
        print(json.dumps(response))
    except Failed as exc:
        print(json.dumps(dict(failed=str(exc))))
    except Exception as exc:
        print(json.dumps(dict(failed="Worker error " + type(exc).__name__)))


# End of isolated worker. The SSH client code below never runs on the target.
def main():
    parser = argparse.ArgumentParser(description="Check two disposable AgentMeter profiles")
    parser.add_argument("--controller-cli", required=True)
    parser.add_argument("--target-cli", required=True)
    transport = parser.add_mutually_exclusive_group(required=True)
    transport.add_argument("--ssh", metavar="TRUSTED_ALIAS")
    transport.add_argument("--local-pair", action="store_true")
    parser.add_argument("--run", action="store_true", help="Explicitly run this test")
    args = parser.parse_args()
    checked_cli(args.controller_cli)
    checked_cli(args.target_cli)
    if args.ssh:
        require(re.fullmatch("[A-Za-z0-9][A-Za-z0-9_.-]{0,31}", args.ssh), "Expected one trusted alias")
        command = ["/usr/bin/ssh", "-T", "-oBatchMode=yes", "-oStrictHostKeyChecking=yes",
                   "-oUpdateHostKeys=no", "-oConnectTimeout=8", "-oForwardAgent=no",
                   "-oAddKeysToAgent=no", "-oTunnel=no", "-oControlPersist=no",
                   "-oForwardX11=no", "-oClearAllForwardings=yes", "-oPermitLocalCommand=no",
                   "-oControlMaster=no", "-oControlPath=none", "-oProxyCommand=none",
                   "-oRequestTTY=no", "--", args.ssh, "/usr/bin/python3 -I -S -"]
    else:
        command = [sys.executable, "-I", "-S", "-"]
    if not args.run:
        print("Dry run. Add --run to check both isolated packages. No commands executed.")
        return
    with tempfile.TemporaryDirectory(prefix="agentmeter-pair-", dir="/tmp") as directory:
        controller = Profile(args.controller_cli, directory)
        controller.local_cycle()
        request = dict(binary=args.target_cli, report=controller.make_report())
        source = Path(__file__).read_text(encoding="utf-8").split("# End of isolated worker.", 1)[0]
        script = source + "\nworker(json.loads(" + repr(json.dumps(request)) + "))\n"
        process = subprocess.run(command, input=script.encode("utf-8"), capture_output=True, timeout=120)
        require(not process.returncode and len(process.stdout) <= 8192, "Worker or SSH session failed")
        reply = json.loads(process.stdout)
        require("failed" not in reply, "Target check failed. " + reply.get("failed", "")[:120])
        local = controller.verify_peer(reply["report"])
        # Never echo unverified fields from the other process or SSH startup.
        remote = reply["summary"]
        require(remote["client"] in ("native", "qt") and type(remote["auditEvents"]) is int
                and 1 <= remote["auditEvents"] <= 64 and
                remote == dict(local, client=remote["client"], platform=reply["report"]["platform"],
                               version=reply["report"]["agentMeterVersion"], auditEvents=remote["auditEvents"]),
                "Unexpected target verification summary")
    print(json.dumps(dict(
        schema=1, passed=True, transport="authenticated SSH" if args.ssh else "local rehearsal",
        controller=local, target=remote, profilesRemoved=True,
        reportSource="synthetic v1, verified fixture totals", operations="local on each host",
        nativeRemoteSyncTested=False, forcedCommandBindingTested=False), sort_keys=True))


if __name__ == "__main__":
    try:
        main()
    except Failed as exc:
        sys.exit(str(exc))
    except Exception as exc:
        sys.exit("Paired verification failed. " + type(exc).__name__)
