#!/bin/bash
# An unsigned local installer by default. Use --notarize only with configured Developer ID credentials.

agentmeter_widget_mode() {
  case "$1:$2" in
    local:0|--notarize:0|--notarize:1) return 0 ;;
    local:1) echo 'Apple widgets require the Developer ID release workflow.' >&2 ;;
    *) echo 'Set AGENTMETER_APPLE_WIDGETS to 0 or 1.' >&2 ;;
  esac
  return 1
}

# pkgbuild assigns the staged files to root. Restore public read/execute
# permissions after a private umask, and only on the validated scratch tree.
agentmeter_install_modes() {
  local root="$1" widgets="$2"
  local contents="$root/Applications/AgentMeter.app/Contents"
  find "$root" -type d -exec chmod 0755 {} +
  find "$root" -type f -exec chmod 0644 {} +
  chmod 0755 "$contents/MacOS/AgentMeter" "$contents/Helpers/agentmeter"
  if [[ "$widgets" == 1 ]]; then
    chmod 0755 "$contents/PlugIns/AgentMeterWidgets.appex/Contents/MacOS/AgentMeterWidgets"
  fi
}

# Verify the actual installer bill of materials. Reading the expanded files
# as the builder would miss an app, helper or extension accessible only to root.
agentmeter_check_bom() {
  awk -F '\t' -v widgets="$1" '
    BEGIN {
      base="./Applications/AgentMeter.app/Contents/"
      programs[base "MacOS/AgentMeter"]=1
      programs[base "Helpers/agentmeter"]=1
      if (widgets == 1) programs[base "PlugIns/AgentMeterWidgets.appex/Contents/MacOS/AgentMeterWidgets"]=1
    }
    /\/\._/ { next }
    $2 ~ /^4/ { if ($2 != "40755") bad=1; next }
    $1 in programs {
      if ($2 != "100755" || ++seen[$1] != 1) bad=1
      next
    }
    $2 != "100644" { bad=1 }
    END {
      for (path in programs) if (seen[path] != 1) bad=1
      if (bad) exit 1
    }
  '
}

# Offline checks source the same mode and BOM rules without running a release.
if [[ "${BASH_SOURCE[0]}" != "$0" ]]; then return 0; fi

set -euo pipefail
cd "$(dirname "$0")/.."
app=AgentMeter.app
numeric=$(/usr/libexec/PlistBuddy -c "Print CFBundleShortVersionString" Info.plist)
version=$(python3 Packaging/Qt/release_version.py)
base="AgentMeter-$version-macOS-$(uname -m)"
out="$PWD/outputs/v$version"
mode="${1:-local}"
case "$mode" in
  --notarize)
    : "${APP_IDENTITY:?Set the Developer ID Application identity}"
    : "${INSTALLER_IDENTITY:?Set the Developer ID Installer identity}"
    : "${NOTARY_PROFILE:?Set an existing notarytool keychain profile name}"
    export APP_IDENTITY
    ;;
  local) unset APP_IDENTITY AGENTMETER_REVIEW_PROFILE ;;
  *) echo 'Usage: bash Packaging/release.sh [--notarize]' >&2; exit 1 ;;
esac
widgets=${AGENTMETER_APPLE_WIDGETS:-0}
agentmeter_widget_mode "$mode" "$widgets"
bash test.sh
bash build.sh
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT
mkdir -p "$scratch/root/Applications"
ditto --norsrc --noextattr --noqtn "$app" "$scratch/root/Applications/$app"
# The distributed bundle must contain only the expected code, icons and signature.
# Fail closed if a stale build tree contains logs, configuration or unexpected files.
if [[ -n "$(find "$scratch/root" -type l -print -quit)" ]]; then
  echo "Unexpected symlink in app bundle" >&2
  exit 1
fi
(
  cd "$scratch/root/Applications/$app"
  find . -type f | LC_ALL=C sort > "$scratch/files"
  cat > "$scratch/expected" <<'FILES'
./Contents/Helpers/agentmeter
./Contents/Info.plist
./Contents/MacOS/AgentMeter
./Contents/Resources/AgentMeter.icns
./Contents/Resources/LICENSE
./Contents/Resources/antigravity.svg
./Contents/Resources/claude.svg
./Contents/Resources/codex.svg
./Contents/Resources/gemini.svg
./Contents/Resources/grok.svg
./Contents/_CodeSignature/CodeResources
FILES
  diff -u "$scratch/expected" "$scratch/files"
)
# Only an explicitly provisioned Developer ID distribution can persist a
# private review key. Keep the repository build and CLI unprovisioned.
if [[ -n "${AGENTMETER_REVIEW_PROFILE:-}" ]]; then
  python3 -B Packaging/mac_review_profile.py "$scratch"
  (
    cd "$scratch/root/Applications/$app"
    printf '%s\n' ./Contents/embedded.provisionprofile >> "$scratch/expected"
    find . -type f | LC_ALL=C sort > "$scratch/files"
    LC_ALL=C sort "$scratch/expected" | diff -u - "$scratch/files"
  )
fi
if [[ "$widgets" == 1 ]]; then
  # Keep the verified host's optional review identity and leave the CLI alone.
  python3 -B Integrations/Apple/stage.py "$scratch"
fi
agentmeter_install_modes "$scratch/root" "$widgets"
bash Tests/fresh.sh "$scratch/root/Applications/$app/Contents/Helpers/agentmeter"
cd "$scratch"
if [[ "$mode" == --notarize ]]; then
  ditto -c -k --keepParent "root/Applications/$app" upload.zip
  xcrun notarytool submit upload.zip --keychain-profile "$NOTARY_PROFILE" --wait
  xcrun stapler staple "root/Applications/$app"
  # Stapler adds this ticket after we normalize the bundle. Under umask 077
  # it can be owner-only. Both the ZIP and the installed app need it readable.
  ticket="root/Applications/$app/Contents/CodeResources"
  if [[ -L "$ticket" || ! -f "$ticket" || ! -s "$ticket" ]]; then
    echo "Missing or unexpected Apple ticket" >&2
    exit 1
  fi
  chmod 0644 "$ticket"
  xcrun stapler validate "root/Applications/$app"
  spctl --assess --type execute "root/Applications/$app"
fi
codesign --verify --deep --strict "root/Applications/$app"
ditto -c -k --keepParent "root/Applications/$app" "$base.zip"
pkgbuild --analyze --root root components.plist
/usr/libexec/PlistBuddy -c 'Set :0:BundleIsRelocatable false' components.plist 2>/dev/null || /usr/libexec/PlistBuddy -c 'Add :0:BundleIsRelocatable bool false' components.plist
options=()
if [[ "$mode" == --notarize ]]; then options=(--sign "$INSTALLER_IDENTITY" --timestamp); fi
pkgbuild --root root --component-plist components.plist --install-location / \
  --identifier io.github.kit3713.AgentMeter --version "$numeric" ${options[@]+"${options[@]}"} "$base.pkg"
if [[ "$mode" == --notarize ]]; then
  xcrun notarytool submit "$base.pkg" --keychain-profile "$NOTARY_PROFILE" --wait
  xcrun stapler staple "$base.pkg"
  xcrun stapler validate "$base.pkg"
  spctl --assess --type install "$base.pkg"
fi
pkgutil --expand-full "$base.pkg" unpacked
lsbom unpacked/Bom | agentmeter_check_bom "$widgets" || { echo "Incorrect package permissions" >&2; exit 1; }
codesign --verify --deep --strict "unpacked/Payload/Applications/$app"
diff -qr "root/Applications/$app" "unpacked/Payload/Applications/$app"
shasum -a 256 "$base.pkg" "$base.zip" > SHA256SUMS
mkdir -p "$out"
cp "$base.pkg" "$base.zip" SHA256SUMS "$out/"
