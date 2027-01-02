"""Run the built extension's stream reader against synthetic data and a built AgentMeter CLI."""
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import time

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE.parents[2] / "Tests"))
from glance import fixture, MACHINE


def check(exe):
    stamp = int(time.time())
    node = shutil.which("node")
    if not node:
        raise SystemExit("Node is required.")
    with tempfile.TemporaryDirectory(prefix="agentmeter-vscode-") as tmp:
        home = Path(tmp).resolve()
        (home / ".agentmeter-test").touch(mode=0o600, exist_ok=False)
        env = {k: v for k, v in os.environ.items() if k.upper() in {"SYSTEMROOT", "WINDIR", "PATH", "LANG", "PATHEXT"}}
        for name in ("HOME", "USERPROFILE", "CFFIXED_USER_HOME", "LOCALAPPDATA", "APPDATA", "XDG_DATA_HOME",
                     "XDG_CACHE_HOME", "XDG_CONFIG_HOME", "TMP", "TMPDIR", "TEMP", "AGENTMETER_TEST_HOME"):
            env[name] = str(home)
        for mode, when in (("fresh", stamp), ("stale", stamp - 240)):
            fixture(home, when)
            subprocess.run([node, str(HERE / "live.cjs"), str(exe), MACHINE, mode],
                           timeout=40, check=True, cwd=home, stdin=subprocess.DEVNULL, env=env)


if __name__ == "__main__":
    if len(sys.argv) != 2:
        raise SystemExit("Pass the path to one test CLI.")
    check(Path(sys.argv[1]).resolve(strict=True))
