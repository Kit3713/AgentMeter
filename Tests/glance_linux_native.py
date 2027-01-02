"""Private test-session activation only. Invoked by check-ubuntu.sh."""
import configparser
import os
from pathlib import Path
import socket
import subprocess
import sys
import time
import zipfile

REPO = Path(__file__).resolve().parents[1]
UUID = "agentmeter@kit3713.github.io"
SERVICE = "io.github.kit3713.AgentMeter.Runner"


def fixture(stage):
    # Only disposable, fabricated data is available to these readers.
    (stage / "bin").mkdir()
    cli = stage / "bin/agentmeter"
    cli.write_text('''#!/usr/bin/python3 -IB
import json, os, sys, time
from pathlib import Path
args = sys.argv[1:]
assert args[0] == "glance" and "--json" in args
assert "WAYLAND_SOCKET" not in os.environ
assert "X_PRIVILEGED_WAYLAND_SOCKET" not in os.environ
preset = args[args.index("--preset")+1]
host = "@fleet" if "--fleet" in args else args[args.index("--machine")+1] if "--machine" in args else "@local"
scope = {"@fleet":"fleet", "@local":"local"}.get(host, "machine")
now = int(time.time())
record = dict(schema=1, host=host, scope=scope, preset=preset, state="denied" if host=="revoked" else "partial",
    title="Test reading", compact="2 waiting", detail="18 MB/s AI writes", source="cached",
    observedAt=now-4, ageSeconds=4, validUntil=now+50, metrics=[],
    quotas=[dict(provider=3, label="AG Claude/GPT", minutes=300, leftPct=28.5, reset=now+3600)])
print(json.dumps(record, ensure_ascii=False), flush=True)
if "--watch" in args:
    Path(os.environ["XDG_RUNTIME_DIR"], "agentmeter-started").touch()
    time.sleep(8)
''', encoding="utf-8")
    cli.chmod(0o700)


def runner(stage):
    desktop = stage / "install/share/krunner/dbusplugins/agentmeter.desktop"
    entry = configparser.ConfigParser(interpolation=None)
    entry.read(desktop)
    assert entry["Desktop Entry"]["X-Plasma-DBusRunner-Service"] == SERVICE

    def invoke(method, *arguments):
        return subprocess.check_output([
            "gdbus", "call", "--session", "--dest", SERVICE, "--object-path", "/runner",
            "--method", "org.kde.krunner1." + method, *arguments
        ], timeout=10, text=True)

    invoke("Actions")
    live = invoke("Match", "agentmeter build builder")
    assert "2 waiting" in live and "builder" in live and "cached" in live
    assert "Fleet" in invoke("Match", "agentmeter fleet")
    denied = invoke("Match", "agentmeter quota revoked")
    assert "Access denied" in denied and "2 waiting" not in denied
    assert "AgentMeter" not in invoke("Match", "agentmeter quota invalid;input")
    invoke("Teardown")
    print("PASS KRunner activation on an isolated session bus, scope, denial and syntax")


def gnome(stage):
    folder = stage / "shell"
    with zipfile.ZipFile(stage / "packages" / (UUID + ".shell-extension.zip")) as archive:
        archive.extractall(folder)
    entry = (folder / "extension.js").read_text(encoding="utf-8")
    # Exercise the packaged asynchronous reader and Cairo drawing in real GJS.
    # St is only available inside a shell. The synthetic actor supplies a
    # fixed offscreen drawing surface and never starts a desktop session.
    start = entry.index("function presets()")
    end = entry.index("export default class AgentMeter")
    script = '''import Cairo from "cairo";
import Gio from "gi://Gio";
import GLib from "gi://GLib";
''' + entry[start:end] + '''
class DrawingArea {
    constructor() { this.surface = new Cairo.ImageSurface(Cairo.Format.ARGB32, 80, 80); }
    get_surface_size() { return [80, 80]; }
    get_context() { return new Cairo.Context(this.surface); }
    get_theme_node() { return {get_foreground_color: () => ({red:255, green:255, blue:255})}; }
    connect(name, callback) { this.repaint = callback; return 1; }
    queue_repaint() { this.repaint(this); }
    disconnect() { this.repaint = null; }
}
const St = {DrawingArea};
const loop = new GLib.MainLoop(null, false);
let ok = false;
const decoder = new TextDecoder();
const done = subscribe("builder", "quota", row => {
    if (row.state !== "partial")
        return;
    const icon = logoRenderer(new DrawingArea(), GLib.get_current_dir());
    const plan = choose(row, 3, 300);
    icon.update(plan, 0);
    quotaBar(plan, 0).queue_repaint();
    icon.destroy();
    ok = plan.left === 28.5;
    loop.quit();
}, bytes => decoder.decode(bytes));
const deadline = GLib.timeout_add_seconds(GLib.PRIORITY_DEFAULT, 5, () => {
    loop.quit();
    return GLib.SOURCE_REMOVE;
});
loop.run();
done();
if (!ok)
    throw new Error("Missing synthetic shell reading");
GLib.Source.remove(deadline);
print("PASS GJS stdio, framing, cancellation, Cairo quota mask and gradient");
'''
    (folder / "test.mjs").write_text(script, encoding="utf-8")
    subprocess.run(["gjs", "-m", "test.mjs"], cwd=folder, check=True, timeout=12)


def stop(child):
    if child.poll() is None:
        child.terminate()
        try:
            child.wait(timeout=4)
        except subprocess.TimeoutExpired:
            child.kill()
            child.wait(timeout=3)


def cosmic(stage):
    runtime = Path(os.environ["XDG_RUNTIME_DIR"])
    (runtime / "agentmeter-started").unlink(missing_ok=True)
    desktop = stage / "install/share/applications/io.github.kit3713.AgentMeter.Panel.desktop"
    entry = configparser.ConfigParser(interpolation=None)
    entry.read(desktop)
    assert entry["Desktop Entry"].getboolean("X-CosmicApplet")
    binary = stage / "install/libexec/agentmeter-cosmic"
    assert entry["Desktop Entry"]["Exec"] == '"' + str(binary) + '"'
    assert subprocess.run([binary], timeout=5).returncode == 2  # no nested display
    log = stage / "weston.log"
    display = runtime / "am-headless"
    server = subprocess.Popen(["weston", "--backend=headless-backend.so", "--no-config",
                               "--shell=kiosk-shell.so", "--idle-time=0",
                               "--socket=" + display.name, "--log=" + str(log)])
    try:
        for _ in range(80):
            if display.is_socket() or server.poll() is not None:
                break
            time.sleep(0.1)
        assert display.is_socket(), log.read_text()[-1024:]
        with socket.socket(socket.AF_UNIX) as conn, (stage / "surface.log").open("w") as trace:
            conn.connect(str(display))
            # Hand the applet the same kind of connected descriptor used by
            # the panel. No system compositor or privileged socket is used.
            env = dict(os.environ, WAYLAND_SOCKET=str(conn.fileno()), COSMIC_PANEL_SIZE="S",
                       COSMIC_PANEL_ANCHOR="Top", COSMIC_PANEL_BACKGROUND="Dark",
                       WAYLAND_DEBUG="client")
            child = subprocess.Popen([binary], pass_fds=(conn.fileno(),), env=env, stderr=trace)
            try:
                for _ in range(100):
                    if (runtime / "agentmeter-started").exists() or child.poll() is not None:
                        break
                    time.sleep(0.1)
                trace_text = (stage / "surface.log").read_text(errors="replace")
                assert child.poll() is None and (runtime / "agentmeter-started").exists(), trace_text[-700:]
                assert "xdg_toplevel" in trace_text and ".commit(" in trace_text
            finally:
                stop(child)
        print("PASS COSMIC desktop metadata and private Wayland handoff under headless Weston")
    finally:
        stop(server)


def main():
    stage = Path(sys.argv[1]).resolve(strict=True)
    assert stage.name.startswith("agentmeter-panel.") and os.getuid() != 0
    assert Path.home() == stage / "home"
    assert Path(os.environ["XDG_RUNTIME_DIR"]) == stage / "run"
    assert os.environ["PATH"].split(":")[0] == str(stage / "bin")
    assert os.environ["DBUS_SESSION_BUS_ADDRESS"]
    fixture(stage)
    runner(stage)
    gnome(stage)
    cosmic(stage)


if __name__ == "__main__":
    if not __debug__:
        raise SystemExit("Enable assertions")
    main()
