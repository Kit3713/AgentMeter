#!/usr/bin/env bash
# Run from the repository root after swift test in linux-core. This test
# artifact deliberately lives outside the desktop and release staging trees.
set -euo pipefail

swift_runtime() {
    swiftc -print-target-info | python3 -c 'import json,sys,pathlib
print(next(d for d in json.load(sys.stdin)["paths"]["runtimeLibraryPaths"] if (pathlib.Path(d)/"libswiftCore.so").is_file()))'
}

# Only the CI checkout contains this launcher. Neither the QA archive nor
# a release carries a privileged command. Never run it on a pull request.
if [[ ${1:-} == --hosted || ${1:-} == --service ]]; then
    if [[ ${AGENTMETER_CI_CGROUP:-} != 1 || ${GITHUB_ACTIONS:-} != true ||
          ${GITHUB_REPOSITORY:-} != Kit3713/AgentMeter || ${GITHUB_EVENT_NAME:-} != push ||
          ${RUNNER_ENVIRONMENT:-} != github-hosted || ${RUNNER_OS:-} != Linux ||
          ${RUNNER_ARCH:-} != X64 || ! ${GITHUB_RUN_ID:-} =~ ^[0-9]+$ ||
          $UID == 0 || $UID != "$EUID" ]]; then
        echo "Refusing privileged cgroup QA outside the opted-in hosted Linux job." >&2
        exit 2
    fi
    grep -qx 'ID=ubuntu' /etc/os-release
    grep -qx 'VERSION_ID="24.04"' /etc/os-release
    temp=$(realpath -e "${RUNNER_TEMP:?}")
    workspace=$(realpath -e "${GITHUB_WORKSPACE:?}")
    [[ $(realpath -e "$0") == "$workspace/Tests/build_linux_cgroup.sh" && "$temp" =~ ^/[A-Za-z0-9_./-]+$ ]] || exit 2
    if [[ $1 == --hosted ]]; then
        [[ $# == 1 && $(pwd -P) == "$workspace" ]] || exit 2
        if [[ ! -d /run/systemd/system ]] || ! grep -qw io /sys/fs/cgroup/cgroup.controllers; then
            echo "SKIP Hosted runner lacks systemd or the cgroup v2 io controller"
            exit 77
        fi
        exec python3 -IB "$temp/amqa-cgroup/storage_linux_cgroup.py" --hosted \
            --runtime "$(swift_runtime)" --scratch "$temp"
    fi
    # Create exactly one bounded unit as the invoking runner. No shell,
    # repository script, probe or writer runs as root inside the service.
    dir=$(pwd -P)
    gid=$(id -g)
    [[ $# == 2 && $2 =~ ^amqa-[0-9a-f]{16}\.service$ && $gid != 0 &&
       ${dir%/*} == "$temp" && ${dir##*/} =~ ^amqa-cgroup-[a-z0-9_]{8}$ &&
       $(stat -c '%u:%a' .) == "$UID:700" && -f .agentmeter-test && -f .cgroup-prime ]] || exit 2
    for worker in amqa-agent amqa-build amqa-compile; do
        [[ -x "$worker" && ! -L "$worker" ]] || exit 2
        cmp -s "$worker" "$temp/amqa-cgroup/storage_process_worker" || exit 2
    done
    exec /usr/bin/sudo -n -- /usr/bin/systemd-run --quiet --wait --collect --no-ask-password \
        --unit="$2" --uid="$UID" --gid="$gid" --service-type=exec --working-directory="$dir" \
        --setenv="AGENTMETER_TEST_HOME=$dir" --setenv="HOME=$dir" \
        -p IOAccounting=yes -p TasksAccounting=yes -p TasksMax=3 -p RuntimeMaxSec=25s \
        -p NoNewPrivileges=yes -p PrivateNetwork=yes -p CapabilityBoundingSet= \
        -p ProtectSystem=strict -p "ReadWritePaths=$dir" -p LimitFSIZE=2097152 \
        -- "$dir/amqa-agent" agent
fi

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
python3 -B "$out/storage_linux_cgroup.py" --check --runtime "$(swift_runtime)"
tar -C "$(dirname "$out")" -czf "$out.tar.gz" "$(basename "$out")"
