"""Compare packaged quota and plan estimates against synthetic percentage readings.

Run with one or more native or Qt CLI paths. Only the marked disposable profile
is used. No provider executables, sign-in flows, live sampling or network calls.
"""
from contextlib import closing
import datetime as dt
import json
import math
import os
from pathlib import Path
import sqlite3
import subprocess
import sys
import tempfile
import time


FIVE, WEEK = 300, 10080
KEYS = ["CX", "CC", "AGG", "AGC", "GR", "P00", "P01", "LOCAL"]
PROFILES = {
    "CX": (0, ".codex/sessions"), "CC": (1, ".claude/projects"),
    "AGG": (2, ".gemini/antigravity-cli/conversations"),
    "AGC": (3, ".gemini/antigravity-cli/conversations"),
    "P00": (0, "secondary/sessions"), "P01": (1, "secondary/projects"),
}
CANARY = "private-fixture-text-must-never-appear"


def cli(program, home):
    # Preserve the packaged runtime's loader paths, excluding provider and
    # credential environment variables even when the caller is signed in.
    keep = {"PATH", "PATHEXT", "SYSTEMROOT", "WINDIR", "COMSPEC", "LANG",
            "LD_LIBRARY_PATH", "DYLD_LIBRARY_PATH", "DYLD_FRAMEWORK_PATH"}
    env = {k: v for k, v in os.environ.items() if k.upper() in keep}
    for key in ("HOME", "CFFIXED_USER_HOME", "USERPROFILE", "LOCALAPPDATA", "APPDATA",
                "XDG_CONFIG_HOME", "XDG_DATA_HOME", "XDG_CACHE_HOME", "TMPDIR", "TMP", "TEMP",
                "AGENTMETER_TEST_HOME"):
        env[key] = str(home)
    env["TZ"] = "UTC"

    def call(*args, status=0, text=False, payload=None):
        command = [program, *args] + ([] if text else ["--json"])
        reply = subprocess.run(command, cwd=home, env=env, timeout=30, capture_output=True,
                               input=b"" if payload is None else json.dumps(payload).encode())
        if reply.returncode != status:
            raise AssertionError((program.name, args, "exit", reply.returncode, "expected", status))
        assert CANARY.encode() not in reply.stdout + reply.stderr
        assert home.name.encode() not in reply.stdout
        if status:
            assert not reply.stdout and reply.stderr.strip(), args
            return None
        return reply.stdout.decode("utf-8") if text else json.loads(reply.stdout)

    call("index", "status", status=2)
    (home / ".agentmeter-test").touch(mode=0o600, exist_ok=False)
    info = call("index", "status")
    if info.get("testProfile") is not True or info.get("exists") is not False:
        raise RuntimeError("Refusing to write outside an empty, isolated AgentMeter profile")
    return call


def codex_log(folder, points, weekly_only=False):
    """Use the actual event parser, including the explicit weekly-only signal."""
    with (folder / "rollout-synthetic.jsonl").open("x", encoding="utf-8") as stream:
        for stamp, minutes, used, reset in points:
            primary = dict(window_minutes=minutes, used_percent=used, resets_at=reset)
            rates = dict(primary=primary, limit_id="codex")
            if weekly_only:
                rates.update(secondary=None, plan_type="promax")
            date = dt.datetime.fromtimestamp(stamp, dt.timezone.utc).isoformat()
            event = dict(type="event_msg", timestamp=date, payload=dict(
                type="token_count", rate_limits=rates, ignored=CANARY))
            stream.write(json.dumps(event) + "\n")


def seed(call, home, t):
    for _, folder in PROFILES.values():
        (home / folder).mkdir(parents=True, exist_ok=True, mode=0o700)

    def points(minutes, pct, reset, span=1800):
        return [(t - span, minutes, pct[0], t + reset), (t - span // 2, minutes, pct[1], t + reset),
                (t, minutes, pct[2], t + reset)]

    # An older, much steeper rate must not distort a sufficient recent run.
    cx = [(t - 5400, FIVE, 3, t + 9600)] + points(FIVE, [30, 40, 50], 9600)
    cx += points(WEEK, [10, 10.125, 10.25], 7200, 14400)
    secondary = [(t - 14400, WEEK, 10, t + 200000)] + points(WEEK, [49, 51, 53], 200000, 7200)
    codex_log(home / PROFILES["CX"][1], sorted(cx))
    codex_log(home / PROFILES["P00"][1], secondary, weekly_only=True)
    indexed = call("index", "update", "--budget-ms", "10000")
    assert indexed["testProfile"] and indexed["events"] == 0 and not indexed["partial"]
    archive = home / "data/activity.sqlite"
    if not archive.is_file() or archive.is_symlink() or archive.resolve().parent != home / "data":
        raise RuntimeError("Expected the archive created inside the fixture")
    with closing(sqlite3.connect(archive.as_uri() + "?mode=rw", uri=True)) as db, db:
        # Resolve every profile by kind and full folder. Database IDs are
        # independent of provider indexes. AGG and AGC share a directory.
        paths = {(kind, (home / folder).resolve()): key for key, (kind, folder) in PROFILES.items()}
        ids = {}
        for number, identity in db.execute("SELECT id, identity FROM profiles"):
            kind, raw = identity.split("|", 1)
            raw = raw.replace("\\", "/")
            path = home / raw[2:] if raw.startswith("~/") else Path(raw)
            key = paths.get((int(kind), path.resolve()))
            if key:
                assert key not in ids, ("duplicate profile", key)
                ids[key] = number
        assert ids.keys() == PROFILES.keys(), ("missing profile", PROFILES.keys() - ids.keys())
        for key, expected in (("CX", cx), ("P00", secondary)):
            recorded = db.execute("SELECT data FROM quota_samples WHERE src=?", (ids[key],))
            rows = [json.loads(data) for data, in recorded]
            assert all(row["profileKey"] == key for row in rows), key
            assert sorted((r["time"], r["minutes"], r["used"], r["reset"]) for r in rows) == sorted(expected), key

        def insert(key, history, profile=None):
            for stamp, minutes, used, reset in history:
                data = dict(provider=KEYS.index(key), minutes=minutes, used=used, time=stamp,
                            reset=reset, profileKey=profile or key)
                db.execute("INSERT INTO quota_samples(src,minutes,t,data) VALUES(?,?,?,?)",
                           (ids[key], minutes, stamp, json.dumps(data)))

        # Status-line and agy windows use the same archived Sample records.
        insert("CC", points(FIVE, [60, 60.5, 61], 1200) + [(t, WEEK, 100, t + 86400)])
        insert("P01", points(FIVE, [12.5, 12.5, 12.5], 1200))
        insert("AGG", points(FIVE, [30, 60, 90], 12600) + [(t - 700, WEEK, 12, t + 7200)])
        insert("AGC", [(t - 1800, FIVE, 4, t - 800), (t, FIVE, 65, t + 12600),
                       (t - 85, WEEK, 97, t - 30)])
        # Never accept a newer sample that belongs to a different profile.
        insert("P00", [(t + 1, FIVE, 94, t + 9600)], profile="CX")
        insert("CC", [(t + 1, FIVE, 98, t + 1200)], profile="P01")
    return archive


def indexed_windows(report):
    rows = {(row["account"], row["minutes"]): row for row in report["windows"]}
    assert len(rows) == len(report["windows"]), "duplicate quota window"
    return rows


def pace(row, state, used, observed, reset, *, start=None, span=0, rate=None, seconds=None):
    key = (row["account"], row["minutes"])
    assert row["state"] == "fresh" and row["observed"] == observed and row["reset"] == reset, key
    assert row["usedPct"] == used and row["remainingPct"] == 100 - used, key
    kind = PROFILES[key[0]][0]
    assert row["source"] == ("Codex session", "Claude status line", "agy usage", "agy usage")[kind], key
    data = row.get("pace")
    assert isinstance(data, dict) and data["state"] == state, (key, "expected", state, "got", data)
    assert data["minutes"] == row["minutes"] and data["asOf"] == observed and data["reset"] == reset, key
    assert data["usedPct"] == used, key
    if start is not None:
        assert data["startUsedPct"] == start and data["from"] == observed - span, (key, data)
        assert data["samples"] == 3, (key, data)
    else:
        assert data["samples"] == 1 and data["from"] == observed and data["startUsedPct"] == used, key
    deadline = min(reset, observed + (600 if kind in (2, 3) else 1800))
    assert row["validUntil"] == deadline, (key, "measurement expiry")
    if seconds is not None:
        assert math.isclose(data["pointsPerHour"], rate, abs_tol=1e-6), (key, data)
        assert data["remainingSeconds"] == seconds, (key, data)
        assert (observed + seconds < reset) == (state == "projected"), key
        deadline = min(deadline, observed + seconds)
    else:
        assert "remainingSeconds" not in data and "pointsPerHour" not in data, key
    assert data["validUntil"] == deadline, (key, data)
    display = row["paceDisplay"]
    assert display["title"].strip() and display["detail"].strip(), key
    assert display["asOf"] == observed and display["validUntil"] == deadline, (key, display)
    assert "secondsBeforeReset" not in data, "the derived display gap must stay off the pace wire"
    if state == "projected":
        assert display["secondsBeforeReset"] == reset - observed - seconds, key
        assert "before reset" in display["detail"], key
    else:
        assert "secondsBeforeReset" not in display, key


def no_estimate(row, state):
    assert row["state"] == state and row.get("usedPct") is None and row.get("remainingPct") is None, row
    assert row.get("pace") is None and row.get("paceDisplay") is None, row


def check_plans(call, home, windows):
    config = home / ".agentmeter/finance.json"
    config.parent.mkdir(exist_ok=True, mode=0o700)
    plans = [dict(id="plan-" + key.lower(), accounts=[key], monthlyCents=1000) for key in PROFILES]
    config.write_text(json.dumps(dict(schema=1, plans=plans)), encoding="utf-8")
    result = call("finance")["subscriptions"]["plans"]
    panel, = [s for s in call("finance", "--panel")["sections"] if s["title"] == "Plans"]
    visible = {row["title"]: row for row in panel["rows"]}
    assert len(result) == len(plans) == len(visible)
    for plan in result:
        key = plan["id"].removeprefix("plan-").upper()
        assert plan["availableAccounts"] == 1 and len(plan["windows"]) == 2
        view = visible[plan["id"]]
        shown = {row["minutes"]: row for row in view["windows"]}
        deadlines = []
        for row in plan["windows"]:
            observation = windows[key, row["minutes"]]
            assert row.get("pace") == observation.get("pace"), (key, row["minutes"], "plan/quota mismatch")
            assert row.get("usedPct") == observation.get("usedPct"), key
            item = shown[row["minutes"]]
            assert item.get("pace") == observation.get("pace"), (key, "finance panel mismatch")
            if "pace" in observation:
                deadline = observation["pace"]["validUntil"]
                assert item["validUntil"] == deadline and item["paceDisplay"]["validUntil"] == deadline, key
                deadlines.append(deadline)
        assert deadlines and view["pace"]["validUntil"] == min(deadlines), (key, "plan expiry")
    closed = call("finance", "--month", "2025-01")["subscriptions"]["plans"]
    assert closed and all(row["state"] == "historical" and row.get("pace") is None
                          for plan in closed for row in plan["windows"])

    # A shared invoice alone cannot establish that two profiles use the same allowance.
    config.write_text(json.dumps(dict(schema=1, plans=[dict(
        id="group", accounts=["CC", "P01"], monthlyCents=1500)])), encoding="utf-8")
    group, = call("finance")["subscriptions"]["plans"]
    five, week = sorted(group["windows"], key=lambda w: w["minutes"])
    assert five["state"] == "conflict" and five.get("pace") is None
    assert week.get("paceIssue") == "multiple-accounts" and week.get("pace") is None


def snapshot_checks(call, home, t, latest):
    counts = [dict(fresh=0, cached=0, output=0) for _ in KEYS]
    cut = t - 45
    sample = dict(provider=0, profileKey="CX", minutes=FIVE, time=cut, reset=t + 9600, used=49.5)
    meter = dict(updated=t - 1, today=counts, week=counts, recent=[], perMinute=0, projectedHour=0,
                 limits=[sample], exhaust={}, days={}, models={}, problems=[], profileKeys=KEYS)
    path = home / "data/snapshot.json"
    path.write_text(json.dumps(meter), encoding="utf-8")
    args = ("quotas", "--account", "CX", "--window", "5h")
    current = call(*args)
    assert current["snapshot"] == "fresh" and current["asOf"] == meter["updated"]
    captured, = current["windows"]
    pace(captured, "projected", 49.5, cut, t + 9600, start=30, span=1755, rate=40, seconds=4545)
    # A newer collector can save a complete estimate. Its measured cutoff
    # must still win by default, and --latest may only supersede it in memory.
    meter["quotaPace"] = {"0-300": captured["pace"]}
    saved = json.dumps(meter).encode()
    path.write_bytes(saved)
    assert call(*args)["windows"][0]["pace"] == captured["pace"]
    after, = call(*args, "--latest")["windows"]
    assert after["pace"] == latest["pace"]
    assert call(*args, "--explain")["days"]["asOf"] == cut
    assert call(*args, "--latest", "--explain")["days"]["asOf"] == t
    assert path.read_bytes() == saved, "latest changed the snapshot"

    # Feed a synthetic receipt through the public stdin callback. No sign-in is required.
    call("statusline", "--account", "P01", text=True, payload={"ignored": CANARY, "rate_limits": {
        "seven_day": {"used_percentage": 33.75, "resets_at": t + 72000}}})
    other = ("quotas", "--account", "P01", "--window", "7d")
    no_estimate(call(*other)["windows"][0], "not reported")
    receipt, = call(*other, "--latest")["windows"]
    assert receipt["account"] == "P01" and receipt["source"] == "Claude status line"
    pace(receipt, "insufficient", 33.75, receipt["observed"], t + 72000)

    # The reporter must reject an inconsistent on-disk estimate even if the
    # outer snapshot and the reported percentage are still current.
    meter["quotaPace"]["0-300"] = dict(captured["pace"], remainingSeconds=123)
    path.write_text(json.dumps(meter), encoding="utf-8")
    checked, = call(*args)["windows"]
    assert checked["usedPct"] == 49.5 and checked.get("pace", {}).get("remainingSeconds") in (None, 4545)
    del meter["quotaPace"]

    # An estimate can expire before the underlying percentage becomes stale.
    sample["used"] = 99
    path.write_text(json.dumps(meter), encoding="utf-8")
    expired, = call(*args)["windows"]
    assert expired["state"] == "fresh" and expired["usedPct"] == 99
    assert "pace" not in expired and "paceDisplay" not in expired

    sample["profileKey"] = "P00"
    path.write_text(json.dumps(meter), encoding="utf-8")
    no_estimate(call(*args)["windows"][0], "not reported")
    sample["profileKey"] = "CX"
    meter["profileKeys"] = list(reversed(KEYS))
    path.write_text(json.dumps(meter), encoding="utf-8")
    mismatch = call(*args)
    assert mismatch["snapshot"] == "missing" and mismatch["warnings"]
    assert mismatch["windows"][0]["pace"] == latest["pace"]
    meter.update(profileKeys=KEYS, updated=t - 120)
    path.write_text(json.dumps(meter), encoding="utf-8")
    stale = call(*args)
    assert stale["snapshot"] == "stale" and stale["windows"][0]["pace"] == latest["pace"]


def check(program):
    with tempfile.TemporaryDirectory(prefix="AgentMeter quota pace ") as folder:
        home = Path(folder).resolve()
        call = cli(program, home)
        call("quotas", status=2)
        assert "pace" in call("quotas", "--help", text=True).lower(), "CLI help omits quota pace"
        t = int(time.time()) - 5
        archive = seed(call, home, t)
        snapshot = call("quotas", "--latest")
        rows = indexed_windows(snapshot)
        plans = {row["account"]: row for row in snapshot["plans"]}
        assert plans["CX"]["secondsBeforeReset"] == 5100
        assert plans["P00"]["secondsBeforeReset"] == 115400
        assert "secondsBeforeReset" not in plans["CC"]
        assert "1h 25m before the 5h reset" in call("quotas", "--account", "CX", "--latest", text=True)
        assert set(rows) == {(key, minutes) for key in PROFILES for minutes in (FIVE, WEEK)}
        pace(rows["CX", FIVE], "projected", 50, t, t + 9600, start=30, span=1800, rate=40, seconds=4500)
        pace(rows["CX", WEEK], "reset-first", 10.25, t, t + 7200,
             start=10, span=14400, rate=.0625, seconds=5169600)
        pace(rows["CC", FIVE], "reset-first", 61, t, t + 1200, start=60, span=1800, rate=2, seconds=70200)
        pace(rows["CC", WEEK], "exhausted", 100, t, t + 86400)
        pace(rows["P01", FIVE], "idle", 12.5, t, t + 1200, start=12.5, span=1800)
        pace(rows["P00", WEEK], "projected", 53, t, t + 200000,
             start=49, span=7200, rate=2, seconds=84600)
        pace(rows["AGG", FIVE], "projected", 90, t, t + 12600, start=30, span=1800, rate=120, seconds=300)
        pace(rows["AGC", FIVE], "insufficient", 65, t, t + 12600)
        no_estimate(rows["AGG", WEEK], "stale")
        no_estimate(rows["AGC", WEEK], "reset passed")
        no_estimate(rows["P01", WEEK], "not reported")
        no_estimate(rows["P00", FIVE], "no 5h cap")
        assert rows["P00", FIVE]["plan"] == "Pro Max"
        alone, = call("quotas", "--account", "Profile 1", "--window", "5h")["windows"]
        assert alone["account"] == "P01" and alone["pace"] == rows["P01", FIVE]["pace"]
        assert alone["paceDisplay"]["title"] in call("quotas", "--account", "P01", text=True)
        assert "days" not in call("quotas", "--account", "CX")
        assert "days" not in call("quotas", "--explain")
        detail = ("quotas", "--account", "CX", "--window", "5h", "--latest", "--explain")
        history = call(*detail)["days"]
        assert history["minutes"] == FIVE and history["asOf"] == t and not history["historical"]
        assert len(history["weekdays"]) == 7 and 7 <= len(history["dates"]) <= 84
        assert history["validUntil"] == rows["CX", FIVE]["pace"]["validUntil"]
        assert history["starts"][-2] <= t < history["starts"][-1]
        # At most one of the three measured pairs can cross local midnight.
        assert sum(history["pairs"]) in (2, 3)
        assert sum(v for v in history["points"] if v is not None) in (20, 37, 47)
        missing = call("quotas", "--account", "P01", "--window", "7d", "--explain")["days"]
        assert missing["historical"] and "validUntil" not in missing
        assert all(point is None for point in missing["points"])
        assert "Weekday averages" in call(*detail, text=True)
        call("quotas", "--account", "missing", status=1)
        # A wait evaluates the actual percentage and a strict threshold.
        wait = ("wait", "CX", "--window", "5h", "--timeout", "0", "--below")
        call(*wait, "50", status=3)
        assert call(*wait, "51")["usedPct"] == 50
        check_plans(call, home, rows)
        snapshot_checks(call, home, t, rows["CX", FIVE])
        with closing(sqlite3.connect(archive.as_uri() + "?mode=ro", uri=True)) as db:
            assert db.execute("SELECT count(*) FROM events").fetchone()[0] == 0
        print("PASS", program.name, "quota pace, six profiles, snapshots, deadlines, daily history and weekday averages")
        # Compare evidence across executables, excluding wall clock and localized display text.
        return {key: (row["state"], row.get("source"), row.get("usedPct"),
                      {k: v - t if k in ("from", "asOf", "validUntil", "reset") else v
                       for k, v in row.get("pace", {}).items()}) for key, row in rows.items()}


if __name__ == "__main__":
    if not __debug__ or len(sys.argv) < 2:
        raise SystemExit("Run with assertions enabled using python3 Tests/quota_pace.py CLI [CLI ...]")
    previous = None
    for binary in sys.argv[1:]:
        observed = check(Path(binary).resolve(strict=True))
        assert previous is None or observed == previous, "Packaged quota measurements differ"
        previous = observed
