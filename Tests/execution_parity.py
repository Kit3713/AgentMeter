"""Exercise an installed CLI and optional real panels against the same disposable project.

python3 Tests/execution_parity.py /path/to/agentmeter [another/agentmeter ...]
  [--qt-panels /path/to/panel_tests] [--swift-panels /path/to/previews]

No host sampler, shell job, provider, SSH connection or account is needed.
The process tree is a pair of synchronized local snapshots, not a live probe.
"""
import argparse
import datetime as dt
import json
import math
import os
from pathlib import Path
import re
import subprocess
import tempfile
import time

CANARY = "private-example-DO-NOT-EXPORT"
COMPONENTS = ("inputUSD", "cachedUSD", "writeUSD", "outputUSD")
COST = (*COMPONENTS, "estimatedUSD")
COUNTS = ("records", "pricedRecords", "assumedRecords", "input", "cached", "output", "total")
RESOURCE = ("processes", "cpuKnown", "memoryKnown", "readKnown", "writtenKnown",
            "cpuCores", "cpuPercent", "memoryBytes", "readBytes", "writtenBytes")
METER = "data/snapshot.json"
IMPACT = "data/impact.json"


def put(path, value):
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(json.dumps(value, allow_nan=False), encoding="utf-8")


def seed_events(root, now, prefix):
    def stamp(at):
        return dt.datetime.fromtimestamp(at, dt.timezone.utc).isoformat()

    def lines(relative, *events):
        path = root / relative
        path.parent.mkdir(parents=True, exist_ok=True)
        with path.open("a", encoding="utf-8") as stream:
            for event in events:
                stream.write(json.dumps(event) + "\n")

    def claude(key, model, fresh, reads, output, write=0, stop="end_turn", **extra):
        usage = dict(input_tokens=fresh, cache_read_input_tokens=reads, output_tokens=output,
                     cache_creation_input_tokens=write, **extra)
        content = [dict(type="text", text=CANARY)]
        if key == "parent":
            content.append(dict(type="tool_use", id=prefix+"call", input=dict(text=CANARY)))
        return dict(timestamp=stamp(now), type="assistant",
                    message=dict(id=prefix+key, model=model, stop_reason=stop, usage=usage, content=content))

    parent = claude("parent", "example-main", 20000, 15000, 5000, 10000,
                    cache_creation=dict(ephemeral_5m_input_tokens=6000, ephemeral_1h_input_tokens=4000))
    worker = claude("child", "example-main", 8000, 5000, 1000, 3000, "failed",
                    output_tokens_details=dict(thinking_tokens=200))
    conflict = claude("shared", "example-unknown", 7000, 0, 2000, stop="refusal")
    # Parent mirrors and duplicate helper claims are a single provider response.
    lines(".claude/projects/task.jsonl", parent, worker, conflict, parent)
    lines(".claude/projects/task/subagents/worker.jsonl", worker, conflict)
    lines(".claude/projects/task/subagents/second.jsonl", conflict)
    lines("secondary/projects/guest.jsonl", claude("guest", "example-free", 2500, 500, 200))
    turn = dict(turn_id=prefix + "private-turn-" + CANARY)
    nested = dict(timestamp=stamp(now), type="token_usage_record", payload=dict(
        model="example-tiered", response_id=prefix+"codex-sample", **turn,
        usage=dict(input_tokens=120000, cached_input_tokens=20000, output_tokens=4000)))
    lines(".codex/sessions/nested.jsonl",
          dict(timestamp=stamp(now-18), type="event_msg", payload=dict(type="task_started", **turn)),
          nested, nested,
          dict(timestamp=stamp(now), type="event_msg",
               payload=dict(type="task_complete", last_agent_message=CANARY, **turn)))
    lines("local/example.jsonl", dict(timestamp=stamp(now), model="example-main", id=prefix+"local",
                                     input=500, cached=300, output=200))


def seed(root, now, month):
    # Keep the live execution tree and partial-month checks. Give both desktop
    # panels a completed calendar month, unaffected by test duration, DST or
    # differences between the reporter and controller clocks.
    first = dt.date.fromisoformat(month + "-01")
    prior = (first - dt.timedelta(days=1)).replace(day=15)
    previous = prior.strftime("%Y-%m")
    earlier = int(dt.datetime.combine(prior, dt.time(12), dt.timezone.utc).timestamp())
    seed_events(root, earlier, "earlier-")
    seed_events(root, now, "")
    rates = {"example-main": [4, 1, 8, 6, 12, 0, 1, 1],
             "example-tiered": [2, 0.5, 10, 3, 6, 100000, 2, 3],
             "example-free": [0, 0, 0, 0, 0, 0, 1, 1]}
    revision = dict(id="sample", effective=earlier, rates=rates, unpriced=["example-unknown"])
    put(root / ".agentmeter/price-history.json", dict(schema=1, revisions=[revision]))
    settings = dict(schema=1, plans=[dict(id="Shared", accounts=["CC", "P01"], monthlyCents=2400)],
                    bills=[dict(id=key+"-"+period, month=period, cents=cents)
                           for period in (previous, month) for key, cents in (("one", 2645), ("credit", -150))],
                    allocations={"CC-task": dict(project="Compiler", task="Build"),
                                 "CC-task/worker": dict(task="Review"),
                                 "CX-nested": dict(project="Compiler", task="Tiered"),
                                 "P01-guest": dict(project="Docs", task="Readme")},
                    budgets=[dict(basis="subscriptions", limitCents=3000),
                             dict(basis="api", project="Compiler", limitCents=100)],
                    local=dict(usdPerKWh=0.25, kWhByMonth={previous: 8, month: 8}, alternatives=["example-main"],
                               hardware=dict(purchaseCents=120000, months=24, allocationPct=50, **{"from": previous})))
    put(root / ".agentmeter/finance.json", settings)
    return previous


def install_snapshots(root, meter):
    now = int(time.time())
    agents = {row["id"]: row for row in meter["recent"]}
    agents["CC-task"].update(processID=10, processBorn=100, busySince=now-30, running=True,
                             signal="Claude busy status + live PID",
                             jobs=[dict(id="build", pid=11, start=now-20, tools=["Codex"], processBorn=110)])
    agents["CX-nested"].update(processID=12, processBorn=120, running=False, signal="Codex turn ended")
    meter.update(updated=now, recent=list(agents.values()))
    put(root / METER, meter)
    processes = [
        dict(born=100, id=10, parent=1, root=10, name="claude", provider="Claude", child=False,
             cpu=80, memory=100000000, read=12000, written=18000),
        dict(born=110, id=11, parent=10, root=10, name="sh", provider="Claude", child=True,
             cpu=40, memory=20000000, read=0, written=23000),
        dict(born=120, id=12, parent=11, root=12, name="codex", provider="Codex", child=False,
             cpu=160, memory=70000000, read=22000, written=0),
        dict(born=130, id=13, parent=12, root=12, name="swiftc", provider="Codex", child=True,
             cpu=40, memory=50000000, read=16000, written=9000),
        dict(born=140, id=14, parent=9999, root=14, name="make", provider="Codex", child=True,
             memory=10000000, written=3000),
    ]
    load = dict(t=now, seconds=2, cores=8, physical=16000000000, thermal="Unknown",
                cpu=320, memory=250000000, written=53000, visible=5, sampled=5, measuredCPU=4, linked=5)
    put(root / IMPACT, dict(load=load, rows=processes, notes=[]))


def check(actual, **fields):
    for key, expected in fields.items():
        value = actual[key]
        if isinstance(expected, float):
            assert value is not None and math.isclose(value, expected, abs_tol=1e-8), (key, value, expected)
        else:
            assert value == expected, (key, value, expected)


def rows_by(table, name="key"):
    rows = {row[name]: row for row in table["rows"]}
    assert len(rows) == len(table["rows"])
    return rows


def check_tree(call):
    args = ("tree", "--since", "1h", "--details")
    report = call(*args)
    rows = rows_by(report, "id")
    turns = [r for r in rows.values() if r["kind"] == "turn"]
    assert len(turns) == 1
    turn = turns[0]["id"]
    process = lambda n: f"pid-{n}@{n*10}"
    helper = "CC-task/helper-worker"
    disputed = "CC-task/unassigned-conflicting-links"
    links = {"CC-task": None, helper: "CC-task", disputed: "CC-task", process(10): "CC-task",
             "CC-task/job-build": process(10), process(11): "CC-task/job-build",
             "CX-nested": process(11), process(12): "CX-nested", turn: "CX-nested",
             process(13): process(12), process(14): None, "P01-guest": None, "LOCAL-local": None}
    assert {k: row.get("parent") for k, row in rows.items()} == links, list(rows)
    check(report, roots=4, matches=13, truncated=False)
    check(report["coverage"], conflictingRecords=1, unboundProcesses=1, sessions="fresh", resources="fresh")
    check(rows["CC-task"], state="busy", evidence="busy-process")
    check(rows["CC-task/job-build"], evidence="terminal-process")
    check(rows[turn], state="finished", evidence="turn-completed", elapsedSeconds=18)
    check(rows[helper], evidence="helper-log", kind="helper")
    check(rows[disputed], confidence="unknown", kind="unassigned")
    check(rows[process(14)], evidence="parent-unavailable", confidence="unknown")
    # Independently expected direct records and process measurements.
    check(rows["CC-task"]["direct"], total=50000, input=30000, cached=15000, output=5000,
          write=10000, toolCalls=1, toolCallsKnown=1, estimatedUSD=0.219, assumedRecords=0)
    check(rows[helper]["direct"], total=17000, thinking=200, failed=1, assumedRecords=1, estimatedUSD=0.063)
    check(rows[disputed]["direct"], total=9000, estimatedUSD=None, pricedRecords=0)
    check(rows[turn]["direct"], total=124000, input=100000, cached=20000, output=4000, estimatedUSD=0.54)
    check(rows["P01-guest"]["direct"], total=3200, estimatedUSD=0.0, pricedRecords=1)
    check(rows["LOCAL-local"]["direct"], total=1000, estimatedUSD=None)
    check(rows[process(11)]["direct"], cpuPercent=5.0, readBytes=0, writtenBytes=23000)
    check(rows[process(12)]["direct"], cpuPercent=20.0, writtenBytes=0)
    check(rows[process(14)]["direct"], cpuPercent=None, cpuKnown=0, readBytes=None, writtenBytes=3000)
    check(rows["CC-task/job-build"]["inclusive"], processes=3, cpuPercent=30.0, readBytes=38000,
          writtenBytes=32000, memoryBytes=140000000, total=124000)
    check(rows["CC-task"]["inclusive"], total=200000, records=4, processes=4, estimatedUSD=0.822,
          cpuCores=3.2, cpuPercent=40.0, memoryBytes=240000000, readBytes=50000, writtenBytes=50000)
    check(report["overall"], total=204200, records=6, pricedRecords=4, assumedRecords=1, estimatedUSD=0.822,
          inputUSD=0.512, cachedUSD=0.04, writeUSD=0.102, outputUSD=0.168, cpuKnown=4,
          cpuPercent=40.0, processes=5, memoryBytes=250000000, writtenBytes=53000, readBytes=50000)
    for key, row in rows.items():
        parent = links[key]
        assert row["depth"] == (rows[parent]["depth"] + 1 if parent else 0)
        assert not parent or list(rows).index(parent) < list(rows).index(key)
        parts = [row["direct"]] + [child["inclusive"] for child in rows.values() if child.get("parent") == key]
        partition(row["inclusive"], parts)
    partition(report["overall"], (r["direct"] for r in rows.values()))
    partition(report["overall"], (r["inclusive"] for r in rows.values() if "parent" not in r))
    focus = call(*args, "--root", "CC-task/job-build")
    check(focus["overall"], total=124000, processes=3, writtenBytes=32000)
    assert focus["rows"][0]["depth"] == 0
    check(call(*args, "--account", "CC")["overall"], total=76000, processes=2)
    page = call(*args, "--offset", "1", "--limit", "1")
    assert page["overall"] == report["overall"]
    assert page["rows"][0]["parent"] in page["continuationParents"]
    return report


def partition(total, parts):
    parts = list(parts)
    for key in COUNTS + RESOURCE + COST:
        values = [part[key] for part in parts if part.get(key) is not None]
        if values:
            check(total, **{key: sum(values)})
        else:
            assert total.get(key) is None, (key, total[key])


def check_local(report):
    local = report["local"]
    check(local, records=1, tokens=1000, kWh=8, usdPerKWh=0.25, electricityUSD=2,
          energySource="configured-month", incompleteHistory=False)
    fraction = (report["until"] - report["from"]) / (report["forecast"]["through"] - report["from"])
    hardware = 1200 / 24 * 0.50 * fraction
    total = 2 + hardware
    check(local, amortizationUSD=hardware, operatingUSD=total, minimumOperatingUSD=None)
    alternative, = local["alternatives"]
    check(alternative, model="example-main", basis="effective-catalog", pricedRecords=1,
          inputUSD=0.002, cachedUSD=0.0003, writeUSD=0.0, outputUSD=0.0016,
          estimatedUSD=0.0039, differenceUSD=0.0039 - total)


def displayed_amount(text, expected):
    # The fixture values are below 1,000. Accept the locale's currency
    # placement, decimal separator and negative sign, but no loss of precision.
    parts = re.findall(r"\d+(?:[.,٫]\d+)?", text)
    assert len(parts) == 1 and not any(mark in text for mark in "<≥"), text
    number = float(parts[0].replace(",", ".").replace("٫", "."))
    if any(mark in text for mark in ("-", "−", "(")):
        number = -number
    assert number == expected, (text, expected)


def check_display(panel):
    assert len(panel["cards"]) == len(panel["sections"]) == 4
    costs = panel["cards"][3]
    check(costs, title="Local costs", note="Power + hardware")
    displayed_amount(costs["value"], 27)
    local = panel["sections"][3]
    check(local, title="Local AI")
    power, hardware, records = (part.strip() for part in local["note"].splitlines()[0].split("·"))
    assert power.startswith("Power ") and hardware.startswith("Hardware ") and "local record" in records
    displayed_amount(power, 2)
    displayed_amount(hardware, 25)
    energy, recent, alternative = local["rows"]
    check(recent, title="Recent energy use", value="—", note="Month complete")
    assert "Only recorded request energy" in recent["detail"]
    check(energy, title="Energy")
    assert energy["value"].endswith(" kWh") and "Monthly meter input" in energy["note"]
    assert "Electricity" in energy["detail"] and "per kWh" in energy["detail"]
    displayed_amount(energy["value"], 8)
    displayed_amount(energy["detail"], 0.25)
    check(alternative, title="example-main")
    assert "API minus local" in alternative["note"] and "Effective catalog" in alternative["note"]
    displayed_amount(alternative["value"], 0.0039)
    displayed_amount(alternative["note"], -26.9961)
    parts = alternative["detail"].splitlines()[0].split("·")
    assert len(parts) == 4
    for component, expected in zip(parts, (0.002, 0.0003, 0.0, 0.0016)):
        displayed_amount(component, expected)


def check_finance(call, tree, month, previous):
    docs = {name: call("finance", "--by", name, "--month", month) for name in
            ("agent", "provider", "task", "project", "session", "account", "model")}
    base = docs["agent"]
    overall = base["overall"]
    for key in COUNTS + COST:
        check(overall, **{key: tree["overall"][key]})
    check(overall, unpricedRecords=1, localRecords=1, cacheEffectUSD=0.07)
    for report in docs.values():
        assert report["overall"] == overall
        for field in COUNTS + COST + ("cacheEffectUSD", "localRecords", "unpricedRecords"):
            check(overall, **{field: sum((r[field] or 0) for r in report["rows"])})
        for row in report["rows"]:
            if row["pricedRecords"]:
                check(row, estimatedUSD=sum(row[k] for k in COMPONENTS))
            else:
                assert all(row[k] is None for k in COST)
    by_agent = rows_by(base)
    check(by_agent["CC-task"], total=50000, inputUSD=0.08, cachedUSD=0.015, writeUSD=0.084, outputUSD=0.04)
    check(by_agent["CC-task/worker"], total=17000, inputUSD=0.032, cachedUSD=0.005,
          writeUSD=0.018, outputUSD=0.008, assumedRecords=1)
    check(by_agent["unassigned"], total=9000, records=1, estimatedUSD=None)
    check(by_agent["CX-nested"], inputUSD=0.4, cachedUSD=0.02, outputUSD=0.12, estimatedUSD=0.54)
    check(rows_by(docs["session"])["CC-task"], total=76000, records=3)
    check(rows_by(docs["task"])["Review"], total=17000, estimatedUSD=0.063)
    check(rows_by(docs["project"])["Compiler"], total=200000, records=4, estimatedUSD=0.822)
    check(rows_by(docs["provider"])["Claude Code"], total=79200, records=4)
    check(base["observed"], billedUSD=24.95, entries=2)
    check(base["subscriptions"], monthlyUSD=24)
    plan, = base["subscriptions"]["plans"]
    check(plan, accounts=2, availableAccounts=2, records=4, tokens=79200, monthlyUSD=24,
          usdPerRecord=6, estimatedUSD=0.282)
    assert all(q["usedPct"] is None for q in plan["windows"])
    check_local(base)
    checked = {b["basis"]: b for b in base["budgets"]}
    check(checked["subscriptions"], usedUSD=24, usedPct=80, state="near")
    check(checked["api"], usedUSD=0.822, usedPct=82.2, state="near", unpricedRecords=1)
    short = call("finance", "--by", "agent", "--limit", "1", "--month", month)
    check(short["other"], records=5, total=80200, estimatedUSD=0.282)
    # Compare real UI output with an independent, fully elapsed period. Its
    # hardware cost cannot move between CLI generation and widget rendering.
    closed = call("finance", "--by", "agent", "--month", previous, "--limit", "100")
    check(closed["forecast"], state="closed-month", through=closed["until"])
    assert len(closed["rows"]) == 6
    for key in COUNTS + COST:
        check(closed["overall"], **{key: tree["overall"][key]})
    check(closed["observed"], billedUSD=24.95, entries=2)
    check(closed["subscriptions"], monthlyUSD=24)
    check_local(closed)
    panel = call("finance", "--by", "agent", "--panel", "--month", previous, "--limit", "100")
    check(panel, month=previous, by="agent")
    check_display(panel)
    assert "1 with pricing assumptions" in panel["coverage"]
    breakdown = {r["title"]:r for r in panel["sections"][0]["rows"]}
    assert "1 with pricing assumptions" in breakdown["CC-task/worker"]["detail"]
    return panel


def exercise(executable, qt_panels, swift_panels):
    with tempfile.TemporaryDirectory(prefix="agentmeter-execution-") as folder:
        root = Path(folder).resolve()
        (root / ".agentmeter-test").touch()
        env = dict(os.environ, HOME=str(root), CFFIXED_USER_HOME=str(root),
                   AGENTMETER_TEST_HOME=str(root), XDG_CONFIG_HOME=str(root), XDG_DATA_HOME=str(root),
                   QT_QPA_PLATFORM="offscreen")
        for key in ("CODEX_HOME", "CLAUDE_CONFIG_DIR", "AGENTMETER_TEST_VIEW"):
            env.pop(key, None)

        def call(*args):
            cmd = [str(executable), *args, "--json"]
            proc = subprocess.run(cmd, env=env, capture_output=True, timeout=90)
            assert proc.returncode == 0, (args, proc.returncode, proc.stderr.decode(errors="replace")[:200])
            assert CANARY.encode() not in proc.stdout
            return json.loads(proc.stdout)

        month = call("finance", "--compact")["month"]
        previous = seed(root, int(time.time()), month)
        for expected in (12, 0):
            result = call("index", "update", "--budget-ms", "30000")
            check(result, events=expected, partial=False)
        meter = call("summary", "--scan")
        install_snapshots(root, meter)
        tree = check_tree(call)
        finance = check_finance(call, tree, month, previous)
        for path in (root / "data").glob("activity.sqlite*"):
            assert CANARY.encode() not in path.read_bytes()
        if qt_panels or swift_panels:
            put(root / "execution-parity.json", dict(tree=tree, finance=finance))
            for tester, marker in ((qt_panels, b"Qt execution hierarchy"),
                                   (swift_panels, b"SwiftUI direct and inclusive execution")):
                if tester:
                    install_snapshots(root, meter)
                    panel = subprocess.run([str(tester.resolve()), "--execution-parity"], env=env,
                                           stdout=subprocess.PIPE, timeout=90, check=True)
                    # An older test binary can ignore the new option and run
                    # a general smoke test. Require this fixture's own proof.
                    assert marker in panel.stdout and b"4 cards, 4 sections" in panel.stdout, tester.name
                    assert CANARY.encode() not in panel.stdout, tester.name
                    print(panel.stdout.decode().strip())
        print("PASS •", executable.name, "mixed execution and finance, 6 records per month, prorated and closed-month local costs")
        return tree["overall"]


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("executables", type=Path, nargs="+")
    parser.add_argument("--qt-panels", type=Path)
    parser.add_argument("--swift-panels", type=Path)
    args = parser.parse_args()
    previous = None
    for executable in args.executables:
        result = exercise(executable.resolve(strict=True), args.qt_panels, args.swift_panels)
        assert previous is None or result == previous
        previous = result


if __name__ == "__main__":
    main()
