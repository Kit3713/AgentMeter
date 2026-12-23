#!/bin/bash
# Run from the maintainer's local Terminal. Only --release submits software.
set -euo pipefail
cd "$(dirname "$0")/.."
mode=${1:---check}
case "$mode" in
  --check|--setup|--release) ;;
  *) echo 'Usage: bash Packaging/notarize.sh [--check|--setup|--release]' >&2; exit 1 ;;
esac
for tool in notarytool stapler; do
  xcrun --find "$tool" >/dev/null || { echo 'Select a full Xcode installation under Xcode > Settings > Locations.' >&2; exit 1; }
done
# Inspect identity names, never export certificates or read keychain secrets.
names=$(security find-identity -v -p basic | awk -F'"' '/"Developer ID (Installer|Application): / {print $2}')
choose() {
  local type=$1 match=$2 result
  result=$(printf '%s\n' "$names" | awk -v prefix="Developer ID $type: " -v exact="$match" 'index($0,prefix)==1 && (exact=="" || $0==exact)' | sort -u)
  if [[ -z "$result" ]]; then
    echo "Missing usable Developer ID $type identity. Check the login keychain for the certificate and its matching private key." >&2
    return 1
  fi
  if [[ "$result" == *$'\n'* ]]; then
    echo "Multiple Developer ID $type identities. Set APP_IDENTITY and INSTALLER_IDENTITY to the exact certificate names." >&2
    return 1
  fi
  echo "$result"
}
missing=0
APP_IDENTITY=$(choose Application "${APP_IDENTITY:-}") || missing=1
INSTALLER_IDENTITY=$(choose Installer "${INSTALLER_IDENTITY:-}") || missing=1
if (( missing )); then
  echo 'Check Apple Developer membership agreements and Xcode > Settings > Apple Accounts > Manage Certificates.' >&2
  exit 1
fi
if [[ "${APP_IDENTITY##*(}" != "${INSTALLER_IDENTITY##*(}" ]]; then
  echo 'Select signing identities from the same Apple Developer team.' >&2
  exit 1
fi
export APP_IDENTITY INSTALLER_IDENTITY
export NOTARY_PROFILE=${NOTARY_PROFILE:-AgentMeter}
echo 'Found matching Developer ID application and installer identities.'
if [[ "$mode" == --setup ]]; then
  echo "Follow Apple's prompts locally for Keychain profile $NOTARY_PROFILE."
  xcrun notarytool store-credentials "$NOTARY_PROFILE"
fi
if ! xcrun notarytool history --keychain-profile "$NOTARY_PROFILE" >/dev/null; then
  echo 'Check network access and Apple agreements. To configure a local profile, run bash Packaging/notarize.sh --setup.' >&2
  exit 1
fi
echo 'Apple accepted the notary profile. No software submitted during preflight.'
if [[ "$mode" == --release ]]; then
  exec bash Packaging/release.sh --notarize
fi
