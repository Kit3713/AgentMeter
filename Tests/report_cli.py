"""Exercise native and Qt machine commands without SSH, providers or a dashboard.

Run with one or more executable paths. Windows Known Folders require a clean,
disposable hosted runner, as in Tests/accounts.py.
"""
import datetime
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile


def check(binary, home):
    env = dict(os.environ, HOME=str(home), CFFIXED_USER_HOME=str(home),
               CODEX_HOME=str(home / ".codex"), CLAUDE_CONFIG_DIR=str(home / ".claude"),
               XDG_CONFIG_HOME=str(home / "config"), XDG_DATA_HOME=str(home / "data"))
    env.pop("AGENTMETER_TEST_HOME", None)
    if sys.platform == "win32":
        if os.getenv("RUNNER_ENVIRONMENT") != "github-hosted":
            raise RuntimeError("Use a disposable Windows runner")
        storage = Path(os.environ["LOCALAPPDATA"]) / "AgentMeter/AgentMeterDesktop"
        if any((storage / name).exists() for name in
               ("accounts.json", "claude-windows.json", "activity.sqlite", "DirectFleet", "fleet-policy.json")):
            raise RuntimeError("Expected a fresh Windows runner profile")
    else:
        storage = home / ("Library/Application Support" if sys.platform == "darwin" else ".local/share") / "AgentMeter"

    def run(*args, status=0):
        proc = subprocess.run([binary, *map(str, args)], env=env, capture_output=True,
                              timeout=45, stdin=subprocess.DEVNULL)
        assert proc.returncode == status, (args, proc.returncode, proc.stderr[:180])
        if status:
            assert not proc.stdout and proc.stderr, args
        return proc.stdout

    def result(*args):
        return json.loads(run(*args))

    qt = result("--version", "--json")["client"] == "qt"
    reports = home / "shared reports"
    reports.mkdir()
    sessions = home / ".codex/sessions"
    sessions.mkdir(parents=True)
    model = "gpt-6.3-astra"
    event = {"type": "token_usage_record", "timestamp": datetime.datetime.now(datetime.timezone.utc).isoformat(),
             "payload": {"model": model, "response_id": "fixture-private-id",
                         "usage": {"input_tokens": 30, "cached_input_tokens": 8, "output_tokens": 12}}}
    (sessions / "sample.jsonl").write_text((json.dumps(event) + "\n") * 2, encoding="utf-8")
    # Only the Unix clients honor a disposable HOME for automatic API feeds.
    # Never create a feed in the current Windows user's real profile.
    if sys.platform != "win32":
        folder = home / ".agentmeter/feeds/Private Example"
        folder.mkdir(parents=True)
        external = {"timestamp": event["timestamp"], "model": "api-example", "id": "one",
                    "input": 20, "cached": 10, "output": 3}
        (folder / "usage.jsonl").write_text((json.dumps(external) + "\n") * 2, encoding="utf-8")

    # Unrecognized words and malformed options must fail before a scan or write.
    for args in (("nonsense", "--json"), ("machines", "unexpected", "--json"),
                 ("machines", "--name", "../escape"), ("machines", "--folder"),
                 ("report", "--name", "alpha", "extra"), ("report", "--tokens"),
                 ("report", "--name", "alpha", "--name", "beta"),
                 ("report", "--name", "alpha", "--snapshot", "--folder", reports),
                 ("report", "--name", "alpha", "--every", "30")):
        run(*args, status=1)
    if qt:
        for args in (("--json", "--scan", "extra"), ("--report", "alpha", "extra"),
                     ("--machines", "extra", "--json")):
            run(*args, status=1)
    assert not list(reports.iterdir())
    schema = result("report", "--help", "--json")
    assert "--tokens" in schema["report"] and "--name" in schema["machines"]
    assert result("machines", "--json")["machines"] == []
    run("machines", "--folder", home / "missing", "--json", status=2)

    details = {"tools", "models", "readings", "localUsage", "jobs", "busy", "subagents",
               "launches", "workers", "truncated"}
    usage = {"tokens", "tokensSince", "tokensPartial"}
    basic = result("report", "--name", "alpha")
    assert basic["id"] == "alpha" and basic["cores"] > 0 and 0.1 <= basic["sampleSeconds"] <= 95
    assert not (usage | details).intersection(basic)
    assert not list(storage.glob("activity.sqlite*"))
    assert not run("report", "--history", "--folder", reports, "--name", "alpha")
    stored = json.loads((reports / "alpha.agentmeter.json").read_bytes())
    assert len(stored["history"]) == 1 and not (usage | details).intersection(stored)
    assert not run("report", "--name", "alphabet", "--tokens", "--folder", reports)
    limited = json.loads((reports / "alphabet.agentmeter.json").read_bytes())
    assert limited["tokens"] == [{"provider": "Codex", "input": 22, "cached": 8, "output": 12}]
    assert limited["tokensPartial"] is False and limited["tokensSince"] <= limited["timestamp"]
    assert not details.intersection(limited)
    assert not list(storage.glob("activity.sqlite*"))

    # A host name is an exact match. The aggregate must use the same subset.
    query = ("machines", "--folder", reports)
    selected = result(*query, "--name", "alpha", "--json")
    assert [r["id"] for r in selected["machines"]] == ["alpha"]
    assert selected["fleet"]["hosts"] == 1 and selected["fleet"]["tokens"] == 0
    assert selected["machines"][0]["fresh"] and selected["machines"][0]["connection"] == "folder"
    assert result(*query, "--name", "other", "--json")["machines"] == []
    if not qt:
        # A native inventory must honor the folder saved by the dashboard
        # while deduplicating a host also observed over its direct route.
        direct = storage / "DirectFleet"
        direct.mkdir(parents=True, exist_ok=True)
        (storage / "reports-folder").write_text(str(reports), encoding="utf-8")
        (direct / "alpha.agentmeter.json").write_text(json.dumps(stored), encoding="utf-8")
        combined = result("machines", "--json")
        assert {s["id"]: s["connection"] for s in combined["machines"]} == {
            "alpha": "ssh", "alphabet": "folder"}
        assert combined["ignored"] == 1 and combined["fleet"]["hosts"] == 2
        assert combined["fleet"]["tokens"] == 42
        assert result("machines", "--name", "alphabet", "--json")["fleet"]["hosts"] == 1
        assert result(*query, "--json")["ignored"] == 0
        (storage / "reports-folder").unlink()
        assert result("machines", "--json")["fleet"]["hosts"] == 1
    compact = result(*query, "--compact")
    assert "machines" not in compact and compact["fleet"]["hosts"] == 2 and compact["fleet"]["tokens"] == 42
    text = run(*query, "--name", "alpha")
    assert b"alpha" in text and b"alphabet" not in text

    extended = result("report", "--name", "alpha", "--details")
    assert "tools" in extended and "readings" not in extended and "models" not in extended
    # This is the exact on-demand SSH argument shape, executed only locally.
    snapshot = result("report", "--name", "alpha", "--details", "--snapshot", "--models")
    assert any(item["model"] == model for item in snapshot["models"])
    assert snapshot["readings"]["usage"]
    # A new SSH reporter has no dashboard or historical readings. Exercise
    # the real host adapter as well as the synthetic provider records.
    assert snapshot["collectorState"] == "on-demand"
    assert 0 <= snapshot["systemCPUPercent"] <= 100
    assert 0 <= snapshot["availableBytes"] <= snapshot["physicalBytes"] and snapshot["physicalBytes"] > 0
    watts = snapshot["power"]
    attributed = sum(watts.get(key, 0) for key in ("localW","clientW","localChildW","clientChildW"))
    assert watts["systemW"] > 0 and 0 <= attributed <= watts["systemW"] + 1e-6
    if sys.platform != "win32":
        other = [row for row in snapshot["readings"]["usage"] if row["tool"] == "Other"]
        assert len(other) == 1 and other[0]["values"]["total"] == 33
        assert any(item["model"] == "api-example" for item in snapshot["models"])
    for item in (basic, stored, limited, extended, snapshot):
        encoded = json.dumps(item)
        assert "fixture-private-id" not in encoded and "Private Example" not in encoded and str(home) not in encoded
        if item is not snapshot:
            assert model not in encoded
    assert not list(storage.glob("activity.sqlite*"))
    if qt:
        assert result("--machines", "--folder", reports, "--compact")["hosts"] == 2
        # The legacy detailed scan may index usage. Avoid touching Windows'
        # persistent Known Folders before other installed-package checks.
        if sys.platform != "win32":
            legacy = result("--report", "legacy", "--history")
            assert "tools" in legacy and legacy["history"]
    print("PASS", binary, "· resource-only, token-only, detailed and snapshot reports, exact inventory and CLI validation")


if __name__ == "__main__":
    if len(sys.argv) < 2:
        raise SystemExit("Usage: report_cli.py <executable> [<executable> ...]")
    for cli in sys.argv[1:]:
        with tempfile.TemporaryDirectory(prefix="AgentMeter report ") as tmp:
            check(cli, Path(tmp).resolve())
