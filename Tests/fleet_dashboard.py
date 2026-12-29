"""Exercise cached machine previews using a disposable native or Qt CLI profile."""

import argparse
import json
import os
from pathlib import Path
import subprocess
import tempfile
import time


def stress(folder, query):
    """Maximum host count and reading groups, with a single selected expansion."""
    now = int(time.time()) - 10
    for i in range(64):
        label = f"machine{i:02d}"
        token = dict(tool="Codex", values=dict(input=400, cached=1000, output=25, total=1425),
                     cacheKnown=3, records=5)
        process = dict(tool="Codex", values=dict(cpuPct=7, memoryBytes=123456789, writeBps=4500000,
                                                  readBps=3500000, gpuMsPerSecond=33))
        quota = dict(tool="Codex", values=dict(sourceIndex=0, minutes=300, usedPct=22, remainingPct=78,
                                                reset=now+3600, observed=now))
        agent = dict(tool="Codex", values=dict(total=1425, running=1, last=now))
        readings = dict(usage=[token]*96, models=[token]*96, agents=[agent]*96,
                        processes=[process]*96, quotas=[quota]*96)
        sample = dict(version=1, id=label, machineID=f"{i+1:032x}", agentMeterVersion="0.8.1",
                      platform=("Linux", "Windows", "macOS")[i % 3], timestamp=now, cores=8,
                      sampleSeconds=5, linked=1, measured=1, runtimes=[], aiCPUPercent=13+i,
                      aiMemoryBytes=400_000_000+i, writeBytesPerSecond=2000+i,
                      diskWriteBytesPerSecond=4000+i, directWriteBytesPerSecond=1000,
                      childWriteBytesPerSecond=1000+i, readings=readings,
                      tools=[dict(id="Codex", processes=1, children=0, agents=1, input=400, cached=1000,
                                  output=25, records=5, priced=1, estimatedUSD=0.55, cacheKnown=3)],
                      history=[[now-j*60, 130, 400_000_000, 2000+i, -1] for j in range(59, -1, -1)])
        (folder / (label + ".agentmeter.json")).write_text(json.dumps(sample), encoding="utf-8")
    results = {}
    for mode, flags in [("cards", []), ("selected", ["--selected", "machine14"])]:
        started = time.perf_counter()
        response = query("manage", "list", "--dashboard", *flags)
        seconds = time.perf_counter()-started
        machines = response["dashboard"]
        assert len(machines) == 65
        full = [row for row in machines[1:] if "pages" in row or "sharedReport" in row]
        assert len(full) == (1 if flags else 0)
        if full:
            assert full[0]["host"] == "machine14" and len(full[0]["pages"]) == 14
            assert len(full[0]["sharedReport"]["history"]) == 60
        size = len(json.dumps(response, ensure_ascii=False, separators=(",", ":")).encode())
        assert size < (524_288 if flags else 131_072)
        results[mode] = {"localJSONBytes": size, "secondsIncludingStartupAndDecode": round(seconds, 3)}
    return results


def check(program, load=False):
    with tempfile.TemporaryDirectory(prefix="AgentMeter-dashboard-") as directory:
        home = Path(directory).resolve()
        (home / ".agentmeter-test").touch()
        env = dict(os.environ, AGENTMETER_TEST_HOME=str(home), HOME=str(home),
                   CFFIXED_USER_HOME=str(home), XDG_DATA_HOME=str(home), XDG_CONFIG_HOME=str(home))
        for field in ("CODEX_HOME", "CLAUDE_CONFIG_DIR"):
            env.pop(field, None)

        def query(*args):
            process = subprocess.run([program, *args, "--json"], env=env, cwd=home, timeout=25,
                                     stdin=subprocess.DEVNULL, capture_output=True, check=True)
            return json.loads(process.stdout)

        if query("index", "status").get("testProfile") is not True:
            raise RuntimeError("Expected an isolated test profile")
        folder = home / "data" / "DirectFleet"
        folder.mkdir(parents=True, exist_ok=True)
        if load:
            return stress(folder, query)
        now = int(time.time())
        for i, (label, platform, age) in enumerate([
                ("builder", "Linux", 10), ("studio", "macOS", 45), ("workstation", "Windows", 600)]):
            stamp = now - age
            sample = dict(version=1, id=label, platform=platform, timestamp=stamp, cores=8,
                          sampleSeconds=5, linked=1, measured=1, runtimes=[], aiCPUPercent=12+i,
                          aiMemoryBytes=350_000_000, writeBytesPerSecond=500_000,
                          directWriteBytesPerSecond=150_000, childWriteBytesPerSecond=350_000,
                          history=[[stamp-60, 80, 320_000_000, 0, -1], [stamp, (12+i)*10, 350_000_000, 500_000, -1]])
            if label != "workstation":
                sample["machineID"] = str(i+1) * 32
                sample["agentMeterVersion"] = "0.8.1"
                sample["tools"] = [dict(id="Codex", agents=1, processes=1, children=0, input=400,
                                        cached=1000, output=25, records=5, priced=1, cacheKnown=3)]
                sample["readings"] = dict(agents=[dict(tool="Codex", account="PABCDEF", model="private-model",
                                                      values=dict(running=1, last=stamp, total=1425))])
            (folder / (label + ".agentmeter.json")).write_text(json.dumps(sample), encoding="utf-8")

        cards = query("manage", "list", "--dashboard")["dashboard"]
        local, *others = cards
        assert local["host"] == "@local" and local["local"] and "sharedReport" not in local
        assert [row["host"] for row in others] == ["builder", "studio", "workstation"]
        assert [row["state"] for row in others] == ["fresh", "fresh", "stale"]
        assert others[-1]["machineID"] is None and not others[-1]["fresh"]
        assert all("pages" not in r and "sharedReport" not in r for r in others)
        for card in others:
            selected = query("manage", "list", "--dashboard", "--selected", card["host"])
            expanded = [row for row in selected["dashboard"] if "sharedReport" in row]
            assert len(selected["dashboard"]) == 4 and len(expanded) == 1
            row = expanded[0]
            assert row["host"] == card["host"] and row["selectionKey"] == card["selectionKey"]
            assert len(row["pages"]) == 14 and row["mode"] == "report"
            assert not row["controlRoute"] and not any(page["automatic"] for page in row["pages"].values())
            assert row["sharedReport"]["childWriteBytesPerSecond"] == 350_000
            assert row["pages"]["Storage/Overview"]["permission"] == "storage"
            assert not any(field in json.dumps(selected) for field in ("PABCDEF", "private-model", str(home)))
            if row["host"] == "workstation":
                assert row["sharedReport"]["writeBasis"] == "process transfers"
                assert "totalTokens" not in row["sharedReport"]
            else:
                assert row["sharedReport"]["totalTokens"] == 1425
        filtered = query("manage", "list", "--dashboard", "--host", "builder")
        assert [row["host"] for row in filtered["dashboard"]] == ["@local", "builder"]
        assert len(filtered["dashboard"][1]["pages"]) == 14
        return query("manage", "list", "--dashboard", "--selected", "builder")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("program", type=Path, help="Path to a built AgentMeter command-line client")
    parser.add_argument("--json", action="store_true", help="Show the complete synthetic dashboard result")
    parser.add_argument("--stress", action="store_true", help="Measure compact and selected queries for 64 synthetic machines")
    args = parser.parse_args()
    output = check(args.program.resolve(), args.stress)
    if args.json or args.stress:
        print(json.dumps(output, indent=2, ensure_ascii=False))
    else:
        for machine in output["dashboard"]:
            print(machine["label"], machine["state"], machine["overview"], sep=" · ")
        print("PASS - isolated previews, permissions, 14 dashboard pages and shared report privacy")
