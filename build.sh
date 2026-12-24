#!/bin/bash
set -eu
cd "$(dirname "$0")"
app=AgentMeter.app
export MACOSX_DEPLOYMENT_TARGET=14.0
mkdir -p "$app/Contents/"{MacOS,Helpers,Resources}
cp Logos/{LICENSE,antigravity.svg,claude.svg,codex.svg,gemini.svg,grok.svg} "$app/Contents/Resources/"
cp Info.plist "$app/Contents/"
iconset="$(mktemp -d)/AgentMeter.iconset"
mkdir -p "$iconset"
trap 'rm -rf "$iconset"; rmdir "$(dirname "$iconset")"' EXIT
swift Packaging/Icon.swift "$iconset" "$app/Contents/Resources/AgentMeter.icns"
clang -I SharedCore/include -c SharedCore/FleetSetup.c -o "$iconset/setup.o"
clang -I SharedCore/include -c SharedCore/PhoneServer.c -o "$iconset/phone.o"
clang -I SharedCore/include -O2 -c SharedCore/GPU.c -o "$iconset/gpu.o"
clang -I SharedCore/include -O2 -c SharedCore/Tasks.c -o "$iconset/tasks.o"
swiftc -I SharedCore/include "$iconset/setup.o" "$iconset/phone.o" "$iconset/tasks.o" "$iconset/gpu.o" -framework IOKit -O -swift-version 5 src/Shared.swift src/Query.swift src/Impact.swift src/Archive.swift src/{Drive,MacProbe,Machines,FleetPeer,Aggregator,PhoneFeed,History,ReadLogs,Tokens,CLI}.swift -o "$app/Contents/Helpers/agentmeter"
swiftc -I SharedCore/include "$iconset/setup.o" "$iconset/phone.o" "$iconset/tasks.o" "$iconset/gpu.o" -framework IOKit -O -whole-module-optimization -swift-version 5 src/{Shared,Query,Impact,Archive,Drive,MacProbe,Machines,FleetPeer,Aggregator,PhoneFeed,PhoneView,Tokens,Views,LocalView,DirectFleet,History,ReadLogs,Antigravity,Collector,Setup,Brand,Dashboard,ProviderView,DesktopPanel,App}.swift -o "$app/Contents/MacOS/AgentMeter"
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
# A menu-bar-only build still launches, but disappears from the Dock and app switcher.
plist="$app/Contents/Info.plist"
for flag in LSUIElement LSBackgroundOnly; do
  if [[ "$(/usr/libexec/PlistBuddy -c "Print :$flag" "$plist" 2>/dev/null || true)" == true ]]; then
    echo "Expected a regular macOS app, found $flag" >&2
    exit 1
  fi
done
icon=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIconFile' "$plist")
test -s "$app/Contents/Resources/$icon"
