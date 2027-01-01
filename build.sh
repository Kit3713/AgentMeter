#!/bin/bash
set -eu
cd "$(dirname "$0")"
app=AgentMeter.app
export MACOSX_DEPLOYMENT_TARGET=14.0
# Clang reads the variable above. A direct swiftc call ignores it and targets
# the build Mac's own macOS version, so Swift needs the same minimum here.
swift_target="$(uname -m)-apple-macosx$MACOSX_DEPLOYMENT_TARGET"
mkdir -p "$app/Contents/"{MacOS,Helpers,Resources}
cp Logos/{LICENSE,antigravity.svg,claude.svg,codex.svg,gemini.svg,grok.svg} "$app/Contents/Resources/"
cp Info.plist "$app/Contents/"
iconset="$(mktemp -d)/AgentMeter.iconset"
mkdir -p "$iconset"
trap 'rm -rf "$iconset"; rmdir "$(dirname "$iconset")"' EXIT
swift Packaging/Icon.swift "$iconset" "$app/Contents/Resources/AgentMeter.icns"
source Packaging/engine.sh
compile_engine_support "$iconset"
swiftc -target "$swift_target" -I SharedCore/include "${engine_objects[@]}" -framework IOKit -framework Security -O -swift-version 5 \
  "${engine_sources[@]}" src/CLI.swift -o "$app/Contents/Helpers/agentmeter"
swiftc -target "$swift_target" -I SharedCore/include "${engine_objects[@]}" -framework IOKit -framework Security -O -whole-module-optimization -swift-version 5 \
  "${engine_sources[@]}" "${dashboard_sources[@]}" src/App.swift -o "$app/Contents/MacOS/AgentMeter"
# Stop before signing if a program would refuse to open on the oldest supported macOS.
for program in MacOS/AgentMeter Helpers/agentmeter; do
  minimum=$(xcrun vtool -show-build "$app/Contents/$program" | awk '$1 == "minos" { print $2 }')
  if [[ "$minimum" != "$MACOSX_DEPLOYMENT_TARGET" ]]; then
    echo "$program needs macOS ${minimum:-unknown}. Expected $MACOSX_DEPLOYMENT_TARGET." >&2
    exit 1
  fi
done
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
