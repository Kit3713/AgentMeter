#!/usr/bin/env bash
# Run from the repository root after swift test in linux-core. This test
# artifact deliberately lives outside the desktop and release staging trees.
set -euo pipefail
out=${1:?supply a new QA directory under the runner temp directory}
[[ $(uname -s) == Linux && ! -e "$out" && ! -e "$out.tar.gz" ]]
umask 077
mkdir -- "$out"
# A SwiftPM debug build needs libswiftSwiftOnoneSupport, which does not
# ship with the Linux CLI. Build an optimized, test-visible engine *only*
# in this QA job. The observer uses the same runtime as the release.
swift build -c release --product AgentMeterEngine -Xswiftc -enable-testing
bin=$(swift build -c release --show-bin-path)
swiftc -O -swift-version 5 -I "$bin/Modules" -I "$bin" -I SharedCore/include -I Tests/CSQLite \
    -L "$bin" -lAgentMeterEngine Tests/StorageLinuxCgroupProbe.swift -o "$out/storage_cgroup_probe"
cp -L "$bin/libAgentMeterEngine.so" "$out/"
strip --strip-debug "$out/libAgentMeterEngine.so" "$out/storage_cgroup_probe"
if readelf -d "$out"/{libAgentMeterEngine.so,storage_cgroup_probe} | grep -F libswiftSwiftOnoneSupport; then
    echo "The hardware fixture cannot depend on the Swift debug runtime." >&2
    exit 1
fi
cc -std=c11 -O2 -Wall -Wextra -Werror Tests/StorageProcessWorker.c -o "$out/storage_process_worker"
cp Tests/storage_linux_cgroup.py "$out/"
runtime=$(swiftc -print-target-info | python3 -c 'import json,sys,pathlib
print(next(d for d in json.load(sys.stdin)["paths"]["runtimeLibraryPaths"] if (pathlib.Path(d)/"libswiftCore.so").is_file()))')
python3 -B "$out/storage_linux_cgroup.py" --check --runtime "$runtime"
tar -C "$(dirname "$out")" -czf "$out.tar.gz" "$(basename "$out")"
