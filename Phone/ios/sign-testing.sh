#!/bin/bash
# Build and export locally. Never submit an app or send an invite.
set -euo pipefail
umask 077
cd "$(dirname "$0")"
if [[ $# != 3 ]]; then
    echo "Usage: bash sign-testing.sh TEAM_ID BUNDLE_ID BUILD_NUMBER" >&2
    exit 2
fi
project=$(python3 prepare-testing.py --team "$1" --bundle "$2" --build "$3")
work=$(dirname "$project")
echo "Using $project"
echo "Xcode may register the app and widget identifiers and update signing profiles on your team."
echo "The exported IPA is for internal TestFlight only. This script does not upload it."
options="$work/Testing.plist"
python3 - "$options" "$1" <<'PY'
import plistlib,sys
with open(sys.argv[1],'wb') as output:
    plistlib.dump(dict(method='app-store-connect',destination='export',teamID=sys.argv[2],
                       signingStyle='automatic',manageAppVersionAndBuildNumber=False,
                       testFlightInternalTestingOnly=True,uploadSymbols=False),output)
PY
xcodebuild archive -project "$project" -scheme AIPocket -configuration Release \
  -destination generic/platform=iOS -archivePath "$work/Testing.xcarchive" \
  -derivedDataPath "$work/DerivedData" -quiet -allowProvisioningUpdates
xcodebuild -exportArchive -archivePath "$work/Testing.xcarchive" -exportPath "$work/TestFlight" \
  -exportOptionsPlist "$options" -allowProvisioningUpdates
ditto -xk "$work"/TestFlight/*.ipa "$work/check"
app=$(find "$work/check/Payload" -maxdepth 1 -type d -name '*.app' -print -quit)
codesign --verify --deep --strict "$app"
test "$(/usr/libexec/PlistBuddy -c 'Print CFBundleIdentifier' "$app/Info.plist")" = "$2"
test "$(/usr/libexec/PlistBuddy -c 'Print CFBundleVersion' "$app/Info.plist")" = "$3"
codesign -dv --verbose=4 "$app" 2>&1 | grep -Fx "TeamIdentifier=$1"
codesign -dv --verbose=4 "$app" 2>&1 | grep '^Authority=Apple Distribution:'
test -f "$app/sample.json"
echo "Verified local internal-testing IPA in $work/TestFlight"
echo "Nothing was uploaded to App Store Connect."
