#!/bin/bash
# Archives Afterword and uploads it to App Store Connect for TestFlight.
# One-time setup is in docs/TESTFLIGHT.md (team ID and bundle IDs in Signing.local.xcconfig).
#
#   scripts/testflight.sh            archive + upload
#   scripts/testflight.sh --no-upload   archive + export an .ipa to build/export only
#
# Signs in with the Apple ID added in Xcode → Settings → Accounts, or with an App Store
# Connect API key if ASC_KEY_ID, ASC_ISSUER_ID and ASC_KEY_PATH (the .p8 file) are set.
set -euo pipefail
cd "$(dirname "$0")/.."

UPLOAD=1
[[ "${1:-}" == "--no-upload" ]] && UPLOAD=0

if ! grep -qsE '^DEVELOPMENT_TEAM *= *[A-Z0-9]{10}' Signing.local.xcconfig; then
  echo "Set DEVELOPMENT_TEAM (and your own bundle ID / App Group) in Signing.local.xcconfig first — see docs/TESTFLIGHT.md." >&2
  exit 1
fi

# App Store Connect needs a new, increasing build number for every upload.
BUILD_NUMBER="${BUILD_NUMBER:-$(date +%Y%m%d%H%M)}"
ARCHIVE="build/Afterword.xcarchive"
EXPORT="build/export"

AUTH=()
if [[ -n "${ASC_KEY_ID:-}" ]]; then
  AUTH=(-authenticationKeyID "$ASC_KEY_ID" -authenticationKeyIssuerID "$ASC_ISSUER_ID" -authenticationKeyPath "$ASC_KEY_PATH")
fi

echo "▸ Generating the Xcode project"
xcodegen generate --quiet

echo "▸ Archiving build $BUILD_NUMBER"
rm -rf "$ARCHIVE" "$EXPORT"
xcodebuild archive \
  -project Afterword.xcodeproj -scheme Afterword -configuration Release \
  -destination "generic/platform=iOS" -archivePath "$ARCHIVE" \
  -allowProvisioningUpdates ${AUTH[@]+"${AUTH[@]}"} \
  CURRENT_PROJECT_VERSION="$BUILD_NUMBER" | (command -v xcbeautify >/dev/null && xcbeautify || cat)

DESTINATION=upload
[[ $UPLOAD == 0 ]] && DESTINATION=export
cat > build/ExportOptions.plist <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>method</key><string>app-store-connect</string>
  <key>destination</key><string>$DESTINATION</string>
  <key>signingStyle</key><string>automatic</string>
  <key>manageAppVersionAndBuildNumber</key><false/>
  <key>testFlightInternalTestingOnly</key><false/>
</dict>
</plist>
PLIST

echo "▸ $( [[ $UPLOAD == 1 ]] && echo 'Uploading to App Store Connect' || echo 'Exporting the .ipa' )"
xcodebuild -exportArchive -archivePath "$ARCHIVE" -exportPath "$EXPORT" \
  -exportOptionsPlist build/ExportOptions.plist -allowProvisioningUpdates ${AUTH[@]+"${AUTH[@]}"}

if [[ $UPLOAD == 1 ]]; then
  echo "✓ Uploaded build $BUILD_NUMBER. It appears in App Store Connect → TestFlight after processing (usually 5–30 minutes)."
else
  echo "✓ Exported to $EXPORT"
fi
