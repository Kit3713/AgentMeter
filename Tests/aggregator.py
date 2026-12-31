"""Isolated on macOS and Linux Qt. Use a disposable hosted runner for Windows."""
from contextlib import ExitStack
import http.client
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import time

def check(cli, reader):
    with tempfile.TemporaryDirectory() as tmp, ExitStack() as cleanup:
        env=dict(os.environ,HOME=tmp,CFFIXED_USER_HOME=tmp,XDG_CONFIG_HOME=tmp+"/config")
        root=Path(tmp)/"Library/Application Support/AgentMeter"
        if sys.platform=="linux": root=Path(tmp)/".local/share/AgentMeter"
        if sys.platform=="win32":
            if os.getenv("RUNNER_ENVIRONMENT")!="github-hosted": raise RuntimeError("Use a disposable Windows runner")
            root=Path(os.environ["LOCALAPPDATA"])/"AgentMeter/AgentMeterDesktop"
            if any((root/f).exists() for f in ("aggregator.json","DirectFleet","FleetConnections","HubLocal.json")):
                raise RuntimeError("Expected an empty runner profile")
            # Later Windows tests share this Known Folder even if this test
            # fails. Only clean up files introduced by this fixture.
            for name in ("DirectFleet/work.agentmeter.json","DirectFleet/sleep.agentmeter.json",
                         "DirectFleet/family.linked","FleetConnections/family.json","FleetConnections/family.paused"):
                cleanup.callback((root/name).unlink,missing_ok=True)
        def run(*args, exe=cli, ok=True):
            result=subprocess.run([exe,"fleet",*args,"--json"],env=env,capture_output=True,timeout=15)
            if not ok:
                assert result.returncode, args
                return
            assert not result.returncode,(args,result.stderr[:120])
            return json.loads(result.stdout)
        version = subprocess.run([cli, "--version", "--json"], env=env, capture_output=True,
                                 timeout=15, check=True)
        if json.loads(version.stdout).get("client") == "qt":
            # An unavailable inventory must never be a successful empty fleet.
            root.mkdir(parents=True, exist_ok=True)
            policy = root / "fleet-policy.json"
            with policy.open("xb") as handle:
                handle.write(b"invalid synthetic policy")
            try:
                for flags in ([], ["--compact"], ["--folder", str(root / "missing")]):
                    result = subprocess.run([cli, "--machines", "--json", *flags], env=env,
                                            capture_output=True, timeout=15)
                    assert result.returncode == 2 and not result.stdout, flags
                    assert b"Fleet inventory unavailable" in result.stderr, flags
            finally:
                policy.unlink()
            empty = subprocess.run([cli, "--machines", "--json"], env=env, capture_output=True,
                                   timeout=15, check=True)
            assert json.loads(empty.stdout)["machines"] == []
        for target in ["linux","windows","macos"]:
            args=("setup","server","--os",target,"--install","--hub","central","--link","family","--share","--phone","--start")
            preview=run(*args)
            assert preview["applied"] is False and preview==run(*args,exe=reader)
            assert preview["viewing"]["registeredBySetup"] is False and preview["viewing"]["os"] == target
            assert preview["viewing"]["includeModels"] is False and "server" not in preview["viewing"].values()
            assert "fleet watch --history" not in preview["plan"]
            for installation in ((), ("--install",)):
                start=("setup","server","--os",target,*installation,"--start","--history")
                collector=run(*start)
                assert collector==run(*start,exe=reader) and collector["applied"] is False
                assert "fleet watch --history" in collector["plan"]
                assert "minute resource readings" in collector["plan"]
                assert "no new access" in collector["plan"]
                if installation and target!="macos":
                    assert "CLI only" in collector["plan"]
                assert collector["viewing"]==preview["viewing"]
            assert not (root/"aggregator.json").exists()
        for args in [("--add","../bad"),("--hub","secret"),("--phone",),("--add","x","--link","y"),("--add","self name"),
                     ("--history",),("--install","--history"),("--start","--history","--history")]:
            run("setup","server","--os","linux",*args,ok=False)
        run("export",ok=False)
        run("hub","bad/name","--phone",ok=False)
        run("hub","central","--phone","--share")
        assert (root/"aggregator.json").exists()
        key=run("hub","address")["path"]
        assert key.endswith("/feed.json") and key not in json.dumps(run("hub"))
        assert run("hub",exe=reader)["share"]
        if sys.platform!="win32": assert (root/"aggregator.json").stat().st_mode & 0o077 == 0
        # No remote hosts are configured while the test watcher runs.
        watcher=subprocess.Popen([cli,"fleet","watch"],env=env,stdout=subprocess.DEVNULL,stderr=subprocess.PIPE)
        def get(path,method="GET"):
            c=http.client.HTTPConnection("127.0.0.1",8098,timeout=4)
            try:
                c.request(method,path)
                r=c.getresponse()
                return r.status,r.read()
            finally:
                c.close()
        try:
            for _ in range(180):
                if (root/"HubLocal.json").is_file(): break
                time.sleep(.1)
            assert (root/"HubLocal.json").is_file(),"Missing local report"
            run("watch",ok=False)
            direct=root/"DirectFleet"
            direct.mkdir(exist_ok=True)
            now=int(time.time())
            sample=dict(version=1,id="work",timestamp=now,cores=8,linked=1,measured=1,
                        sampleSeconds=10,platform="Linux",runtimes=[],aiMemoryBytes=1024,
                        tools=[dict(id="Codex",input=50,cached=25,output=5,records=1,priced=0,agents=3,processes=1,children=0)],
                        readings={"agents":[dict(tool="Codex",model="private-model",values={"running":1})]},
                        privateTitle="private-task")
            sample["readings"]["quotas"]=[dict(tool="Codex",values=dict(sourceIndex=0,minutes=300,observed=now,reset=now+600,usedPct=25,remainingPct=75))]
            sample["localUsage"]=[dict(input=12,cached=8,output=4,records=1,longInput=0,longCached=0,longOutput=0,longPrompts=0)]*3
            for name,age in [("work",0),("sleep",240)]:
                (direct/(name+".agentmeter.json")).write_text(json.dumps(dict(sample,id=name,timestamp=now-age)))
            status,data=get(key)
            assert status==200,status
            feed=json.loads(data)
            assert feed["fleet"]["fresh"]==2 and feed["fleet"]["stale"]==1,feed["fleet"]
            assert feed["mac"]["tokensToday"]>=80 and feed["mac"]["activeAgents"]>=3
            assert len(feed["limits"])==1 and feed["limits"][0]["windows"][0]["left"]==75
            assert feed["savings"]["tokens"]==[24,24,24]
            by_host={m["name"]:m for m in feed["machines"]}
            assert by_host["work"]["tokensToday"]==80 and by_host["work"]["activeAgents"]==3
            assert "tokensToday" not in by_host["sleep"]
            assert b"private" not in data
            # Same tool, different subscriptions. A shared link has one weekly
            # balance even if two hosts recorded different usage at different times.
            account="0123456789abcdef"
            def quota(key, used, observed):
                return dict(tool="Codex",account=key,values=dict(sourceIndex=0,minutes=10080,
                            observed=observed,reset=now+3600,usedPct=used,remainingPct=100-used))
            try:
                for name,amount in [("one",12),("two",8)]:
                    windows=[quota(account,20 if name=="one" else 30,now-(10 if name=="one" else 0))]
                    if name=="one":
                        windows.append(quota("CX",91,now))
                    readings=dict(quotas=windows,usage=[dict(tool="Codex",account=account,values=dict(total=amount))])
                    (direct/(name+".agentmeter.json")).write_text(json.dumps(dict(sample,id=name,readings=readings)))
                state,payload=get(key)
                assert state==200 and account.encode() not in payload
                plans=json.loads(payload)["limits"]
                assert len(plans)==3 and sorted(p["windows"][0]["left"] for p in plans)==[9,70,75],plans
                assert next(p for p in plans if p["windows"][0]["left"]==70)["tokensToday"]==20
                linked=run("--by","accounts","--filter",account,exe=reader)["rows"]
                assert len(linked)==1 and linked[0]["total"]==20 and linked[0]["windows"][0]["remainingPct"]==70
            finally:
                for name in ("one","two"):
                    (direct/(name+".agentmeter.json")).unlink(missing_ok=True)
            assert get("/feed.json")[0]==404 and get(key,"POST")[0]==404
            run("hub","central","--phone","--share")
            assert get(key)[0]!=200
            assert get(run("hub","address")["path"])[0]==200
        finally:
            watcher.terminate()
            watcher.wait(timeout=6)
        exported=run("export",exe=reader)
        assert "private" not in json.dumps(exported)
        assert {m["id"] for m in exported["machines"]}=={"central","work","sleep"}
        run("add","family","--hub","--exclude","my-mac",exe=reader)
        assert run("list")["connections"][0]["hub"]
        assert run("pause","family")=={"id":"family","paused":True}
        assert run("list",exe=reader)["connections"][0]["paused"]
        run("pause","unregistered",ok=False)
        assert run("--by","diagnostics","--host","family",exe=reader)["rows"][0]["state"]=="missing"
        assert run("refresh",exe=reader)["results"]=={"family":"paused"}
        run("refresh","family",ok=False)
        history=[[now-i*60,900 if i<5 else 110,2**30 if i<5 else 0,
                  3000000 if i<5 else 0,-1 if i<3 else 300] for i in range(19,-1,-1)]
        remote=dict(sample,id="studio",platform="Windows",history=history)
        bundle=dict(schema=1,generated=now,machines=[remote,dict(sample,id="work"),dict(sample,id="my-mac")])
        link=direct/"family.linked"
        link.write_text(json.dumps(bundle))
        # Pausing the hub also pauses each linked host. Keep its saved report
        # available, but exclude measurements from live findings and totals.
        for exe in [cli,reader]:
            diags=run("--by","diagnostics","--details","--host","studio",exe=exe)
            assert diags["fresh"]==0 and diags["stale"]==1,diags
            coverage,=diags["rows"]
            assert coverage["metric"]=="coverage" and coverage["state"]=="paused" and coverage["paused"]
            assert "recentMedian" not in coverage and "baselineMedian" not in coverage
            view=run(exe=exe)
            assert view["tokens"]==80 and view["fresh"]==1 and view["stale"]==2,view
            studio=next(r for r in view["rows"] if r["host"]=="studio")
            assert studio["paused"] and not studio["fresh"] and studio["tokens"]==80
        assert run("resume","family",exe=reader)=={"id":"family","paused":False}
        assert not run("list")["connections"][0]["paused"]
        for exe in [cli,reader]:
            diags=run("--by","diagnostics","--details","--host","studio",exe=exe)
            findings={f["metric"]:f for f in diags["rows"]}
            cpu=findings["cpuPct"]
            assert cpu["state"]=="high" and cpu["recentMedian"]==90 and cpu["baselineMedian"]==11
            assert cpu["recentSamples"]==5 and cpu["baselineSamples"]==15
            assert cpu["refreshTarget"]=="family" and not cpu["paused"]
            assert findings["runtimeCPUPercent"]["state"]=="insufficient"
            assert findings["memoryBytes"]["state"]==findings["writeBps"]["state"]=="increase"
            assert "Windows" in findings["writeBps"]["action"]
            old=run("--by","diagnostics","--host","sleep",exe=exe)["rows"]
            assert len(old)==1 and old[0]["state"]=="stale" and "recentMedian" not in old[0]
            assert run("--by","diagnostics","--filter","increase",exe=exe)["matches"]==2
            view=run(exe=exe)
            assert view["tokens"]==160 and view["fresh"]==2 and view["stale"]==1,view
            assert {r["host"] for r in view["rows"]}=={"studio","sleep","work"}
            assert "studio" not in json.dumps(run("export",exe=exe))
            assert "private-model" not in json.dumps(run("--by","agents","--host","studio","--details",exe=exe))
        spike=[[now-i*60,1000 if i==0 else 100,0,0,0] for i in range(19,-1,-1)]
        link.write_text(json.dumps(dict(bundle,machines=[dict(remote,history=spike)])))
        for exe in [cli,reader]:
            checks=run("--by","diagnostics","--host","studio",exe=exe)["rows"]
            assert len(checks)==4 and all(r["state"]=="within-range" for r in checks)
        print("PASS",cli,"· linked diagnostic routing, medians, missing metrics, stale reports and pause/resume")
        link.write_text(json.dumps(dict(bundle,machines=[remote,remote])))
        assert run()["tokens"]==80
        link.write_text(json.dumps(dict(bundle,generated=now+1000)))
        assert run()["tokens"]==80
        run("remove","family")
        assert not link.exists()
        run("hub","off")
        run("export",ok=False)
        run("hub","address",ok=False)
        # Windows uses the runner's Known Folder even with a temporary HOME.
        # Remove only the reports created here so the subsequent account
        # test sees its own two current hosts and one expired host.
        for name in ("work","sleep"):
            (direct/(name+".agentmeter.json")).unlink()
        assert not list(direct.glob("*.agentmeter.json"))
        print("PASS",cli,"→",reader,"· phone feed, isolation, expiry, deduplication, one-hop links, rotation and disconnect")

if __name__=="__main__":
    if len(sys.argv)<2:
        sys.exit("Usage: python3 Tests/aggregator.py SWIFT_CLI [QT_CLI]")
    clients=sys.argv[1:]
    for i,exe in enumerate(clients):
        check(exe,clients[(i+1)%len(clients)])
