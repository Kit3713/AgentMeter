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
ALIASES = {"--json": "summary", "-q": "summary", "index": "index status", "wait": "quotas"}
CONTROLLER = {"report", "fleet", "machines", "manage"}
REQUIREMENTS = {"phone": "Phone pairing and status line", "statusline": "Phone pairing and status line",
                "discover": "Discovery", "wait": "Quota wait"}
# Validate both halves of mixed report / operator features. Keep actions
# distinct from inspection even if they appear on the same local page.
OPERATIONS = {
    "configuration": {"interval"}, "maintenance": {"suspend", "resume"},
    "runtime": {"load", "unload"}, "update": {"activate"},
    "storage-control": {"write-budget", "health-schedule", "footprint-schedule",
                        "health-refresh", "footprint-scan", "folders-scan", "folder-schedule", "disk-audit"},
    "costs-control": {"api-budget", "power-rate"},
    "index-control": {"update-index", "backup-index"},
    "incident-control": {"poll-incidents", "incident-ack", "incident-unack", "incident-clear"},
}

# Explicit subcommand counterparts. Direct reports (e.g. lab devices) are
# discovered by their own names. These mappings cannot authorize a command.
REPORT_MODES = {"lab summary": "lab", "incidents list": "incidents", "local --status": "local",
                "storage folders list": "storage folders", "storage folders history": "storage folders"}
ACTION_MODES = {
    "storage health schedule": "health-schedule", "storage footprint schedule": "footprint-schedule",
    "storage footprint scan": "footprint-scan", "storage folders scan": "folders-scan",
    "storage folders schedule": "folder-schedule", "storage audit": "disk-audit",
    "index update": "update-index", "index backup": "backup-index",
    "incidents poll": "poll-incidents", "incidents ack": "incident-ack",
    "incidents unack": "incident-unack", "incidents clear": "incident-clear",
    "finance set": "api-budget",
}
DEVICE_MODES = {
    "Edit account folders": {"accounts add", "accounts remove", "accounts link", "accounts unlink"},
    "Local AI source": {"local --folder", "local --disconnect"},
    "Archive watch": {"index watch"}, "Archive files": {"index retention", "index restore"},
    "Finance files": {"finance backups", "finance configure", "finance restore"},
    "Working directory consent": {"storage folders add", "storage folders remove", "storage folders context"},
}
CONTROLLER_MODES = {"analytics save": "save-view", "analytics list": "views",
                    "analytics open": "open-view", "analytics remove": "remove-view"}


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
        assert report["permission"] in {"insights", "storage", "costs"}, name
        for key in ("title", "area", "page", "description", "displayType"):
            assert report[key].strip(), (name, key)
        for field in ("groups", "metrics"):
            assert len(report[field]) == len(set(report[field])), (name, field)
        filters = report["filters"]
        assert isinstance(filters, dict) and blocked[name]["filters"] == filters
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
        assert set(plain["metrics"] + money["metrics"]) == local
        assert set(plain["groups"]) == set(money["groups"])
        assert plain["filters"] == money["filters"]
        assert {"--account", "--session", "--helper", "--provider", "--model"} <= plain["filters"].keys()
    assert {"--left", "--right"} <= tools["query"]["filters"].keys()
    assert {"--agent", "--project", "--task", "--hour", "--weekday"} <= tools["analytics"]["filters"].keys()
    assert set(tools["lab compare"]["filters"]["--vary"]) == {"runtime", "model"}
    assert set(tools["query"]["groups"]) == set(schema["query"]["groups"])
    for name in ("storage writers", "storage health", "storage folders", "storage footprint", "storage budget"):
        assert tools[name]["permission"] == "storage", name
    actions = indexed(catalog["actions"], "name")
    assert actions.keys() == set().union(*OPERATIONS.values()), actions.keys()
    assert actions.keys().isdisjoint(tools.keys())
    for scope, group in OPERATIONS.items():
        for name in group:
            row = actions[name]
            assert row["required"] == scope and row["description"].strip(), name
            assert row["requiresPreview"] is True and row["eligibleRole"] is False, name
            assert re.search(r"\b" + re.escape(name) + r"\b", schema["engine"]["manage"]), ("help", name)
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
    assert {"Hardware cost inputs", "Import local drive files",
            "Live provider check", "Saved analytics views"} <= limits.keys()
    return tools, actions, limits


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
            done = subprocess.run([cli, *args, "--json"], cwd=home, env=env,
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
        schema = call("help")
        assert schema["commands"] == call("help", "--compact")["commands"]
        info = call("manage", "tools")
        denied = call("manage", "tools", "fixture")
        tools, actions, limits = validate(schema, info, denied)
        assert not call("manage", "views")["rows"]
        call("manage", "save-view", "weekly", "fixture", "storage", "writers", expected=2)
        call("manage", "open-view", "weekly", expected=2)
        call("manage", "remove-view", "weekly", expected=2)
        assert not call("manage", "views", "--host", "fixture")["rows"]
        for report in tools.values():
            # A missing grant must never trigger a fallback to the
            # controller's own history or an implicit live request.
            args = list(report["arguments"])
            if report.get("pairs"):
                args.extend(["--before", "1.2", "--after", "1.3"])
            call("manage", "inspect", "fixture", *args, "--source", "cached", expected=2)
        fresh("after")
        print(f"PASS {cli.name} | {len(tools)} typed reports | {len(actions)} explicit changes | "
              f"{len(limits)} device requirements | no enrolled target")
        return tools, actions, limits


if __name__ == "__main__":
    if not __debug__ or len(sys.argv) < 2:
        raise SystemExit("Run with assertions enabled: python Tests/fleet_coverage.py CLI [CLI ...]")
    reference = check(Path(sys.argv[1]).resolve(strict=True))
    for arg in sys.argv[2:]:
        assert check(Path(arg).resolve(strict=True)) == reference, "Clients expose different Fleet tools"
