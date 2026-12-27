"""Replay chart selections through one or more installed CLI hosts on a disposable archive."""

import csv
import datetime as dt
import io
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile


START = 1_735_689_601
END = START + 203
CANARY = "private-transcript-canary"


def seed(root):
    def stamp(t):
        return dt.datetime.fromtimestamp(t, dt.timezone.utc).isoformat()

    def claude(key, t, fresh):
        return {"type": "assistant", "timestamp": stamp(t), "message": {
            "id": key, "model": "claude-opus-5-6", "stop_reason": "end_turn",
            "content": [{"type": "text", "text": CANARY}],
            "usage": {"input_tokens": fresh, "cache_read_input_tokens": 0, "output_tokens": 2}}}

    def write(path, *records):
        file = root / path
        file.parent.mkdir(parents=True, exist_ok=True)
        with file.open("x", encoding="utf-8") as stream:
            for record in records:
                stream.write(json.dumps(record) + "\n")

    earlier = claude("earlier", START - 1, 0)
    earlier["message"]["usage"]["cache_read_input_tokens"] = 9
    write(".claude/projects/task.jsonl", earlier, claude("direct", START, 20), claude("boundary", END, 100))
    child = claude("helper", END - 1, 31)
    del child["message"]["usage"]["cache_read_input_tokens"]
    write(".claude/projects/task/subagents/worker.jsonl", child, child)
    write(".codex/sessions/prior.jsonl", {"type": "token_usage_record", "timestamp": stamp(START - 14),
          "payload": {"model": "gpt-4.1", "response_id": "prior", "usage": {"input_tokens": 14, "output_tokens": 2}}})
    write(".agentmeter/finance.json", {"schema": 1, "allocations": {
        "CC-task": {"project": "Atlas", "task": "Build"}, "CC-task/worker": {"task": "Review"}}})


def verify(binary, root, initial):
    env = {**os.environ, "TZ": "UTC"}
    for name in ("AGENTMETER_TEST_HOME", "HOME", "CFFIXED_USER_HOME", "XDG_CONFIG_HOME", "XDG_DATA_HOME"):
        env[name] = str(root)
    for name in ("CODEX_HOME", "CLAUDE_CONFIG_DIR", "DISPLAY", "WAYLAND_DISPLAY"):
        env.pop(name, None)

    def call(*args):
        result = subprocess.run([binary, *args], env=env, capture_output=True, timeout=35)
        assert result.returncode == 0, (args, result.returncode, result.stderr[:300])
        assert CANARY.encode() not in result.stdout + result.stderr
        data = result.stdout.decode("utf-8")
        return data if "--csv" in args else json.loads(data)

    status = call("index", "status", "--json")
    assert status["testProfile"] and status["exists"] != initial
    if initial:
        seed(root)
        update = call("index", "update", "--budget-ms", "30000", "--json")
        assert update["events"] == 5 and not update["partial"]

    outputs = []

    def chart(options):
        flags = [word for key, value in options.items() for word in ([key, value] if value else [key])]
        screen = call("analytics", "workspace", "--labels", "--json", *flags)
        panel = screen["workspace"]
        args = panel["replay"]["arguments"]
        assert args[0] == "analytics" and args[-1] == "--json" and "--labels" not in args
        snapshot = json.loads(panel["json"])
        assert call(*args) == snapshot
        csv_text = call(*args[:-1], "--csv")
        table = list(csv.DictReader(io.StringIO(csv_text)))
        assert table == list(csv.DictReader(io.StringIO(panel["csv"])))
        assert len(table) == len(screen["rows"]) == len(snapshot["rows"])
        for row, exported in zip(screen["rows"], table):
            assert exported["total"] == ("" if row["total"] is None else str(row["total"]))
            assert int(exported["from"]) == START and int(exported["until"]) == END
        for secret in ("CC-task", "worker", "CX-prior", "Atlas", "Review", "claude-opus"):
            assert secret not in csv_text + panel["json"]
        outputs.append((snapshot, table))
        return screen

    period = {"--since": str(START), "--until": str(END), "--timezone": "UTC", "--compare": ""}
    for group, route in (("machine", ["This machine", "Claude Code", "Claude Code · CC",
                                      "claude-opus-5-6", "CC-task", "CC-task/worker"]),
                         ("project", ["Atlas", "Review", "CC-task", "CC-task/worker"])):
        screen = chart({**period, "--by": group})
        assert screen["overall"]["total"] == 55 and screen["overall"]["previous"]["total"] == 27
        for label in route:
            row = {x["key"]: x for x in screen["rows"]}[label]
            screen = chart(row["destination"])
            assert screen["overall"]["total"] == row["total"]
            assert screen["overall"]["previous"]["total"] == row["previous"]["total"]
        assert screen["overall"]["total"] == 33
    direct = chart({**period, "--by": "agent"})
    assert [(x["agentKind"], x["total"]) for x in direct["rows"]] == [("helper", 33), ("direct", 22), ("direct", None)]
    assert chart(direct["rows"][-1]["destination"])["overall"]["previous"]["total"] == 16
    assert chart(direct["heatmap"][0]["destination"])["overall"]["total"] == direct["heatmap"][0]["total"]
    for metric, prior in (("cached", 9), ("cache-reads", 1)):
        checked = chart({**period, "--by": "agent", "--metric": metric})
        total = checked["overall"]
        assert (total["state"], total["value"], total["known"], total["records"]) == ("partial", 0, 1, 2)
        assert total["previous"]["value"] == prior and total["delta"] is None
        agents = {x["key"]: x for x in checked["rows"]}
        assert agents["CC-task"]["value"] == 0 and agents["CC-task"]["delta"] == -prior
        assert agents["CC-task/worker"]["value"] is None and agents["CC-task/worker"]["known"] == 0
        flags = ["--since", "2025-01-01T00:00:01Z", "--until", "2025-01-01T00:03:24Z",
                 "--metric", metric, "--json"]
        query = call("query", *flags, "--compare")["rows"][0]
        assert (query["value"], query["known"], query["requests"]) == (0, 1, 2)
        assert (query["previous"], query["previousKnown"], query["previousRequests"]) == (prior, 1, 2)
        assert query.get("delta") is None
        grouped = call("query", *flags, "--by", "helper")["rows"]
        assert [(x["value"], x["known"], x["requests"]) for x in grouped] == [(0, 1, 1), (None, 0, 1)]
        details = call("query", *flags, "--details")["overall"]
        assert (details["cached"], details["cachedRecords"], details["cacheKnown"], details["records"]) == (0, 0, 1, 2)
    return outputs


if __name__ == "__main__":
    if len(sys.argv) < 2:
        raise SystemExit("Usage: python3 Tests/analytics_parity.py /path/to/agentmeter [second-host ...]")
    with tempfile.TemporaryDirectory(prefix="agentmeter-analytics-") as temp:
        home = Path(temp).resolve()
        (home / ".agentmeter-test").touch()
        reference = verify(Path(sys.argv[1]).resolve(), home, True)
        for executable in sys.argv[2:]:
            assert verify(Path(executable).resolve(), home, False) == reference
        print(f"PASS · {len(reference)} chart, CSV and JSON comparisons on {len(sys.argv) - 1} CLI host(s)")
