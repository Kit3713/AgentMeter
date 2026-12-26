#!/bin/bash
# Archives, signs and uploads the iPhone app for the owner's own testers. Usage: testflight.sh archive|upload
set -euo pipefail
case "${1:-}" in
  archive|upload) ;;
  *) echo 'Usage: testflight.sh archive|upload' >&2; exit 2 ;;
esac
cd "$(dirname "$0")"; umask 077
export DEVELOPER_DIR=${DEVELOPER_DIR:-$(xcode-select -p)}
# ASC_KEY_ID, ASC_ISSUER_ID and ASC_KEY_PATH: an App Store Connect API key that may sign builds.
set -a; source "${ASC_ENV:-$HOME/.config/asc-admin.env}"; set +a
AUTH=(-allowProvisioningUpdates -authenticationKeyPath "$ASC_KEY_PATH" -authenticationKeyID "$ASC_KEY_ID" -authenticationKeyIssuerID "$ASC_ISSUER_ID")
if [ "$1" = archive ]; then
  xcodegen generate -q
  xcodebuild archive -project AIPocket.xcodeproj -scheme AIPocket -configuration Release -destination generic/platform=iOS -archivePath build/AIPocket.xcarchive -derivedDataPath build/release -quiet "${AUTH[@]}"
else
  xcodebuild -exportArchive -archivePath build/AIPocket.xcarchive -exportPath build/export -exportOptionsPlist ExportOptions.plist "${AUTH[@]}"
fi
