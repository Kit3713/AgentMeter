#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
scratch="$(mktemp -d)"
trap 'rm -rf "$scratch"' EXIT
export MACOSX_DEPLOYMENT_TARGET=14.0
source Packaging/engine.sh
compile_engine_support "$scratch"
swiftc -I SharedCore/include "${engine_objects[@]}" -framework IOKit -framework Security -swift-version 5 \
  "${engine_sources[@]}" "${dashboard_sources[@]}" Tests/DashboardTests.swift Tests/PrivateReviewViewTests.swift Tests/FleetToolsPanels.swift \
  Tests/StorageEvidencePanels.swift Tests/MachineDashboardPanels.swift Tests/GlanceMac.swift \
  Tests/ForecastMac.swift Tests/SecurityAlertsMac.swift Tests/AgentAccessMac.swift -o "$scratch/check"
mkdir "$scratch/home"
HOME="$scratch/home" CFFIXED_USER_HOME="$scratch/home" "$scratch/check" "$scratch/home"
