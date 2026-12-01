#!/bin/sh
# Archive Agent Tiles for iPhone (target AgentTilesMobile) and upload it to App Store Connect for TestFlight.
# Signing is automatic with the Apple ID signed in to Xcode (team MT8UXYG3FR). The build number is a UTC
# timestamp, so every upload is newer than the last. The app record (bundle ID dev.jbacule.AgentTiles.ios) must
# already exist in App Store Connect.
#
# Usage: scripts/testflight.sh [--no-upload]   (--no-upload archives and exports an .ipa to build/ios only)
set -eu
cd "$(dirname "$0")/.."

ARCHIVE="build/ios/AgentTilesMobile.xcarchive"
BUILD_NUMBER="$(date -u +%Y%m%d%H%M)"
DESTINATION="upload"
[ "${1-}" = "--no-upload" ] && DESTINATION="export"

xcodegen generate --quiet
rm -rf "$ARCHIVE"
xcodebuild -project AgentTiles.xcodeproj -scheme AgentTilesMobile -configuration Release \
  -destination 'generic/platform=iOS' -archivePath "$ARCHIVE" -derivedDataPath .derived-ios \
  -allowProvisioningUpdates CURRENT_PROJECT_VERSION="$BUILD_NUMBER" archive -quiet

OPTIONS="build/ios/ExportOptions.plist"
cat > "$OPTIONS" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>method</key><string>app-store-connect</string>
  <key>destination</key><string>$DESTINATION</string>
  <key>teamID</key><string>MT8UXYG3FR</string>
  <key>signingStyle</key><string>automatic</string>
  <key>manageAppVersionAndBuildNumber</key><false/>
  <key>testFlightInternalTestingOnly</key><false/>
</dict>
</plist>
EOF

xcodebuild -exportArchive -archivePath "$ARCHIVE" -exportPath build/ios -exportOptionsPlist "$OPTIONS" \
  -allowProvisioningUpdates

if [ "$DESTINATION" = "upload" ]; then
  echo "Uploaded build $BUILD_NUMBER. It shows in App Store Connect > TestFlight after processing (about 5-15 minutes)."
else
  echo "Exported build $BUILD_NUMBER to build/ios."
fi
