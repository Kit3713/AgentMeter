"""Isolated, bidirectional stdio smoke test. No model, remote or actual provider."""
import json
import os
from pathlib import Path
import queue
import subprocess
import sys
import tempfile
import threading
import time


def check_fleet(home, call, request):
    # Keep one connection while alternating hosts and aging saved reports.
    folder = home / "data/DirectFleet"
    folder.mkdir(parents=True, exist_ok=True)
    clock = call("activity_days", days=7)
    now = clock["asOf"]
    hosts = [("builder", "Linux", 0), ("studio", "Windows", 0),
             ("sleep", "macOS", 240), ("legacy", "Linux", 0)]
    for i, (name, platform, age) in enumerate(hosts):
        stamp = now - age
        day = next(row["start"] for row in clock["dates"] if row["start"] <= stamp < row["until"])
        tool = dict(id="Local AI", input=25, cached=10, output=2, processes=1,
                    children=0, agents=0, records=1, priced=0)
        window = dict(sourceIndex=1, minutes=300, usedPct=50+i, remainingPct=50-i,
                      reset=stamp+7200, observed=stamp)
        item = dict(
            version=1, id=name, platform=platform, timestamp=stamp, cores=4, sampleSeconds=5,
            agentMeterVersion="0.9.0", machineID=f"{i+1:032x}", runtimes=[], linked=1, measured=1,
            systemCPUPercent=48+i, physicalBytes=16_000_000_000, availableBytes=8_000_000_000,
            aiCPUPercent=20, aiMemoryBytes=1_000_000, writeBytesPerSecond=45, diskWriteBytesPerSecond=90,
            childWriteBytesPerSecond=24, directWriteBytesPerSecond=21, usageDayStart=day, tools=[tool],
            readings={"quotas": [dict(account="CC", tool="Claude", values=window)]},
            timers=dict(asOf=stamp, active=i+1, expired=1, nextDeadline=stamp+420, earliestExpired=stamp-250),
            power=dict(systemW=50+i, source="modeled", localW=12, clientW=14, localChildW=1, clientChildW=2,
                       serviceOnly=False, partial=False, coverage=1.0, gpuLinked=False, gpuActive=False),
            waiting=dict(observed=stamp, tools=[dict(tool="Claude", count=1, oldestWaitSince=stamp-60)]))
        if name == "builder":
            item["serviceMetrics"] = [dict(id="whisper-api.service", cpu=100, memory=4096, read=0, written=40)]
            item["collectorState"] = "history"
            item["lastHistoryAt"] = stamp
        if name == "legacy":
            for key in ("usageDayStart", "power", "timers", "waiting"):
                del item[key]
            item["agentMeterVersion"] = "0.8.1"
        (folder / (name + ".agentmeter.json")).write_text(json.dumps(item), encoding="utf-8")

    def observed_day(doc):
        return next(row for row in doc["dates"] if row["start"] <= now < row["until"])

    fleet = call("power", fleet=True)
    assert fleet["reporting"] == 2 and fleet["systemW"] == 101
    assert fleet["aiW"] == 58 and fleet["childrenW"] == 6
    assert call("power", machine="sleep")["fresh"] is False
    assert call("power", machine="legacy")["source"] == "unavailable"
    for name, platform in (("builder", "Linux"), ("studio", "Windows"), ("builder", "Linux")):
        facts = call("resources", machine=name)
        assert facts["host"] == name and facts["platform"] == platform and facts["waiting"]["count"] == 1
        assert facts["childrenWriteBps"] == 24 and facts["hostWriteBps"] == 90
        assert facts["ioScope"] == ("process transfers" if name == "studio" else "process writes")
        if name == "builder":
            assert facts["services"][0]["id"] == "whisper-api.service"
        else:
            assert not facts.get("services")
        single = call("plans", machine=name)
        assert single["host"] == name and len(single["windows"]) == 1
        quota = single["windows"][0]
        assert "account" not in quota and quota["values"]["usedPct"] == (50 if name == "builder" else 51)
        doctor = call("developer_checks", machine=name)
        assert doctor["host"] == name and doctor["source"] == "shared" and doctor["fresh"]
        one = call("activity_days", machine=name, days=7)
        assert len(one["hosts"]) == 1 and one["hosts"][0]["host"] == name
        entry = observed_day(one)
        assert entry["total"] == 37 and entry["hosts"][0]["local"] == 37
    days = call("activity_days", fleet=True, days=7)
    entry = observed_day(days)
    assert entry["reporting"] == 2 and entry["total"] == 74 and len(days["hosts"]) == 5
    summary = call("watchdogs", fleet=True)
    assert summary["active"] == 3 and summary["expired"] == 2
    assert request("tools/call", name="resources", arguments={"machine": "sleep"})["result"]["isError"]
    assert call("developer_checks", machine="sleep")["fresh"] is False
    print("PASS one plugin connection, selected Linux and Windows reports, Fleet totals, stale and legacy observations")


def test(program):
    with tempfile.TemporaryDirectory(prefix="AgentMeter plugin ") as raw:
        home = Path(raw).resolve()
        env = {k: v for k, v in os.environ.items() if k.upper() in {
            "PATH", "SYSTEMROOT", "COMSPEC", "PATHEXT", "WINDIR", "LANG",
            "LD_LIBRARY_PATH", "DYLD_LIBRARY_PATH", "DYLD_FRAMEWORK_PATH"}}
        for key in ("AGENTMETER_TEST_HOME", "HOME", "CFFIXED_USER_HOME", "USERPROFILE",
                    "LOCALAPPDATA", "APPDATA", "XDG_CONFIG_HOME", "XDG_DATA_HOME",
                    "XDG_CACHE_HOME", "TMP", "TMPDIR", "TEMP"):
            env[key] = str(home)
        (home / ".agentmeter-test").touch(mode=0o600)
        (home / ".claude/projects").mkdir(parents=True)

        def cli(*args, payload=b""):
            out = subprocess.run([program, *args], cwd=home, env=env, input=payload,
                                 capture_output=True, timeout=25)
            assert out.returncode == 0, (args, out.returncode, out.stderr[:120])
            return out.stdout

        profile = json.loads(cli("index", "status", "--json"))
        if not profile.get("testProfile") or profile["exists"]:
            raise RuntimeError("Refusing to test against an existing profile.")
        proc = subprocess.Popen([program, "mcp"], cwd=home, env=env, stdin=subprocess.PIPE,
                                stdout=subprocess.PIPE, stderr=subprocess.PIPE)
        lines = queue.Queue()

        def listen():
            for line in proc.stdout:
                lines.put(line)
            lines.put(b"")

        threading.Thread(target=listen, daemon=True).start()
        seen = 0

        def write(doc):
            encoded = doc if isinstance(doc, bytes) else json.dumps(doc).encode()
            proc.stdin.write(encoded + b"\n")
            proc.stdin.flush()

        def read():
            line = lines.get(timeout=20)
            assert line and line.endswith(b"\n"), "Expected exactly one complete JSON line"
            assert b"private-fixture" not in line and home.name.encode() not in line
            return json.loads(line)

        def request(method, **params):
            nonlocal seen
            seen += 1
            write({"jsonrpc": "2.0", "id": seen, "method": method, "params": params})
            doc = read()
            assert doc["id"] == seen and doc["jsonrpc"] == "2.0"
            return doc

        def call(tool, **values):
            doc = request("tools/call", name=tool, arguments=values)
            result = doc["result"]
            assert not result["isError"], (tool, result.get("content"))
            assert json.loads(result["content"][0]["text"]) == result["structuredContent"]
            return result["structuredContent"]

        try:
            # No client closes stdin to get a response. Verify that an older
            # initialization handshake and modern per-request calls both work.
            meta = {"io.modelcontextprotocol/protocolVersion": "2026-07-28",
                    "io.modelcontextprotocol/clientCapabilities": {}}
            modern = request("server/discover", _meta=meta)["result"]
            assert modern["supportedVersions"] == ["2026-07-28"]
            listed = request("tools/list", _meta=meta)["result"]
            assert listed["resultType"] == "complete"
            reply = request("initialize", protocolVersion="2025-11-25", capabilities={},
                            clientInfo={"name": "fixture", "version": "1.0.0"})
            assert reply["result"]["protocolVersion"] == "2025-11-25"
            write({"jsonrpc": "2.0", "method": "notifications/initialized"})
            tools = request("tools/list")["result"]["tools"]
            assert tools == listed["tools"]
            names = {item["name"] for item in tools}
            assert names == {"plans", "resources", "power", "developer_checks", "activity_days",
                             "watchdogs", "set_watchdog", "change_watchdog"}
            assert all(t["inputSchema"]["additionalProperties"] is False for t in tools)
            assert {t["name"] for t in tools if not t["annotations"]["readOnlyHint"]} == {
                "set_watchdog", "change_watchdog"}
            # Invalid JSON, oversized frames, and notifications have no side effects.
            write(b"{")
            assert read()["error"]["code"] == -32700
            write(b"x" * 70000)
            assert read()["error"]["code"] == -32600
            write({"jsonrpc": "2.0", "method": "tools/call", "params": {
                "name": "set_watchdog", "arguments": {"duration": "5m"}}})
            for name, args in [
                ("set_watchdog", {"duration": "10s", "command": "unavailable"}),
                ("set_watchdog", {"metric": "tokens-today", "threshold": True}),
                ("change_watchdog", {"operation": "acknowledge", "id": "bad"}),
                ("plans", {"machine": "missing", "account": "CC"}),
                ("power", {"fleet": True, "machine": "missing"}),
                ("developer_checks", {"refresh": True}),
                ("activity_days", {"days": 100}),
            ]:
                assert request("tools/call", name=name, arguments=args)["error"]["code"] == -32602
            assert call("watchdogs")["rows"] == []
            assert call("activity_days", days=7)["scope"] == "machine"
            assert call("power", fleet=True)["reporting"] == 0
            assert call("developer_checks")["source"] == "local"
            # A separately launched CLI client can see an MCP-created watchdog
            # and the same observer can check the outcome without polling logs.
            timer = call("set_watchdog", metric="quota-7d", threshold=80, provider="CC")
            key = timer["id"]
            assert timer["watch"]["atLeast"] is True
            receipt = {"rate_limits": {"seven_day": {"used_percentage": 80, "resets_at": int(time.time()) + 7200}}}
            cli("statusline", "--account", "CC", payload=json.dumps(receipt).encode())
            event = json.loads(cli("timer", "wait", key, "--timeout", "8", "--json"))
            assert event.get("alert") and event["id"] == key
            assert call("watchdogs", id=key)["state"] == "expired"
            assert call("change_watchdog", id=key, operation="acknowledge")["state"] == "acknowledged"
            quota = call("plans", account="CC", explain=True)
            assert any(row.get("usedPct") == 80 for row in quota["windows"])
            job = json.loads(cli("timer", "set", "10m", "--name", "private-fixture", "--heartbeat", "--json"))
            assert call("change_watchdog", operation="check-in", id=job["id"])["generation"] == 2
            assert call("change_watchdog", operation="cancel", id=job["id"])["state"] == "canceled"
            assert call("watchdogs")["active"] == 0
            assert request("tools/call", name="resources", arguments={})["result"]["isError"]
            check_fleet(home, call, request)
        finally:
            proc.stdin.close()
            try:
                proc.wait(timeout=12)
            except subprocess.TimeoutExpired:
                proc.kill()
                proc.wait()
                raise
            assert proc.returncode == 0, proc.stderr.read()[:200]
        print("PASS", program.name, len(names), "plugin tools, bidirectional stdio, CLI alert, isolated settings")


if __name__ == "__main__":
    if not __debug__ or len(sys.argv) < 2:
        raise SystemExit("Run python3 Tests/agent_plugins.py CLI [CLI ...] with assertions enabled")
    for binary in sys.argv[1:]:
        test(Path(binary).resolve(strict=True))
