"""Exercise OS process attribution with a bounded native worker tree.

Pass the two CMake test targets storage_process_probe and storage_process_worker.
Only the worker built from StorageProcessWorker.c is copied, never an installed
tool or a provider. Both synthetic compiler processes run the same executable.
A separate observer limits counter reads to these four names and identities.
No provider, network, trace, device change or normal AgentMeter profile is used.
"""
import argparse
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import time

SUFFIX = ".exe" if sys.platform == "win32" else ""
BLOCKS = {"agent": 4, "build": 8, "compiler": 16, "other": 20}
NAMES = ("amqa-agent", "amqa-build", "amqa-compile")


def require(ok, message):
    if not ok:
        raise RuntimeError(message)


def measure(root, env, worker, probe):
    require(worker.name == "storage_process_worker" + SUFFIX and
            probe.name == "storage_process_probe" + SUFFIX, "Expected both CMake test helpers")
    require(worker.is_file() and worker.stat().st_size < 1024 * 1024, "Invalid test writer")
    # Reject an older helper before launching the tree or writing its payload.
    plan = subprocess.run([worker, "--plan"], env=env, cwd=root, timeout=5,
                          stdin=subprocess.DEVNULL, capture_output=True)
    expected = [f"{role} {count}".encode() for role, count in BLOCKS.items()]
    require(plan.returncode == 0 and plan.stdout.splitlines() == expected,
            "Rebuild both fixture helpers from the same revision")
    images = [root / (name + SUFFIX) for name in NAMES]
    for path in images:
        shutil.copyfile(worker, path)
        path.chmod(0o700)
    processes = {}
    codes = []
    try:
        for role, binary in (("agent", images[0]), ("other", images[2])):
            processes[role] = subprocess.Popen([binary, role], cwd=root, env=env,
                                                stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
                                                stderr=subprocess.DEVNULL)
        ready = [root / (name + ".pid") for name in BLOCKS]
        deadline = time.monotonic() + 8
        while not all(p.is_file() and p.stat().st_size for p in ready):
            require(all(p.poll() is None for p in processes.values()), "Worker launch failed")
            require(time.monotonic() < deadline, "Worker readiness timed out")
            time.sleep(0.025)
        for role, proc in processes.items():
            require(int((root / (role + ".pid")).read_bytes()) == proc.pid, "Worker identity mismatch")
        result = subprocess.run([probe, "--fixture"], env=env, cwd=root, timeout=15,
                                stdin=subprocess.DEVNULL, capture_output=True)
        if result.returncode == 9:
            raise RuntimeError("Missing write deltas. Use a disk-backed --scratch folder and check counter permissions.")
        require(result.returncode == 0, "Counter validation failed at stage %d" % result.returncode)
        report = json.loads(result.stdout)
    finally:
        (root / "finish").touch()
        for proc in processes.values():
            codes.append(proc.wait(timeout=23))
    require(codes == [0, 0], "Worker cleanup failed")
    require(set(report) == set(BLOCKS) | {"direct", "children", "total", "seconds"},
            "Unexpected fields from observer")
    require(0.1 <= report["seconds"] <= 15, "Unusable sample interval")
    for role, count in BLOCKS.items():
        written = count * 65536
        require((root / (role + ".bin")).stat().st_size == written, "Fixture output mismatch")
        # OS counters can include metadata and block rounding. Keep measured
        # values independent of the bytes requested by our worker.
        require(written // 2 <= report[role] <= written * 2, "Unexpected counter for " + role)
    require(report["direct"] == report["agent"] and
            report["children"] == report["build"] + report["compiler"] and
            report["total"] == report["direct"] + report["children"], "Incorrect attribution")
    return report


def snapshot(report):
    """Synthetic Impact shape with fixed, artificial IDs and scoped measured bytes."""
    rows = []
    for index, role in enumerate(("agent", "build", "compiler")):
        row = dict(id=101+index, root=101, parent=100+index, born=11+index,
                   name=NAMES[index], provider="Codex", child=index != 0, written=report[role])
        if index:
            row["parentAI"] = 101
        rows.append(row)
    load = dict(t=int(time.time()), seconds=report["seconds"], cores=4, physical=0,
                thermal="Unknown", direct=report["direct"], children=report["children"],
                written=report["total"], visible=4, sampled=4, linked=3, other=report["other"])
    return dict(rows=rows, load=load, notes=[], includeChildren=True)


def replay(root, env, cli, fixture):
    def request(*args):
        result = subprocess.run([cli, *args, "--json"], env=env, cwd=root, timeout=10,
                                stdin=subprocess.DEVNULL, capture_output=True)
        require(result.returncode == 0, "Isolated CLI failed on " + args[0])
        return json.loads(result.stdout)

    status = request("index", "status")
    require(status.get("testProfile") is True and status.get("exists") is False,
            "Expected an isolated CLI profile")
    data = root / "data"
    data.mkdir(exist_ok=True)
    (data / "impact.json").write_text(json.dumps(fixture), encoding="utf-8")
    capture = request("impact", "--tree")
    rows = capture["rows"]
    require([(r["id"], r["depth"], r["written"]) for r in rows] ==
            [(r["id"], i, r["written"]) for i, r in enumerate(fixture["rows"])],
            "Shared engine lost the build chain")
    actual = capture["impact"]
    require(actual["directProcesses"] == 1 and actual["childProcesses"] == 2 and
            actual["writeSamples"] == 3, "Unexpected process coverage")
    for key, field in (("directWriteBps", "direct"), ("childWriteBps", "children"), ("writeBps", "written")):
        require(round(actual[key] * fixture["load"]["seconds"]) == fixture["load"][field],
                "Shared engine write totals disagree")
    disk = request("disk", "--scope", "children")
    require(sorted(r["id"] for r in disk["rows"]) == [102, 103], "Unexpected child filter")


def main():
    parser = argparse.ArgumentParser(description="Isolated native process-counter smoke test")
    parser.add_argument("probe", type=Path)
    parser.add_argument("worker", type=Path)
    parser.add_argument("--cli", type=Path, help="Also replay the sanitized sample through an installed CLI")
    parser.add_argument("--snapshot", action="store_true", help="Print the synthetic Impact document only")
    parser.add_argument("--scratch", type=Path, help="Writable local disk directory for the private test folder")
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix="AgentMeter process ", dir=args.scratch) as folder:
        root = Path(folder).resolve()
        (root / ".agentmeter-test").touch()
        env = dict(os.environ, HOME=str(root), AGENTMETER_TEST_HOME=str(root), CFFIXED_USER_HOME=str(root),
                   XDG_DATA_HOME=str(root), XDG_CONFIG_HOME=str(root), XDG_CACHE_HOME=str(root))
        for key in ("DISPLAY", "WAYLAND_DISPLAY", "CODEX_HOME", "CLAUDE_CONFIG_DIR",
                    "SSH_CONNECTION", "SSH_ORIGINAL_COMMAND"):
            env.pop(key, None)
        report = measure(root, env, args.worker.resolve(strict=True), args.probe.resolve(strict=True))
        fixture = snapshot(report)
        if args.cli:
            replay(root, env, args.cli.resolve(strict=True), fixture)
    if args.snapshot:
        print(json.dumps(fixture, separators=(",", ":")))
    else:
        source = "process transfers" if sys.platform == "win32" else "process storage"
        print("PASS", sys.platform, source, "bytes", "direct", report["direct"], "build", report["build"],
              "compiler", report["compiler"], "linked", report["total"], "excluded compiler", report["other"],
              "CLI replay" if args.cli else "counter only")


if __name__ == "__main__":
    try:
        main()
    except RuntimeError as error:
        sys.exit(str(error))
    except (KeyError, OSError, ValueError, subprocess.TimeoutExpired) as error:
        sys.exit("Process fixture failed with " + type(error).__name__)
