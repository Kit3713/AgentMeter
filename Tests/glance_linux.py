"""Build Linux add-ons in a disposable directory and check synthetic readings.

Pass --qt-bin /path/to/Qt/bin for the offscreen presentation tests. The CLI,
Plasma desktop and GNOME Shell are never started by this script.
"""
import argparse
import hashlib
import json
import os
from pathlib import Path
import shutil
import struct
import subprocess
import sys
import tempfile
from xml.etree import ElementTree
import zipfile

ROOT = Path(__file__).resolve().parents[1]
SRC = ROOT / "Integrations/Linux"
UUID = "agentmeter@kit3713.github.io"


def run(*args, **kwargs):
    return subprocess.run(args, check=True, timeout=60, **kwargs)


def unpack(output, target):
    records = {}
    for line in (output / "SHA256SUMS").read_text(encoding="ascii").splitlines():
        digest, name = line.split("  ", 1)
        assert Path(name).name == name and name not in records
        path = output / name
        assert digest == hashlib.sha256(path.read_bytes()).hexdigest()
        records[name] = digest
        if target is None:
            continue
        with zipfile.ZipFile(path) as package:
            files = package.infolist()
            assert package.testzip() is None
            assert len({f.filename for f in files}) == len(files)
            assert len(files) < 42 and sum(f.file_size for f in files) < 2_000_000
            for item in files:
                key = item.filename
                assert not key.startswith("/") and ".." not in key.split("/")
                assert not key.endswith((".py", ".o", ".so"))
                if name == "agentmeter-native-linux.zip":
                    assert key.startswith("agentmeter-native-linux/")
                    assert key.endswith((".cpp", ".txt", ".in", ".desktop", ".h", ".c", ".inc", ".md", "/LICENSE"))
                else:
                    assert not key.endswith((".in", ".c"))
                assert (item.external_attr >> 16) == 0o100644
            package.extractall(target / name)
    assert len(records) == 6
    return records


def inspect(target):
    shell = target / (UUID + ".shell-extension.zip")
    cinnamon = target / "agentmeter-cinnamon.zip" / UUID
    plasma = target / "agentmeter-plasma6.plasmoid"
    quick = target / "agentmeter-quickshell.zip" / "agentmeter"
    native = target / "agentmeter-native-linux.zip" / "agentmeter-native-linux"
    sources = [p for p in native.rglob("*") if p.is_file()]
    assert len(sources) == 15
    for file in sources:
        assert file.read_bytes() == (ROOT / file.relative_to(native)).read_bytes()
    for directory in (shell, cinnamon):
        assert json.loads((directory / "metadata.json").read_bytes())["uuid"] == UUID
    for file in [shell / "extension.js", shell / "prefs.js", cinnamon / "applet.js"]:
        script = file.read_bytes()
        if file.name != "prefs.js":
            assert script.count(b"function subscribe(") == 1
            assert b"Gio.Subprocess.new(argv" in script and b"/bin/sh" not in script
        run("node", "--input-type=module", "--check", input=script)
    run("node", ROOT / "Tests/glance_linux_shell.js", shell / "extension.js", cinnamon / "applet.js")
    settings = json.loads((cinnamon / "settings-schema.json").read_bytes())
    assert settings["target"]["default"] == "@local"
    assert settings["provider"]["options"]["Antigravity + Claude"] == 4
    compiler = shutil.which("glib-compile-schemas")
    if compiler:
        run(compiler, "--strict", "--dry-run", shell / "schemas")
    else:
        print("SKIP GLib schema compiler unavailable")
    metadata = json.loads((plasma / "metadata.json").read_bytes())
    assert metadata["KPlugin"]["Id"] == "io.github.kit3713.agentmeter"
    assert metadata["KPackageStructure"] == "Plasma/Applet"
    ui = plasma / "contents/ui"
    config = ElementTree.parse(plasma / "contents/config/main.xml")
    keys = {item.attrib["name"] for item in config.findall(".//{*}entry")}
    page = (ui / "Preferences.qml").read_text(encoding="utf-8")
    assert len(keys) == 9 and all("cfg_" + key + ":" in page for key in keys)
    for directory in [ui, quick / "AgentMeter", shell, cinnamon]:
        files = list((directory / "marks").glob("*.png"))
        assert len(files) == 12
        for name in files:
            data = name.read_bytes()
            assert data[:8] == b"\x89PNG\r\n\x1a\n"
            assert struct.unpack_from(">II", data, 16) == (400, 160)
            assert data == (ui / "marks" / name.name).read_bytes()
    for directory in [plasma, quick, shell, cinnamon]:
        assert (directory / "LICENSE-LobeHub").read_bytes() == (ROOT / "Logos/LICENSE").read_bytes()
        assert (directory / "LICENSE").read_bytes() == (ROOT / "LICENSE").read_bytes()
    bars = target / "agentmeter-bars.zip" / "agentmeter-bars"
    for file, style in [("polybar.ini", "polybar"), ("waybar.jsonc", "waybar"),
                        ("i3bar.conf", "i3bar"), ("xfce-genmon.txt", "genmon")]:
        content = (bars / file).read_text(encoding="utf-8")
        assert "agentmeter glance" in content and "--format " + style in content
        assert ("--watch" in content) == (style != "genmon")
    assert json.loads((bars / "waybar.jsonc").read_bytes())["custom/agentmeter"]["return-type"] == "json"
    print("PASS archive structure, settings, bundle syntax, 12 shared atlases, MIT notices and bar commands")
    return ui, quick


def offscreen(bin_dir, temp, ui, quick):
    home = temp / "profile"
    home.mkdir(mode=0o700)
    env = dict(os.environ, HOME=str(home), XDG_CONFIG_HOME=str(home), XDG_CACHE_HOME=str(home),
               XDG_RUNTIME_DIR=str(home), QT_QPA_PLATFORM="offscreen",
               QT_QUICK_BACKEND="software", QML_DISABLE_DISK_CACHE="1")
    suite = temp / "qml-cases"
    shutil.copytree(ROOT / "Tests/glance_linux_qml", suite)
    meter = suite / "Meter"
    meter.mkdir()
    shutil.copytree(ui / "marks", meter / "marks")
    for name in ["Glance.js", "CompactMeter.qml", "FullMeter.qml", "QuotaRow.qml",
                 "QuotaLogo.qml", "MeterFeed.qml"]:
        assert (ui / name).read_bytes() == (quick / "AgentMeter" / name).read_bytes()
        shutil.copyfile(ui / name, meter / name)
    imports = []
    if sys.platform.startswith("linux") and env.get("QML_IMPORT_PATH"):
        for directory in env["QML_IMPORT_PATH"].split(os.pathsep):
            if directory:
                imports.extend(["-I", directory])
    run(bin_dir / "qmllint", *imports, *sorted(meter.glob("*.qml")), cwd=temp, env=env)
    generator = bin_dir.parent / "libexec/qmlcachegen"
    for i, file in enumerate([*ui.parent.rglob("*.qml"), *quick.rglob("*.qml")]):
        run(generator, "-o", temp / f"parsed-{i}.qmlc", file, env=env)
    run(bin_dir / "qmltestrunner", "-input", suite, cwd=temp, env=env)
    print("PASS offscreen Qt presentation and input, excluding shell-specific imports")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--qt-bin", type=Path)
    args = parser.parse_args()
    if not __debug__:
        parser.error("Run with assertions enabled")
    run("node", ROOT / "Tests/glance_linux.js")
    with tempfile.TemporaryDirectory(prefix="am-glance-linux-") as work:
        temp = Path(work)
        for stage in ("first", "repeat"):
            run(sys.executable, "-I", "-B", SRC / "package.py", "--output", temp / stage)
        target = temp / "inspect"
        assert unpack(temp / "first", target) == unpack(temp / "repeat", None)
        print("PASS repeatable archive bytes with this compiler and zlib")
        ui, quick = inspect(target)
        if args.qt_bin:
            offscreen(args.qt_bin.resolve(), temp, ui, quick)
        else:
            print("SKIP offscreen rendering. Pass --qt-bin to run Qt Quick tests.")


if __name__ == "__main__":
    main()
