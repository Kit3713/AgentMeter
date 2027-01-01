"""Run the installed CLI against two synthetic Fleet routes and a local role.

No SSH, runtime, installer or personal settings. Require the engine's explicit
test-profile acknowledgement before issuing even a local configuration change.
"""

import json
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile
import time


def check(binary: Path) -> None:
    if not binary.is_file():
        raise SystemExit("AgentMeter executable missing. Supply the full CLI path visible to the test process.")
    with tempfile.TemporaryDirectory(prefix="AgentMeter control ") as folder:
        home = Path(folder)
        env = dict(os.environ, HOME=folder, CFFIXED_USER_HOME=folder,
                   XDG_CONFIG_HOME=folder, XDG_DATA_HOME=folder, AGENTMETER_TEST_HOME=folder)
        for key in ("CLAUDE_CONFIG_DIR", "CODEX_HOME", "SSH_CONNECTION", "SSH_ORIGINAL_COMMAND"):
            env.pop(key, None)
        (home / ".agentmeter-test").touch()

        def invoke(*args, fail=False):
            result = subprocess.run([str(binary), *args, "--json"], env=env, timeout=20,
                                    stdin=subprocess.DEVNULL, capture_output=True)
            if fail:
                assert result.returncode in (1, 2) and not result.stdout, (args[0], args[1])
                return None
            assert result.returncode == 0, (args[0], args[1], result.returncode, result.stderr[:100])
            return json.loads(result.stdout)

        if invoke("index", "status").get("testProfile") is not True:
            raise RuntimeError("This build does not acknowledge an isolated test profile")
        guide = invoke("fleet", "--help")
        help_text = guide.get("fleet", guide.get("help", ""))
        assert "watch [--history] [--once]" in help_text
        assert "--private-alerts FINGERPRINT" in help_text
        assert "--sensitive-access" in help_text and "--ai-connections" in help_text
        # Watchers may normally poll SSH. A disposable profile must decline
        # even a one-cycle request before opening a sampler, socket or lease.
        invoke("fleet", "watch", "--history", "--once", fail=True)
        invoke("fleet", "watch", "--private-alerts", "a"*64, fail=True)
        invoke("manage", "private-review", fail=True)
        invoke("manage", "open", fail=True)
        data = home / "data"
        assert not (data / "FleetWatcher.lock").exists()
        assert invoke("manage", "identity")["machineID"] is None
        assert not (data / "fleet-policy.json").exists()
        invoke("manage", "preview", "@local", "suspend", fail=True)
        machine = invoke("manage", "identity", "--apply")["machineID"]
        assert re.fullmatch("[0-9a-f]{32}", machine)
        assert invoke("manage", "identity")["machineID"] == machine
        assert (data / "fleet-policy.json").is_file()
        invoke("manage", "grant", "self", "--role", "observer", "--allow", "maintenance", "--apply", fail=True)
        role = ("manage", "grant", "self", "--role", "operator", "--allow", "configuration,maintenance")
        assert not invoke(*role)["applied"]
        assert not invoke("manage", "grants")["rows"]
        assert invoke(*role, "--apply")["applied"]
        first = invoke("manage", "preview", "@local", "interval", "120")
        assert first["phase"] == "prepared" and first["before"] == "60" and first["after"] == "120"
        assert invoke("manage", "identity")["intervalSeconds"] == 60
        apply = ("manage", "apply", "@local", first["request"])
        invoke(*apply, fail=True)
        assert invoke(*apply, "--apply")["phase"] == "verified"
        assert invoke("manage", "identity")["intervalSeconds"] == 120
        invoke(*apply, "--apply", fail=True)
        recovery = invoke("manage", "recover", "@local", first["request"])
        assert recovery["phase"] == "prepared" and recovery["after"] == "60"
        assert invoke("manage", "apply", "@local", recovery["request"], "--apply")["applied"]
        assert invoke("manage", "identity")["intervalSeconds"] == 60
        pending = invoke("manage", "preview", "@local", "suspend")
        assert invoke("manage", "deny", "self", "--apply")["applied"]
        invoke("manage", "apply", "@local", pending["request"], "--apply", fail=True)
        assert not invoke("manage", "identity")["suspended"]
        rows = invoke("manage", "audit", "--request", recovery["request"])["rows"]
        assert [r["outcome"] for r in rows] == ["verified", "executing", "prepared"]

        # The same installation arrives through two older-style alias files.
        # Today's cumulative counters must not become synthetic minute events.
        direct = data / "DirectFleet"
        direct.mkdir()
        now = int(time.time())
        sample = dict(version=1, id="bench", timestamp=now, cores=8, platform="Linux",
                      linked=1, measured=1, sampleSeconds=5, runtimes=[], machineID="1"*32,
                      agentMeterVersion="0.6.2", aiCPUPercent=24, aiMemoryBytes=100,
                      tools=[], history=[[now-60, 0, -1, 0, -1], [now, 240, 100, -1, -1]])
        for name in ("bench", "alias"):
            old = dict(sample, id=name, privateTitle="private-value")
            (direct / (name + ".agentmeter.json")).write_text(json.dumps(old), encoding="utf-8")
        hosts = invoke("manage", "list")["rows"]
        assert len(hosts) == 1 and hosts[0]["state"] == "fresh" and not hosts[0]["controlRoute"]
        history = invoke("manage", "history", hosts[0]["host"])["rows"]
        assert len(history) == 2 and history[0]["cpuPct"] == 0 and history[0]["memoryBytes"] is None
        assert history[1]["cpuPct"] == 24 and history[1]["writeBps"] is None
        panel = invoke("manage", "panel")
        assert len(panel["sections"]) == 3 and "private-value" not in json.dumps(panel)
        assert home.as_posix() not in json.dumps(panel)

        def action(view, identifier, title):
            row = next(row for row in view["sections"][0]["rows"] if row["id"] == identifier)
            return next(form for form in row["actions"] if form["title"] == title)

        # Only the explicit, third observer preset grants detail access.
        preset = action(panel, "@local", "Grant read-only history")
        assert preset["arguments"] == ["grant", "--role", "observer"]
        allow = next(f for f in preset["fields"] if f["flag"] == "--allow")
        assert allow["choices"] == ["history", "history,usage", "history,usage,details"]
        assert allow["value"] == "history" and "opaque" in allow["labels"][allow["choices"][-1]]
        preview = invoke("manage", *preset["arguments"], "2"*32,
                         "--allow", allow["choices"][-1], "--hours", "1")
        assert not preview["applied"] and not invoke("manage", "grants")["rows"]

        # Register the synthetic file as a direct report, without starting a
        # poll. Both desktop panels must default to ordinary resource history.
        connections = data / "FleetConnections"
        connections.mkdir(exist_ok=True)
        (connections / "alias.json").write_text(
            json.dumps(dict(host="alias", windows=False, models=False)), encoding="utf-8")
        for mode in ("usage", "manual-details"):
            enrolled = invoke("manage", "enroll", "alias", "--id", "1"*32, "--role", "observer",
                              "--channel", "restricted", "--sync", mode, "--apply")
            assert enrolled["sync"] == mode and enrolled["applied"]
            panel = invoke("manage", "panel")
            sync = action(panel, "alias", "Synchronize history")["fields"][0]
            assert sync["value"] == "history"
            assert ("details" in sync["choices"]) == (mode == "manual-details")
            device = invoke("manage", "list", "--host", "alias")["rows"][0]
            assert device.get("detailAccess") == ("needs-sync" if mode == "manual-details" else None)
        assert invoke("manage", "revoke", "alias", "--apply")["applied"]
        # Only a disposable public key is used. This never starts a watcher
        # or contacts a machine. Check setup, expiry and separate withdrawal.
        import base64
        import hashlib
        from GuardSeal import PUBLIC
        pin = hashlib.sha256(PUBLIC).hexdigest()
        public = "am1_" + base64.urlsafe_b64encode(PUBLIC).decode("ascii")
        viewer = "3" * 32
        administrator = ("manage", "grant", viewer, "--role", "administrator",
                         "--allow", "insights,ai-privacy", "--hours", "1", "--apply")
        permit = ("manage", "approve-alerts", viewer, "--recipient", public, "--ai-connections")
        invoke(*permit, fail=True)
        grant = invoke(*administrator)
        assert "privateReview" not in invoke("manage", "grants")
        invoke(*permit, "--expected-id", viewer, fail=True)
        status = invoke("manage", "identity")
        bound = invoke(*permit, "--expected-id", status["machineID"])
        assert not bound["applied"] and bound["target"] == status["machineID"]
        draft = invoke(*permit)
        assert draft["pin"] == pin and draft["expires"] <= grant["expires"] and not draft["applied"]
        assert public not in json.dumps(draft)
        invoke(*permit, "--apply", fail=True)
        invoke(*permit, "--pin", "0"*64, "--expected", draft["revision"], "--apply", fail=True)
        invoke(*permit[:-1], "--pin", pin, "--expected", draft["revision"], "--apply", fail=True)
        invoke(*permit, "--pin", pin, "--hours", "4", "--expected", draft["revision"], "--apply", fail=True)
        assert invoke(*permit, "--pin", pin, "--expected", draft["revision"], "--apply")["applied"]
        approved = invoke("manage", "grants")
        assert approved["privateReview"]["authorized"] is True and public not in json.dumps(approved)
        assert "alertEnvelope" not in json.dumps(invoke("manage", "panel"))
        undo = ("manage", "withdraw-alerts", viewer)
        invoke(*undo, "--expected", draft["revision"], "--apply", fail=True)
        rev = invoke(*undo)["revision"]
        assert invoke(*undo, "--expected", rev, "--apply")["applied"]
        restored = invoke("manage", "grants")
        assert "privateReview" not in restored and restored["rows"] == approved["rows"]
        assert public not in json.dumps(invoke("manage", "audit"))
        assert not (data / "FleetWatcher.lock").exists()
        print("PASS", binary.name, "isolated Fleet policy, private approval, recovery, revocation and deduplication")


if __name__ == "__main__":
    if len(sys.argv) < 2:
        sys.exit("Usage: python3 Tests/fleet_management.py CLI [CLI ...]")
    for name in sys.argv[1:]:
        check(Path(name).resolve())
