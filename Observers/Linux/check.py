"""Exercise the isolated Linux access probe without installing a collector."""
from pathlib import Path
import argparse
import os
import subprocess
import sys
import tempfile


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--require-live", action="store_true",
                        help="fail if the host cannot provide this notification source")
    parser.add_argument("--with-engine", action="store_true",
                        help="pass the synthetic read directly to AgentMeter's Swift rules")
    args = parser.parse_args()
    if sys.platform != "linux":
        parser.error("Run on Linux")
    if os.geteuid() == 0:
        parser.error("Run as an ordinary user")
    here = Path(__file__).resolve().parent
    core = here.parents[1] / "SharedCore"
    with tempfile.TemporaryDirectory(prefix="am-read-test-") as folder:
        cc = [os.getenv("CC", "cc"), "-std=c11", "-Wall", "-Wextra", "-Werror", "-O2"]
        for name, sources in (
            ("offline", [here / "ReadEvidence.c", here / "ReadEvidenceTests.c"]),
            ("notice", [here / "ConfigNotice.c", here / "ConfigNoticeTests.c"]),
            ("live", [here / "ReadEvidence.c", here / "AccessProbe.c",
                      here / "AccessProbeTests.c", core / "LinuxStorageIO.c"]),
        ):
            binary = Path(folder) / name
            build = [*cc, "-I", core / "include", *sources]
            if name == "live" and args.with_engine:
                subprocess.run([*build, "-DAM_PROBE_ENGINE", "-c"], cwd=folder, check=True, timeout=60)
                subprocess.run(["swiftc", "-swift-version", "5", "-warnings-as-errors",
                                "-parse-as-library", "-emit-executable",
                                core.parent / "src/Engine/AIBehavior.swift",
                                here.parent / "Shared/ObserverReview.swift", here / "FixtureSignal.swift",
                                *sorted(Path(folder).glob("*.o")), "-o", binary],
                               cwd=folder, check=True, timeout=120)
            else:
                subprocess.run([*build, "-o", binary], cwd=folder, check=True, timeout=60)
            result = subprocess.run([binary], cwd=folder, timeout=10)
            if name == "live" and result.returncode == 77 and not args.require_live:
                print("SKIP kernel file-access probe unavailable. No live read claim.")
            else:
                result.check_returncode()


if __name__ == "__main__":
    main()
