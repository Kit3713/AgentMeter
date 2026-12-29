"""Optional group-only QA. Run the extracted artifact as an ordinary Linux user.

python3 storage_linux_cgroup.py --run --runtime /path/to/AgentMeter-CLI/lib --scratch /disk/directory

The observer stays outside a short-lived systemd user scope. Only 3 synthetic
workers enter it. Their total payload is 1.75 MiB plus a 64 KiB priming write.
Status 77 means inconclusive or unsupported, never a successful measurement.
"""
import argparse
import os
from pathlib import Path
import re
import secrets
import shutil
import subprocess
import sys
import tempfile
import time


def require(ok, message, *, skip=False):
    if not ok:
        print("SKIP" if skip else "FAIL", message)
        raise SystemExit(77 if skip else 1)


def verify_runtime(probe, runtime, env):
    """Fail before launching a scope if a different engine or Swift SDK wins."""
    base = probe.parent
    require(all(":" not in str(p) and ";" not in str(p) for p in (base, runtime)), "Invalid runtime directory")
    env.update(LD_LIBRARY_PATH=f"{base}:{runtime}", LD_BIND_NOW="1")
    deps = subprocess.run(["/usr/bin/ldd", probe], env=env, capture_output=True, timeout=5)
    require(deps.returncode == 0 and b"not found" not in deps.stdout + deps.stderr,
            "Unresolved QA libraries", skip=True)
    names = set()
    for line in os.fsdecode(deps.stdout).splitlines():
        match = re.match(r"^\s*(lib(?:AgentMeterEngine|swift|_?Foundation|dispatch|BlocksRuntime)\S*) => (.+) \(0x", line)
        if match:
            name, origin = match.groups()
            expected = base if name == "libAgentMeterEngine.so" else runtime
            require(Path(origin).resolve().parent == expected, "Runtime path mismatch", skip=True)
            names.add(name)
    require({"libAgentMeterEngine.so", "libswiftCore.so"} <= names, "Missing QA engine or Swift runtime", skip=True)
    ready = subprocess.run([probe, "--check"], env=env, capture_output=True, timeout=5)
    require(ready.returncode == 0 and ready.stdout == b"READY\n", "Incompatible QA runtime", skip=True)


def measure(root, probe, env):
    roles = {"agent": ("amqa-agent", 4), "build": ("amqa-build", 8), "compiler": ("amqa-compile", 16)}
    worker = probe.with_name("storage_process_worker")
    for name, _ in roles.values():
        shutil.copyfile(worker, root / name)
        (root / name).chmod(0o700)
    for marker in (".agentmeter-test", ".cgroup-prime"):
        (root / marker).touch(exist_ok=False)
    unit = "amqa-" + secrets.token_hex(8) + ".scope"
    worker_env = {k: os.environ[k] for k in ("XDG_RUNTIME_DIR", "DBUS_SESSION_BUS_ADDRESS") if k in os.environ}
    worker_env.update(PATH="/usr/bin:/bin", HOME=str(root), AGENTMETER_TEST_HOME=str(root))
    # Scope mode inherits cwd and environment. No service, settings or
    # delegation changes. Only the probe needs the packaged Swift libraries.
    argv = ["/usr/bin/systemd-run", "--user", "--scope", "--quiet", "--collect", "--no-ask-password",
            "--unit=" + unit, "--description=AgentMeter synthetic storage fixture", "--", "./amqa-agent", "agent"]
    proc = subprocess.Popen(argv, cwd=root, env=worker_env, stdin=subprocess.DEVNULL,
                            stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    try:
        until = time.monotonic() + 6
        while not all((root / (role + ".pid")).is_file() and (root / (role + ".pid")).stat().st_size for role in roles):
            require(proc.poll() is None and time.monotonic() < until,
                    "No usable systemd user scope or executable scratch directory", skip=True)
            time.sleep(0.025)
        require((root / "agent.pid").read_bytes() == str(proc.pid).encode(), "Unexpected scope leader")
        require((root / "prime.bin").stat().st_size == 65536, "Missing priming write")
        env["AMQA_SCOPE"] = unit
        result = subprocess.run([probe, "--fixture"], cwd=root, env=env, capture_output=True,
                                stdin=subprocess.DEVNULL, timeout=8)
    finally:
        (root / "finish").touch()
        status = proc.wait(timeout=22)
    if result.returncode == 77 and result.stdout.startswith(b"SKIP "):
        print(result.stdout.decode("ascii").strip())
        return 77
    require(result.returncode == 0 and status == 0, "Observer or fixture worker failed")
    for role, (_, count) in roles.items():
        require((root / (role + ".bin")).stat().st_size == count * 65536, "Unexpected worker payload")
    require(re.fullmatch(rb"PASS (reported|partial) groupBytes \d+ elapsedMs \d+\n", result.stdout),
            "Unexpected QA result")
    print(result.stdout.decode("ascii").strip())
    return 0


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    mode = parser.add_mutually_exclusive_group(required=True)
    mode.add_argument("--run", action="store_true", help="Exercise one disposable user scope")
    mode.add_argument("--check", action="store_true", help="Verify runtime only. No cgroup or disk workload")
    parser.add_argument("--runtime", type=Path, required=True, help="The matching Linux CLI's lib directory")
    parser.add_argument("--scratch", type=Path, help="An executable disk-backed directory")
    args = parser.parse_args()
    require(sys.platform == "linux", "Linux required", skip=True)
    if args.run:
        require(os.getuid() == os.geteuid() != 0 and Path("/usr/bin/systemd-run").is_file()
                and Path("/sys/fs/cgroup/cgroup.controllers").is_file(),
                "Requires unprivileged Linux, systemd user scopes and cgroup v2", skip=True)
    base = Path(__file__).resolve().parent
    probe = base / "storage_cgroup_probe"
    with tempfile.TemporaryDirectory(dir=args.scratch, prefix="amqa-cgroup-") as folder:
        root = Path(folder).resolve()
        env = dict(PATH="/usr/bin:/bin", HOME=str(root), AGENTMETER_TEST_HOME=str(root))
        verify_runtime(probe, args.runtime.resolve(strict=True), env)
        if args.check:
            print("READY Linux cgroup QA runtime")
            return 0
        return measure(root, probe, env)


if __name__ == "__main__":
    try:
        sys.exit(main())
    except (OSError, UnicodeError, subprocess.TimeoutExpired) as exc:
        sys.exit("Linux cgroup fixture failed: " + type(exc).__name__)
