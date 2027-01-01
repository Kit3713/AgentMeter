"""Build and test the offline observer fixtures. Never launch an OS observer."""
from pathlib import Path
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]


def run(*args):
    subprocess.run(args, check=True, cwd=ROOT)


def main():
    with tempfile.TemporaryDirectory(prefix="am-observer-") as folder:
        target = Path(folder)
        suffix = ".exe" if sys.platform == "win32" else ""
        binary = target / ("replay" + suffix)
        run("swiftc", "-swift-version", "5", "-warnings-as-errors",
            "src/Engine/AIBehavior.swift", "src/Engine/AIHookClaim.swift",
            "Observers/Shared/ObserverReview.swift", "Tests/ObserverScenarios.swift",
            "-o", binary)
        run(binary)
        for platform, test in (("Windows", "TestReadEvidence.c"), ("Linux", "ReadEvidenceTests.c")):
            path = Path("Observers") / platform
            fixture = target / (platform + suffix)
            run("clang", "-std=c11", "-Wall", "-Wextra", "-Werror", "-O2",
                path / "ReadEvidence.c", path / test, "-o", fixture)
            run(fixture)
        if sys.platform == "darwin":
            run("sh", "Observers/macOS/check.sh")


if __name__ == "__main__":
    main()
