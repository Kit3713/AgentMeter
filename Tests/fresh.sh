#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
cli=${1:-AgentMeter.app/Contents/Helpers/agentmeter}
area=$(mktemp -d)
trap 'rm -rf "$area"' EXIT
export MACOSX_DEPLOYMENT_TARGET=14.0
source Packaging/engine.sh
compile_engine_support "$area"
swiftc -I SharedCore/include "${engine_objects[@]}" -framework IOKit -framework Security  -swift-version 5 \
  "${engine_sources[@]}" Tests/Fresh.swift -o "$area/check"
export HOME="$area/empty"
export CFFIXED_USER_HOME="$HOME"
unset CLAUDE_CONFIG_DIR CODEX_HOME AGENTMETER_TEST_HOME
mkdir "$HOME"
[[ "$("$cli" sources | grep -c ' missing$')" == 5 ]]
mkdir -p "$HOME"/{.codex/sessions,.claude/projects,.gemini/antigravity-cli/conversations,.grok/sessions}
"$area/check" "$HOME"
"$cli" query --since all --by provider --details --json | python3 -c '
import json,sys
d=json.load(sys.stdin)
assert d["overall"]["total"]==60
assert d["overall"]["pricedRecords"]==2 and abs(d["overall"]["estimatedUSD"]-.0004596)<1e-10
assert {x["key"]:x["total"] for x in d["rows"]}=={"Codex":30,"Claude Code":20,"Grok":10}'
"$cli" --version --json | python3 -c 'import sys,json; assert json.load(sys.stdin)["client"]=="native"'
"$cli" impact --tree --pid 11 --json | python3 -c '
import json,sys
d=json.load(sys.stdin)
assert [(r["id"],r["depth"]) for r in d["rows"]]==[(11,0),(12,1)] and d["matched"]["count"]==2'
"$cli" impact --at "$(cat "$HOME/when")" --json | python3 -c '
import json,sys
d=json.load(sys.stdin)
assert d["cpuPercent"]==10 and d["tokens"]==sum(d["tokensByModel"].values())==60 and d["records"]==3'
echo "PASS • live subtree and archived sample with model activity"
# No real provider login, network requests, or model calls.
reset=$(($(date +%s)+3600))
printf '{"rate_limits":{"five_hour":{"used_percentage":36,"resets_at":%s}}}' "$reset" | "$cli" statusline | grep -q 'CC 5h 64% left'
test -s "$HOME/Library/Application Support/AgentMeter/claude-limits.json"
printf '{"rate_limits":{"seven_day":{"used_percentage":0,"resets_at":%s}}}' "$reset" | "$cli" statusline | grep -q 'CC 7d 100% left'
python3 - "$HOME/Library/Application Support/AgentMeter/claude-limits.json" <<'CHECK'
import json,sys
assert [(r['minutes'],r['used']) for r in json.load(open(sys.argv[1]))]==[(300,36),(10080,0)]
CHECK
"$cli" tps --json | python3 -c '
import json,sys
d=json.load(sys.stdin)
assert d["until"]%60==0 and d["until"]-d["from"]==60
assert sum(row["output"] for row in d["rows"])/60==d["observedTPS"]'
echo "PASS • fresh CLI totals, complete-minute TPS and independent Claude quota receipt"

"$cli" report --name fresh-test --tokens | python3 -c '
import json,sys
d=json.load(sys.stdin)
assert not d["tokensPartial"]
assert sum(r["input"] + r["cached"] + r["output"] for r in d["tokens"]) == 60
assert all(set(row)=={"provider","input","cached","output"} for row in d["tokens"])'
echo "PASS • shared reports contain only provider aggregates"
mkdir "$area/fleet"
"$cli" report --name one --details --history --models --folder "$area/fleet"
"$cli" machines --folder "$area/fleet" --json | python3 -c '
import json,sys
x=json.load(sys.stdin)
assert x["fleet"]["hosts"]==1 and x["fleet"]["tokens"]==60 and x["fleet"]["priced"]==2
assert len(x["machines"][0]["models"])>=2 and x["machines"][0]["tools"] and "sessions" not in x["machines"][0]'
echo "PASS • opt-in fleet rollup, token pricing and tool details"

"$cli" query --since all --by provider-model --details --json | python3 -c '
import json,sys
x=json.load(sys.stdin)
assert len(x["rows"]) == 3 and x["overall"]["total"] == 60
assert x["overall"]["activeMinutes"] == 1 and x["overall"]["peakMinute"] == 60
assert x["overall"]["turn-ms"] is None and x["overall"]["turn-msKnown"] == 0'
echo "PASS • provider/model details group counts once and preserve missing timing fields"

# Optional second executable consumes the very same synthetic files in this isolated home.
if [[ -n "${2:-}" ]]; then
  "$2" --json --scan --by providers | python3 -c '
import sys,json
x=json.load(sys.stdin)
assert not x["partial"] and x["today"]["total"]==60
assert x["today"]["pricedRecords"]==2 and abs(x["today"]["estimatedUSD"]-.0004596)<1e-10
assert {k:v["total"] for k,v in x["providers"].items()} == {"Codex":30,"Claude Code":20,"Grok":10}'
  "$cli" models --json > "$area/models-swift"
  "$2" --json --scan --by models > "$area/models-qt"
  python3 - "$area/models-swift" "$area/models-qt" "$cli" "$2" <<'MODELS'
import sys,json
swift={r["key"].split(" · ",1)[1]:r for r in json.load(open(sys.argv[1]))["rows"]}
qt={k.split(" · ",1)[1]:v for k,v in json.load(open(sys.argv[2]))["models"].items()}
assert len(swift)==3 and swift.keys()==qt.keys()
for name, row in swift.items():
    assert row["distributions"]==qt[name]["distributions"]
    assert sum(row["distributions"]["inputWithReads"]["counts"])==row["records"]==1
for row in (swift["claude-opus-5-6"], qt["claude-opus-5-6"]):
    assert row["tool-calls"]==2 and row["tool-stop"]==row["limitedKnown"]==1
    assert row["limited"]==0 and "omitted" not in json.dumps(row)
import subprocess
keys={k.split(" · ",1)[1]:k for k in json.load(open(sys.argv[2]))["models"]}
a,b="claude-opus-5-6","gpt-6.3-astra"
def compare(cmd,left,right):
    result=json.loads(subprocess.check_output(cmd+["--left",left,"--right",right,"--json"]))
    assert result["left"]==left and result["right"]==right
    for bad in (left,"absent"):
        assert subprocess.run(cmd+["--left",left,"--right",bad,"--json"],capture_output=True).returncode!=0
    return result["metrics"]
native=compare([sys.argv[3],"query","--by","model"],a,b)
desktop=compare([sys.argv[4],"--scan","--by","models"],keys[a],keys[b])
assert native==desktop, (native,desktop)
assert native["outputPerRecord"]["delta"]==-1 and native["freshPerRecord"]["delta"]==3
assert native["limitStopPct"]["left"]==0 and native["limitStopPct"]["right"] is None
assert native["limitStopPct"]["delta"] is None and native["usdPerPricedRecord"]["leftSamples"]==1
print("PASS • Swift and Qt model comparisons, unavailable metrics and invalid pairs")
print("PASS • Swift and Qt model distributions, tool counts, coverage and privacy")
MODELS
  "$2" --report qt-node --history --models --folder "$area/fleet"
  "$cli" machines --folder "$area/fleet" --json | python3 -c '
import json,sys
x=json.load(sys.stdin)
assert all(len(r["models"])>=2 and len(r["history"][0])==5 for r in x["machines"])
assert x["fleet"]["hosts"]==2 and x["fleet"]["tokens"]==120 and x["fleet"]["priced"]==4, x["fleet"]'
  "$2" --machines --folder "$area/fleet" | python3 -c 'import json,sys; assert json.load(sys.stdin)["hosts"]==2'
  "$cli" report --name tokens-only --tokens --folder "$area/fleet"
  python3 - "$area/fleet" <<'CHECK'
import json,sys,pathlib
root=pathlib.Path(sys.argv[1])
d=json.loads((root/"one.agentmeter.json").read_text())
d["ignored"]="private-field"
d["tools"][0]["extra"]="private-field"
(root/"one.agentmeter.json").write_text(json.dumps(d))
bad=dict(d,id="invalidhistory",history=[[d["timestamp"],1011,0,0,0]])
(root/"invalidhistory.agentmeter.json").write_text(json.dumps(bad))
d["id"]="duplicate"
d["tools"].append(d["tools"][0])
(root/"duplicate.agentmeter.json").write_text(json.dumps(d))
CHECK
  "$cli" machines --folder "$area/fleet" --json > "$area/swift-fleet"
  "$2" --machines --folder "$area/fleet" > "$area/qt-fleet"
  python3 - "$area/swift-fleet" "$area/qt-fleet" <<'CHECK'
import json,sys
for path in sys.argv[1:]:
    raw=open(path).read()
    assert "private-field" not in raw and "duplicate" not in raw
    data=json.loads(raw)
    assert "invalidhistory" not in raw
    assert sum("history" in r for r in data["machines"])==2
    totals=data.get("fleet",data)
    assert totals["hosts"]==3 and totals["tokens"]==180,(totals["hosts"],totals["tokens"])
CHECK
  "$cli" machines --compact --folder "$area/fleet" > "$area/compact-swift"
  "$2" --machines --compact --folder "$area/fleet" > "$area/compact-qt"
  python3 - "$area/compact-swift" "$area/compact-qt" <<'CHECK'
import sys,json
a,b=[json.load(open(p)) for p in sys.argv[1:]]
assert "machines" not in a and "machines" not in b
for key in ["hosts","tokens","reporting","leaders","partialHosts"]:
    assert a["fleet"][key]==b[key], key
CHECK
  echo "PASS • Swift and Qt agree on detailed, token-only and duplicate Fleet reports"
fi

"$cli" agents --json | python3 -c '
import json,sys
x=json.load(sys.stdin)
assert x["busy"]==0 and x["recentOnly"]==3 and x["recentSubagents"]==0'
"$cli" agents --view running --json | python3 -c 'import sys,json; assert json.load(sys.stdin)["matches"]==0'
"$cli" agents --filter claude --json | python3 -c 'import sys,json; assert json.load(sys.stdin)["matches"]==1'
if "$cli" agents --view invalid --json >/dev/null 2>&1; then exit 1; fi
"$cli" quotas --json | python3 -c '
import json,sys
x=json.load(sys.stdin)
assert len(x["windows"])==8 and all("remainingPct" not in w for w in x["windows"])'
echo "PASS • recent sessions stay separate from busy turns and absent quotas have no percentage"

mkdir -p "$HOME/.agentmeter"
"$cli" prices --json > "$area/catalog"
printf '%s' '{"claude-opus-5-6":[10,1,40,12.5,20,0,1,1]}' > "$HOME/.agentmeter/prices.json"
"$cli" query --since all --by provider --details --json | python3 -c '
import sys,json
x=json.load(sys.stdin)
assert abs(x["overall"]["estimatedUSD"]-.000625)<1e-10'
if [[ -n "${2:-}" ]]; then
  "$2" --prices | python3 -c '
import json,sys
d=json.load(sys.stdin)
original=json.load(open(sys.argv[1]))
assert d["rates"].pop("claude-opus-5-6")[0]==10
original["rates"].pop("claude-opus-5-6")
assert d["rates"]==original["rates"]' "$area/catalog"
  "$2" --json --scan --by providers | python3 -c '
import sys,json
assert abs(json.load(sys.stdin)["today"]["estimatedUSD"]-.000625)<1e-10'
fi
echo "PASS • rate catalog and custom API prices"

# The hub and all queries below deliberately run without a network connection.
"$cli" fleet add studio --windows --json | python3 -c 'import json,sys; assert json.load(sys.stdin)["models"]'
"$cli" fleet list --json | python3 -c 'import json,sys; assert json.load(sys.stdin)["connections"][0]["windows"]'
"$cli" fleet --json | python3 -c 'import json,sys; assert json.load(sys.stdin)["missing"]==["studio"]'
if "$cli" fleet add '-V' >/dev/null 2>&1; then exit 1; fi
if "$cli" fleet --limit 0 >/dev/null 2>&1; then exit 1; fi
dir="$HOME/Library/Application Support/AgentMeter/DirectFleet"
mkdir -p "$dir"
"$cli" report --name studio --details --models --snapshot >"$dir/studio.agentmeter.json"
"$cli" fleet --by models --host studio --limit 1 --json | python3 -c '
import json,sys
x=json.load(sys.stdin)
assert x["fresh"]==1 and x["matches"]>=2 and len(x["rows"])==1 and x["rows"][0]["total"]==30,x'
if [[ -n "${2:-}" ]]; then
  "$2" report --name studio --details --models --snapshot >"$dir/studio.agentmeter.json"
  "$cli" fleet --by usage --host studio --filter Claude --details --json | python3 -c '
import json,sys
x=json.load(sys.stdin)
assert x["fresh"]==1 and x["rows"][0]["total"]==20,x'
fi
python3 - "$dir/studio.agentmeter.json" "$cli" "${2:-}" <<'SAVINGS'
import json,sys,subprocess,math
path=sys.argv[1]
report=json.load(open(path))
bucket=dict(input=180000,cached=20001,output=2000,records=2,
            longInput=90000,longCached=10001,longOutput=1000,longPrompts=1)
report["localUsage"]=[bucket]*3
report["tokensPartial"]=False
json.dump(report,open(path,"w"))
reports=[json.loads(subprocess.check_output([exe,"savings","--fleet","--json"])) for exe in sys.argv[2:] if exe]
for x in reports:
    assert x["reporting"]==x["hosts"]==1
    assert x["ratesPerMillion"]==reports[0]["ratesPerMillion"]
    assert [p["period"] for p in x["periods"]]==["Today","7 days","All recorded"]
    for p in x["periods"]:
        assert p["total"]==202001 and p["longPrompts"]==1
        assert math.isclose(p["cost"]["Claude Haiku 5.5"],.05760005)
        for model,parts in p["components"].items():
            assert math.isclose(sum(parts.values()),p["cost"][model])
            assert math.isclose(p["cost"][model],reports[0]["periods"][0]["cost"][model])
print("PASS • Fleet savings, list rates, cached inputs and per-request long pricing")
SAVINGS
python3 - "$dir/studio.agentmeter.json" <<'PY'
import json,sys
p=sys.argv[1]
r=json.load(open(p))
# Age the snapshot and its related observations together. A new timer
# count on an older snapshot is an invalid report, not a stale one.
r['timestamp']-=200
if 'timers' in r:
    r['timers']['asOf']-=200
if 'waiting' in r:
    r['waiting']['observed']-=200
if r.get('usageDayStart',0)>r['timestamp']:
    r.pop('usageDayStart')
r.pop('powerEnergy',None)
r.pop('tokens',None)
json.dump(r,open(p,'w'))
PY
"$cli" fleet --by models --json | python3 -c 'import json,sys; x=json.load(sys.stdin); assert x["stale"]==1 and not x["rows"],x'
"$cli" fleet remove studio --json >/dev/null
test ! -e "$dir/studio.agentmeter.json"
echo "PASS • CLI setup, cache-only queries, rank, filter, stale exclusion and disconnect"

export HOME="$area/helpers"
export CFFIXED_USER_HOME="$HOME"
mkdir -p "$HOME"/{.codex/sessions,.claude/projects,.gemini/antigravity-cli/conversations,.grok/sessions}
"$area/check" "$HOME" helpers
python3 - "$cli" "${2:-}" <<'HELPERS'
import json, subprocess, sys, time
def run(exe,*args):
    return json.loads(subprocess.check_output([exe,*args,"--json"]))
swift=sys.argv[1]
helpers=run(swift,"query","--by","helper","--details")
assert helpers["overall"]["total"]==57
assert sorted(x["total"] for x in helpers["rows"])==[18,19,20]
assert all(x["models"]==["claude-opus-5-6"] and x["pricedRecords"]==1 for x in helpers["rows"])
assert run(swift,"query","--helper","CC-example/0123456789","--by","model")["rows"][0]["value"]==19
assert run(swift,"agents","--filter","Orchard")["sessions"][0]["name"]=="Orchard"
assert "private" not in json.dumps(run(swift,"query","--by","session"))
if sys.argv[2]:
    qt=sys.argv[2]
    qtrows=run(qt,"--scan","--by","helpers")["helpers"]
    assert sorted(x["total"] for x in qtrows.values())==[18,19,20]
    assert all(x["pricedRecords"]==1 for x in qtrows.values())
    assert run(qt,"--scan","--by","agents","--filter","Orchard")["matches"]==1
    assert "private" not in json.dumps(run(qt,"--scan","--by","sessions"))
clients=list(filter(None,sys.argv[1:]))
def wait(exe,below,status=3,window="7d",expected=None):
    p=subprocess.run([exe,"wait","claude","--window",window,"--below",str(below),"--timeout","0","--json"],
                     timeout=4,capture_output=True)
    assert p.returncode==status,(exe,window,below,p.stderr,p.stdout)
    if status:
        assert p.stdout==b""
    else:
        reading=json.loads(p.stdout)
        assert reading["account"]=="CC" and reading["minutes"]==(300 if window=="5h" else 10080),reading
        assert reading["usedPct"]==expected and reading["remainingPct"]==100-expected,reading

def deliver(exe,window,used):
    feed="statusline" if exe==swift else "--statusline"
    data={"rate_limits":{window:{"used_percentage":used,"resets_at":int(time.time())+600}}}
    subprocess.run([exe,feed],input=json.dumps(data).encode(),check=True,stdout=subprocess.DEVNULL)

for exe in clients:
    scan=[] if exe==swift else ["--scan"]
    short=run(exe,"helpers","--limit","2",*scan)
    assert short["total"]==57 and short["matches"]==3 and [r["total"] for r in short["rows"]]==[20,19]
    assert run(exe,"helpers","--session","missing",*scan)["total"]==0
    # Verify both consumers are empty before either producer writes a receipt.
    wait(exe,100)
    wait(exe,100,3,"5h")
    wait(exe,0,1)
    wait(exe,101,1)
    wait(exe,100,1,"1h")

deliver(swift,"seven_day",12.5)
for exe in clients:
    wait(exe,13,0,"7d",12.5)
    wait(exe,12.5)
    wait(exe,20,3,"5h")

# The other client adds its own independent window. Neither check depends on
# clock granularity or on two writes in the same second winning a tie.
deliver(clients[-1],"five_hour",37.5)
for exe in clients:
    wait(exe,38,0,"5h",37.5)
    wait(exe,37.5,3,"5h")
    wait(exe,13,0,"7d",12.5)
    wait(exe,12.5)
print("PASS • helper reindex, parent reconciliation, duplicate blocks, Codex folder recovery and strict quota waits")

# The marker overrides the disposable fallback HOME. A missing marker must
# fail closed in both hosts. A malformed or oversized message is never a
# heartbeat and an empty valid receipt cannot refresh either usage window.
import os
from pathlib import Path
fixture=Path.home()/"status-fixture"
fixture.mkdir()
env=dict(os.environ,AGENTMETER_TEST_HOME=str(fixture))
def callback(exe,payload,ok=True):
    feed="statusline" if exe==swift else "--statusline"
    result=subprocess.run([exe,feed],env=env,input=payload,capture_output=True,timeout=5)
    assert (result.returncode==0)==ok,(exe,result.returncode,result.stderr)
for exe in clients:
    callback(exe,b"{}",False)
assert not (fixture/"data").exists()
(fixture/".agentmeter-test").touch()
beat=fixture/"data/claude-status-time"
for exe in clients:
    callback(exe,b"invalid")
    callback(exe,b" "*1048577)
assert not beat.exists()
for exe in reversed(clients):
    callback(exe,b"{}")
    assert beat.is_file()
stamp=beat.read_text()
for exe in clients:
    callback(exe,b"{}")
    assert beat.read_text()==stamp
payload=json.dumps({"private":"unrelated-status-field","rate_limits":{
    "five_hour":{"used_percentage":7.5,"resets_at":int(time.time())+1800}}}).encode()
callback(clients[-1],payload)
for exe in clients:
    data=json.loads(subprocess.check_output([exe,"quotas","--account","CC","--latest","--json"],env=env))
    assert data["windows"][0]["usedPct"]==7.5 and "usedPct" not in data["windows"][1],data
    wait(exe,38,0,"5h",37.5)
for file in fixture.rglob("*"):
    if file.is_file(): assert b"unrelated-status-field" not in file.read_bytes()
print("PASS • independent callback home, shared heartbeat, bounded messages and status-field privacy")
HELPERS
