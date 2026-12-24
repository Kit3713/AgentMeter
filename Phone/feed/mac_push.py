#!/usr/bin/env python3
"""Mac side: what AgentMeter knows, written to feed/mac.json on the machine that serves the feed. Every minute, by launchd.

Usage: mac_push.py [--titles] [ssh-host]      Without a host it prints the document.
Session titles can reveal what you are working on, so the phone shows only the tool name unless you pass --titles.
"""
import glob, json, os, subprocess, sys, time

A = os.path.expanduser("~/.local/bin/agentmeter")
def ask(*args): return json.loads(subprocess.run([A, *args, "--json"], capture_output=True, timeout=40, check=True).stdout)


def limits(d, now):
    rows, keys = [], d.get("providers") or []
    today = d.get("today") or []
    for i in sorted({l["provider"] for l in d.get("limits", [])}):
        wins, plan = [], None
        for l in sorted((l for l in d["limits"] if l["provider"] == i and l["reset"] > now), key=lambda l: l["minutes"]):
            plan = l.get("weeklyOnlyPlan") or plan
            wins.append({"label": "5h" if l["minutes"] == 300 else "7d", "left": 100 - l["used"], "reset": l["reset"]})
        t = today[i] if i < len(today) else None
        total = sum(t.get(k) or 0 for k in ("fresh", "cached", "output")) if isinstance(t, dict) else None
        if wins: rows.append({"name": str(keys[i]) if i < len(keys) else "Service %d" % i, "plan": plan, "tokensToday": total, "windows": wins})
    return rows


def titles():
    """Session names as the Claude apps show them, by the end of the session id (AgentMeter's own key)."""
    found = {}
    for path in glob.glob(os.path.expanduser("~/.claude/sessions/*.json")):
        try: d = json.load(open(path)); found["CC-" + d["sessionId"][-10:]] = d["name"]
        except (OSError, ValueError, KeyError, TypeError): pass
    return found


def machines(now):
    rows = [{"name": m["id"], "cpu": m.get("aiCPUPercent"), "mem": m.get("aiMemoryBytes"), "seen": m["timestamp"]} for m in ask("machines")["machines"]]
    try:
        i = ask("impact"); rows.insert(0, {"name": "Mac", "cpu": i["load"].get("cpuPercent"), "mem": i["load"].get("memory"), "seen": int(now - i.get("ageSeconds", 0))})
    except Exception as e: print("no load", type(e).__name__, file=sys.stderr)
    return rows


def savings(now):
    s = ask("savings")
    p = s["periods"]
    names = sorted(p[0]["cost"], key=lambda n: -p[-1]["cost"][n])
    return {"seen": now, "periods": [x["period"].replace("All recorded", "All") for x in p], "tokens": [x["total"] for x in p],
            "rows": [{"name": n.replace("Claude ", ""), "usd": [round(x["cost"][n], 2) for x in p]} for n in names]}


def main():
    now, show = int(time.time()), "--titles" in sys.argv[1:]
    host = next((a for a in sys.argv[1:] if a != "--titles"), None)
    if host and host.startswith("-"): sys.exit(__doc__)
    d = ask(); d = d.get("meter", d)
    ag, names, services = ask("agents"), titles() if show else {}, d.get("providers") or []
    def service(s): return services[s["provider"]] if s.get("provider", 99) < len(services) else "Session"
    doc = {"mac": {"seen": d["updated"], "tokensToday": d.get("totalToday"), "activeAgents": ag.get("estimatedAgents"),
                   "agents": [{"title": str(names.get(s["id"]) or service(s))[:80], "busy": bool(s.get("running", s.get("busy")))}
                              for s in ag.get("sessions", []) if service(s) != "Local models"][:12]}, "limits": limits(d, now)}
    for key, f in (("savings", lambda: savings(d["updated"])), ("machines", lambda: machines(now))):
        try: doc[key] = f()
        except Exception as e: print("no", key, type(e).__name__, file=sys.stderr)
    text = json.dumps(doc)
    if not host: return print(text)
    subprocess.run(["ssh", "-o", "BatchMode=yes", "-o", "ConnectTimeout=5", host,
                    "cat > ai-pocket/mac.json.part && mv -f ai-pocket/mac.json.part ai-pocket/mac.json"], input=text.encode(), timeout=30, check=True)


main()
