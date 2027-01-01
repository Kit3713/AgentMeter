#!/bin/bash
# Optional offscreen SwiftUI review on a logged-in Mac with Xcode.
set -euo pipefail
cd "$(dirname "$0")/.."
output=${1:-work/native-previews}
mkdir -p "$output"
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT
export MACOSX_DEPLOYMENT_TARGET=14.0
source Packaging/engine.sh
compile_engine_support "$scratch"
mkdir "$scratch/AgentMeter.iconset"
swift Packaging/Icon.swift "$scratch/AgentMeter.iconset" "$scratch/AgentMeter.icns"
if [[ -d Logos ]]; then cp Logos/*.svg "$scratch/"; fi
swiftc -I SharedCore/include "${engine_objects[@]}" -framework IOKit -framework Security -swift-version 5 \
  "${engine_sources[@]}" "${dashboard_sources[@]}" Tests/PanelPreviews.swift Tests/ExecutionFinancePanels.swift \
  Tests/StorageEvidencePanels.swift Tests/MachineDashboardPanels.swift -o "$scratch/previews"
id=$(uuidgen)
mkdir "$scratch/$id"
unset CODEX_HOME CLAUDE_CONFIG_DIR AGENTMETER_TEST_HOME
HOME="$scratch/$id" CFFIXED_USER_HOME="$scratch/$id" TZ=UTC "$scratch/previews" "$id" "$output"
if [[ $# -ge 2 ]]; then
  python3 Tests/execution_parity.py "$2" --swift-panels "$scratch/previews"
fi
