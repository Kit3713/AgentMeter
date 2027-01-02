"""Check each installed CLI's Fleet inventory in a fresh, offline test profile.

Only help, status, the local catalog and cache denials are exercised. The
portable tests exercise successful typed reads and grants with synthetic peers.
"""
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile


# Every public entry point must map to a read or a concrete controller task.
# A profile-specific requirement below must also be visible in manage tools.
ALIASES = {"privacy": "doctor", "--json": "summary", "-q": "summary", "index": "index status", "wait": "quotas",
           "power": "impact", "timer": "timers", "watchdog": "timers"}
CONTROLLER = {"report", "fleet", "machines", "manage", "days", "mcp", "glance"}
REQUIREMENTS = {"phone": "Phone pairing and status line", "statusline": "Phone pairing and status line",
                "discover": "Discovery", "update": "Software installation"}
# Validate both halves of mixed report / operator features. Keep actions
# distinct from inspection even if they appear on the same local page.
OPERATIONS = {
    "configuration": {"interval"}, "maintenance": {"suspend", "resume"},
    "runtime": {"load", "unload"}, "update": {"activate"},
    "tool-updates": {"update-tool"},
    "storage-control": {"write-budget", "health-schedule", "footprint-schedule",
                        "health-refresh", "footprint-scan", "folders-scan", "folder-scan",
                        "folder-schedule", "disk-audit"},
    "storage-purge": {"health-clear"},
    "costs-control": {"api-budget", "power-rate", "hardware-cost",
                      "kwh-budget", "electricity-budget", "local-budget", "power-calibration"},
    "finance-restore": {"restore-finance"},
    "index-control": {"update-index", "backup-index"},
    "archive-control": {"index-retention", "restore-index"},
    "incident-control": {"poll-incidents", "incident-ack", "incident-unack", "incident-clear"},
    "timer-control": {"timer-set", "timer-check-in", "timer-cancel", "timer-acknowledge"},
}
ADDITIONAL_SCOPES = {
    "storage-control": {"storage"}, "storage-purge": {"storage", "storage-control"},
    "costs-control": {"costs"}, "index-control": {"insights"}, "incident-control": {"insights"},
    "archive-control": {"insights", "index-control"},
    "finance-restore": {"costs", "costs-control"},
    "timer-control": {"timers"},
    "tool-updates": {"insights"},
}

# Explicit subcommand counterparts. Direct reports (e.g. lab devices) are
# discovered by their own names. These mappings cannot authorize a command.
REPORT_MODES = {"lab summary": "lab", "incidents list": "incidents", "local --status": "local",
                "timer list": "timers", "timer status": "timers",
                "storage folders list": "storage folders", "storage folders history": "storage folders"}
ACTION_MODES = {
    "storage health schedule": "health-schedule", "storage footprint schedule": "footprint-schedule",
    "storage footprint scan": "footprint-scan", "storage folders scan": "folders-scan",
    "storage folders schedule": "folder-schedule", "storage audit": "disk-audit",
    "index update": "update-index", "index backup": "backup-index",
    "index restore": "restore-index", "index retention": "index-retention",
    "incidents poll": "poll-incidents", "incidents ack": "incident-ack",
    "incidents unack": "incident-unack", "incidents clear": "incident-clear",
    "finance set": "api-budget", "finance restore": "restore-finance",
    "timer set": "timer-set", "timer check-in": "timer-check-in",
    "timer cancel": "timer-cancel", "timer acknowledge": "timer-acknowledge",
}
DEVICE_MODES = {
    "Edit account folders": {"accounts add", "accounts remove", "accounts link", "accounts unlink"},
    "Local AI source": {"local --folder", "local --disconnect"},
    "Archive watch": {"index watch"},
    "Finance files": {"finance configure"},
    "Working directory consent": {"storage folders add", "storage folders remove", "storage folders context"},
}
CONTROLLER_MODES = {"analytics save": "save-view", "analytics list": "views",
                    "analytics open": "open-view", "analytics remove": "remove-view", "timer wait": "timer-wait"}


def modes(guides):
    """Read the shared CLI's documented command forms without running any."""
    found = set()
    for verb, guide in guides.items():
        for line in guide.splitlines():
            if not line.strip().startswith("agentmeter " + verb + " ") or verb in {"manage", "wait"}:
                # Management is the controller. Wait lists provider selectors.
                continue
            rest = line.strip().split(maxsplit=2)[2]
            if rest.startswith("(health|footprint) "):
                for family in ("health", "footprint"):
                    found.add("storage " + family + " " + rest.split()[1])
                continue
            if verb == "storage" and rest.startswith("folders "):
                found.add("storage folders " + rest.split()[1])
                continue
            if verb == "storage" and rest.startswith("footprint [scan]"):
                found.add("storage footprint scan")
            if verb == "local" and rest.startswith("--"):
                found.add("local " + rest.split()[0])
                continue
            if rest.startswith(("--", "[--", "[filters]", "[same options")):
                continue
            if rest.startswith("["):
                alternatives = rest[1:].split("]", 1)[0].split("|")
            else:
                alternatives = re.sub(r"\[[^]]*]", "", rest).split(" | ")
            for alternative in alternatives:
                match = re.match(r"^\s*([a-z][a-z0-9-]*)(?:\s|$)", alternative)
                if match:
                    found.add(verb + " " + match[1])
    return found


def indexed(items, field):
    rows = {row[field]: row for row in items}
    assert len(rows) == len(items) and all(rows), ("missing or duplicate", field)
    return rows


def report_options(row):
    """Selectors declared by the reporter, grouped by the wire representation."""
    fields = set(row["filters"]) | set(row["bounds"]) | set(row["switches"])
    assert len(fields) == len(row["filters"]) + len(row["bounds"]) + len(row["switches"]), row["name"]
    live = set(row["liveOnlySwitches"])
    assert live <= set(row["switches"]), row["name"]
    if row["name"] == "finance":
        assert live == {"--plan-windows"} and row["permission"] == "costs"
        assert row["switchPermissions"] == {"--plan-windows": ["costs", "insights"]}
        assert "--plan-windows" not in row["unavailableSwitches"]
    elif row["name"] == "timers":
        assert not live and row["permission"] == "timers"
        assert set(row["switchPermissions"]["--details"]) == {"timers", "insights"}
        assert "--timer" in row["filters"] and "--details" in row["switches"]
    else:
        assert live == ({"--sample"} if row["name"] in {"diagnose", "impact live", "disk live"} else set())
        assert not row["switchPermissions"] and "--plan-windows" not in row["switches"]
    if row["name"] in {"impact", "disk"}:
        assert "--details" in row["switches"] and row["permission"] == "insights"
        assert set(row["unavailableSwitches"]) <= {"--details"}
    elif row["name"] == "storage writers":
        assert "--whole-samples" in row["switches"] and row["permission"] == "storage"
        assert set(row["unavailableSwitches"]) <= {"--whole-samples"}
    else:
        assert set(row["unavailableSwitches"]) <= live
    assert all(v.strip() for v in row["unavailableSwitches"].values())
    for bounds in row["bounds"].values():
        assert len(bounds) == 2 and all(type(value) is int for value in bounds) and bounds[0] <= bounds[1], bounds
    for key, options in {"range": ["--since", "--until"], "groups": ["--by"], "metrics": ["--metric"],
                         "limited": ["--limit"], "pairs": ["--before", "--after"],
                         "timeZone": ["--timezone"]}.items():
        if row[key]:
            fields.update(options)
    if row["name"] == "storage writers":
        fields.update({"--filter", "--filter-by"})
    if row["name"] == "finance":
        fields.add("--month")
    assert all(re.fullmatch(r"--[a-z][a-z-]*", key) for key in fields), row["name"]
    forbidden = {"--source", "--host", "--expected-id", "--labels", "--apply", "--path", "--file",
                 "--refresh", "--start", "--scan", "--import", "--clear"}
    assert not fields & forbidden, ("unexpected report selector", row["name"], fields & forbidden)
    return {key[2:] for key in fields}


def review_options(schema, tools, actions, limits):
    """Require a route for each documented switch, including new verb modes.

    Match typed options from the actual catalog first. The explicit mappings
    below cover syntax changes, presentation, controller setup, mutations and
    inputs that require local identity or paths.
    """
    guides = {**schema["engine"], **{key: schema[key] for key in ("fleet", "machines", "report")}}
    flags = {name: set(re.findall(r"--([A-Za-z0-9][A-Za-z0-9_-]*)", guide))
             for name, guide in guides.items()}
    # JSON is the shared CLI renderer. Resource commands share one guide.
    assert guides["diagnose"] == guides["disk"] == guides["impact"]
    remaining = {name: names - {"json"} for name, names in flags.items()}
    selectors = {name: report_options(row) for name, row in tools.items()}

    def route(verbs, switches, destination):
        assert (destination in tools or destination in actions or destination in limits or
                destination in CONTROLLER or destination in CONTROLLER_MODES.values()), destination
        for verb in verbs.split():
            assigned = set(switches.split())
            assert assigned <= flags[verb], ("retired local option", verb, sorted(assigned-flags[verb]))
            remaining[verb] -= assigned

    # The report for a local verb and any named sub-reports share its guide.
    # Keep aliases explicit. A switch on an unrelated tool cannot cover a gap.
    for name, accepted in selectors.items():
        verb = name.split()[0]
        if verb in remaining:
            remaining[verb] -= accepted
        remaining["manage"] -= accepted
    for role in ("query", "analytics"):
        assert selectors[role] == selectors[role + " costs"], ("inconsistent selectors", role)
        assert "model" in selectors[role]
    assert "Inspection size" in limits
    assert tools["doctor"]["permission"] == "insights"
    assert tools["doctor"]["area"] == "Diagnostics" and not selectors["doctor"]
    assert tools["incidents"]["permission"] == "insights", "incident details need insights"
    assert tools["incidents costs"]["permission"] == "costs", "cost incidents require costs"
    assert tools["incidents costs"]["filters"]["--rule"] == ["cost-spike"]
    assert "cost-spike" not in tools["incidents"]["filters"]["--rule"]
    backups = tools["finance backups"]
    assert backups["permission"] == "costs" and backups["limited"], "finance backup visibility"
    assert backups["bounds"]["--offset"] == [0, 1_000_000], "finance backup paging"
    assert "heatmap" in tools["analytics"]["groups"]
    assert {"recent", "running", "waiting", "attention"} <= set(tools["agents"]["groups"])
    assert {"5h", "7d"} <= set(tools["quotas"]["groups"])
    for report in ("impact live", "disk live"):
        assert "tree" in tools[report]["groups"]
        for option, field in (("--sort", "sort"), ("--scope", "liveScopes")):
            assert set(tools[report]["filters"][option]) == set(schema["impact"][field])

    # Enrollment, aggregation and the reporter run on the controller or
    # profile owner. Reporters cannot forward a request to a third machine.
    route("fleet", "windows no-models by host filter limit", "fleet")
    route("days", "days machine fleet", "days")
    # The help text also illustrates timer wait --json as a separate
    # command. Only the mcp invocation itself can advertise MCP flags.
    usage = [line.strip() for line in guides["mcp"].splitlines()
             if line.strip().startswith("agentmeter mcp")]
    assert usage and all(line in {"agentmeter mcp", "agentmeter mcp [--help]", "agentmeter mcp --help"}
                         for line in usage), "MCP only accepts local stdio and help"
    assert remaining["mcp"] <= {"help"}
    if "help" in flags["mcp"]:
        route("mcp", "help", "mcp")
    route("privacy", "machine", "fleet")
    route("privacy", "inspect watch samples", "doctor")
    route("doctor update", "machine", "fleet")
    route("doctor update", "inspect", "doctor")
    route("doctor", "privacy", "doctor")
    route("doctor update", "refresh tool", "Version catalog refresh")
    route("update", "all", "Version catalog refresh")
    route("doctor update", "defer restore", "Update display preferences")
    route("doctor", "version apply", "Update display preferences")
    route("update", "version sha256 apply history resume discard", "Software installation")
    route("update", "start review", "update-tool")
    route("timer", "fleet machine", "fleet")
    route("timer", "name", "Private labels")
    route("timer manage", "heartbeat watch provider window above at-least", "timer-set")
    route("timer", "timeout wait any", "timer-wait")
    route("manage", "any details timeout", "timer-wait")
    route("power", "machine fleet", "fleet")
    route("power", "since until at details", "impact")
    route("power", "sample", "impact live")
    route("machines", "name folder compact", "machines")
    route("report", "name tokens details snapshot models history folder every", "report")
    if "phone" in schema["commands"]:  # Qt omits advertisement on the headless reporter.
        route("report", "announce", "report")
    route("manage", "dashboard selected host group tag limit apply since until source expected-id by filter-by filter metric csv "
          "month enrollment-revision revision request id channel role tags sync allow hours manifest", "manage")
    route("discover", "seconds", "Discovery")
    route("wait manage", "below timeout", "quotas")
    route("manage", "window", "quotas")
    route("manage", "recipient pin expected sensitive-access ai-connections notifications", "Private alert review")
    route("glance", "catalog fleet format interval machine preset samples watch", "glance")
    assert "agentmeter manage wait HOST ACCOUNT_ID" in guides["manage"]
    route("wait quotas", "window", "quotas")
    route("local", "disconnect folder", "Local AI source")
    route("local", "status", "local")
    route("savings analytics incidents", "fleet", "fleet")
    route("analytics", "machine", "machines")
    # These three are already filters on the controller's synchronized
    # analytics --fleet data. The local archive rejects them in local mode.
    route("analytics", "unassigned-account unassigned-model unassigned-session", "fleet")
    route("incidents", "host", "machines")
    route("analytics", "replace", "save-view")
    route("analytics", "apply", "remove-view")

    # Alternate selector names, fixed read formats and local rendering.
    route("agents", "view compact", "agents")
    route("agents", "filter", "Private labels")
    route("analytics storage", "labels", "Private labels")
    route("query analytics", "exact-model", "Private labels")  # --model takes the masked exact ID.
    assert {name for name, item in tools.items() if item["csv"]} == {
        "analytics", "analytics costs", "storage", "storage writers"}
    route("analytics", "compact csv compare heatmap", "analytics")
    route("finance", "compact panel", "finance")
    route("incidents", "display", "incidents")
    route("lab", "details", "lab")
    route("savings", "cached", "savings")
    route("storage", "compact csv", "storage")
    route("summary", "compact", "summary")
    route("tree", "compact details", "tree")
    for report in ("impact", "disk"):
        route(report, "compact", report)
        route(report, "tree", report + " live")
        route(report, "sample", "Diagnostic sample")
    remaining["diagnose"] = remaining["impact"] | remaining["disk"]

    # Updating the archive, changing monitoring and scanning folders have
    # separate reviewed operations. Their limits are enforced on the reporter.
    route("-q accounts agents alerts brief claude helpers history resets savings summary tokens", "scan", "update-index")
    route("finance", "api-budget apply", "api-budget")
    route("finance", "source", "manage")
    for goal in ("kwh-budget", "electricity-budget", "local-budget"):
        route("finance", goal, goal)
    route("finance", "kwh-usd", "power-rate")
    route("finance", "idle-watts load-watts", "power-calibration")
    route("finance", "hardware-usd from months share", "hardware-cost")
    route("finance", "file history revision", "Finance files")
    route("finance", "apply revision", "restore-finance")
    route("incidents", "cooldown", "poll-incidents")
    route("incidents", "for", "incident-ack")
    route("index", "budget-ms", "update-index")
    route("index", "interval count", "Archive watch")
    route("index", "apply backup", "restore-index")
    route("index", "apply backup-first days revision", "index-retention")
    route("storage", "alias path working-directory", "Working directory consent")
    route("storage", "import", "Import local drive files")
    route("storage", "clear", "health-clear")
    route("storage", "refresh", "health-refresh")
    route("storage", "seconds start", "disk-audit")
    route("storage", "all budget-ms", "folders-scan")
    route("storage", "id budget-ms", "folder-scan")
    route("storage", "every-hours id", "folder-schedule")
    route("storage", "apply weekly-tb", "write-budget")
    gaps = {name: sorted(values) for name, values in remaining.items() if values}
    assert not gaps, ("local options need a managed route or concrete boundary", gaps)
    return sum(len(values) for values in flags.values())


def validate(schema, catalog, denied):
    assert catalog["action"] == denied["action"] == "tools"
    assert denied["host"] == "fixture" and denied["machineID"] is None
    for view in (catalog, denied):
        assert view["enrolled"] is False and view["controlRoute"] is False and view["reason"]
    tools = indexed(catalog["tools"], "name")
    blocked = indexed(denied["tools"], "name")
    assert tools and blocked.keys() == tools.keys()
    limits = indexed(catalog["unsupported"], "name")
    for item in limits.values():
        assert item["area"] and item["page"] and item["reason"].strip(), item["name"]
    commands = set(schema["commands"])
    assert set(schema["engine"]) <= commands and CONTROLLER <= commands
    assert CONTROLLER.isdisjoint(tools), "A reporter cannot forward a second controller session"
    accessibility = limits["Display accessibility"]
    assert accessibility["area"] == "Settings"
    assert "local and selected-machine views" in accessibility["reason"] and "never sent" in accessibility["reason"]
    for verb in commands:
        if verb in REQUIREMENTS:
            assert REQUIREMENTS[verb] in limits, ("missing device requirement", verb)
            if verb not in ALIASES:
                continue
        if verb not in CONTROLLER:
            assert ALIASES.get(verb, verb) in tools, ("missing Fleet route", verb)
    for name, report in tools.items():
        assert report["access"] == "unknown" and blocked[name]["access"] == "blocked", name
        assert report["arguments"] == name.split(), name
        assert report["permission"] in {"insights", "storage", "costs", "timers"}, name
        for key in ("title", "area", "page", "description", "displayType"):
            assert report[key].strip(), (name, key)
        for field in ("groups", "metrics"):
            assert len(report[field]) == len(set(report[field])), (name, field)
        for field in ("csv", "pairs", "timeZone", "range", "limited"):
            assert type(report[field]) is bool, (name, field)
        filters = report["filters"]
        assert isinstance(filters, dict)
        for field in ("filters", "bounds", "switches", "timeZone", "range", "limited", "pairs", "groups",
                      "metrics", "liveOnlySwitches", "unavailableSwitches", "switchPermissions", "csv"):
            assert report[field] == blocked[name][field], (name, field)
        for flag, choices in filters.items():
            assert re.fullmatch(r"--[a-z][a-z-]*", flag), (name, flag)
            assert isinstance(choices, list) and len(choices) == len(set(choices)), (name, flag)
            assert all(isinstance(v, str) and v.strip() for v in choices), (name, flag)
    for family in ("query", "analytics"):
        plain, money = tools[family], tools[family + " costs"]
        assert plain["permission"] == "insights" and money["permission"] == "costs"
        assert money["metrics"] == ["api-microusd"] and "api-microusd" not in plain["metrics"]
        local = set(schema["query"]["metrics"])
        if family == "analytics":
            local.add("span-seconds")
        managed = set(plain["metrics"] + money["metrics"])
        assert managed == local, ("metric divergence", family, sorted(managed ^ local))
        assert set(plain["groups"]) == set(money["groups"]), ("cost groups", family)
        assert plain["filters"] == money["filters"], ("cost filters", family)
        expected = {"--account", "--session", "--helper", "--provider", "--model"}
        expected.update({"--left", "--right"} if family == "query" else
                        {"--agent", "--project", "--task", "--hour", "--weekday"})
        missing = expected - plain["filters"].keys()
        assert not missing, ("missing managed filters", family, sorted(missing))
    assert set(tools["lab compare"]["filters"]["--vary"]) == {"runtime", "model"}
    assert set(tools["query"]["groups"]) == set(schema["query"]["groups"])
    for name in ("storage writers", "storage health", "storage folders", "storage footprint", "storage budget"):
        assert tools[name]["permission"] == "storage", name
    actions = indexed(catalog["actions"], "name")
    assert actions == indexed(denied["actions"], "name")
    assert actions.keys() == set().union(*OPERATIONS.values()), actions.keys()
    assert actions.keys().isdisjoint(tools.keys())
    for scope, group in OPERATIONS.items():
        for name in group:
            row = actions[name]
            assert row["required"] == scope and row["description"].strip(), name
            required = sorted({scope} | ADDITIONAL_SCOPES.get(scope, set()))
            money = ["costs", "costs-control"] if scope == "incident-control" else []
            assert row["requiresAll"] == required, (name, required)
            assert row["requiresForCosts"] == money, (name, money)
            if scope == "timer-control":
                assert row["requiresForConditions"] == ["insights"], name
            assert row["requiresPreview"] is True and row["eligibleRole"] is False, name
            assert re.search(r"\b" + re.escape(name) + r"\b", schema["engine"]["manage"]), ("help", name)
    for form in ("folders-scan [MILLISECONDS]", "folder-scan FOLDER_ID [MILLISECONDS]",
                 "poll-incidents [SECONDS]", "incident-ack ID [SECONDS]", "update-index [MILLISECONDS]",
                 "index-retention DAYS|all", "restore-index BACKUP_ID", "restore-finance BACKUP_ID",
                 "hardware-cost USD MONTHS YYYY-MM [PERCENT]", "hardware-cost off"):
        assert form in schema["engine"]["manage"], ("missing action options", form)
    declared = modes(schema["engine"])
    routed = set(tools) | set(REPORT_MODES) | set(ACTION_MODES) | set(CONTROLLER_MODES)
    assert set(REPORT_MODES.values()) <= tools.keys()
    assert set(ACTION_MODES.values()) <= actions.keys()
    for action in CONTROLLER_MODES.values():
        assert f"agentmeter manage {action} " in schema["engine"]["manage"], ("controller help", action)
    for requirement, names in DEVICE_MODES.items():
        assert requirement in limits, ("explain device requirement", requirement)
        routed.update(names)
    assert declared <= routed, ("local mode needs Fleet route", sorted(declared-routed))
    named = set(REPORT_MODES) | set(ACTION_MODES) | set(CONTROLLER_MODES) | set().union(*DEVICE_MODES.values())
    assert named <= declared, ("undocumented local mode", sorted(named-declared))
    assert {"Import local drive files", "Live provider check", "Saved analytics views"} <= limits.keys()
    assert limits.keys().isdisjoint({"Quota wait", "Hardware cost inputs"})
    return tools, actions, limits, review_options(schema, tools, actions, limits)


def check(cli):
    with tempfile.TemporaryDirectory(prefix="AgentMeter Fleet inventory ") as tmp:
        home = Path(tmp).resolve()
        (home / ".agentmeter-test").touch()
        env = dict(os.environ)
        for key in ("AGENTMETER_TEST_HOME", "HOME", "CFFIXED_USER_HOME", "XDG_CONFIG_HOME", "XDG_DATA_HOME"):
            env[key] = str(home)
        for key in ("CLAUDE_CONFIG_DIR", "CODEX_HOME", "DISPLAY", "WAYLAND_DISPLAY"):
            env.pop(key, None)

        def call(*args, expected=0):
            output = [] if "--csv" in args else ["--json"]
            done = subprocess.run([cli, *args, *output], cwd=home, env=env,
                                  stdin=subprocess.DEVNULL, capture_output=True, timeout=30)
            assert done.returncode == expected, (cli.name, args, done.returncode, done.stderr[:160])
            if expected:
                assert not done.stdout and done.stderr.strip(), args
                return None
            assert str(home).encode() not in done.stdout
            return json.loads(done.stdout)

        def fresh(phase):
            status = call("index", "status")
            assert status.get("testProfile") is True and status["exists"] is False, phase

        fresh("before")
        # Glance composes saved local and permitted remote evidence on the
        # viewer. An empty profile cannot contact or synthesize a reporter.
        for args, scope in [((), "local"), (("--machine", "fixture"), "machine"), (("--fleet",), "fleet")]:
            glance = call("glance", *args)
            assert (glance["scope"], glance["source"], glance["state"]) == (scope, "cached", "unavailable")
            assert not glance["metrics"] and not glance["quotas"]
        fresh("after cached widgets")
        schema = call("help")
        assert schema["commands"] == call("help", "--compact")["commands"]
        assert schema["engine"]["mcp"] == call("help", "mcp")["help"]
        info = call("manage", "tools")
        denied = call("manage", "tools", "fixture")
        tools, actions, limits, options = validate(schema, info, denied)
        assert not call("manage", "views")["rows"]
        call("manage", "save-view", "weekly", "fixture", "storage", "writers", expected=2)
        call("manage", "open-view", "weekly", expected=2)
        call("manage", "open-view", "weekly", "--csv", expected=2)
        call("manage", "remove-view", "weekly", expected=2)
        assert not call("manage", "views", "--host", "fixture")["rows"]
        call("manage", "wait", "fixture", "a"*32, "--window", "5h", "--below", "50", "--timeout", "0", expected=1)
        call("manage", "inspect", "fixture", "finance", "backups", "--offset", "1000000", "--limit", "100",
             "--source", "cached", expected=2)
        call("manage", "inspect", "fixture", "finance", "--plan-windows", "--source", "cached", expected=2)
        for report in tools.values():
            # A missing grant must never trigger a fallback to the
            # controller's own history or an implicit live request.
            args = list(report["arguments"])
            if report.get("pairs"):
                args.extend(["--before", "1.2", "--after", "1.3"])
            call("manage", "inspect", "fixture", *args, "--source", "cached", expected=2)
            if report["csv"]:
                call("manage", "inspect", "fixture", *args, "--csv", "--source", "cached", expected=2)
        fresh("after")
        print(f"PASS {cli.name} | {len(tools)} typed reports | {len(actions)} explicit changes | "
              f"{len(limits)} device requirements | {options} documented switches by verb | no enrolled target")
        return tools, actions, limits


def compare(reference, other):
    for category, left, right in zip(("reports", "actions", "requirements"), reference, other):
        assert left.keys() == right.keys(), ("different Fleet " + category, sorted(left.keys() ^ right.keys()))
        for name, expected in left.items():
            found = right[name]
            keys = expected.keys() | found.keys()
            changed = sorted(k for k in keys if k not in expected or k not in found or expected[k] != found[k])
            assert not changed, ("Fleet catalogs differ", category, name, changed)


if __name__ == "__main__":
    if not __debug__ or len(sys.argv) < 2:
        raise SystemExit("Run with assertions enabled: python Tests/fleet_coverage.py CLI [CLI ...]")
    reference = check(Path(sys.argv[1]).resolve(strict=True))
    for arg in sys.argv[2:]:
        compare(reference, check(Path(arg).resolve(strict=True)))
