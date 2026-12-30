"""Exercise the Qt CLI against disposable logs. No real CLI login or model calls."""
from pathlib import Path
import json
import os
import sqlite3
import subprocess
import sys
import tempfile
import time
import datetime

if sys.platform not in ("darwin","linux"):
    raise SystemExit("This HOME isolation fixture is for macOS and Linux only")

binary = Path(sys.argv[1]).resolve()
now = int(time.time())
timestamp = datetime.datetime.fromtimestamp(now, datetime.timezone.utc).isoformat()


def varint(n):
    return bytes([n]) if n < 128 else bytes([(n & 127) | 128]) + varint(n >> 7)


def blob(key, payload):
    return varint(key * 8 + 2) + varint(len(payload)) + payload


with tempfile.TemporaryDirectory() as tmp:
    home = Path(tmp)
    env = {**os.environ, "HOME": tmp, "CFFIXED_USER_HOME": tmp, "XDG_DATA_HOME": tmp, "XDG_CONFIG_HOME": tmp}
    env["CLAUDE_CONFIG_DIR"] = str(home/"Claude test")
    def connection(action):
        return json.loads(subprocess.check_output([binary, "--claude-connection", action], env=env))
    assert connection("status")["configuration"]=="off"
    assert connection("connect")["configuration"]=="configured"
    assert connection("status")["configuration"]=="configured"
    assert connection("disconnect")["configuration"]=="off"
    # Synthetic Antigravity metadata. Both the source and steps databases stay read-only to the app.
    db = home / ".gemini/antigravity-cli/conversations/11111111-2222-3333-4444-555555555555.db"
    db.parent.mkdir(parents=True)
    with sqlite3.connect(db) as conn:
        conn.execute("create table gen_metadata(idx integer primary key,data blob)")
        conn.execute("create table steps(idx integer primary key,metadata blob)")
        conn.execute("insert into steps values(1,?)", (blob(1, b'\x08'+varint(now)),))
        for i, name in enumerate([b'gemini-test', b'claude-test']):
            msg = blob(1, blob(4, bytes([16, 5, 24, 3, 40, 10])) + blob(19, name)) + blob(2, b'\x01')
            conn.execute("insert into gen_metadata values(?,?)", (i, msg))
    feeds = home / ".agentmeter/feeds"
    examples = {
        "DeepSeek": {"usage": {"prompt_tokens": 50, "prompt_cache_hit_tokens": 30, "completion_tokens": 9}},
        "Qwen": {"usage": {"prompt_tokens": 50, "prompt_tokens_details": {"cached_tokens": 30}, "completion_tokens": 9}},
        "Gemini": {"usageMetadata": {"promptTokenCount": 50, "cachedContentTokenCount": 30,
                                    "candidatesTokenCount": 5, "thoughtsTokenCount": 4}}
    }
    for name, row in examples.items():
        folder = feeds / name
        folder.mkdir(parents=True)
        row.update(model=name, id="r", timestamp=timestamp)
        (folder / "data.jsonl").write_text((json.dumps(row)+"\n")*2)
    def query(*args):
        return json.loads(subprocess.check_output([binary, "--json", "--scan", *args], env=env))
    version=json.loads(subprocess.check_output([binary,"--version","--json"],env=env))
    assert version["client"]=="qt" and version["schema"]==1
    headless=json.loads(subprocess.check_output([binary,"report","--name","studio","--details"],env=env))
    assert headless["id"]=="studio" and headless["tools"] and "models" not in headless
    assert not set(headless).intersection({"sessions","quotas","paths","processes","agents"})
    print("PASS · Headless SSH report with aggregate counters only")
    direct=json.loads(subprocess.check_output([binary,"report","--name","studio","--details","--snapshot","--models"],env=env))
    assert direct["readings"]["usage"] and direct["readings"]["models"]
    assert sum(row["values"]["total"] for row in direct["readings"]["usage"]) == 213
    assert sum(row["values"]["total"] for row in direct["readings"]["models"]) == 213
    for group, rows in direct["readings"].items():
        assert len(rows)<=96
        for row in rows:
            fields = {"tool","model","values"}
            if group in {"usage","agents","models"}:
                fields.update({"cacheKnown","records"})
                assert all(type(row[k]) is int and row[k]>=0 for k in ("records","cacheKnown") if k in row)
                if "cacheKnown" in row:
                    assert row["cacheKnown"] <= row["records"]
            assert set(row) <= fields and all(type(n) in (int,float) for n in row["values"].values())
            assert "cacheKnown" not in row["values"]
    for name in examples:
        model = next(r for r in direct["readings"]["models"] if r["model"] == name)
        assert model["cacheKnown"] == model["records"] == 1 and model["values"]["cached"] == 30
    print("PASS · Detailed fleet counters, limited fields and no private session data")
    def fleet(*args):
        return json.loads(subprocess.check_output([binary,"fleet",*args,"--json"],env=env))
    assert fleet("add","studio")["registered"]=="studio"
    assert fleet()["missing"]==["studio"]
    storage=home/("Library/Application Support" if sys.platform=="darwin" else ".local/share")/"AgentMeter/DirectFleet"
    storage.mkdir(parents=True,exist_ok=True)
    sample=storage/"studio.agentmeter.json"
    sample.write_text(json.dumps(direct))
    # A standalone reporter has no running dashboard to fill in host metrics.
    # Follow the same observation through the machine picker and the power CLI.
    for record in (headless, direct):
        assert record["collectorState"] == "on-demand"
        assert 0 <= record["systemCPUPercent"] <= 100
        assert record["power"]["systemW"] > 0
    dashboard=json.loads(subprocess.check_output(
        [binary,"manage","list","--dashboard","--selected","studio","--json"],env=env))["dashboard"]
    selected, = [row["sharedReport"] for row in dashboard if row.get("sharedReport")]
    assert selected["timestamp"] == direct["timestamp"]
    assert selected["systemCPUPercent"] == direct["systemCPUPercent"]
    power=json.loads(subprocess.check_output([binary,"power","--machine","studio","--json"],env=env))
    assert power["host"] == "studio" and power["fresh"] and power["asOf"] == direct["timestamp"]
    assert power["systemW"] == selected["power"]["systemW"] == direct["power"]["systemW"]
    print("PASS · On-demand CPU and power agree across reporter, selected dashboard and CLI")
    cached=fleet("--by","models","--filter","Qwen","--details")
    assert cached["fresh"]==1 and len(cached["rows"])==1 and cached["rows"][0]["total"]==59,cached
    assert fleet("--by","providers","--limit","1")["matches"]>=2
    # Backdate the entire observation. An otherwise recent timer or wait
    # attached to an old report is invalid and would test rejection, not age.
    direct["timestamp"]-=200
    if "timers" in direct:
        direct["timers"]["asOf"]-=200
    if "waiting" in direct:
        direct["waiting"]["observed"]-=200
    if direct.get("usageDayStart",0)>direct["timestamp"]:
        direct.pop("usageDayStart")
    # A run just after midnight may predate the start of today's totals.
    if direct.get("tokensSince",0)>direct["timestamp"]:
        direct.pop("tokens",None)
        direct.pop("tokensSince")
    direct.pop("powerEnergy",None)
    sample.write_text(json.dumps(direct))
    assert fleet("--by","models")["rows"]==[] and fleet()["stale"]==1
    stale=json.loads(subprocess.check_output([binary,"power","--fleet","--json"],env=env))
    old, = [row for row in stale["hosts"] if row["host"]=="studio"]
    assert not old["fresh"] and old["asOf"]==direct["timestamp"]
    assert stale["reporting"] == sum(row["fresh"] for row in stale["hosts"] if row["host"]!="studio")
    assert stale.get("systemW",0) == sum(row["systemW"] for row in stale["hosts"] if row["fresh"])
    assert fleet("remove","studio")["removed"]=="studio" and not sample.exists()
    assert subprocess.run([binary,"fleet","add","-bad"],env=env,stdout=subprocess.DEVNULL).returncode
    print("PASS · Headless fleet registration, filtering, stale samples and removal")
    compact=query("--by","models","--compact","--filter","Qwen")
    assert len(compact["models"])==1 and "impact" not in compact and "today" not in compact and "quotas" not in compact
    tree=query("--tree")
    assert "tree" in tree and "impact" not in tree and all("depth" in p for p in tree["tree"])
    result = query()
    assert result["today"]["total"] == 213 and result["today"]["records"] == 5
    assert result["providers"]["AG Gemini"]["total"] == result["providers"]["AG Claude/GPT"]["total"] == 18
    assert all(result["providers"]["API / "+name]["cached"] == 30 for name in examples)
    assert len(query("--by", "models", "--filter", "Qwen")["models"]) == 1
    assert query("--from", datetime.date.today().isoformat())["period"]["total"] == 213
    for k, pct in [("five_hour", 40), ("seven_day", 0)]:
        payload = {"rate_limits": {k: {"used_percentage": pct, "resets_at": now+7200}}}
        subprocess.run([binary, "--statusline"], input=json.dumps(payload).encode(), env=env, check=True)
    assert connection("status")["seven_day"]["remainingPct"]==100
    windows = query()["quotas"]
    assert windows["1/300"]["remainingPct"] == 60 and windows["1/10080"]["remainingPct"] == 100
    print("PASS · Qt CLI, AG SQLite, DeepSeek, Qwen, Gemini, date filters, independent Claude windows")
    extra = feeds / "Mixed"
    extra.mkdir()
    rows = [
        {"id":"a", "usage":{"input_tokens":12,"cache_creation_input_tokens":3,
          "cache_read_input_tokens":5,"output_tokens":4}, "stop_reason":"max_tokens",
          "content":[{"type":"tool_use","input":"private"}],"time_to_first_token_ms":0},
        {"id":"b", "usage":{"prompt_tokens":100001,"completion_tokens":10,
          "completion_tokens_details":{"accepted_prediction_tokens":0,"audio_tokens":True}},
          "choices":[{"finish_reason":"stop"}], "time_to_first_token_ms":10001},
        {"id":"c","done":True,"prompt_eval_count":10,"eval_count":20,"eval_duration":1000000000},
        {"id":"d","done":True,"prompt_eval_count":0,"eval_count":80,"eval_duration":3000000000}
    ]
    (extra / "test.jsonl").write_text("".join(json.dumps(dict(row, timestamp=timestamp, model="demo",session="private-session-"+str(i%2)))+"\n" for i,row in enumerate(rows)))
    flagged=query("--by","agents","--view","attention","--filter","demo","--compact")
    assert flagged["matches"]==1 and next(iter(flagged["agents"].values()))["review"]["limited"]==1
    assert not query("--by","agents","--view","running","--filter","demo")["agents"]
    assert "private" not in json.dumps(flagged)
    print("PASS · Qt attention, running, model search and private session IDs")
    profile=query("--by","models","--filter","Mixed")["models"]["API / Mixed · demo"]
    assert profile["total"]==100145 and profile["records"]==4
    assert profile["limited"]==profile["completed"]==profile["tool-calls"]==1
    assert profile["blocked"]==0 and profile["blockedKnown"]==2 and "audio-output" not in profile
    assert profile["decode-tps"]==25 and profile["accepted-prediction"]==0
    timing=profile["distributions"]["ttft-ms"]
    assert timing["counts"]==[1,0,0,0,0,1] and timing["p50Bin"]==0 and timing["p95Bin"]==5
    assert profile["distributions"]["inputWithReads"]["tokensByBin"]==[30,0,0,0,0,100001,0,0,0,0,0]
    assert "private" not in json.dumps(profile)
    sessions=query("--by","sessions","--filter","Mixed")["sessions"]
    assert len(sessions)==2 and "private-session" not in json.dumps(sessions)
    samples=[
        {"id":"lm","model_instance_id":"studio","stats":{"input_tokens":50,"total_output_tokens":20,
            "reasoning_output_tokens":7,"tokens_per_second":23.75,"time_to_first_token_seconds":0.125,
            "model_load_time_seconds":1.5}},
        {"id":"lmBad","model_instance_id":"studio","stats":{"input_tokens":1,"total_output_tokens":1,
            "reasoning_output_tokens":2}},
        {"id":"ollama","model":"cached","done":True,"prompt_eval_count":50,"prompt_eval_cached_count":30,
            "eval_count":9,"prompt_eval_duration":100000000,"eval_duration":300000000},
        {"id":"c","model":"command","usage":{"tokens":{"input_tokens":31,"output_tokens":3},"billed_units":{"input_tokens":1}}},
        {"id":"b","model":"nova","usage":{"inputTokens":30,"outputTokens":5,"cacheReadInputTokens":20,"cacheWriteInputTokens":10,"totalTokens":65}},
        {"id":"bad","model":"nova","usage":{"inputTokens":10,"outputTokens":8,"totalTokens":2}},
        {"id":"t","model":"local","usage":{"prompt_tokens":50,"completion_tokens":10},
         "timings":{"prompt_n":20,"cache_n":30,"prompt_ms":100.2,"predicted_n":10,"predicted_ms":200.4}}
    ]
    (extra/"more.jsonl").write_text("".join(json.dumps(dict(row,timestamp=timestamp,id="extra-"+row["id"]))+"\n" for row in samples))
    models=query("--by","models","--filter","Mixed")["models"]
    assert models["API / Mixed · command"]["total"]==34 and models["API / Mixed · nova"]["total"]==65
    lm=models["API / Mixed · studio"]
    assert lm["total"]==70 and lm["thinking"]==7 and lm["reported-tps"]==24 and "decode-tps" not in lm
    assert lm["ttft-ms"]==125 and lm["load-ms"]==1500
    assert models["API / Mixed · cached"]["prefill-tps"]==200
    print("PASS · LM Studio v1 reported speed and Ollama uncached prefill")
    local=models["API / Mixed · local"]
    assert local["total"]==60 and local["cached"]==30 and local["prefill-tps"]==200 and local["decode-tps"]==50
    print("PASS · Cohere, Bedrock, llama.cpp timed prefill and decode")
    print("PASS · Qt per-model input volume, timing ranges, outcomes and rate coverage")
    # Use an isolated XDG settings directory on Linux. Native macOS preferences
    # can outlive a temporary HOME and must never be modified by this fixture.
    if sys.platform == "linux":
        def run(*args):
            return json.loads(subprocess.check_output([binary,*args],env=env))
        folder=home/"local test"
        folder.mkdir()
        assert run("local","--folder",str(folder))=={"configured":True,"readable":True}
        usage={"id":"local-1","created":now,"input":90000,"cached":10001,"output":1000,"model":"demo"}
        (folder/"data.jsonl").write_text((json.dumps(usage)+"\n")*2)
        result=run("savings","--json")
        p=result["periods"][0]
        assert p["total"]==101001 and p["records"]==p["longPrompts"]==1
        for name,parts in p["components"].items():
            assert abs(sum(parts.values())-p["cost"][name])<1e-10
        remote=run("report","--name","lab","--details")
        assert remote["localUsage"][0]["records"]==1 and "local-1" not in json.dumps(remote)
        assert not run("local","--disconnect")["configured"] and (folder/"data.jsonl").is_file()
        print("PASS · headless local setup, savings, reporting and disconnect")
