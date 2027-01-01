#!/bin/bash
# Standalone permissioned exchange with a real second process and a
# disposable public key. All identities and file contents are synthetic.
set -euo pipefail
if [[ $# -gt 1 || ( $# -eq 1 && "$1" != --measure-cost ) ]]; then
  echo "Usage: bash Tests/guard_processes.sh [--measure-cost]" >&2
  exit 2
fi
cd "$(dirname "$0")/.."
scratch="$(mktemp -d)"
trap 'rm -rf "$scratch"' EXIT
if [ "$(uname -s)" = Darwin ]; then export MACOSX_DEPLOYMENT_TARGET=14.0; fi
swift build -c debug --product AgentMeterEngine
swift build -c debug --product agentmeter
bin="$(swift build -c debug --show-bin-path)"
swiftc -parse-as-library -D GUARD_PROCESS_TEST -swift-version 5 \
  -I "$bin" -I "$bin/Modules" -I SharedCore/include -I Tests/CSQLite \
  -L "$bin" -lAgentMeterEngine -Xlinker -rpath -Xlinker "$bin" \
  Tests/GuardProcesses.swift -o "$scratch/process"
python3 -B Tests/guard_processes.py "$bin/agentmeter" "$scratch/process" "$@"
