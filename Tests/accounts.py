"""Per-profile fixtures. All configuration, transcripts, and reports are disposable."""
import copy
import datetime
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import time


def check(binary, home):
    tmp = str(home)
    env = dict(os.environ, HOME=tmp, CFFIXED_USER_HOME=tmp, XDG_CONFIG_HOME=tmp, XDG_DATA_HOME=tmp)
    for key in ("CLAUDE_CONFIG_DIR", "CODEX_HOME"):
        env.pop(key, None)

    def run(*args, payload=None, extra=None, status=0):
        proc = subprocess.run([binary, *args], env={**env, **(extra or {})}, text=True,
                              input=json.dumps(payload) if payload else "", capture_output=True, timeout=30)
        assert proc.returncode == status, (args, proc.returncode, proc.stdout, proc.stderr)
        if not status and payload is None:
            return json.loads(proc.stdout)

    if sys.platform=="win32":
        # Windows Qt reads LocalAppData. Only use a disposable hosted runner.
        assert os.getenv("RUNNER_ENVIRONMENT")=="github-hosted"
        windows_data=Path(os.environ["LOCALAPPDATA"])/"AgentMeter/AgentMeterDesktop"
        assert not (windows_data/"accounts.json").exists() and not (windows_data/"claude-windows.json").exists()
        # The aggregation check runs in the same Known Folder. Require the
        # three reports below to be the only inputs to the account totals.
        assert not any((windows_data/"DirectFleet").glob("*.agentmeter.json")), "Unexpected prior direct reports"
        assert not any((windows_data/"DirectFleet").glob("*.linked")), "Unexpected prior hub reports"
        env.update(CLAUDE_CONFIG_DIR=str(home/".claude"),CODEX_HOME=str(home/".codex"))
    accounts = lambda *args: run("accounts", *args)
    version = run("--version", "--json")["client"]
    now = int(time.time())
    at = datetime.datetime.fromtimestamp(now, datetime.timezone.utc).isoformat()
    for i in range(2):
        root = home if not i else home / "secondary"
        claude = root / ".claude/projects"
        codex = root / ".codex/sessions"
        claude.mkdir(parents=True)
        codex.mkdir(parents=True)
        event = {"timestamp":at, "type":"assistant", "message":{"id":"same", "model":"claude-opus-5-6",
                 "usage":{"input_tokens":10+i, "cache_read_input_tokens":30, "output_tokens":2}}}
        helper = claude / "example/subagents/agent-1234567890.jsonl"
        helper.parent.mkdir(parents=True)
        helper.write_text((json.dumps(event)+"\n")*2)
        events = [
            {"timestamp":at, "type":"token_usage_record", "payload":{"model":"gpt-6.3-astra",
             "response_id":"same", "usage":{"input_tokens":20+i, "cached_input_tokens":5, "output_tokens":4}}},
            {"timestamp":at, "type":"event_msg", "payload":{"type":"token_count", "rate_limits":{
             "primary":{"window_minutes":300,"used_percent":25+i,"resets_at":now+3600}}}}
        ]
        (codex/"test.jsonl").write_text("".join(json.dumps(x)+"\n" for x in events)*2)

    cc = accounts("add", "claude", "PrivateOne", claude)["account"]
    cx = accounts("add", "codex", "PrivateTwo", codex)["account"]
    run("accounts", "add", "claude", "Overlap", claude, status=1)
    run("accounts", "add", "codex", "Overlap", home/".codex/sessions", status=1)
    for i, key in enumerate(["CC", cc]):
        run("statusline", "--account", key, payload={"rate_limits":{
            "five_hour":{"used_percentage":74-70*i,"resets_at":now+3600}}})
    run("statusline", payload={"rate_limits":{"seven_day":{"used_percentage":0,"resets_at":now+7000}}},
        extra={"CLAUDE_CONFIG_DIR": str(claude.parent)})
    run("statusline", payload={"rate_limits":{"five_hour":{"used_percentage":1,"resets_at":now+8000}}},
        extra={"CLAUDE_CONFIG_DIR": str(home/"unknown")}, status=1)
    rows = {a["account"]:a for a in accounts("--scan","--models","--json")["accounts"]}
    assert {k:v.get("total") for k,v in rows.items()} == {"CC":42,cc:43,"CX":24,cx:25}, rows
    assert rows[cc]["models"]["claude-opus-5-6"]["total"]==43
    assert rows[cx]["models"]["gpt-6.3-astra"]["total"]==25
    for key, used in [("CC",74),(cc,4),("CX",25),(cx,26)]:
        assert rows[key]["windows"][0].get("usedPct")==used, (key,rows[key])
    assert rows[cc]["windows"][1]["usedPct"]==0 and rows["CC"]["windows"][1]["state"]=="unknown"
    assert len(accounts("--provider","claude")["accounts"])==2
    assert [r["account"] for r in accounts("--account","PrivateOne")["accounts"]]==[cc]
    run("accounts","--account","unknown",status=1)
    wait = ["--window","5h","--below","10","--timeout","0","--json"]
    assert run("wait","--account",cc,*wait)["usedPct"]==4
    run("wait","--account","CC",*wait,status=3)
    if version=="qt":
        assert run("helpers","--account",cc,"--scan","--json")["rows"][0]["total"]==43
    link = accounts("link",cc)["link"]
    run("accounts","link","CC",link,status=1)
    report = run("report","--name","first","--details","--snapshot","--models")
    raw = json.dumps(report)
    assert "PrivateOne" not in raw and "PrivateTwo" not in raw and tmp not in raw
    assert {r["account"]:r["values"]["total"] for r in report["readings"]["usage"]}=={"CC":42,link:43,"CX":24,cx:25},report
    storage = home/("Library/Application Support" if sys.platform=="darwin" else ".local/share")/"AgentMeter/DirectFleet"
    if sys.platform=="win32":
        storage = Path(os.environ["LOCALAPPDATA"])/"AgentMeter/AgentMeterDesktop/DirectFleet"
    storage.mkdir(parents=True, exist_ok=True)
    template = report
    for name in ("first","second","expired"):
        # Each host owns its original time-bound receipts. A different
        # balance cannot carry over the previous machine's calculated pace.
        report=copy.deepcopy(template)
        run("fleet","add",name,"--json")
        report["id"]=name
        if name=="expired":
            report["timestamp"]-=300
            for key in ("readings","waiting","timers","powerEnergy","powerHistory","systemHistory",
                        "history","lastHistoryAt","usageDayStart","tokens","tokensSince"):
                report.pop(key,None)
        if name=="first":
            for q in report["readings"]["quotas"]:
                if q["account"]==link and q["values"]["minutes"]==300:
                    q.pop("pace",None)
                    q["values"].update(usedPct=81,remainingPct=19,observed=now-20)
        elif name=="second":
            for q in report["readings"]["quotas"]:
                if q["account"]==link and q["values"]["minutes"]==300:
                    assert q["values"]["usedPct"]==4 and q["values"]["observed"]>=now
                    if "pace" in q:
                        assert q["pace"]["asOf"]==q["values"]["observed"]
        (storage/(name+".agentmeter.json")).write_text(json.dumps(report))
    hosts=run("fleet","--by","hosts","--json")
    assert {r["host"]:r["fresh"] for r in hosts["rows"]}=={"first":True,"second":True,"expired":False},hosts
    result=run("fleet","--by","accounts","--json")
    assert result["fresh"]==2 and result["stale"]==1 and not result["missing"],result
    shared=[r for r in result["rows"] if r["linked"]]
    assert len(result["rows"])==7 and len(shared)==1 and shared[0]["total"]==86,result
    assert shared[0]["windows"][0]["usedPct"]==4,shared
    assert run("fleet","--by","accounts","--filter",link,"--json")["matches"]==1
    accounts("unlink",cc)
    accounts("remove",cc)
    new = accounts("add","claude","PrivateOne",claude)["account"]
    assert new!=cc
    rows = {a["account"]:a for a in accounts("--scan")["accounts"]}
    assert rows[new]["windows"][0]["state"]=="unknown" and rows[cx]["windows"][0]["usedPct"]==26
    if sys.platform=="win32":
        # Unlike Unix, Qt uses per-user LocalAppData regardless of HOME. Leave
        # the subsequent installer smoke test its original, unconfigured state.
        for name in ("first","second","expired"):
            run("fleet","remove",name,"--json")
        for filename in ("accounts.json","claude-windows.json",f"claude-windows-{cc}.json"):
            (windows_data/filename).unlink()
    if version=="qt":
        # Both the configured and unrelated profile directories may be missing.
        # Two empty canonical paths must never count as an identity match.
        unknown=home/"unregistered"
        if sys.platform!="win32":
            claude.rename(claude.with_name("offline"))
            run("--claude-connection","connect",extra={"CLAUDE_CONFIG_DIR":str(unknown)},status=1)
            assert not (unknown/"settings.json").exists()
        else:
            # The installer should now be free to select a fresh default home.
            assert not accounts("--provider","claude")["accounts"][0]["linked"]
    print("PASS",version,"· isolated profiles, quotas, waits, identity reuse, private fleet links and stale hosts")


if sys.platform not in ("darwin","linux") and not (sys.platform=="win32" and os.getenv("RUNNER_ENVIRONMENT")=="github-hosted"):
    raise SystemExit("Requires isolated home directories")
for arg in sys.argv[1:]:
    with tempfile.TemporaryDirectory() as tmp:
        check(Path(arg).resolve(), Path(tmp))
