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
    if version() != 1 or timed(100, 4000) != 25 or timed(10, 0) != -1:
        raise RuntimeError(f"Incompatible {file.name}")
    print("PASS • packaged Swift engine ABI v1")


if __name__ == "__main__":
    check(Path(sys.argv[1]).resolve(strict=True))
