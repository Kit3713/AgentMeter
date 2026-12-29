"""Exercise storage history, allocation and consent using installed CLIs in private fixtures."""
import csv
import io
import json
import os
from pathlib import Path
import sqlite3
import subprocess
import sys
import tempfile
from contextlib import closing


def verify(exe):
    with tempfile.TemporaryDirectory(prefix="AgentMeter storage ") as scratch:
        root = Path(scratch).resolve()
        env = dict(os.environ, HOME=str(root), CFFIXED_USER_HOME=str(root),
                   XDG_CONFIG_HOME=str(root), XDG_DATA_HOME=str(root), AGENTMETER_TEST_HOME=str(root))
        for key in ("CODEX_HOME", "CLAUDE_CONFIG_DIR", "DISPLAY", "WAYLAND_DISPLAY"):
            env.pop(key, None)
        (root / ".agentmeter-test").touch()

        def call(*args, invalid=False):
            p = subprocess.run([exe, *args], env=env, stdin=subprocess.DEVNULL,
                               cwd=root, capture_output=True, timeout=35)
            if invalid:
                assert p.returncode != 0 and not p.stdout, args
                return
            assert p.returncode == 0, (args, p.returncode, p.stderr[:150])
            assert str(root).encode() not in p.stdout and b"not-a-label" not in p.stdout
            return p.stdout.decode() if "--csv" in args else json.loads(p.stdout)

        def request(*args, **opts):
            return call("storage", *args, "--json", **opts)

        marker = call("index", "status", "--json")
        assert marker["testProfile"] and not marker["exists"]
        assert "storage" in call("help", "--compact", "--json")["commands"]
        assert "--start" in call("help", "storage", "audit", "--json")["help"]
        request("audit", "--seconds", "1", invalid=True)
        request("audit", "--start", invalid=True)
        request("audit", "--start", "--seconds", "31", invalid=True)
        request("audit", "--start", "--start", "--seconds", "1", invalid=True)
        # An isolated profile must decline *even with* syntactic consent.
        # The physical collector and any OS trace stay off in this check.
        audit = request("audit", "--start", "--seconds", "1")
        assert audit["kind"] == "disk-audit" and audit["state"] == "unavailable", audit
        assert audit["observedWriteBytes"] is None and audit["aiWriteBytes"] is None
        assert not call("index", "status", "--json")["exists"]
        assert request()["summary"]["aiWriteBytes"] is None
        assert request()["footprint"]["state"] == "not-scanned"
        call("index", "update", "--json")
        assert call("index", "status", "--json")["exists"]
        # Same mixed archive on all three platforms. Row timestamps are
        # sample ends. Only the middle two samples are in the selected range.
        start = 1746532800
        end = start + 120
        compare = sys.platform != "win32"
        with closing(sqlite3.connect(root / "data/activity.sqlite")) as conn, conn:
            for at, amount in ((start-1, 999), (start+59, 100), (start+119, 0), (end, 555)):
                host = amount * 2
                supplemental = dict(basis="storage" if compare else "transfer", host=60, observed=60,
                                    matched=60 if compare else 0, sampled=1, missing=0,
                                    directOnly=False, truncated=False, capacity=1_000_000,
                                    available=900_000-at+start, peak=amount/60, peakAt=at,
                                    writers=[dict(p="Codex", n="compiler", c=True, w=amount, r=0, s=1)])
                if compare:
                    supplemental.update(matchedHost=host, matchedProcess=amount, linuxTaskIO=True)
                supplemental["work"] = [dict(
                    k=dict(p="Codex", c=["codex", "sh", "cargo", "rustc"], r="aa00112233445566", a=2),
                    f=at, l=at, w=amount, r=0, n=1, p=amount/60, t=at)] if amount else []
                row = dict(t=at, seconds=60, cores=4, physical=1_000_000, thermal="Unknown",
                           written=amount, direct=0, children=amount, diskWrite=host, diskRead=0,
                           monitorWrites=5, visible=3, sampled=2, linked=1, storage=supplemental)
                conn.execute("INSERT INTO machine(t,data) VALUES (?,?)", (at, json.dumps(row)))
        flags = ["--since", str(start), "--until", str(end), "--timezone", "UTC"]
        result = request(*flags)
        s = result["summary"]
        assert s["hostWriteBytes"] == 200 and s["aiWriteBytes"] == s["childWriteBytes"] == 100, s
        assert s["directWriteBytes"] == 0 and s["monitorWriteBytes"] == 10
        assert s["spaceChangeBytes"] == 60 and s["coveragePct"] == 100 and s["gapSeconds"] == 0
        assert s["aiSharePct"] == (50 if compare else None)
        assert result["comparable"] == compare and "compiler" not in json.dumps(result)
        names = request(*flags, "--labels")["writers"]
        assert len(names) == 1 and names[0]["name"] == "compiler" and names[0]["provider"] == "Codex"
        assert names[0]["writeBytes"] == 100 and names[0]["role"] == "child"
        paths = request("writers", *flags, "--by", "chain")
        assert "rustc" not in json.dumps(paths) and paths["summary"]["indirectPct"] == 100
        assert paths["summary"]["unlinkedWriteBytes"] == 0 and paths["summary"]["runs"] == 1
        assert paths["rows"][0]["writeBytes"] == 100 and paths["rows"][0]["samples"] == 1
        assert len(paths["rows"]) == 1 and len(paths["rows"][0]["chain"]) == 4
        filtered = request("writers", *flags, "--by", "run", "--filter-by", "chain",
                           "--filter", paths["rows"][0]["key"], "--labels")
        entry = filtered["rows"][0]
        assert entry["chain"] == ["codex", "sh", "cargo", "rustc"]
        assert "cargo" in entry["title"] and entry["category"] == "Compilers"
        assert entry["writeBytes"] == 100 and entry["sharePct"] == 100
        assert sum(row["writeBytes"] or 0 for row in filtered["series"]) == 100
        assert "aa00112233445566" not in json.dumps(filtered)
        categories = request("writers", *flags, "--by", "category")
        assert categories["rows"][0]["title"] == "Compilers"
        assert categories["summary"]["aiSharePct"] == (50 if compare else None)
        report = call("storage", "writers", *flags, "--labels", "--csv")
        assert "rustc" not in report and list(csv.DictReader(io.StringIO(report)))[0]["writeBytes"] == "100"
        request("writers", "--filter-by", "run", "--filter", "not-a-label", invalid=True)
        csv_text = call("storage", *flags, "--csv")
        table = list(csv.DictReader(io.StringIO(csv_text)))
        assert sum(int(r["hostWriteBytes"] or 0) for r in table) == 200
        assert sum(int(r["aiWriteBytes"] or 0) for r in table) == 100 and "compiler" not in csv_text
        assert request("budget", "--weekly-tb", "1.250")["applied"] is False
        assert request("budget")["weeklyBytes"] is None
        assert request("budget", "--weekly-tb", "1.250", "--apply")["weeklyBytes"] == 1_250_000_000_000
        assert request("budget", "--weekly-tb", "off", "--apply")["weeklyBytes"] is None
        folder = root / "developer workspace"
        (folder / "target").mkdir(parents=True)
        f = folder / "target/not-a-label"
        f.write_bytes(b"s" * 2200)
        add = ["folders", "add", "--path", str(folder), "--alias", "My private build"]
        assert not request(*add)["added"]
        assert not request("folders", "list")["folders"]
        rowid = request(*add, "--apply")["id"]
        assert request("folders", "list")["folders"][0]["logicalBytes"] is None
        assert "My private build" not in json.dumps(request("folders", "list"))
        scan = request("folders", "scan", "--id", rowid)["folders"][0]
        assert scan["logicalBytes"] == 2200 and not scan["partial"], scan
        for freq in ["24", "off"]:
            response = request("folders", "schedule", "--id", rowid, "--every-hours", freq, "--apply")
            assert response["scheduled"] == (freq != "off")
        assert request("folders", "remove", "--id", rowid, "--apply")["removed"]
        assert f.read_bytes() == b"s" * 2200
        # Even an explicit test-only scan cannot escape this fixture.
        request("folders", "add", "--path", str(root.parent / "outside"), "--apply", invalid=True)
        models = root / ".ollama/models"
        models.mkdir(parents=True)
        (models / "not-a-label").write_bytes(b"x" * 7654)
        data = request("footprint", "scan")
        model = next(row for row in data["rows"] if row["label"] == "Ollama")
        assert model["logicalBytes"] == 7654
        assert request()["footprint"]["at"] == data["at"]
        plan = ["footprint", "schedule", "--every-hours", "6"]
        assert request(*plan)["applied"] is False
        assert request("footprint")["schedule"]["state"] == "manual"
        scheduled = request(*plan, "--apply")
        assert scheduled["everyHours"] == 6 and scheduled["state"] == "enabled", scheduled
        assert request()["footprint"]["schedule"]["nextAt"] == scheduled["nextAt"]
        assert scheduled["nextAt"] >= data["at"] + 6 * 3600
        manual = request("footprint", "schedule", "--every-hours", "off", "--apply")
        assert manual["everyHours"] is None and manual["state"] == "manual", manual
        assert request("footprint")["schedule"]["nextAt"] is None
        assert request()["footprint"]["at"] == data["at"]
        assert not request("folders", "list")["folders"]
        assert call("index", "verify", "--json")["integrity"] == "ok"
        print("PASS", exe.name, "storage deltas, attribution, coverage, budget, schedules, footprint, audit consent and privacy")
        return tuple(s[k] for k in ("hostWriteBytes", "aiWriteBytes", "directWriteBytes", "childWriteBytes",
                                    "spaceChangeBytes", "coveragePct", "aiSharePct"))


if __name__ == "__main__":
    if len(sys.argv) < 2:
        raise SystemExit("Supply at least one installed CLI")
    assert len({verify(Path(arg).resolve(strict=True)) for arg in sys.argv[1:]}) == 1
