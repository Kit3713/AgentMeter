"""Windows only. Verify that a busy settings file is never rewritten in place.

The CLI and both readers use a fresh marked profile. Each held handle points
at this test's own budget file. No devices, users or other apps are involved.
"""
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import time


def verify(binary):
    if sys.platform != "win32":
        raise RuntimeError("Windows required")
    with tempfile.TemporaryDirectory(prefix="AgentMeter save test ") as scratch:
        root = Path(scratch).resolve()
        (root / ".agentmeter-test").touch()
        env = dict(os.environ, HOME=scratch, CFFIXED_USER_HOME=scratch, XDG_CONFIG_HOME=scratch,
                   XDG_DATA_HOME=scratch, AGENTMETER_TEST_HOME=scratch)
        for key in ("CODEX_HOME", "CLAUDE_CONFIG_DIR"):
            env.pop(key, None)
        def launch(*args):
            return subprocess.Popen([binary, *args, "--json"], stdin=subprocess.DEVNULL, env=env, cwd=root,
                                    stdout=subprocess.PIPE, stderr=subprocess.PIPE)

        def finish(task, expected=0):
            stdout, stderr = task.communicate(timeout=18)
            assert task.returncode == expected, (expected, task.returncode)
            if expected:
                assert not stdout and stderr and os.fsencode(scratch) not in stderr
                return
            return json.loads(stdout)

        profile = finish(launch("index", "status"))
        assert profile["testProfile"] is True and not profile["exists"]

        def change(amount):
            return launch("storage", "budget", "--weekly-tb", amount, "--apply")

        assert finish(change("1.25"))["weeklyBytes"] == 1_250_000_000_000
        path = root / "data/storage-budget.json"
        assert path.is_file() and not path.is_symlink()
        original = path.read_bytes()
        # An ordinary Windows read handle disallows deletion or renaming.
        # A long hold must fail without removing or truncating the last save.
        with path.open("rb") as held:
            finish(change("off"), expected=2)
            assert held.read() == original and path.read_bytes() == original
        entries = set(path.parent.iterdir())
        assert not any(item.name.startswith(".am-state-") for item in entries)
        assert finish(launch("storage", "budget"))["weeklyBytes"] == 1_250_000_000_000

        # Release only after the writer has actually staged the new file.
        # This avoids relying on process startup speed under host load.
        with path.open("rb") as held:
            task = change("2")
            deadline = time.monotonic() + 12
            while task.poll() is None and time.monotonic() < deadline:
                pending = set(path.parent.glob(".am-state-*.tmp"))
                if pending:
                    break
                time.sleep(.004)
            else:
                finish(task)
                raise AssertionError("No staged budget observed under contention")
            time.sleep(.04)
            assert task.poll() is None and held.read() == original
            assert len(pending) == 1 and set(path.parent.glob(".am-state-*.tmp")) == pending
        reply = finish(task)
        assert reply["weeklyBytes"] == 2_000_000_000_000 and reply["previousBytes"] == 1_250_000_000_000
        assert set(path.parent.iterdir()) == entries
        assert finish(launch("storage", "budget"))["weeklyBytes"] == 2_000_000_000_000
        for step in range(12):
            amount = "off" if step % 2 == 0 else "1.25"
            expected = None if amount == "off" else 1_250_000_000_000
            assert finish(change(amount))["weeklyBytes"] == expected
            assert json.loads(path.read_bytes()).get("weeklyBytes") == expected
        assert set(path.parent.iterdir()) == entries
        print("PASS sustained Windows lock preserved the old budget, brief lock recovered, 12 replacements left no temporary files")


if __name__ == "__main__":
    if len(sys.argv) != 2 or not __debug__:
        raise SystemExit("Run python Tests/storage_contention.py CLI with assertions enabled")
    verify(Path(sys.argv[1]).resolve(strict=True))
