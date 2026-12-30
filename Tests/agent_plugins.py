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
