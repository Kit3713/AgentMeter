#!/usr/bin/env bash
# Opt in only on a fresh GitHub-hosted Ubuntu 24.04 runner after Linux packaging.
# No host accounts, host SSH files, sockets or Docker credentials enter the test.
set -euo pipefail

if [[ $# != 2 || ${1:-} != --run || ${AGENTMETER_CI_FLEET_SSH:-} != 1 ||
      ${GITHUB_ACTIONS:-} != true || ${RUNNER_ENVIRONMENT:-} != github-hosted ||
      ${RUNNER_OS:-} != Linux || ${RUNNER_ARCH:-} != X64 ||
      ${GITHUB_REPOSITORY:-} != Kit3713/AgentMeter ||
      ! ${GITHUB_EVENT_NAME:-} =~ ^(push|workflow_dispatch)$ ||
      ! ${GITHUB_RUN_ID:-} =~ ^[0-9]+$ || ! ${GITHUB_RUN_ATTEMPT:-} =~ ^[0-9]+$ ]]; then
    echo "Refusing Fleet SSH test outside the opted-in hosted Linux workflow." >&2
    exit 2
fi
grep -qx 'ID=ubuntu' /etc/os-release
grep -qx 'VERSION_ID="24.04"' /etc/os-release
package=$(realpath -e "$2")
workspace=$(realpath -e "${GITHUB_WORKSPACE:?}")
[[ "$package" == "$workspace/AgentMeter-CLI" && -x "$package/agentmeter" &&
   -x "$package/lib/agentmeter" && -f "$package/release.json" &&
   -f "$package/lib/libAgentMeterEngine.so" ]]
[[ -z $(find "$package" ! -type f ! -type d -print -quit) ]]
cd "$workspace"
umask 077
scratch=$(mktemp -d "${RUNNER_TEMP:?}/agentmeter-ssh.XXXXXXXX")
tag="agentmeter-fleet-ci:$GITHUB_RUN_ID-$GITHUB_RUN_ATTEMPT"
export DOCKER_CONFIG="$scratch/docker" DOCKER_HOST=unix:///var/run/docker.sock
unset DOCKER_CONTEXT DOCKER_CERT_PATH DOCKER_TLS_VERIFY
mkdir "$DOCKER_CONFIG" "$scratch/context"

cleanup() {
    if [[ -s "$scratch/cid" ]]; then
        local cid
        cid=$(cat "$scratch/cid")
        if [[ "$cid" =~ ^[0-9a-f]{64}$ ]]; then docker container rm -f "$cid" >/dev/null 2>&1 || true; fi
    fi
    if [[ -s "$scratch/image" ]]; then docker image rm "$tag" >/dev/null 2>&1 || true; fi
    rm -rf -- "$scratch"
}
trap cleanup EXIT
trap 'exit 130' INT TERM HUP

# Build a tools-only image. This context contains no checkout or package.
cp Tests/fleet_ssh.Dockerfile "$scratch/context/Dockerfile"
cp Tests/fleet_ssh.py Tests/fleet_transport_benchmark.py "$scratch/context/"
docker build --iidfile "$scratch/image" --tag "$tag" "$scratch/context"

# Test keys and profiles live exclusively on the container's temporary filesystems.
# No published ports, external interfaces, host SSH agent or writable host mounts.
timeout --kill-after=10s 210s docker run --rm --cidfile "$scratch/cid" \
    --network none --read-only --security-opt=no-new-privileges \
    --cap-drop ALL --cap-add SETUID --cap-add SETGID --cap-add SYS_CHROOT \
    --cap-add CHOWN --cap-add DAC_OVERRIDE --pids-limit 192 --memory 1g \
    --tmpfs /run:rw,noexec,nosuid,nodev,size=16m,mode=0755 \
    --tmpfs /home:rw,noexec,nosuid,nodev,size=96m,mode=0755 \
    --tmpfs /tmp:rw,noexec,nosuid,nodev,size=64m,mode=1777 \
    --mount "type=bind,source=$package,target=/opt/AgentMeter-CLI,readonly" \
    --env AGENTMETER_CI_FLEET_SSH=1 --env GITHUB_ACTIONS=true --env RUNNER_ENVIRONMENT=github-hosted \
    "$(cat "$scratch/image")"
