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


def measure(root, probe, env, hosted=False):
    roles = {"agent": ("amqa-agent", 4), "build": ("amqa-build", 8), "compiler": ("amqa-compile", 16)}
    worker = probe.with_name("storage_process_worker")
    for name, _ in roles.values():
        shutil.copyfile(worker, root / name)
        (root / name).chmod(0o700)
    for marker in (".agentmeter-test", ".cgroup-prime"):
        (root / marker).touch(exist_ok=False)
    unit = "amqa-" + secrets.token_hex(8) + (".service" if hosted else ".scope")
    if hosted:
        # The guarded launcher exists only in the hosted checkout. Supply
        # neither runner credentials nor a path from a workflow event.
        names = ("GITHUB_WORKSPACE", "RUNNER_TEMP", "GITHUB_REPOSITORY", "GITHUB_ACTIONS",
                 "GITHUB_EVENT_NAME", "RUNNER_ENVIRONMENT", "RUNNER_OS", "RUNNER_ARCH",
                 "GITHUB_RUN_ID", "AGENTMETER_CI_CGROUP")
        worker_env = {k: os.environ.get(k, "") for k in names}
        worker_env["PATH"] = "/usr/bin:/bin"
        launcher = Path(worker_env["GITHUB_WORKSPACE"]) / "Tests/build_linux_cgroup.sh"
        argv = ["/bin/bash", launcher, "--service", unit]
    else:
        # User scope mode inherits cwd and environment without elevation.
        worker_env = {k: os.environ[k] for k in ("XDG_RUNTIME_DIR", "DBUS_SESSION_BUS_ADDRESS") if k in os.environ}
        worker_env.update(PATH="/usr/bin:/bin", HOME=str(root), AGENTMETER_TEST_HOME=str(root))
        argv = ["/usr/bin/systemd-run", "--user", "--scope", "--quiet", "--collect", "--no-ask-password",
                "--unit=" + unit, "--description=AgentMeter synthetic storage fixture", "--", "./amqa-agent", "agent"]
    proc = subprocess.Popen(argv, cwd=root, env=worker_env, stdin=subprocess.DEVNULL,
                            stdout=subprocess.DEVNULL, stderr=None if hosted else subprocess.DEVNULL)
    try:
        until = time.monotonic() + 6
        while not all((root / (role + ".pid")).is_file() and (root / (role + ".pid")).stat().st_size for role in roles):
            require(proc.poll() is None and time.monotonic() < until,
                    "Hosted service did not start" if hosted else "No usable systemd user scope or executable scratch directory",
                    skip=not hosted)
            time.sleep(0.025)
        leader = str(proc.pid).encode()
        if hosted:
            # systemd-run waits outside the service. Verify its actual main
            # process through the read-only system manager interface.
            query = subprocess.run(["/usr/bin/systemctl", "show", "--property=MainPID", "--value", unit],
                                   env={"PATH": "/usr/bin:/bin"}, capture_output=True, timeout=3)
            leader = query.stdout.strip()
            require(query.returncode == 0 and leader.isdigit() and int(leader) > 1, "Missing service leader")
            require(all((root / (role + ".pid")).stat().st_uid == os.getuid() for role in roles),
                    "Unexpected worker owner")
        require((root / "agent.pid").read_bytes() == leader, "Unexpected group leader")
        require((root / "prime.bin").stat().st_size == 65536, "Missing priming write")
        env["AMQA_SCOPE"] = unit
        result = subprocess.run([probe, "--fixture"], cwd=root, env=env, capture_output=True,
                                stdin=subprocess.DEVNULL, timeout=8)
    finally:
        (root / "finish").touch()
        status = proc.wait(timeout=22)
    if result.returncode == 77 and re.fullmatch(rb"SKIP [A-Za-z0-9. /-]+\n", result.stdout):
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
    mode.add_argument("--hosted", action="store_true", help=argparse.SUPPRESS)
    parser.add_argument("--runtime", type=Path, required=True, help="The matching Linux CLI's lib directory")
    parser.add_argument("--scratch", type=Path, help="An executable disk-backed directory")
    args = parser.parse_args()
    require(sys.platform == "linux", "Linux required", skip=True)
    base = Path(__file__).resolve().parent
    if args.hosted:
        require(os.environ.get("AGENTMETER_CI_CGROUP") == "1" and os.environ.get("GITHUB_ACTIONS") == "true"
                and os.environ.get("GITHUB_EVENT_NAME") == "push" and os.environ.get("RUNNER_ENVIRONMENT") == "github-hosted"
                and os.environ.get("GITHUB_REPOSITORY") == "Kit3713/AgentMeter"
                and args.scratch == base.parent == Path(os.environ.get("RUNNER_TEMP", ""))
                and base.name == "amqa-cgroup", "Hosted CI mode unavailable")
    if args.run or args.hosted:
        require(os.getuid() == os.geteuid() != 0 and Path("/usr/bin/systemd-run").is_file()
                and Path("/sys/fs/cgroup/cgroup.controllers").is_file(),
                "Requires an ordinary Linux account, systemd and cgroup v2", skip=True)
    probe = base / "storage_cgroup_probe"
    with tempfile.TemporaryDirectory(dir=args.scratch, prefix="amqa-cgroup-") as folder:
        root = Path(folder).resolve()
        env = dict(PATH="/usr/bin:/bin", HOME=str(root), AGENTMETER_TEST_HOME=str(root))
        verify_runtime(probe, args.runtime.resolve(strict=True), env)
        if args.check:
            print("READY Linux cgroup QA runtime")
            return 0
        return measure(root, probe, env, args.hosted)


if __name__ == "__main__":
    try:
        sys.exit(main())
    except (OSError, UnicodeError, subprocess.TimeoutExpired) as exc:
        sys.exit("Linux cgroup fixture failed: " + type(exc).__name__)
