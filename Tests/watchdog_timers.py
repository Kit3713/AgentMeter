"""Exercise independent AgentMeter CLI processes in a marked synthetic profile.

No shell command, provider process, login, networking or production profile.
Run python3 Tests/watchdog_timers.py CLI [CLI ...] with native and Qt binaries.
"""
from concurrent.futures import ThreadPoolExecutor
from contextlib import closing
import json
import os
from pathlib import Path
import re
import sqlite3
import subprocess
import sys
import tempfile
import time


def check(program):
    with tempfile.TemporaryDirectory(prefix="AgentMeter watchdog ") as raw:
        folder = Path(raw).resolve()
        keep = {"PATH", "SYSTEMROOT", "COMSPEC", "PATHEXT", "WINDIR", "LANG",
                "LD_LIBRARY_PATH", "DYLD_LIBRARY_PATH", "DYLD_FRAMEWORK_PATH"}
        env = {k: v for k, v in os.environ.items() if k.upper() in keep}
        for key in ("AGENTMETER_TEST_HOME", "HOME", "CFFIXED_USER_HOME", "USERPROFILE",
                    "LOCALAPPDATA", "APPDATA", "XDG_CONFIG_HOME", "XDG_DATA_HOME",
                    "XDG_CACHE_HOME", "TMP", "TMPDIR", "TEMP"):
            env[key] = str(folder)

        def invoke(args, status=0, payload=None):
            output = subprocess.run([program, *args], input=payload or b"", capture_output=True,
                                    cwd=folder, env=env, timeout=30)
            assert output.returncode == status, (args, output.returncode, status, output.stderr[:120])
            if status in (1, 2):
                assert output.stderr and not output.stdout, (args, "errors must use stderr")
            else:
                assert not output.stderr, (args, output.stderr[:120])
            return output.stdout

        invoke(["index", "status", "--json"], 2)
        (folder / ".agentmeter-test").touch(mode=0o600)
        profile = json.loads(invoke(["index", "status", "--json"]))
        if profile.get("testProfile") is not True or profile.get("exists") is not False:
            raise RuntimeError("A fresh isolated profile is required")

        def timer(*args, status=0):
            output = invoke(["timer", *args, "--json"], status)
            if status in (1, 2):
                return None
            assert output.endswith(b"\n") and len(output.splitlines()) == 1, (args, "one stdout event required")
            data = json.loads(output)
            if "id" in data:
                assert re.fullmatch(r"[a-f0-9]{32}", data["id"])
            return data

        assert timer("list")["rows"] == []
        timer("set", "1m", "--command", "noop", status=1)
        timer("status", "bad", status=1)
        timer("status", "a"*32, status=2)
        timer("set", "1m", "--name", "line\nbreak", status=1)
        with ThreadPoolExecutor(max_workers=6) as pool:
            # Aim concurrent calls across a wall-clock tick. A process that
            # waited behind a newer writer must still create exactly one ID.
            boundary = int(time.time()) + 1

            def create(index):
                time.sleep(max(0, boundary - time.time() - 0.075 + 0.011 * index))
                return timer("set", "20m", "--name", "compile")

            timers = list(pool.map(create, range(6)))
            assert len({row["id"] for row in timers}) == len(timers)
            assert timer("list")["active"] == len(timers)
            assert b"compile" not in invoke(["timer", "list", "--fleet", "--json"])
            original = timers[0]
            ident = original["id"]
            assert timer("wait", ident, "--timeout", "0", status=4)["outcome"] == "timeout"
            refreshed = timer("check-in", ident)
            assert refreshed["generation"] == 2 and refreshed["deadline"] >= original["deadline"]
            watcher = pool.submit(timer, "wait", ident, "--timeout", "12", status=5)
            assert timer("cancel", ident)["state"] == "canceled"
            assert watcher.result(timeout=20)["outcome"] == "stopped"

            # Two readers can observe one persisted alert. Neither clears it.
            due = timer("set", "2s", "--heartbeat", "--name", "review")
            first = pool.submit(timer, "wait", due["id"], "--timeout", "10")
            second = pool.submit(timer, "wait", "--any", "--timeout", "10")
            a, b = first.result(timeout=20), second.result(timeout=20)
            assert a["id"] == b["id"] == due["id"] and a["outcome"] == b["outcome"] == "alert"
            assert a["state"] == "expired" and a["alert"] is True
            assert timer("status", due["id"], status=3)["alert"]
            timer("check-in", due["id"], status=2)
            assert timer("acknowledge", due["id"])["state"] == "acknowledged"

            line = invoke(["timer", "set", "1s", "--wait", "--timeout", "8"])
            assert line.startswith(b"ALERT") and len(line.splitlines()) == 1
            count = timer("list")
            assert count["active"] == 5 and count["expired"] == 1

            # A CLI can leave a rule running, then reconnect from a new process.
            watch = timer("set", "--watch", "quota-used", "--provider", "claude", "--window", "7d",
                          "--at-least", "80", "--wait", "--timeout", "0", status=4)
            assert watch["watch"]["metric"] == "quota-7d" and watch["watch"]["provider"] == "CC"
            assert watch["observation"]["state"] == "unavailable"
            (folder / ".claude/projects").mkdir(parents=True, exist_ok=True)
            synthetic = {"rate_limits": {"seven_day": {"used_percentage": 80, "resets_at": int(time.time()) + 9000}}}
            invoke(["statusline", "--account", "CC"], payload=json.dumps(synthetic).encode())
            alert = timer("wait", watch["id"], "--timeout", "5")
            assert alert["alert"] is True and alert["observation"]["value"] == 80
            assert alert["id"] == watch["id"] and alert["generation"] == 1
            assert timer("list")["expired"] == 2

            # Independent processes validate the profile while another
            # writer is replacing its file. A partial scan must never
            # dispatch a second command or lose a completed operation.
            saved = {row["id"] for row in timer("list")["rows"]}
            batch = list(pool.map(lambda _: timer("set", "20m"), range(18)))
            keys = {row["id"] for row in batch}
            assert len(keys) == len(batch) and keys.isdisjoint(saved)
            reads, changes = [], []
            for index, row in enumerate(batch):
                changes.append(pool.submit(timer, "cancel", row["id"]))
                if index % 3 == 0:
                    reads.append(pool.submit(timer, "list"))
            assert {job.result()["id"] for job in changes} == keys
            for job in reads:
                assert {row["id"] for row in job.result()["rows"]} == saved | keys
            final = timer("list")
            assert final["active"] == 5 and final["expired"] == 2
            assert {row["id"] for row in final["rows"] if row["state"] == "canceled"} >= keys

            # Model a slow save on a busy disk. The waiting process must
            # acquire the same lease after release and create exactly one ID.
            lock, = folder.glob("**/watchdogs/timers.json.lock")
            assert lock.resolve(strict=True).is_relative_to(folder) and not lock.is_symlink()
            with closing(sqlite3.connect(lock.as_uri() + "?mode=rw", uri=True)) as db:
                db.execute("PRAGMA journal_mode=MEMORY")
                db.execute("BEGIN EXCLUSIVE")
                pending = pool.submit(timer, "set", "20m")
                # Readers still see the last completed file while the
                # writer is in line. They never report its pending timer.
                assert {row["id"] for row in timer("list")["rows"]} == saved | keys
                time.sleep(1)
                assert not pending.done()
                db.rollback()
            created = pending.result(timeout=15)
            assert created["id"] not in saved | keys
            assert {row["id"] for row in timer("list")["rows"]} == saved | keys | {created["id"]}
            # No prediction or wall-clock reset can supply quota. The new
            # rules only see fresh synthetic observations from this profile.
            query = ["set", "--watch", "quota-left", "--provider", "claude", "--window", "5h"]
            strict = timer(*query, "--above", "15")
            inclusive = timer(*query, "--at-least", "15")
            assert strict["watch"]["metric"] == "quota-left-5h"
            assert timer("status", strict["id"])["observation"]["state"] == "unavailable"
            receipt = {"used_percentage": 85, "resets_at": int(time.time()) + 7200}
            def observe():
                invoke(["statusline", "--account", "CC"],
                       payload=json.dumps({"rate_limits": {"five_hour": receipt}}).encode())
            observe()
            assert timer("status", strict["id"])["observation"]["state"] == "clear"
            assert timer("status", inclusive["id"], status=3)["observation"]["value"] == 15
            # Move into a distinct observation second for both backends.
            time.sleep(1.05)
            receipt["used_percentage"] = 10
            receipt["resets_at"] += 3600
            observe()
            assert timer("wait", strict["id"], "--timeout", "5")["observation"]["value"] == 90
        print("PASS", program.name, "watchdog JSON lines, concurrent writers and waits, check-in, restart and quota alert")


if __name__ == "__main__":
    if not __debug__ or len(sys.argv) < 2:
        raise SystemExit("Run with assertions enabled using python3 Tests/watchdog_timers.py CLI [CLI ...]")
    for path in sys.argv[1:]:
        check(Path(path).resolve(strict=True))
