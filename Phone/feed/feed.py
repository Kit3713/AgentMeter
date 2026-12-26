#!/usr/bin/env python3
"""The one private document the phone apps read (../SPEC.md).

Runs beside the AI speed monitor. Model speeds come from the monitor on this machine, so they stay live when the Mac
sleeps. Limits, savings, agents and the other machines come from the Mac, which leaves mac.json here every minute.
Only the addresses in POCKET_ALLOW may read it: the machine that publishes it on the private network.
"""
import glob, json, os, time, urllib.request
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

HOME = os.path.dirname(os.path.abspath(__file__))
MONITOR = os.environ.get("POCKET_MONITOR", "http://127.0.0.1:8099/api/state")
REPORTS = os.path.expanduser(os.environ.get("POCKET_REPORTS", "~/agentmeter-reports"))
ALLOW = set(os.environ.get("POCKET_ALLOW", "127.0.0.1").split(","))


def num(v):
    return v if isinstance(v, (int, float)) and not isinstance(v, bool) and v == v and abs(v) != float("inf") else None


def models(state, now):
    rows = []
    for h in state.get("hosts", []):
        seen = num(h.get("seen_ago"))
        busy = seen is not None and seen < 60 and (h.get("phase", "idle") != "idle" or bool(h.get("recent_n")))
        week = (h.get("periods") or {}).get("week")
        if not busy and week and not any(week): continue
        temp = num((h.get("mem") or {}).get("gpu_temp"))
        speed = next((x for x in (num(h.get("live_write")), num(h.get("last_write"))) if x), None)
        rows.append({"name": str(h.get("name", "")), "detail": str(h.get("model") or ""), "speed": speed, "busy": busy, "tempC": temp,
                     "hot": temp is not None and temp >= (num(h.get("hot")) or 80), "seen": None if seen is None else int(now - seen)})
    return rows


def machine(r):
    return {"name": r["id"], "cpu": num(r.get("aiCPUPercent")), "mem": num(r.get("aiMemoryBytes")), "seen": int(r["timestamp"])}


def document():
    now = time.time()
    doc = {"v": 1, "now": int(now)}
    try:
        with urllib.request.urlopen(MONITOR, timeout=4) as response:
            doc["models"] = models(json.load(response), now)
    except Exception: doc["models"] = None
    machines = {}
    try:
        with open(HOME + "/mac.json") as handle: mac = json.load(handle)
        for k in ("mac", "limits", "savings"): doc[k] = mac.get(k)
        for m in mac.get("machines") or []: machines[m["name"]] = m
    except (OSError, ValueError, KeyError, TypeError, AttributeError): pass
    for path in glob.glob(REPORTS + "/*.agentmeter.json"):
        try:
            with open(path) as handle: m = machine(json.load(handle))
        except (OSError, ValueError, KeyError, TypeError): continue
        if m["seen"] >= (machines.get(m["name"], {}).get("seen") or 0): machines[m["name"]] = m
    doc["machines"] = list(machines.values()) or None
    return doc


class H(BaseHTTPRequestHandler):
    timeout = 10
    def log_message(self, *a): pass
    def do_GET(self):
        ok = self.client_address[0] in ALLOW
        code = 403 if not ok else 200 if self.path == "/feed.json" else 404
        body = json.dumps(document() if code == 200 else {}).encode()
        self.send_response(code)
        for k, v in (("Content-Type", "application/json"), ("Cache-Control", "no-store"), ("Content-Length", str(len(body)))): self.send_header(k, v)
        self.end_headers(); self.wfile.write(body)


if __name__ == "__main__":
    ThreadingHTTPServer((os.environ.get("POCKET_BIND", "127.0.0.1"), int(os.environ.get("POCKET_PORT", "8097"))), H).serve_forever()
