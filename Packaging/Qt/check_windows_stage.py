"""Compare a clean Windows setup installation with the separate QA artifact."""
import filecmp
from pathlib import Path
import re
import stat
import sys


REQUIRED = {
    "AgentMeterDesktop.exe", "agentmeter.exe", "AgentMeterEngine.dll",
    "Qt6Core.dll", "Qt6Gui.dll", "Qt6Network.dll", "Qt6Widgets.dll",
    "platforms/qwindows.dll", "platforms/qoffscreen.dll",
    "LICENSE", "NOTICE.txt", "licenses/Swift-runtime.txt",
}


def inventory(root, installed):
    files = {}
    for path in root.rglob("*"):
        name = path.relative_to(root).as_posix()
        info = path.lstat()
        # Never include redirected or hidden input in a portable test bundle.
        if (path.is_symlink() or getattr(info, "st_file_attributes", 0) & stat.FILE_ATTRIBUTE_REPARSE_POINT
                or path.name.startswith(".")):
            raise ValueError(f"Unexpected redirected or hidden package entry {name}")
        if path.name.lower().startswith("unins"):
            if installed and re.fullmatch(r"unins[0-9]+\.(exe|dat|msg)", name, re.IGNORECASE) and path.is_file():
                continue
            raise ValueError(f"Unexpected uninstaller entry {name}")
        if path.is_dir():
            continue
        if not stat.S_ISREG(info.st_mode):
            raise ValueError(f"Expected a regular file at {name}")
        files[name] = path
    return files


def verify(stage, installed):
    expected = inventory(stage, False)
    actual = inventory(installed, True)
    if REQUIRED.difference(expected):
        raise ValueError("Windows QA stage is missing required application files")
    if expected.keys() != actual.keys():
        raise ValueError("Windows QA and installed file lists differ")
    filecmp.clear_cache()
    for name, source in expected.items():
        if not filecmp.cmp(source, actual[name], shallow=False):
            raise ValueError(f"Windows QA differs from Setup at {name}")
    return len(expected)


if __name__ == "__main__":
    count = verify(Path(sys.argv[1]), Path(sys.argv[2]))
    print(f"PASS Windows QA payload matches all {count} installed application files")
