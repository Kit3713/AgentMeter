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


def check(binary, root):
    env = {**os.environ, "AGENTMETER_TEST_HOME": str(root),
           "HOME": str(root), "CFFIXED_USER_HOME": str(root),
           "XDG_CONFIG_HOME": str(root), "XDG_DATA_HOME": str(root), "TZ": "UTC"}
    for key in ("CODEX_HOME", "CLAUDE_CONFIG_DIR", "DISPLAY", "WAYLAND_DISPLAY"):
        env.pop(key, None)

    def call(*args, status=0, raw=False):
        completed = subprocess.run([binary, *args], env=env, capture_output=True, timeout=35)
        assert completed.returncode == status, (args, completed.returncode, completed.stderr[:500])
        assert CANARY.encode() not in completed.stdout + completed.stderr
        assert str(root).encode() not in completed.stdout
        if status:
            assert not completed.stdout and completed.stderr, args
            return
        result = completed.stdout.decode("utf-8")
        return result if raw else json.loads(result)

    call("index", "status", "--json", status=2)
    (root / ".agentmeter-test").touch()
    info = call("index", "status", "--json")
    assert info["testProfile"] and not info["exists"], info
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

    def query(*flags):
        return call("query", "--since", "all", *flags, "--details", "--json")

    profile = query("--by", "model")
    rows = {row["key"]: row for row in profile["rows"]}
    assert profile["overall"]["records"] == 6 and profile["overall"]["total"] == 160, profile["overall"]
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
    call("finance", "--json")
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


if __name__ == "__main__":
    if len(sys.argv) < 2:
        raise SystemExit("Supply one or more AgentMeter CLI executables.")
    previous = None
    for path in sys.argv[1:]:
        with tempfile.TemporaryDirectory(prefix="agentmeter-test ") as tmp:
            result = check(Path(path).resolve(), Path(tmp))
            assert previous is None or result == previous, "Client archives disagree"
            previous = result
