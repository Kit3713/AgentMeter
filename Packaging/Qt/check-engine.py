"""Exercise the packaged Swift ABI without a developer toolchain on PATH."""
import ctypes
import os
from pathlib import Path
import sys


def check(folder):
    if sys.platform == "win32":
        file = folder / "AgentMeterEngine.dll"
        with os.add_dll_directory(str(folder)):
            bridge = ctypes.CDLL(str(file))
    else:
        suffix = "dylib" if sys.platform == "darwin" else "so"
        file = folder / f"libAgentMeterEngine.{suffix}"
        bridge = ctypes.CDLL(str(file))
    version = bridge.am_engine_v1_version
    version.argtypes = []
    version.restype = ctypes.c_uint32
    timed = bridge.am_engine_v1_timed_rate
    timed.argtypes = [ctypes.c_int64, ctypes.c_int64]
    timed.restype = ctypes.c_int64
    scope = bridge.am_engine_v1_agent_scope
    scope.argtypes = [ctypes.c_char_p]
    scope.restype = ctypes.c_int32
    visible = bridge.am_engine_v1_agent_visible
    visible.argtypes = [ctypes.c_int32, ctypes.c_int64, ctypes.c_int64] + [ctypes.c_int32] * 5
    visible.restype = ctypes.c_int32
    rate = bridge.am_engine_v1_cache_rate
    rate.argtypes = [ctypes.c_int64] * 4
    rate.restype = ctypes.c_double
    if (version() != 1 or timed(100, 4000) != 25 or timed(10, 0) != -1
            or visible(scope(b"recent"), 1000, 880, 0, 0, 0, 0, 1) != 1
            or visible(scope(b"recent"), 1000, 879, 0, 0, 0, 0, 1) != 0
            or rate(10, 0, 1, 1) != 0 or rate(10, 0, 0, 1) != -1):
        raise RuntimeError(f"Incompatible {file.name}")
    print("PASS • packaged Swift engine ABI v1")


if __name__ == "__main__":
    check(Path(sys.argv[1]).resolve(strict=True))
