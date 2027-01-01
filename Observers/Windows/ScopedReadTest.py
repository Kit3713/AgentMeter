"""Bounded test of Windows I/O evidence from a cooperative fixture only.

No path, process, command, network or credential input. The CLI accepts only
--with-engine on the parent. The isolated child receives unnamed handles.
"""
from contextlib import ExitStack
import ctypes as c
from ctypes import wintypes as w
import os
import runpy
from pathlib import Path
import subprocess
import sys
import tempfile
import time

SIZE = 37
WAIT_MS = 8000
PARTIAL, UNAVAILABLE = "partial", "unavailable"


def classify(before, after, elapsed, granted=True):
    """Only meaningful for one serialized operation in the controlled child."""
    if not granted or not before or not after:
        return UNAVAILABLE
    pid, birth, position, reads, transferred = before
    if pid <= 0 or birth <= 0 or after[:2] != (pid, birth) or not 0 <= elapsed < WAIT_MS:
        return UNAVAILABLE
    moved, operations, count = after[2]-position, after[3]-reads, after[4]-transferred
    if position == 0 and moved == SIZE and operations == 1 and count == SIZE:
        return "fixtureRead"
    if moved == 0 and operations in (0, 1) and count == 0:
        return "noWitness"
    return PARTIAL


def controls():
    initial = (11, 1 << 33, 0, 82, 1024)
    final = (11, 1 << 33, SIZE, 83, 1024+SIZE)
    assert classify(initial, final, 1) == "fixtureRead"
    assert classify(initial, final, 1, False) == UNAVAILABLE
    assert classify(initial, None, 1) == UNAVAILABLE
    assert classify(initial, final, WAIT_MS) == UNAVAILABLE
    for index, value in enumerate([12, 1 << 34, SIZE-1, 84, 1024]):
        changed = list(final)
        changed[index] = value
        expected = UNAVAILABLE if index < 2 else PARTIAL
        assert classify(initial, tuple(changed), 1) == expected
    assert classify(initial, initial, 1) == "noWitness"


if sys.platform == "win32":
    kernel = c.WinDLL("kernel32", use_last_error=True)
    Handle, Dword = w.HANDLE, w.DWORD
    Ptr = c.c_void_p

    def api(name, result, *args):
        fn = getattr(kernel, name)
        fn.restype, fn.argtypes = result, args
        return fn

    create_event = api("CreateEventW", Handle, Ptr, w.BOOL, w.BOOL, w.LPCWSTR)
    signal = api("SetEvent", w.BOOL, Handle)
    wait_one = api("WaitForSingleObject", Dword, Handle, Dword)
    close = api("CloseHandle", w.BOOL, Handle)
    seek = api("SetFilePointerEx", w.BOOL, Handle, c.c_longlong, Ptr, Dword)
    read = api("ReadFile", w.BOOL, Handle, Ptr, Dword, Ptr, Ptr)
    current = api("GetCurrentProcess", Handle)
    duplicate = api("DuplicateHandle", w.BOOL, Handle, Handle, Handle, Ptr, Dword, w.BOOL, Dword)
    open_process = api("OpenProcess", Handle, Dword, w.BOOL, Dword)
    pid_for = api("GetProcessId", Dword, Handle)
    times = api("GetProcessTimes", w.BOOL, Handle, Ptr, Ptr, Ptr, Ptr)
    io_counters = api("GetProcessIoCounters", w.BOOL, Handle, Ptr)


def require(value):
    if not value:
        raise c.WinError(c.get_last_error())
    return value


def wait(event):
    if wait_one(event, WAIT_MS) != 0:
        raise TimeoutError("Incomplete fixture handshake")


def child(mode, handle, ready, start, done, release):
    # Complete Python startup and allocate buffers before the measured interval.
    block, size = c.create_string_buffer(SIZE), Dword()
    require(signal(ready))
    wait(start)
    success = True
    if mode in ("read", "eof"):
        success = read(handle, block, SIZE, c.byref(size), None) and size.value == (SIZE if mode == "read" else 0)
    elif mode == "seek":
        success = seek(handle, SIZE, None, 0)
    elif mode != "idle":
        success = False
    require(signal(done))
    wait(release)
    return 0 if success else 1


def snapshot(process, expected_pid, file):
    # The parent also retains Popen's original process handle until child exit.
    pid = require(pid_for(process))
    birth, end, system, user = (w.FILETIME() for _ in range(4))
    require(times(process, c.byref(birth), c.byref(end), c.byref(system), c.byref(user)))
    created = (birth.dwHighDateTime << 32) | birth.dwLowDateTime
    position = c.c_longlong()
    require(seek(file, 0, c.byref(position), 1))  # FILE_CURRENT
    counters = (c.c_ulonglong * 6)()  # IO_COUNTERS, read operations and read transfers
    require(io_counters(process, counters))
    if expected_pid != pid or wait_one(process, 0) != 258:  # WAIT_TIMEOUT = still running
        raise RuntimeError("Changed process identity")
    return pid, created, position.value, counters[0], counters[3]


def observe(mode):
    import msvcrt
    with ExitStack() as stack:
        def retained(h):
            stack.callback(close, require(h))
            return h

        # One exclusive, temporary, known-size file. No user-selected path.
        tmp = stack.enter_context(tempfile.TemporaryFile(buffering=0))
        if os.write(tmp.fileno(), b"x" * SIZE) != SIZE:
            raise RuntimeError("Incomplete fixture")
        file = msvcrt.get_osfhandle(tmp.fileno())
        require(seek(file, SIZE if mode == "eof" else 0, None, 0))
        reader = Handle()
        # FILE_READ_DATA | SYNCHRONIZE. The child cannot write or delete via this handle.
        require(duplicate(current(), file, current(), c.byref(reader), 0x100001, True, 0))
        handles = [retained(reader.value)]
        for _ in range(4):
            h = retained(create_event(None, True, False, None))
            os.set_handle_inheritable(h, True)
            handles.append(h)
        ready, start, done, release = handles[1:]
        startup = subprocess.STARTUPINFO(lpAttributeList={"handle_list": handles})
        env = {k: v for k, v in os.environ.items() if k.upper() in {"SYSTEMROOT", "WINDIR", "TEMP", "TMP"}}
        args = [sys.executable, "-I", "-B", "-S", str(Path(__file__).resolve()), "--child", mode, *map(str, handles)]
        with subprocess.Popen(args, startupinfo=startup, env=env, close_fds=True) as helper:
            try:
                wait(ready)
                # PROCESS_QUERY_LIMITED_INFORMATION | SYNCHRONIZE, only our retained child.
                process = retained(open_process(0x101000, False, helper.pid))
                begin = time.monotonic_ns()
                before = snapshot(process, helper.pid, file)
                require(signal(start))
                wait(done)
                after = snapshot(process, helper.pid, file)
                elapsed = (time.monotonic_ns() - begin) / 1_000_000
            finally:
                signal(start)
                signal(release)
            if helper.wait(timeout=10) != 0:
                raise RuntimeError("Helper operation failed")
        return classify(before, after, elapsed), before[:2], elapsed


def verify_engine(receipts):
    folder = Path(__file__).resolve().parent
    with tempfile.TemporaryDirectory() as scratch:
        executable = Path(scratch) / "fixture.exe"
        subprocess.run(["swiftc", "-swift-version", "5", "-warnings-as-errors",
                        folder.parents[1] / "src/Engine/AIBehavior.swift",
                        folder / "FixtureSignal.swift", "-o", executable], check=True, timeout=120)
        # No paths or content. The short-lived identities stay inside this isolated test.
        data = "".join("%s %d %d %d\n" % row for row in receipts)
        subprocess.run([executable], input=data.encode(), check=True, timeout=15)


def main(args):
    if not __debug__:
        raise SystemExit("Run with assertions enabled")
    if args == ["--controls"]:
        runpy.run_path(str(Path(__file__).with_name("ConfigNotice.py")))["controls"]()
        controls()
        print("PASS synthetic lifetime, denial, timeout and ambiguous counters")
        return 0
    if sys.platform != "win32":
        raise SystemExit("Windows required for the scoped read probe")
    if len(args) == 7 and args[0] == "--child":
        return child(args[1], *map(int, args[2:]))
    if args not in ([], ["--with-engine"]):
        raise SystemExit("Expected no options or --with-engine")
    controls()
    receipts = []
    for mode, expected in (("idle", "noWitness"), ("seek", PARTIAL), ("eof", "noWitness"), ("read", "fixtureRead")):
        status, identity, elapsed = observe(mode)
        if status != expected:
            raise RuntimeError(f"Unexpected {mode} coverage: {status}")
        receipts.append((status, *identity, int(time.time())))
        print(f"PASS {mode} {status} {elapsed:.2f} ms", flush=True)
    runpy.run_path(str(Path(__file__).with_name("ConfigNotice.py")))["fixture"]()
    if args:
        verify_engine(receipts)
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main(sys.argv[1:]))
    except OSError as exc:
        state = "denied" if getattr(exc, "winerror", 0) == 5 else "unavailable"
        raise SystemExit(f"Windows observation {state} ({getattr(exc, 'winerror', 0)})") from None
