#!/usr/bin/env python3
"""Optional, read-only macOS gauge comparison. Use a trusted local build.

The default self-test never reads sensors. Explicit --engine samples the
first accelerator's utilization with no clients, and --stats compares PSTR
with the separately installed and signature-checked Stats helper. These
compare software interfaces. They cannot calibrate a hardware sensor.
"""
import argparse
import ctypes as C
import json
import math
import os
from pathlib import Path
import re
import runpy
import subprocess
import sys
import time


def summarize(samples):
    groups = {"missing": 0, "changed": 0, "stable": 0, "exact": 0, "endpointMatch": 0}
    errors = []
    for before, other, after, _ in samples:
        if any(v is None or not math.isfinite(v) or v < 0 for v in (before, other, after)):
            groups["missing"] += 1
            continue
        if other == before or other == after:
            groups["endpointMatch"] += 1
        if before != after:
            groups["changed"] += 1
            continue
        groups["stable"] += 1
        groups["exact"] += int(other == before)
        errors.append(other - before)
    return dict(groups, attempts=len(samples),
                maxBracketMilliseconds=max((duration * 1000 for *_, duration in samples), default=None),
                bias=sum(errors)/len(errors) if errors else None,
                maxAbsoluteDifference=max(map(abs, errors), default=None))


def installed_stats():
    bundle = Path("/Applications/Stats.app")
    program = bundle / "Contents/Resources/smc"
    for path, identifier in ((bundle, "eu.exelban.Stats"), (program, "smc")):
        if path.resolve(strict=True) != path:
            raise ValueError("Unexpected Stats layout")
        requirement = 'anchor apple generic and certificate leaf[subject.OU] = "RP2S87B72W" and identifier "' + identifier + '"'
        subprocess.run(["/usr/bin/codesign", "--verify", "--strict", "-R=" + requirement, str(path)],
                       stdin=subprocess.DEVNULL, capture_output=True, timeout=15, check=True)
    stamp = program.stat()

    def read():
        info = program.stat()
        if info.st_ino != stamp.st_ino or info.st_mtime_ns != stamp.st_mtime_ns:
            raise ValueError("Stats changed during the comparison")
        data = subprocess.run([str(program), "list", "-p"], stdin=subprocess.DEVNULL,
                              capture_output=True, timeout=4, check=True).stdout
        fields = re.findall(rb"(?m)^\[PSTR\][ \t]+([0-9]+(?:\.[0-9]+)?)[ \t]*$", data)
        return float(fields[0]) if len(fields) == 1 and 0 < float(fields[0]) <= 1000 else None
    return read


def bracket(left, middle):
    begin = time.perf_counter()
    a, b, c = left(), middle(), left()
    return a, b, c, time.perf_counter() - begin


def collect(engine, n, stats):
    reference = runpy.run_path(str(Path(__file__).with_name("resource_reference.py")))["mac_gpu"]
    lib = C.CDLL(str(engine.resolve(strict=True)))
    lib.am_gpu_create.restype = C.c_void_p
    lib.am_gpu_sample.restype = C.c_double
    lib.am_gpu_sample.argtypes = [C.c_void_p, C.c_void_p, C.c_size_t, C.c_double]
    lib.am_gpu_free.argtypes = [C.c_void_p]
    lib.am_gpu_free.restype = None
    lib.am_mac_system_watts.restype = C.c_double
    power = installed_stats() if stats else None
    device = lib.am_gpu_create()
    if not device:
        raise ValueError("GPU probe unavailable")
    watts, gpu = [], []
    try:
        for i in range(n):
            if i:
                time.sleep(1)
            gpu.append(bracket(reference, lambda: lib.am_gpu_sample(device, None, 0, 1)))
            if power:
                watts.append(bracket(lib.am_mac_system_watts, power))
    finally:
        lib.am_gpu_free(device)
    report = {"gpuPercentagePoints": summarize(gpu)}
    if power:
        report["systemWatts"] = summarize(watts)
    return report


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--engine", type=Path, help="Absolute path to a trusted local libAgentMeterEngine.dylib")
    parser.add_argument("--samples", type=int, default=10)
    parser.add_argument("--stats", action="store_true", help="Compare Stats' read-only power gauge as well")
    parser.add_argument("--self-test", action="store_true")
    args = parser.parse_args()
    if args.self_test:
        cases = [(5, 5, 5, .001), (3, 4, 4, .001), (0, 1, 0, .002), (None, 4, 4, .002), (-1, 4, 4, .002)]
        result = summarize(cases)
        if result != dict(missing=2, changed=1, stable=2, exact=1, endpointMatch=2,
                          attempts=5, maxBracketMilliseconds=2.0, bias=.5, maxAbsoluteDifference=1):
            return 1
        print("Synthetic gauge comparisons passed")
        return 0
    if sys.platform != "darwin" or os.geteuid() == 0 or not args.engine or not args.engine.is_absolute() or not 1 <= args.samples <= 300:
        parser.error("Use an unprivileged Mac session and a trusted absolute engine path, with 1 to 300 samples.")
    try:
        result = collect(args.engine, args.samples, args.stats)
    except (OSError, ValueError, AttributeError, subprocess.SubprocessError) as exc:
        print("Reference unavailable", type(exc).__name__, file=sys.stderr)
        return 2
    print(json.dumps(result, sort_keys=True, allow_nan=False))
    if any(row["stable"] == 0 for row in result.values()):
        return 2
    return int(any(row["exact"] < row["stable"] for row in result.values()))


if __name__ == "__main__":
    sys.exit(main())
