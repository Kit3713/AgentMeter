"""Exercise the real Qt window, console query and second-launch IPC offscreen.

Only two disposable profiles are used. The surrounding home has synthetic
canaries so a fallback can be detected without exposing a real account.
"""
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile
import time


def windows_shared_directory(folder):
    """Create one empty test-only directory with a non-inherited Everyone read grant."""
    import ctypes
    from ctypes import wintypes

    class Attributes(ctypes.Structure):
        _fields_ = [("size", wintypes.DWORD), ("descriptor", wintypes.LPVOID), ("inherit", wintypes.BOOL)]

    kernel = ctypes.WinDLL("kernel32", use_last_error=True)
    convert = ctypes.WinDLL("advapi32", use_last_error=True).ConvertStringSecurityDescriptorToSecurityDescriptorW
    convert.argtypes = (wintypes.LPCWSTR, wintypes.DWORD, ctypes.POINTER(wintypes.LPVOID), wintypes.LPDWORD)
    convert.restype = wintypes.BOOL
    create = kernel.CreateDirectoryW
    create.argtypes = (wintypes.LPCWSTR, ctypes.POINTER(Attributes))
    create.restype = wintypes.BOOL
    kernel.LocalFree.argtypes = (wintypes.LPVOID,)
    kernel.LocalFree.restype = wintypes.LPVOID
    # Match Python's private mkdir ACL except for the final directory-only
    # read permission. No existing file or parent permissions are modified.
    acl = "D:P(A;OICI;FA;;;SY)(A;OICI;FA;;;BA)(A;OICI;FA;;;OW)(A;;FR;;;WD)"
    descriptor = wintypes.LPVOID()
    if not convert(acl, 1, ctypes.byref(descriptor), None):
        raise AssertionError(f"Test permission descriptor failed with code {ctypes.get_last_error()}")
    try:
        attributes = Attributes(ctypes.sizeof(Attributes), descriptor, False)
        if not create(str(folder), ctypes.byref(attributes)):
            raise AssertionError(f"Test directory creation failed with code {ctypes.get_last_error()}")
    finally:
        kernel.LocalFree(descriptor)


def diagnostic(log):
    # Surface only fixed labels and numeric test state, never paths or plugin output.
    match = re.search(r"Isolated dashboard (?:assertion failed at InteractiveDesktop\.h line \d+, step \d+"
                      r"(?:, selectors [01]/[01], room \d+, hint \d+, fonts [01](?:, tab width \d+)?)?"
                      r"|startup failed at (?:profile-validation|offscreen-request|offscreen-plugin|"
                      r"engine-profile|instance-reopen|instance-lock))", log.decode(errors="replace"))
    return match.group() if match else ""


def window_diagnostic(log, root):
    log.seek(0)
    issue = diagnostic(log.read())
    if issue:
        return issue
    # Windows GUI applications can route warnings to the debugger. Accept
    # only the same fixed failure labels from this disposable fixture.
    try:
        with (root / "data/qt/window-failure").open("rb") as report:
            return diagnostic(report.read(256))
    except OSError:
        return ""


def seed(folder, name, tokens):
    folder.mkdir(parents=True, exist_ok=True)
    event = {"id": name, "model": name, "done": True, "created": int(time.time()),
             "prompt_eval_count": tokens - 4, "eval_count": 4}
    (folder / "sample.jsonl").write_text(json.dumps(event) + "\n", encoding="utf-8")


def profile_env(root, fallback):
    env = dict(os.environ, AGENTMETER_TEST_HOME=str(root), QT_QPA_PLATFORM="offscreen",
               XDG_CONFIG_HOME=str(fallback), XDG_DATA_HOME=str(fallback),
               HOME=str(fallback), CFFIXED_USER_HOME=str(fallback),
               CODEX_HOME=str(fallback / "provider-sentinel"), CLAUDE_CONFIG_DIR=str(fallback / "provider-sentinel"))
    if os.name == "nt":
        # Qt 6.8 offscreen uses FreeType and otherwise looks for Qt/lib/fonts.
        # Missing fonts turn each label into full-em blocks, which changes
        # the width of the Quotas toolbar. Use the installed desktop fonts.
        fonts = Path(os.environ["SystemRoot"]) / "Fonts"
        if not fonts.is_dir() or not any(fonts.glob("*.ttf")):
            raise AssertionError("Windows system fonts unavailable for the isolated layout check")
        env["QT_QPA_FONTDIR"] = str(fonts)
    return env


def child(binary, args, env, expected=0):
    result = subprocess.run([str(binary), *args], env=env, stdin=subprocess.DEVNULL,
                            capture_output=True, timeout=10)
    if result.returncode != expected:
        raise AssertionError(f"Expected exit {expected}, got {result.returncode} from {binary.name}. "
                             f"{diagnostic(result.stderr)}")
    if any(x in result.stdout for x in (b"provider-sentinel", b"fallback-workload", b"fallback-data")):
        raise AssertionError("Fallback data appeared in output")
    return result.stdout


def await_hidden(process, log, root):
    deadline = time.monotonic() + 35
    signal = root / "data/qt/window-hidden"
    while time.monotonic() < deadline:
        code = process.poll()
        if code is not None:
            issue = window_diagnostic(log, root)
            raise AssertionError(f"Window quit before handshake with exit {code}. {issue}")
        if signal.exists() and signal.read_bytes() == b"ready":
            return
        time.sleep(0.05)
    raise AssertionError("Dashboard did not complete the keyboard and geometry exercise")


def verify(desktop, cli):
    with tempfile.TemporaryDirectory(prefix="AgentMeter profiles ") as directory:
        base = Path(directory).resolve()
        outer = base / "fallback-data"
        seed(outer / "local", "fallback-workload", 904)
        seed(outer / ".agentmeter/feeds/provider-sentinel", "fallback-workload", 906)
        initial = {f.relative_to(outer): f.read_bytes() for f in outer.rglob("*") if f.is_file()}
        first = base / "First profile"
        other = base / "Second profile"
        first.mkdir(mode=0o700)
        other.mkdir(mode=0o700)
        env = profile_env(first, outer)
        alternate = profile_env(other, outer)

        # Invalid profiles cannot start the normal dashboard or contact its CLI.
        for bad in ("", "relative", str(first)):
            invalid = dict(env, AGENTMETER_TEST_HOME=bad)
            child(desktop, [], invalid, 2)
            child(cli, ["--json"], invalid, 2)
        marker = first / ".agentmeter-test"
        marker.write_bytes(b"nonempty")
        child(desktop, [], env, 2)
        marker.unlink()
        if os.name != "nt":
            destination = base / "outside"
            destination.touch()
            marker.symlink_to(destination)
            child(desktop, [], env, 2)
            marker.unlink()
        marker.touch()
        if os.name == "nt":
            shared = base / "Nonprivate fixture"
            windows_shared_directory(shared)
            (shared / ".agentmeter-test").touch()
            child(desktop, ["--test-dashboard"], profile_env(shared, outer), 2)
            assert not (shared / "data").exists()
        else:
            first.chmod(0o755)
            child(desktop, [], env, 2)
            first.chmod(0o700)
            (first / "data").symlink_to(outer, target_is_directory=True)
            child(desktop, [], env, 2)
            (first / "data").unlink()
        assert not (first / "data").exists()
        (other / ".agentmeter-test").touch()
        for settings in (env, alternate):
            status = json.loads(child(cli, ["index", "status", "--json"], settings))
            assert status.get("testProfile") is True and not status["exists"]
            child(cli, ["local", "--status"], settings, 2)
            child(cli, ["--claude-connection=status"], settings, 2)
            child(cli, ["manage", "sync", "fixture"], settings, 2)
            child(cli, ["accounts", "--help"], settings)
        seed(first / "local", "first-example", 42)
        seed(other / "local", "second-example", 173)
        processes, logs = [], []
        try:
            for settings, root in ((env, first), (alternate, other)):
                # A full, unread stderr pipe can block the offscreen plugin
                # when it emits size warnings during a window restoration.
                log = tempfile.TemporaryFile(dir=base)
                logs.append(log)
                window = subprocess.Popen([str(desktop), "--test-dashboard"], env=settings,
                                          stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=log)
                processes.append(window)
                await_hidden(window, log, root)
                assert (root / "data/qt/dashboard.lock").is_file()
                if root == first:
                    # The second profile cannot read the first window or its summary.
                    child(cli, ["--json"], alternate, 2)
            for i, (settings, root, expected) in enumerate(((env, first, 42), (alternate, other, 173))):
                report = json.loads(child(cli, ["--json"], settings))
                assert report.get("liveDashboard") is True and report.get("testProfile") is True
                assert report["today"]["total"] == expected
                assert "monitor" in report["impact"]
                lock = root / "data/qt/dashboard.lock"
                owner = lock.read_bytes()
                child(desktop, [], settings)
                assert processes[i].poll() is None and owner and lock.read_bytes() == owner
                reopened = json.loads(child(cli, ["--json"], settings))
                assert reopened.get("liveDashboard") is True and reopened.get("testProfile") is True
                assert reopened["today"]["total"] == expected and "monitor" in reopened["impact"]
                (root / "data/qt/window-checked").touch(exist_ok=False)
                code = processes[i].wait(timeout=10)
                if code:
                    issue = window_diagnostic(logs[i], root)
                    raise AssertionError(f"Window quit after reopen with exit {code}. {issue}")
                assert not (root / "data/qt/dashboard.lock").exists()
                assert any(b"geometry=" in f.read_bytes() for f in (root / "data/qt/settings").rglob("*.ini"))
                child(cli, ["--json"], settings, 2)
                assert not (root / "data/fleet-policy.json").exists()
                assert not (root / "data/FleetWatcher.lock").exists()
                assert not (root / "data/qt/accounts.json").exists()
        finally:
            for window in processes:
                if window.poll() is None:
                    window.terminate()
                    window.wait(timeout=5)
            for log in logs:
                log.close()
        assert initial == {f.relative_to(outer): f.read_bytes() for f in outer.rglob("*") if f.is_file()}
    print("PASS  Two private Qt windows, eight sections and sixteen views, scrolling, live CLI and second launches")


if __name__ == "__main__":
    if len(sys.argv) != 3:
        sys.exit("Usage: python3 Tests/desktop_profile.py DESKTOP_EXECUTABLE CLI_EXECUTABLE")
    verify(Path(sys.argv[1]).resolve(), Path(sys.argv[2]).resolve())
