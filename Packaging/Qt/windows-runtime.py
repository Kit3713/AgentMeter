"""Copy the Swift DLLs imported by the Windows engine, including transitive imports."""
from pathlib import Path
import os
import re
import shutil
import subprocess
import sys


def imported_dlls(dumpbin, image):
    report = subprocess.check_output([dumpbin, "/nologo", "/dependents", image])
    names = re.findall(rb"^\s*([\w.+-]+\.dll)\s*$", report, re.MULTILINE | re.IGNORECASE)
    if not names:
        raise RuntimeError(f"Could not read imports of {image.name}")
    return {name.decode("ascii").lower() for name in names}


def find_runtime():
    # Swift's Windows installer puts its runtime under Runtimes/.../usr/bin
    # separately from the compiler and SDK, and adds it to PATH.
    for name in os.get_exec_path():
        folder = Path(name.strip('"'))
        if folder.is_absolute() and (folder / "swiftCore.dll").is_file():
            return folder
    raise RuntimeError("No Swift runtime on PATH")


def stage_engine(stage, dumpbin, source=Path("build-desktop/Release/AgentMeterEngine.dll")):
    runtime = find_runtime()
    libraries = {file.name.lower(): file for file in runtime.glob("*.dll")}
    target = stage / "AgentMeterEngine.dll"
    shutil.copy2(source, target)
    for app in ("AgentMeterDesktop.exe", "agentmeter.exe"):
        imports = imported_dlls(dumpbin, stage / app)
        if target.name.lower() not in imports:
            raise RuntimeError(f"{app} is not linked to the Swift engine")
        if app == "agentmeter.exe" and imports.intersection({"qt6gui.dll", "qt6widgets.dll"}):
            raise RuntimeError("The headless CLI unexpectedly imports Qt GUI libraries")
    copied = {target.name.lower(): target}
    pending = [target]
    while pending:
        for name in imported_dlls(dumpbin, pending.pop()):
            if name not in libraries or name in copied:
                continue
            # OS and MSVC dependencies come from Windows and the explicit CRT
            # package. Never copy DLLs from arbitrary PATH or system folders.
            if name.startswith(("api-ms-", "vcruntime", "msvcp", "concrt")):
                continue
            file = libraries[name]
            if (stage / file.name).exists():
                raise RuntimeError(f"Conflicting runtime file {file.name}")
            shutil.copy2(file, stage)
            copied[name] = file
            pending.append(file)
    if "swiftcore.dll" not in copied:
        raise RuntimeError("Engine did not resolve the Swift runtime")
    # The CLI distribution gets the identical engine and runtime set.
    for name in sorted(copied):
        print(copied[name].name)


if __name__ == "__main__":
    stage_engine(Path(sys.argv[1]).resolve(strict=True), sys.argv[2])
