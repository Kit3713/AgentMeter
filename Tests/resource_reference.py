#!/usr/bin/env python3
"""One read-only counter comparison. The default self-test uses invented values.

Supply --cli and the absolute path to a trusted AgentMeter executable to
bracket one compact sample. No trace session, synthetic load or output files.
"""
import argparse
import ctypes as C
import json
import math
import os
import re
import subprocess
import sys
import time


PLATFORMS = {"darwin": "macOS", "win32": "Windows", "linux": "Linux"}
MEMORY = {"macOS": "footprint", "Windows": "workingSet", "Linux": "rss"}
AVAILABLE = {"macOS": "Free + inactive pages", "Windows": "Available physical RAM",
             "Linux": "MemAvailable estimate"}
TRANSFERS = {"macOS": "macOS process storage counters", "Linux": "Linux paired task storage counters",
             "Windows": "Windows process transfers (file, network and device)"}
RATES = {"read": "readBps", "written": "writeBps", "direct": "directWriteBps",
         "children": "childWriteBps", "diskRead": "diskReadBps", "diskWrite": "diskWriteBps"}


def numeric(x):
    return x if type(x) in (int, float) and math.isfinite(x) and x >= 0 else None


def command(args, timeout=5):
    # Never include subprocess output, executable paths or OS errors in a diagnostic.
    result = subprocess.run(args, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                            stderr=subprocess.DEVNULL, timeout=timeout, check=False)
    if result.returncode or len(result.stdout) > 4 * 1024 * 1024:
        raise ValueError("command failed")
    return result.stdout


def vm_available(text, physical):
    # vm_stat removes speculative pages from its printed "Pages free".
    # Mach's raw free_count already includes them.
    match = re.search(r"page size of (\d+) bytes", text)
    if not match:
        return None
    size = int(match.group(1))
    fields = {k: int(v) for k, v in re.findall(r"^Pages ([a-z ]+):\s+(\d+)\.?\s*$", text, re.M)}
    if not size or not all(k in fields for k in ("free", "inactive", "speculative")):
        return None
    pages = fields["free"] + fields["speculative"] + fields["inactive"]
    if physical and max(pages, fields.get("wired down", 0),
                        fields.get("occupied by compressor", 0)) > physical // size:
        return None
    return pages * size


def mac_gpu():
    """Read one aggregate IOAccelerator gauge. Never enumerate GPU clients."""
    io = C.CDLL("/System/Library/Frameworks/IOKit.framework/IOKit")
    cf = C.CDLL("/System/Library/Frameworks/CoreFoundation.framework/CoreFoundation")
    ptr, u32, word = C.c_void_p, C.c_uint32, C.c_ulong

    def bind(lib, name, result, *arguments):
        function = getattr(lib, name)
        function.argtypes, function.restype = arguments, result
        return function

    matching = bind(io, "IOServiceMatching", ptr, C.c_char_p)
    first = bind(io, "IOServiceGetMatchingService", u32, u32, ptr)
    prop = bind(io, "IORegistryEntryCreateCFProperty", ptr, u32, ptr, ptr, u32)
    close = bind(io, "IOObjectRelease", C.c_int, u32)
    key = bind(cf, "CFStringCreateWithCString", ptr, ptr, C.c_char_p, u32)
    kind = bind(cf, "CFGetTypeID", word, ptr)
    number = bind(cf, "CFNumberGetTypeID", word)
    dictionary = bind(cf, "CFDictionaryGetTypeID", word)
    field = bind(cf, "CFDictionaryGetValue", ptr, ptr, ptr)
    read = bind(cf, "CFNumberGetValue", C.c_bool, ptr, C.c_long, ptr)
    release = bind(cf, "CFRelease", None, ptr)
    match = matching(b"IOAccelerator")
    device = first(0, match) if match else 0  # Matching dictionary is consumed.
    if not device:
        return None
    stats = title = busy = None
    try:
        title = key(None, b"PerformanceStatistics", 0x08000100)  # UTF-8
        busy = key(None, b"Device Utilization %", 0x08000100)
        if not title or not busy:
            return None
        stats = prop(device, title, None, 0)
        if stats and kind(stats) == dictionary():
            value = field(stats, busy)
            percent = C.c_double()
            if value and kind(value) == number() and read(value, 13, C.byref(percent)):
                return percent.value if 0 <= percent.value <= 100 else None
    finally:
        for owned in (stats, busy, title):
            if owned:
                release(owned)
        close(device)
    return None


def mac_ticks():
    system = C.CDLL("/usr/lib/libSystem.B.dylib")
    u32 = C.c_uint32
    system.mach_host_self.restype = u32
    system.host_statistics.argtypes = [u32, C.c_int, C.POINTER(u32), C.POINTER(u32)]
    task = u32.in_dll(system, "mach_task_self_")
    host = system.mach_host_self()
    try:
        values, size = (u32 * 4)(), u32(4)
        if system.host_statistics(host, 3, values, C.byref(size)) == 0 and size.value == 4:
            user, system_ticks, idle, nice = values
            return user + system_ticks + nice, sum(values)
    finally:
        system.mach_port_deallocate(task, u32(host))
    return None


def mac_sample():
    cores, size = map(int, command(["/usr/sbin/sysctl", "-n", "hw.activecpu", "hw.memsize"]).split())
    available = vm_available(command(["/usr/bin/vm_stat"]).decode("ascii", "ignore"), size)
    return dict(cores=cores, total=size, available=available, gpu=optional(mac_gpu),
                ticks=optional(mac_ticks))


def windows_sample():
    from ctypes import wintypes as W

    class Memory(C.Structure):
        _fields_ = [("length", W.DWORD), ("load", W.DWORD)] + [
            (k, C.c_uint64) for k in ("total", "available", "commit", "free_commit",
                                     "virtual", "free_virtual", "extended")]

    kernel = C.WinDLL("kernel32")
    kernel.GetActiveProcessorCount.argtypes = [W.WORD]
    kernel.GetActiveProcessorCount.restype = W.DWORD
    cores = kernel.GetActiveProcessorCount(0xffff) or None
    mem = Memory()
    mem.length = C.sizeof(mem)
    memory = kernel.GlobalMemoryStatusEx(C.byref(mem))
    ticks = None
    if cores and cores <= 64:
        idle, system, user = W.FILETIME(), W.FILETIME(), W.FILETIME()
        if kernel.GetSystemTimes(C.byref(idle), C.byref(system), C.byref(user)):
            def units(value):
                return (value.dwHighDateTime << 32) | value.dwLowDateTime
            total = units(system) + units(user)
            ticks = total - units(idle), total
    return dict(cores=cores, total=mem.total if memory else None,
                available=mem.available if memory else None, ticks=ticks)


def linux_sample():
    with open("/proc/meminfo", encoding="ascii") as stream:
        memory = dict(re.findall(r"^(MemTotal|MemAvailable):\s+(\d+) kB$", stream.read(65536), re.M))
    with open("/proc/stat", encoding="ascii") as stream:
        row = stream.readline(1024).split()
    ticks = None
    if len(row) >= 9 and row[0] == "cpu":
        values = list(map(int, row[1:9]))
        ticks = sum(values[:3] + values[5:]), sum(values)
    return dict(cores=os.sysconf("SC_NPROCESSORS_ONLN"),
                total=int(memory["MemTotal"]) * 1024 if "MemTotal" in memory else None,
                available=int(memory["MemAvailable"]) * 1024 if "MemAvailable" in memory else None,
                ticks=ticks)


def optional(read):
    try:
        return read()
    except (OSError, AttributeError, ValueError, subprocess.SubprocessError):
        return None


def delta(before, after):
    if before is None or after is None:
        return None
    busy, total = (end - start for start, end in zip(before, after))
    return busy * 100 / total if 0 <= busy <= total and total > 0 else None


def deviation(value, reference):
    return abs(value-reference) if value is not None and reference is not None else None


def bracket(value, before, after):
    return dict(reported=value, before=before, after=after,
                absoluteDeltaBefore=deviation(value, before), absoluteDeltaAfter=deviation(value, after))


def compare(platform, before, after, sample, elapsed, at):
    """Project a fixed numeric allowlist. Keep free-form text out of the result."""
    impact, load = sample["impact"], sample["load"]
    if not isinstance(impact, dict) or not isinstance(load, dict):
        raise ValueError("invalid sample")
    differences, missing = [], []

    def value(row, key):
        raw = row.get(key)
        n = numeric(raw)
        if raw is not None and n is None:
            differences.append(key)
        return n

    def same(name, a, b):
        if a is None or b is None:
            if a != b:
                differences.append(name)
            else:
                missing.append(name)
        elif (a != b if isinstance(a, int) and isinstance(b, int)
              else not math.isclose(a, b, rel_tol=1e-12, abs_tol=1e-12)):
            differences.append(name)

    def compare_value(name, reading, key, stable=False):
        bounds = bracket(reading, before.get(key), after.get(key))
        if None in (reading, bounds["before"], bounds["after"]):
            missing.append(name)
        elif stable and bounds["before"] == bounds["after"]:
            same(name, reading, bounds["before"])
        return bounds

    cores, seconds = value(sample, "cores"), value(sample, "sampleSeconds")
    if not cores or not 0.1 <= (seconds or 0) <= 95 or sample.get("source") != "sample":
        raise ValueError("paired sample unavailable")
    same("loadTime", value(load, "t"), value(sample, "asOf"))
    same("loadSeconds", value(load, "seconds"), seconds)
    same("impactSeconds", value(impact, "sampleSeconds"), seconds)
    same("loadCores", value(load, "cores"), cores)
    if type(cores) is not int or cores > 65536:
        differences.append("logicalProcessors")
    logical = compare_value("logicalProcessors", cores, "cores", stable=True)
    total, available = value(impact, "physicalBytes"), value(impact, "availableBytes")
    capacity = compare_value("physicalBytes", total, "total", stable=True)
    memory = compare_value("availableBytes", available, "available")
    same("physicalBytes", value(load, "physical") or None, total)
    same("availableBytes", value(load, "availableMemory"), available)
    if total is not None and available is not None and available > total:
        differences.append("availableExceedsCapacity")
    for key, expected in (("memoryBasis", MEMORY[platform]), ("availableBasis", AVAILABLE[platform]),
                          ("ioSource", TRANSFERS[platform])):
        if impact.get(key) is None:
            missing.append(key)
        elif impact[key] != expected:
            differences.append(key)
    reference = delta(before.get("ticks"), after.get("ticks"))
    busy = value(impact, "systemCPUPercent")
    same("hostCPU", busy, value(load, "systemCPU"))
    if busy is None or reference is None:
        missing.append("cpuComparison")
    if busy is not None and busy > 100:
        differences.append("hostCPURange")
    raw, linked = value(load, "cpu"), value(impact, "cpuPercent")
    same("aiCPU", linked, raw / cores if raw is not None else None)
    same("aiRawShare", value(impact, "cpuPctRaw"), linked)
    same("aiCores", value(impact, "cpuCores"), raw / 100 if raw is not None else None)
    same("aiGauge", value(impact, "cpuPct"), min(linked, 100) if linked is not None else None)
    same("aiMemory", value(impact, "memoryBytes"), value(load, "memory"))
    count = value(impact, "linkedProcesses")
    if count is not None:
        for key in ("cpuSamples", "readSamples", "writeSamples", "memorySamples"):
            if (value(impact, key) or 0) > count:
                differences.append(key)
    matched = sample.get("matched")
    if isinstance(matched, dict):
        same("processCount", count, value(matched, "count"))
        same("processCPU", raw, value(matched, "cpu"))
        same("processMemory", value(load, "memory"), value(matched, "memory"))
    direct, children = value(load, "direct"), value(load, "children")
    if direct is not None or children is not None:
        same("writeSplit", value(load, "written"), (direct or 0) + (children or 0))
    device = value(impact, "systemGPUPercent")
    graphics = compare_value("systemGPUPercent", device, "gpu")
    linked_gpu, workers = value(impact, "aiGPUMsPerSecond"), value(impact, "runtimeGPUMsPerSecond")
    if device is not None and device > 100:
        differences.append("deviceBusyRange")
    if workers is not None and (linked_gpu is None or workers > linked_gpu + 1e-9):
        differences.append("workerGPUExceedsLinked")
    if linked_gpu is None:
        missing.append("aiGPUMsPerSecond")
    if workers is None:
        missing.append("runtimeGPUMsPerSecond")
    rates = {}
    for counter, field in RATES.items():
        amount, rate = value(load, counter), value(impact, field)
        expected = amount / seconds if amount is not None else None
        same(field, rate, expected)
        rates[field] = dict(bytes=amount, reportedBytesPerSecond=rate,
                            absoluteDeltaBytesPerSecond=deviation(rate, expected))
    return dict(schema=1, platform=platform, result="mismatch" if differences else "checked",
                sampleUnixSeconds=value(sample, "asOf"), referenceStartUnixSeconds=at,
                sampleSeconds=seconds, outerSeconds=elapsed, logicalProcessors=logical,
                physicalBytes=capacity, availableBytes=memory, processMemoryBasis=MEMORY[platform],
                availableBasis=AVAILABLE[platform], aiMemoryBytes=value(impact, "memoryBytes"),
                linkedProcesses=count, aiCPUPercent=linked,
                aiCoreSeconds=raw * seconds / 100 if raw is not None else None,
                hostCPUPercent=dict(reported=busy, outer=reference,
                                    absoluteDeltaPoints=deviation(busy, reference)),
                gpuScope="One IOAccelerator" if platform == "macOS" else "No comparable aggregate gauge",
                sampledGPUPercent=graphics, aiGPUMsPerSecond=linked_gpu,
                runtimeGPUMsPerSecond=workers, processTransferBasis=TRANSFERS[platform],
                networkOnlyBytesPerSecond=None, rates=rates, discrepancies=sorted(set(differences)),
                unavailable=sorted(set(missing) | {"networkOnlyBytesPerSecond"}))


def self_test():
    # These cases deliberately change the volatile readings between endpoints.
    # A volatile deviation is evidence, never an arithmetic failure by itself.
    text = ("Mach Virtual Memory Statistics: (page size of 16384 bytes)\n"
            "Pages free:  10.\nPages inactive:  20.\nPages speculative:  3.\n")
    assert vm_available(text, 64*16384) == 33*16384 and vm_available(text, 10*16384) is None
    assert delta((50, 100), (81, 130)) is None
    assert delta((50, 100), (50, 130)) == 0
    for platform in MEMORY:
        before = dict(cores=16, total=32768, available=2048, ticks=(100, 200), gpu=35)
        after = dict(cores=16, total=32768, available=8192, ticks=(125, 300), gpu=16)
        load = dict(t=75, seconds=2, cores=16, physical=32768, availableMemory=1024, cpu=200,
                    systemCPU=65, memory=240, read=0, written=500, direct=200, children=300)
        impact = dict(sampleSeconds=2, physicalBytes=32768, availableBytes=1024, memoryBytes=240,
                      linkedProcesses=2, cpuPercent=12.5, cpuPct=12.5, cpuPctRaw=12.5, cpuCores=2,
                      systemCPUPercent=65, aiGPUMsPerSecond=1200, runtimeGPUMsPerSecond=700,
                      memoryBasis=MEMORY[platform], availableBasis=AVAILABLE[platform],
                      ioSource=TRANSFERS[platform], readBps=0, writeBps=250, systemGPUPercent=0,
                      directWriteBps=100, childWriteBps=150)
        payload = dict(cores=16, sampleSeconds=2, source="sample", asOf=75, load=load,
                       matched=dict(count=2, cpu=200, memory=240),
                       impact=impact, notes=["secret-fixture"], rows=[{"name": "secret-fixture"}])
        report = compare(platform, before, after, payload, 2.5, 73)
        assert report["result"] == "checked" and "secret-fixture" not in json.dumps(report)
        assert report["hostCPUPercent"]["absoluteDeltaPoints"] == 40
        assert report["availableBytes"]["absoluteDeltaAfter"] == 7168
        assert report["rates"]["readBps"]["reportedBytesPerSecond"] == 0
        assert report["aiCoreSeconds"] == 4
        assert "diskReadBps" in report["unavailable"]
        impact.update(cpuCores=8, writeBps=2000, runtimeGPUMsPerSecond=2200)
        assert set(compare(platform, before, after, payload, 2.5, 73)["discrepancies"]) == {
            "aiCores", "writeBps", "workerGPUExceedsLinked"}
    return dict(result="synthetic checks passed", platforms=len(MEMORY))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--self-test", action="store_true", help="only synthetic fixtures (default)")
    mode.add_argument("--cli", help="absolute path to the trusted local AgentMeter CLI")
    args = parser.parse_args()
    if args.cli is None:
        if not __debug__:
            return dict(result="self-test requires Python assertions"), 2
        return self_test(), 0
    if not os.path.isabs(args.cli) or not os.path.isfile(args.cli) or sys.platform not in PLATFORMS:
        return dict(result="provide an absolute CLI path on a supported OS"), 2
    platform = PLATFORMS[sys.platform]
    capture = {"macOS": mac_sample, "Windows": windows_sample, "Linux": linux_sample}[platform]
    try:
        at, start = time.time(), time.monotonic()
        before = optional(capture) or {}
        data = command([args.cli, "impact", "--sample", "--compact", "--json"], timeout=30)
        after = optional(capture) or {}
        report = compare(platform, before, after, json.loads(data), time.monotonic()-start, at)
    except (OSError, AttributeError, KeyError, TypeError, ValueError, OverflowError, subprocess.SubprocessError):
        return dict(result="paired CLI reading unavailable", platform=platform), 2
    if not before or not after:
        report["result"] = "OS reference unavailable"
        return report, 2
    return report, int(bool(report["discrepancies"]))


if __name__ == "__main__":
    output, status = main()
    print(json.dumps(output, allow_nan=False, indent=2, sort_keys=True))
    sys.exit(status)
