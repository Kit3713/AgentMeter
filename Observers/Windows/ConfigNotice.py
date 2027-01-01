"""One nonrecursive Windows notification batch for a disposable .mcp.json.

The caller owns an already scoped, non-reparse directory handle. This module
never chooses a path or reads file contents. No production watchers are armed.
"""
import ctypes as c
from ctypes import wintypes as w
from pathlib import Path
import struct
import sys
import tempfile

CAPACITY = 4096
TARGET = ".mcp.json".encode("utf-16-le")


def decode(batch):
    """Collapse FILE_NOTIFY_INFORMATION to one category. Reject a broken tail."""
    if not 12 <= len(batch) <= CAPACITY:
        return "partial"
    pos, match = 0, False
    while pos + 12 <= len(batch):
        next_pos, action, length = struct.unpack_from("<III", batch, pos)
        end = pos + 12 + length
        if action not in (1, 2, 3, 4, 5) or not length or length % 2 or end > len(batch):
            return "partial"
        if batch[pos+12:end] == TARGET:
            match = True
        if not next_pos:
            if len(batch) - end > 3:
                return "partial"
            return "configNotice" if match else "noMatch"
        if next_pos % 4 or pos + next_pos < end:
            return "partial"
        pos += next_pos
    return "partial"


def controls():
    packet = struct.pack("<III", 0, 1, len(TARGET)) + TARGET
    assert decode(packet) == "configNotice"
    for i in range(len(packet)):
        assert decode(packet[:i]) == "partial"
    assert decode(packet + b"x" * 4) == "partial"
    first = struct.pack("<I", 32) + packet[4:] + b"\0\0"
    assert decode(first + packet) == "configNotice"
    assert decode(first + packet[:-1]) == "partial"
    assert decode(struct.pack("<I", 8) + first[4:]) == "partial"
    assert decode(struct.pack("<III", 0, 0, len(TARGET)) + TARGET) == "partial"
    assert decode(b"x" * (CAPACITY+1)) == "partial"
    assert observe(None, False, lambda: None) == "unavailable"


if sys.platform == "win32":
    kernel = c.WinDLL("kernel32", use_last_error=True)
    Ptr, Handle, Dword = c.c_void_p, w.HANDLE, w.DWORD

    class Overlapped(c.Structure):
        _fields_ = (("internal", c.c_size_t), ("info", c.c_size_t),
                    ("offset", Dword), ("high", Dword), ("event", Handle))

    def api(name, result, *args):
        fn = getattr(kernel, name)
        fn.restype, fn.argtypes = result, args
        return fn

    open_dir = api("CreateFileW", Handle, w.LPCWSTR, Dword, Dword, Ptr, Dword, Dword, Handle)
    attributes = api("GetFileInformationByHandleEx", w.BOOL, Handle, c.c_int, Ptr, Dword)
    create_event = api("CreateEventW", Handle, Ptr, w.BOOL, w.BOOL, w.LPCWSTR)
    changes = api("ReadDirectoryChangesW", w.BOOL, Handle, Ptr, Dword, w.BOOL, Dword, Ptr, Ptr, Ptr)
    result = api("GetOverlappedResult", w.BOOL, Handle, Ptr, Ptr, w.BOOL)
    wait_one = api("WaitForSingleObject", Dword, Handle, Dword)
    cancel = api("CancelIoEx", w.BOOL, Handle, Ptr)
    close = api("CloseHandle", w.BOOL, Handle)


def observe(directory, granted, armed, timeout_ms=3000):
    """Observe one batch only. Do not attribute changes to the issuer of the probe."""
    if sys.platform != "win32" or not granted or not directory or not 1 <= timeout_ms <= 3000:
        return "unavailable"
    tag = (Dword * 2)()
    # FileAttributeTagInfo. Reject reparse points and non-directories.
    if not attributes(directory, 9, c.byref(tag), c.sizeof(tag)) or tag[0] & 0x410 != 0x10:
        return "unavailable"
    pending = Overlapped()
    buffer = (Dword * (CAPACITY // 4))()
    copied = Dword()
    pending.event = create_event(None, True, False, None)
    if not pending.event:
        return "unavailable"
    try:
        # File names, sizes and last writes only. Never request a subtree.
        if not changes(directory, buffer, CAPACITY, False, 1 | 8 | 16, None, c.byref(pending), None):
            return "unavailable"
        try:
            armed()
            if wait_one(pending.event, timeout_ms) != 0:
                return "partial"
        finally:
            # Cancellation is asynchronous. Drain before the OVERLAPPED or buffer goes away.
            if wait_one(pending.event, 0) != 0:
                cancel(directory, c.byref(pending))
            completed = result(directory, c.byref(pending), c.byref(copied), True)
        if not completed or not 0 < copied.value <= CAPACITY:
            return "partial"
        return decode(c.string_at(buffer, copied.value))
    finally:
        c.memset(buffer, 0, CAPACITY)
        close(pending.event)


def fixture():
    controls()
    if sys.platform != "win32":
        raise SystemExit("Windows required")
    for mode, expected in (("timeout", "partial"), ("neighbor", "noMatch"), ("create", "configNotice"),
                           ("rewrite", "configNotice"), ("remove", "configNotice")):
        with tempfile.TemporaryDirectory(prefix="agentmeter-config-") as scratch:
            base = Path(scratch)
            target = base / ".mcp.json"
            if mode in ("rewrite", "remove"):
                target.write_bytes(b"{}")
            # FILE_LIST_DIRECTORY, all share modes, OPEN_EXISTING,
            # BACKUP_SEMANTICS | OPEN_REPARSE_POINT | OVERLAPPED.
            handle = open_dir(scratch, 1, 7, None, 3, 0x42200000, None)
            if handle in (None, c.c_void_p(-1).value):
                raise RuntimeError("Directory probe unavailable")

            def change():
                if mode == "timeout":
                    return
                if mode == "neighbor":
                    (base / ".mcp.json.bak").write_bytes(b"{}")
                elif mode == "remove":
                    target.unlink()
                else:
                    target.write_bytes(b'{"mcpServers":{}}')

            try:
                assert observe(handle, False, change) == "unavailable"
                state = observe(handle, True, change, 50 if mode == "timeout" else 3000)
                assert state == expected, (mode, state)
            finally:
                close(handle)
            print("PASS Windows configuration", mode, state, flush=True)
