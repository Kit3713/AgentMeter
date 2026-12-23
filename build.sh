#!/bin/bash
set -eu
cd "$(dirname "$0")"
app=AgentMeter.app
export MACOSX_DEPLOYMENT_TARGET=14.0
mkdir -p "$app/Contents/"{MacOS,Helpers,Resources}
cp Logos/* "$app/Contents/Resources/"
cp Info.plist "$app/Contents/"
iconset="$(mktemp -d)/AgentMeter.iconset"
mkdir -p "$iconset"
trap 'rm -rf "$iconset"; rmdir "$(dirname "$iconset")"' EXIT
swift Packaging/Icon.swift "$iconset" "$app/Contents/Resources/AgentMeter.icns"
swiftc -O -swift-version 5 src/Shared.swift src/Query.swift src/Impact.swift src/Archive.swift src/{Drive,MacProbe,Machines,CLI}.swift -o "$app/Contents/Helpers/agentmeter"
swiftc -O -whole-module-optimization -swift-version 5 src/{Shared,Query,Impact,Archive,Drive,MacProbe,Machines,Views,LocalView,History,ReadLogs,Antigravity,Collector,Setup,Brand,Dashboard,App}.swift -o "$app/Contents/MacOS/AgentMeter"
sign() {
  if [[ -n "${APP_IDENTITY:-}" ]]; then
    codesign --force --options runtime --timestamp --sign "$APP_IDENTITY" "$1"
  else
    codesign --force --options runtime --sign - "$1"
  fi
}
sign "$app/Contents/Helpers/agentmeter"
sign "$app"
codesign --verify --deep --strict "$app"
