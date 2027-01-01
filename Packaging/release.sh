#!/bin/bash
# An unsigned local installer by default. Use --notarize only with configured Developer ID credentials.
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
# pkgbuild assigns these files to root. A private build umask must not
# prevent other accounts from launching the installed app or its helper.
# Normalize only the checked distribution tree inside the private scratch dir.
find "$scratch/root" -type d -exec chmod 0755 {} +
find "$scratch/root" -type f -exec chmod 0644 {} +
chmod 0755 "$scratch/root/Applications/$app/Contents/MacOS/AgentMeter" \
  "$scratch/root/Applications/$app/Contents/Helpers/agentmeter"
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
# Reading the expanded files as the builder alone cannot catch an installer
# that would grant access only to root. Check actual install modes in the BOM.
lsbom unpacked/Bom | awk -F '\t' '
  /\/\._/ { next }
  $2 ~ /^4/ { if ($2 != "40755") bad=1; next }
  $1 == "./Applications/AgentMeter.app/Contents/MacOS/AgentMeter" ||
  $1 == "./Applications/AgentMeter.app/Contents/Helpers/agentmeter" {
    if ($2 != "100755") bad=1
    programs++
    next
  }
  $2 != "100644" { bad=1 }
  END { if (bad || programs != 2) exit 1 }
' || { echo "Incorrect package permissions" >&2; exit 1; }
codesign --verify --deep --strict "unpacked/Payload/Applications/$app"
diff -qr "root/Applications/$app" "unpacked/Payload/Applications/$app"
shasum -a 256 "$base.pkg" "$base.zip" > SHA256SUMS
mkdir -p "$out"
cp "$base.pkg" "$base.zip" SHA256SUMS "$out/"
