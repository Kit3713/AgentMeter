"""Cross-platform, offline AI activity and Update Center acceptance tests.

Use a disposable home for every executable. No provider, permissions prompt,
installer, credential store, or real program is needed.
"""
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import time


def check(executable):
    with tempfile.TemporaryDirectory(prefix="AgentMeter privacy ") as root:
        home = Path(root).resolve()
        (home / ".agentmeter-test").touch()
        env = dict(os.environ)
        for name in ("AGENTMETER_TEST_HOME", "HOME", "CFFIXED_USER_HOME", "XDG_CONFIG_HOME", "XDG_DATA_HOME"):
            env[name] = str(home)
        for name in ("DISPLAY", "WAYLAND_DISPLAY", "CODEX_HOME", "CLAUDE_CONFIG_DIR"):
            env.pop(name, None)
        private = ["never-share", "secret-fixture", "private-command", "unshared.stub"]
        configs = {
            ".codex/config.toml": 'sandbox_mode = "workspace-write"\n'
                'approval_policy = "never"\n[sandbox_workspace_write]\nnetwork_access = true\n'
                'writable_roots = ["/never-share"]\n[mcp_servers.secret-fixture]\n'
                'command = "private-command"\n[history]\npersistence = "none"\n',
            ".claude/settings.json": json.dumps({"permissions": {"defaultMode": "acceptEdits",
                "additionalDirectories": ["/never-share"]},
                "env": {"CLAUDE_CODE_ENABLE_TELEMETRY": "1", "OTEL_LOG_USER_PROMPTS": "1"},
                "hooks": {"PostToolUse": [{"hooks": [{"type": "command", "command": "private-command"}]}]}}),
            ".gemini/settings.json": json.dumps({"telemetry": {"enabled": True, "logPrompts": True},
                "mcpServers": {"secret-fixture": {"url": "https://unshared.stub", "trust": True}}}),
            ".ollama/server.json": json.dumps({"disable_ollama_cloud": True, "unused": "never-share"}),
        }

        def call(*args, text=False, reject=False):
            options = args if text else [*args, "--json"]
            p = subprocess.run([executable, *options], env=env, cwd=home, stdin=subprocess.DEVNULL,
                               capture_output=True, timeout=35)
            assert all(word.encode() not in p.stdout + p.stderr for word in private), args
            if reject:
                assert p.returncode != 0 and not p.stdout, args
                return
            assert p.returncode == 0, (args, p.returncode)
            data = p.stdout.decode("utf-8")
            return data if text else json.loads(data)

        assert call("index", "status")["testProfile"] is True
        for relative, body in configs.items():
            target = home / relative
            target.parent.mkdir(exist_ok=True)
            target.write_bytes(body.encode())
        assert call("doctor")["privacy"]["detailed"] is False
        assert call("doctor")["privacy"]["detected"] == 0
        raw = call("doctor", "--privacy")
        assert call("privacy")["privacy"]["detected"] == raw["privacy"]["detected"]
        watch = call("privacy", "--watch", "--samples", "1")
        assert watch["monitor"]["state"] == "baseline" and watch["reviewCount"] > 0
        assert "doctor" not in watch and "apps" not in watch
        call("privacy", "--watch", "--samples", "0", reject=True)
        call("privacy", "--watch", "--inspect", reject=True)
        detail = raw["privacy"]
        apps = {item["id"]: item for item in detail["apps"]}
        assert set(apps) == {"codex", "gemini", "claude", "ollama"}, sorted(apps)
        assert detail["detailed"] and not detail["historical"] and detail["reviewCount"] >= 2
        assert "Codex" not in detail["support"] and "Claude" not in detail["support"]
        assert "never-share" not in detail["support"] and "approval_policy" not in str(raw)
        for app in apps.values():
            assert not app.get("active")
            assert [s["id"] for s in app["sections"]] == ["settings", "activity", "permissions"]
            assert app["sections"][1]["rows"][0]["value"] == "No reading"
        assert "Disabled in user settings" in str(apps["ollama"])
        reviewed = call("doctor", "--privacy", "--inspect", text=True)
        for label in ("Approval prompts", "Configuration", "Observed activity", "OS permissions"):
            assert label in reviewed, label
        for relative, body in configs.items():
            assert (home / relative).read_bytes() == body.encode()
        assert call("index", "status")["exists"] is False

        data = home / "data"
        target = data / "DirectFleet"
        target.mkdir(parents=True, exist_ok=True)
        now = int(time.time())
        for stamp, host, version in [(now - 4, "studio", "0.9.1"), (now - 750, "past", "0.8.1")]:
            report = dict(version=1, id=host, machineID=("1" if host == "studio" else "2") * 32,
                          agentMeterVersion=version, platform="Linux", timestamp=stamp,
                          cores=4, linked=2, measured=2, sampleSeconds=5, runtimes=[],
                          tools=[dict(id="Gemini", processes=2, children=1, agents=0, input=400,
                                      cached=3, output=25, records=4, priced=0, cacheKnown=1)])
            (target / (host + ".agentmeter.json")).write_text(json.dumps(report), encoding="utf-8")
        for host in ("studio", "past"):
            selected = call("doctor", "--machine", host, "--privacy")
            observed = call("privacy", "--machine", host, "--watch", "--samples", "1")
            assert observed["host"] == host and observed["source"] == "shared"
            assert observed["monitor"]["state"] == ("paused" if host=="past" else "baseline")
            assert "apps" not in observed and "privacyPermissions" not in observed
            assert selected["source"] == "shared" and selected["host"] == host
            pane = selected["privacy"]
            assert pane["platform"] == "Linux" and pane["historical"] == (host == "past")
            assert [app["id"] for app in pane["apps"]] == ["gemini"]
            assert bool(pane["apps"][0].get("active")) == (host == "studio")
            assert not any(word in json.dumps(pane) for word in ("private-command", "Open Settings",
                                                                  "Cloud models and web search", "Approval prompts"))
            assert not any("action" in row or "control" in row
                           for group in pane["apps"][0]["sections"] for row in group["rows"])
            assert len(selected["updateCenter"]["items"]) == 1 and not selected["updateCenter"]["history"]
            assert "update" not in selected

        receipt = {"asOf": now, "versions": {"agentmeter": "7.7.0", "codex": "1.2.3"}, "assets": {}}
        (data / "release-catalog.json").write_text(json.dumps(receipt), encoding="utf-8")
        full = call("update", "--all")["updateCenter"]
        assert len(full["items"]) == 9 and full["available"] == 1
        one = call("update", "--tool", "codex")["updateCenter"]
        assert [item["id"] for item in one["items"]] == ["codex"]
        assert call("update", "--history")["history"] == []
        change = ["update", "--machine", "studio", "--defer", "agentmeter", "--version", "7.7.0"]
        assert call(*change)["preference"]["state"] == "preview"
        assert not (data / "update-deferrals.json").exists()
        assert call(*change, "--apply")["updateCenter"]["deferred"] == 1
        assert call("update", "--all")["updateCenter"]["deferred"] == 0
        change[3] = "--restore"
        assert call(*change, "--apply")["updateCenter"]["deferred"] == 0
        for request in [("doctor", "--privacy", "--refresh"), ("doctor", "--privacy", "--machine", "absent"),
                        ("update", "--all", "--apply"), ("update", "--history", "--machine", "studio"),
                        ("update", "--tool", "unshared.stub"), ("doctor", "--apply", "--privacy")]:
            call(*request, reject=True)
        assert not (data / "activity.sqlite").exists()
        print("PASS", executable.name, "explicit privacy, shared and stale hosts, four AI apps, "
              "nine update sources, exact-version defer and restore, local isolation")


if __name__ == "__main__":
    if not __debug__ or len(sys.argv) < 2:
        raise SystemExit("Run with assertions enabled and one or more AgentMeter executables.")
    for value in sys.argv[1:]:
        check(Path(value).resolve(strict=True))
