"""Exercise the same installed query surface in native and Qt hosts.

Never depend on the current login, private CLI logs, network or a running GUI.
Each binary creates and replays an independent archive using the same records.
"""
import csv
from contextlib import closing
import datetime as dt
import io
import json
import os
from pathlib import Path
import sqlite3
import subprocess
import sys
import tempfile
import time

NOW = int(time.time())
WHEN = NOW - NOW % 60 - 30
STAMP = dt.datetime.fromtimestamp(WHEN, dt.timezone.utc).isoformat()
CANARY = "omit-this-conversation-014"


def write(path, *records, extra=b""):
    path.parent.mkdir(parents=True, exist_ok=True)
    with path.open("ab") as stream:
        for record in records:
            stream.write(json.dumps(record, ensure_ascii=False).encode() + b"\n")
        stream.write(extra)


def seed(root):
    codex = {"type": "token_usage_record", "timestamp": STAMP, "payload": {
        "model": "gpt-6.3-astra", "response_id": "same", "turn_id": "turn-1",
        "usage": {"input_tokens": 30, "cached_input_tokens": 10,
                  "output_tokens": 5, "reasoning_output_tokens": 2}}}
    quota = {"type": "event_msg", "timestamp": STAMP, "payload": {
        "type": "token_count", "rate_limits": {
            "primary": {"window_minutes": 300, "used_percent": 0, "resets_at": NOW + 900},
            "secondary": {"window_minutes": 10080, "used_percent": 24, "resets_at": NOW + 7200}}}}
    started = {"type": "event_msg", "timestamp": STAMP,
               "payload": {"type": "task_started", "turn_id": "turn-1"}}
    completed = {"type": "event_msg", "timestamp": STAMP, "payload": {
        "type": "task_complete", "turn_id": "turn-1", "duration_ms": 500, "time_to_first_token_ms": 0}}
    write(root / ".codex/sessions/alpha.jsonl", started, codex, quota, completed, codex)
    write(root / "secondary/sessions/beta.jsonl", codex)
    claude = {"type": "assistant", "timestamp": STAMP, "message": {
        "id": "same", "model": "claude-opus-5-6", "stop_reason": "end_turn",
        "content": [{"type": "text", "text": CANARY}],
        "usage": {"input_tokens": 7, "cache_creation_input_tokens": 3,
                  "cache_read_input_tokens": 0, "output_tokens": 5}}}
    write(root / ".claude/projects/parent/subagents/helper.jsonl", claude, claude)
    ollama = {"id": "a", "model": "example", "created": WHEN, "done": True, "prompt": CANARY,
              "prompt_eval_count": 50, "prompt_eval_cached_count": 30,
              "eval_count": 10, "prompt_eval_duration": 100_000_000, "eval_duration": 200_000_000,
              "load_duration": 0, "total_duration": 700_000_000}
    lm = {"response_id": "b", "created": WHEN, "model_instance_id": "example",
          "stats": {"input_tokens": 5, "total_output_tokens": 5, "reasoning_output_tokens": 3,
                    "time_to_first_token_seconds": 0.125, "tokens_per_second": 23.75}}
    write(root / "local/usage.jsonl", ollama, lm, ollama)
    return root / "local/partial.jsonl"


def check_lab_runtime(binary, parent_env):
    """Replay all four runtime families and a known upgrade slowdown offline."""
    with tempfile.TemporaryDirectory(prefix="agentmeter laboratory ") as folder:
        root = Path(folder).resolve()
        env = dict(parent_env, HOME=folder, CFFIXED_USER_HOME=folder,
                   XDG_CONFIG_HOME=folder, XDG_DATA_HOME=folder, AGENTMETER_TEST_HOME=folder)
        (root / ".agentmeter-test").touch()

        def run(*args):
            proc = subprocess.run([binary, *args, "--json"], env=env, stdin=subprocess.DEVNULL,
                                  capture_output=True, timeout=35)
            assert proc.returncode == 0, (args, proc.returncode, proc.stderr[:160])
            assert CANARY.encode() not in proc.stdout + proc.stderr
            return json.loads(proc.stdout)

        assert run("index", "status").get("testProfile") is True
        clock = int(time.time())
        active = dict(model="demo", digest="a"*64, context_length=4096,
                      details=dict(quantization_level="Q4_K_M"))
        records = []
        for version, age, duration in (("1.0", 300, 200_000_000), ("1.1", 100, 400_000_000)):
            metadata = dict(host_id="1234567890abcdef", platform="linux", server=dict(version=version),
                            instance=active, concurrency=1, queue_depth=0, state="warm")
            for i in range(8):
                records.append(dict(id=f"{version}-{i}", created=clock-age-i, model="demo", done=True,
                                    prompt_eval_count=50, prompt_eval_cached_count=30,
                                    prompt_eval_duration=100_000_000, eval_count=10, eval_duration=duration,
                                    agentmeter=metadata, response=CANARY))
        lm = dict(type="chat.end", timestamp=clock-15,
                  result=dict(response_id="lm", model_instance_id="studio",
                              stats=dict(input_tokens=50, total_output_tokens=10,
                                         model_load_time_seconds=1.5, tokens_per_second=24.1)))
        llama = dict(id="native", model="llama", created=clock-20, stop=True,
                     tokens_evaluated=50, tokens_predicted=10, tokens_cached=59,
                     generation_settings=dict(n_ctx=4096),
                     timings=dict(prompt_n=20, cache_n=30, prompt_ms=100, predicted_n=10, predicted_ms=200))
        response = dict(id="vllm", model="served", created_at=clock-10,
                        usage=dict(input_tokens=50, output_tokens=21),
                        metrics=dict(time_to_first_token_ms=100, time_to_first_content_token_ms=120.5,
                                     generation_time_ms=500, queue_time_ms=6, mean_itl_ms=25))
        stream = dict(type="response.completed", response=response)
        idle = dict(id="idle", model="loaded", created=clock-1, done=True, done_reason="load",
                    agentmeter=dict(runtime="ollama", instance=active))
        write(root / "local/runtime.jsonl", *records, lm, llama, stream, stream, idle)
        assert run("index", "update", "--budget-ms", "30000")["events"] == 19
        assert run("index", "update")["bytes"] == 0
        lab = run("lab", "--since", "1h", "--details")
        assert lab["observations"] == 19 and lab["matches"] == 5
        rows = {r["runtime"]:r for r in lab["rows"]}
        assert rows["ollama"]["modelRevision"] == "a"*64 and rows["ollama"]["contextTokens"] == 4096
        assert rows["lmstudio"]["cold"] == 1 and rows["lmstudio"]["meanReportedTPS"] == 24
        assert rows["llama.cpp"]["metrics"]["prefill-tps"]["timedTokens"] == 20
        assert rows["vllm"]["metrics"]["first-content-ms"]["p50"] == 120.5
        assert rows["vllm"]["metrics"]["decode-tps"]["timedTokens"] == 20
        profile = run("query", "--since", "1h", "--by", "model", "--details")
        models = {r["key"]:r for r in profile["rows"]}
        assert models["demo"]["decode-tpsKnown"] == 16 and models["demo"]["decode-tps"] == 33
        assert models["llama"]["cached"] == 30 and models["llama"]["prefill-tps"] == 200
        assert models["served"]["decode-tps"] == 40 and models["studio"]["decode-tps"] is None
        regression = run("lab", "compare", "--runtime", "ollama", "--before", "1.0", "--after", "1.1")
        assert regression["matches"] == 1 and regression["rows"][0]["assessment"] == "slower"
        delta = regression["rows"][0]["metrics"]["decode-tps"]
        assert delta["medianChangePct"] == -50 and delta["after"]["timedTokens"] == 80
        assert CANARY.encode() not in (root / "data/activity.sqlite").read_bytes()
        print("PASS •", binary.name, "four local runtime adapters and matched upgrade regression")


def check_resource_snapshot(call, root):
    """Use only a synthetic cache. A missing or old fixture may never sample the host."""
    snapshot = root / "data/impact.json"
    call("impact", "--json", status=2)
    call("impact", "--sample", "--json", status=2)
    call("disk", "--limit", "0", "--json", status=1)
    for name in ("impact", "disk", "diagnose"):
        assert "agentmeter" in call(name, "--help", raw=True)
    load = dict(t=int(time.time()), seconds=2, cores=8, physical=2048, thermal="Unknown",
                cpu=520, memory=600, written=60_000_000, direct=0, children=60_000_000,
                monitorCPU=2, monitorMemory=100, monitorWrites=2, visible=2, sampled=2)
    first = dict(id=11, parent=1, root=11, name="codex", provider="Codex", child=False,
                 born=133456789012345670, cpu=120, memory=400, written=0)
    child = dict(id=12, parent=11, root=11, name="make", provider="Codex", child=True,
                 born=133456789012345671, cpu=400, memory=200, written=60_000_000)
    data = dict(load=load, rows=[first, child], notes=[], includeChildren=True)
    with snapshot.open("x", encoding="utf-8") as target:
        json.dump(data, target)
    try:
        impact = call("impact", "--tree", "--pid", "11", "--json")
        assert impact["load"]["cpuPercent"] == 65 and impact["load"]["cpuCores"] == 5.2
        assert [(x["id"], x["depth"]) for x in impact["rows"]] == [(11, 0), (12, 1)]
        assert impact["processes"][1]["born"] == str(child["born"])
        assert impact["processes"][0]["readBps"] is None and impact["processes"][0]["writeBps"] == 0
        assert impact["impact"]["childWriteBps"] == 30_000_000 and impact["matched"]["count"] == 2
        disk = call("disk", "--scope", "children", "--by", "provider", "--json")
        assert disk["clients"][0]["count"] == 1 and disk["providers"][0]["provider"] == "Codex"
        health = call("diagnose", "--json")
        assert health["partial"] and health["monitor"]["cpuPct"] == 0.25
        checks = {x["check"] for x in health["diagnostics"] if x["severity"] == "warning"}
        assert {"High AI CPU", "High AI memory", "High AI writes"} <= checks, checks
        load["t"] -= 100
        snapshot.write_text(json.dumps(data), encoding="utf-8")
        call("disk", "--json", status=2)
    finally:
        snapshot.unlink()


def check_monitor(call, root):
    """Use the public commands both before and after a disposable snapshot."""
    short = call("help", "--compact", "--json")
    assert {"summary", "history", "agents", "tokens", "resets", "sources"} <= set(short["commands"])
    assert short["exit"]["3"] == "wait timeout" and "engine" not in short
    assert "agentmeter agents" in call("agents", "--help", raw=True)
    call("summary", "--json", status=2)
    call("agents", "--view", "waiting", "--scan", status=1)
    call("history", "1d", "1m", status=1)
    call("agents", "--json", "--limit", "0", status=1)
    call("agents", "--filter", "--json", status=1)
    sources = {r["key"]: r["state"] for r in call("sources", "--json")["sources"]}
    assert all(sources[k] == "detected" for k in ["CX", "CC", "P00", "LOCAL"]), sources
    full = call("summary", "--scan", "--json")
    assert full["schema"] == 1 and full["snapshotState"] == "fresh"
    assert full["source"] == "scan" and full["ageSeconds"] == 0
    assert sum(sum(c[k] for k in ("fresh", "cached", "output")) for c in full["week"]) == 160
    assert not (root / "data/snapshot.json").exists(), "an explicit scan replaced a live collector"
    snapshot = root / "data/snapshot.json"
    with snapshot.open("x", encoding="utf-8") as target:
        json.dump(full, target)
    try:
        concise = call("-q", "--json")
        assert concise["totalToday"] == full["totalToday"] and "models" not in concise
        assert "left%" in call("-q", raw=True)
        tokens = call("tokens", "--json")
        assert tokens["week"]["total"] == 160 and tokens["today"]["total"] == concise["totalToday"]
        assert sum(r["total"] for r in tokens["rows"]) == tokens["today"]["total"]
        assert "ALL" in call("tokens", raw=True)
        days = call("history", "1d", "--json")
        assert len(days["rows"]) == 7 and sum(r["total"] for r in days["rows"]) == 160
        assert all(sum(r["counts"]) == r["total"] for r in days["rows"])
        agents = call("agents", "--view", "recent", "--compact", "--limit", "1", "--json")
        assert agents["matches"] == agents["recentOnly"] and agents["busy"] == 0
        assert len(agents["sessions"]) <= 1
        assert all(r["key"] != "LOCAL" and "processID" not in r for r in agents["sessions"])
        assert call("agents", "--view", "running", "--json")["matches"] == 0
        assert call("brief", "--json")["impactFresh"] is False
        assert isinstance(call("alerts", "--json")["alerts"], list)
        assert call("claude", "--json")["primaryQuota"] == []
        assert {r["minutes"] for r in call("resets", "--json")["windows"]} == {300, 10080}
        full["updated"] -= 100
        snapshot.write_text(json.dumps(full), encoding="utf-8")
        call("agents", "--json", status=2)
        call("resets", "--json", status=2)
        stale = call("summary", "--compact", "--json", status=2, with_data=True)
        assert stale["stale"] and not stale["validLimits"] and stale["busy"] is None
    finally:
        snapshot.unlink()


def check_profile_dispatch(binary, root, env):
    """Host-only commands must not silently fall back to the user's profile."""
    with tempfile.TemporaryDirectory(prefix="agentmeter callback ") as tmp:
        profile = Path(tmp).resolve()
        # Keep the fallback login, configuration and override all disposable
        # and distinct. An inherited Claude folder must not select an account.
        isolated = dict(env, AGENTMETER_TEST_HOME=str(profile),
                        CLAUDE_CONFIG_DIR=str(root / "other-claude"))

        def run(*options, payload=b"", status=2):
            result = subprocess.run([binary, *options], env=isolated, input=payload,
                                    capture_output=True, timeout=30)
            assert result.returncode == status, (options, result.returncode, result.stderr[:200])
            if status:
                assert not result.stdout and b"isolated test profile" in result.stderr.lower(), options
            return result.stdout

        # Even host commands that need no history must validate the marker.
        run("--version", "--json")
        run("fleet", "list", "--json")
        assert not any(profile.iterdir())
        (profile / ".agentmeter-test").touch()
        assert json.loads(run("index", "status", "--json", status=0))["testProfile"]
        for args in (("fleet", "list", "--json"), ("phone", "--json"), ("machines", "--json"),
                     ("report", "--name", "synthetic"), ("accounts", "--json", "unlink", "CC"),
                     ("local", "--status"), ("manage", "--json", "sync", "synthetic"),
                     ("manage", "preview", "@local", "activate", "1.0.0")):
            run(*args)
        assert not (profile / "data/activity.sqlite").exists()
        assert not (profile / "data/qt/accounts.json").exists()
        payload = {"rate_limits": {"five_hour": {"used_percentage": 7.5, "resets_at": NOW + 3600}}}
        run("statusline", payload=json.dumps(payload).encode(), status=0)
        row = json.loads(run("quotas", "--account", "CC", "--latest", "--json", status=0))["windows"][0]
        assert row["account"] == "CC" and row["usedPct"] == 7.5, row
        assert not list(root.rglob("claude-*.json")), "receipt escaped the fixture"
        assert not list(root.rglob("activity.sqlite")), "report used the fallback home"


def check(binary, root):
    env = {**os.environ, "AGENTMETER_TEST_HOME": str(root),
           "HOME": str(root), "CFFIXED_USER_HOME": str(root),
           "XDG_CONFIG_HOME": str(root), "XDG_DATA_HOME": str(root), "TZ": "UTC"}
    for key in ("CODEX_HOME", "CLAUDE_CONFIG_DIR", "DISPLAY", "WAYLAND_DISPLAY"):
        env.pop(key, None)

    def call(*args, status=0, raw=False, with_data=False):
        completed = subprocess.run([binary, *args], env=env, capture_output=True, timeout=35)
        assert completed.returncode == status, (args, completed.returncode, completed.stderr[:500])
        assert CANARY.encode() not in completed.stdout + completed.stderr
        assert str(root).encode() not in completed.stdout
        if status and not with_data:
            assert not completed.stdout and completed.stderr, args
            return
        result = completed.stdout.decode("utf-8")
        return result if raw else json.loads(result)

    call("index", "status", "--json", status=2)
    (root / ".agentmeter-test").touch()
    info = call("index", "status", "--json")
    assert info["testProfile"] and not info["exists"], info
    check_profile_dispatch(binary, root, env)
    check_codex_rollout(binary, env)
    check_lab_runtime(binary, env)
    for topic in ("index", "query", "tree", "lab", "analytics", "incidents", "finance", "manage"):
        assert "agentmeter" in call(topic, "--help", raw=True)
    stopped = call("discover", "--json")
    assert stopped["backend"] == "isolated" and stopped["state"] == "unavailable"
    assert stopped["names"] == [] and not stopped["trusted"]
    call("discover","--seconds","0",status=1)
    partial = seed(root)
    write(partial, extra=json.dumps({"id": "p", "model": "one", "input": 0,
                                    "output": 5, "created": WHEN}).encode())
    first = call("index", "update", "--budget-ms", "30000", "--json")
    assert first["events"] == 5 and first["partial"] and first["unfinished"] >= 1, first
    write(partial, extra=b"\n")
    resumed = call("index", "update", "--json")
    assert resumed["events"] == 1 and not resumed["partial"], resumed
    replay = call("index", "update", "--json")
    assert replay["events"] == replay["bytes"] == 0, replay
    assert call("index", "verify", "--json")["integrity"] == "ok"
    check_monitor(call, root)

    def query(*flags):
        return call("query", "--since", "all", *flags, "--details", "--json")

    profile = query("--by", "model")
    rows = {row["key"]: row for row in profile["rows"]}
    assert profile["overall"]["records"] == 6 and profile["overall"]["total"] == 160, profile["overall"]
    check_resource_snapshot(call, root)
    assert rows["gpt-6.3-astra"]["turn-ms"] == 500 and rows["gpt-6.3-astra"]["ttft-ms"] == 0
    assert rows["gpt-6.3-astra"]["thinking"] == 4 and rows["gpt-6.3-astra"]["total"] == 70
    assert query("--by", "helper")["overall"]["total"] == 15
    assert query("--account", "P00")["overall"]["total"] == 35
    assert query("--account", "CX")["overall"]["total"] == 35
    assert query("--by", "account")["matches"] == 4
    example = rows["example"]
    for metric, expected in {"prefill-tps": 200, "decode-tps": 50, "reported-tps": 24,
                             "load-ms": 0, "eval-ms": 200, "prefill-ms": 100, "ttft-ms": 125}.items():
        assert example[metric] == expected and example[metric+"Known"] == 1, (metric, example)
        dist = example["distributions"][metric]
        assert dist["min"] == dist["max"] == expected and sum(dist["counts"]) == 1
        assert dist["p50Bin"] == dist["p99Bin"]
    assert rows["one"]["prefill-tps"] is None and "prefill-tps" not in rows["one"]["distributions"]
    for invalid in (["--by", "bad"], ["--limit", "0"], ["--since", "4d", "--since", "2d"]):
        call("query", *invalid, "--json", status=1)
    call("index", "retention", "--days", "-1", "--apply", status=1)
    financial = call("finance", "--json")
    # The seeded complete minute may fall in the preceding calendar month.
    if WHEN < financial["from"]:
        prior = dt.date.fromisoformat(financial["month"] + "-01") - dt.timedelta(days=1)
        financial = call("finance", "--month", prior.isoformat()[:7], "--json")
    overall = financial["overall"]
    assert overall["records"] == 6 and overall["localRecords"] == overall["pricedRecords"] == 3
    assert overall["estimatedUSD"] == profile["overall"]["estimatedUSD"]
    assert financial["observed"]["billedUSD"] is None and financial["local"]["operatingUSD"] is None
    savings = call("savings", "--cached", "--json")
    lifetime = savings["periods"][-1]
    assert (lifetime["input"], lifetime["cached"], lifetime["output"], lifetime["total"]) == (25, 30, 20, 75)
    for scenario in financial["local"]["alternatives"]:
        model = scenario["model"]
        assert abs(scenario["estimatedUSD"] - lifetime["cost"][model]) < 1e-9
        assert abs(sum(lifetime["components"][model].values()) - lifetime["cost"][model]) < 1e-9
        assert scenario["differenceUSD"] is None
    widget = call("savings", "--cached", "--calendar", "--json")
    assert [p["period"] for p in widget["periods"]] == ["Today", "Week", "Month", "All"]
    assert widget["periods"][-1]["cost"] == lifetime["cost"]
    call("savings", "--fleet", "--calendar", status=1)
    call("incidents", "--json")
    assert call("tree", "--since", "all", "--json")["rows"]
    assert call("lab", "--since", "all", "--json")["matches"] >= 1
    analytics = call("analytics", "--since", "all", "--by", "model", "--heatmap", "--json")
    assert analytics["overall"]["value"] == 160 and len(analytics["heatmap"]) == 1
    assert analytics["heatmap"][0]["total"] == 160
    csv_rows = list(csv.reader(io.StringIO(call("analytics", "--since", "all", "--by", "model", "--csv", raw=True))))
    assert len(csv_rows) == 5 and len({len(row) for row in csv_rows}) == 1
    # Old archives may have a prefill duration and cache reads but no eligible
    # token count. Such samples belong in latency only, including after restart.
    db = root / "data/activity.sqlite"
    with closing(sqlite3.connect(db)) as conn, conn:
        raw = conn.execute("SELECT data FROM telemetry WHERE eid='a'").fetchone()[0]
        fields = json.loads(raw)
        del fields["prefill-count"]
        conn.execute("UPDATE telemetry SET data=? WHERE eid='a'", (json.dumps(fields),))
        assert conn.execute("SELECT COUNT(*) FROM quota_samples").fetchone()[0] == 2
    legacy = query("--exact-model", "example")["overall"]
    assert legacy["prefill-tps"] is None and legacy["prefill-tpsKnown"] == 0 and legacy["prefill-ms"] == 100
    with closing(sqlite3.connect(db)) as conn, conn:
        conn.execute("UPDATE telemetry SET data=? WHERE eid='a'", (raw,))
    # Only the synthetic sources are removed. Each query is a new process.
    for path in root.rglob("*.jsonl"):
        path.unlink()
    assert call("index", "update", "--json")["bytes"] == 0
    after = query("--by", "model")
    # A complete clock minute might elapse while the two executables run.
    # Its wall-clock rate denominator legitimately changes, unlike archived rows.
    for comparison in (profile,after):
        for row in comparison["rows"]:
            row.pop("observedOutput",None)
    assert after["rows"] == profile["rows"] and after["overall"] == profile["overall"]
    assert CANARY.encode() not in db.read_bytes()
    print("PASS •", binary.name, "isolated replay, recovery, timing, account and export parity")
    return profile["rows"], profile["overall"]


def check_codex_rollout(binary, parent_env):
    """Exercise Windows-style CRLF logs across separate CLI invocations."""
    with tempfile.TemporaryDirectory(prefix="agentmeter rollout ") as folder:
        root = Path(folder).resolve()
        env = dict(parent_env, HOME=folder, CFFIXED_USER_HOME=folder, XDG_CONFIG_HOME=folder,
                   XDG_DATA_HOME=folder, AGENTMETER_TEST_HOME=folder)
        (root / ".agentmeter-test").touch()
        turn = "fixture-turn-identifier-not-for-export"

        def run(*args):
            p = subprocess.run([binary, *args, "--json"], env=env, stdin=subprocess.DEVNULL,
                               capture_output=True, timeout=35)
            assert p.returncode == 0, (args, p.returncode, p.stderr[:200])
            assert turn.encode() not in p.stdout and CANARY.encode() not in p.stdout
            return json.loads(p.stdout)

        assert run("index", "status").get("testProfile") is True
        log = root / ".codex/sessions/2026/12/24/rollout-fixture001.jsonl"
        log.parent.mkdir(parents=True)
        clock = int(time.time())

        def event(age, name, **fields):
            stamp = dt.datetime.fromtimestamp(clock-age+0.123, dt.timezone.utc).isoformat()
            kind = "token_usage_record" if name == "token_usage_record" else "event_msg"
            payload = fields if kind == name else dict(type=name, **fields)
            return json.dumps(dict(timestamp=stamp, type=kind, payload=payload)).encode() + b"\r\n"

        def append(*records):
            with log.open("ab") as stream:
                stream.writelines(records)

        usage = dict(input_tokens=30, cached_input_tokens=10, output_tokens=5)
        cumulative = event(80, "token_count", info=dict(last_token_usage=usage, total_token_usage=usage))
        append(event(90, "task_started"), cumulative, cumulative)
        assert run("agents", "--scan")["busy"] == 1
        assert run("query", "--since", "1h", "--details")["overall"]["records"] == 0
        append(event(70, "task_complete", last_agent_message=CANARY))
        assert run("agents", "--scan")["estimatedAgents"] == 0

        first = event(45, "token_usage_record", response_id="a", turn_id=turn, model="base", usage=usage)
        second = event(45, "token_usage_record", response_id="b", turn_id=turn, model="final", usage=usage)
        append(event(55, "turn_started", turn_id=turn), first, second)
        assert run("agents", "--scan")["busy"] == 1
        ended = event(20, "turn_complete", turn_id=turn, duration_ms=35000, time_to_first_token_ms=0,
                      turn_token_usage=usage, thread_token_usage=usage)
        append(first, cumulative, ended)
        current = run("agents", "--scan")
        assert current["busy"] == current["estimatedAgents"] == 0
        append(first, second, ended)
        assert run("index", "update", "--budget-ms", "10000")["events"] == 0
        details = run("query", "--since", "1h", "--by", "model", "--details")
        models = {r["key"]: r for r in details["rows"]}
        assert details["overall"]["total"] == 70 and details["overall"]["records"] == 2
        assert models["base"]["turn-ms"] is None and models["final"]["turn-ms"] == 35000
        result = run("tree", "--since", "1h", "--details")
        turns = [r for r in result["rows"] if r["kind"] == "turn"]
        assert len(turns) == 1 and turns[0]["state"] == "finished" and turns[0]["direct"]["total"] == 70


if __name__ == "__main__":
    if len(sys.argv) < 2:
        raise SystemExit("Supply one or more AgentMeter CLI executables.")
    previous = None
    for path in sys.argv[1:]:
        with tempfile.TemporaryDirectory(prefix="agentmeter-test ") as tmp:
            result = check(Path(path).resolve(), Path(tmp))
            assert previous is None or result == previous, "Client archives disagree"
            previous = result
