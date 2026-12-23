#!/bin/bash
set -eu
cd "$(dirname "$0")"
app=AgentMeter.app
export MACOSX_DEPLOYMENT_TARGET=14.0
mkdir -p "$app/Contents/"{MacOS,Helpers,Resources}
cp Logos/* "$app/Contents/Resources/"
cp Info.plist "$app/Contents/"
swiftc -O -swift-version 5 src/Shared.swift src/Query.swift src/Impact.swift src/Archive.swift src/CLI.swift -o "$app/Contents/Helpers/agentmeter"
swiftc -O -whole-module-optimization -swift-version 5 src/{Shared,Query,Impact,Archive,Drive,MacProbe,Views,History,ReadLogs,Antigravity,Collector,Setup,Brand,Dashboard,App}.swift -o "$app/Contents/MacOS/AgentMeter"
codesign --force --sign - "$app/Contents/Helpers/agentmeter"
codesign --force --sign - "$app"
codesign --verify --deep --strict "$app"
