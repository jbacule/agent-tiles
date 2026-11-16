#!/bin/sh
# Build a signed, notarized Agent Tiles release and its Sparkle appcast entry. See docs/RELEASING.md for the
# one-time setup (Developer ID certificate, notary profile, Sparkle keys, where the feed is hosted).
#
# Usage: scripts/release.sh <version>      e.g. scripts/release.sh 0.2.0
#
# Needs these in the environment (nothing is read from .env files):
#   DEVELOPER_ID      "Developer ID Application: Your Name (TEAMID)"
#   NOTARY_PROFILE    keychain profile made with `xcrun notarytool store-credentials`
#   UPDATE_FEED_URL   where appcast.xml will be served, e.g. https://example.com/agent-tiles/appcast.xml
#   UPDATE_PUBLIC_KEY Sparkle EdDSA public key (from Sparkle's generate_keys)
#   DOWNLOAD_URL_PREFIX  where the .zip will be served, e.g. https://example.com/agent-tiles/
#
# Output goes to build/release/<version>/: the notarized .zip and an updated appcast.xml. Uploading them is
# up to you; this script never publishes anything.
set -eu
cd "$(dirname "$0")/.."

VERSION="${1:?usage: scripts/release.sh <version>}"
: "${DEVELOPER_ID:?set DEVELOPER_ID}" "${NOTARY_PROFILE:?set NOTARY_PROFILE}"
: "${UPDATE_FEED_URL:?set UPDATE_FEED_URL}" "${UPDATE_PUBLIC_KEY:?set UPDATE_PUBLIC_KEY}"
: "${DOWNLOAD_URL_PREFIX:?set DOWNLOAD_URL_PREFIX}"

if [ -n "$(git status --porcelain)" ]; then
  echo "Commit or stash your changes first: a release builds the working tree." >&2
  exit 1
fi

OUT="build/release/$VERSION"
DERIVED=".derived-release"
APP="$DERIVED/Build/Products/Release/Agent Tiles.app"
ZIP="$OUT/Agent-Tiles-$VERSION.zip"
mkdir -p "$OUT"

xcodegen generate --quiet
xcodebuild -project AgentTiles.xcodeproj -scheme AgentTiles -configuration Release \
  -derivedDataPath "$DERIVED" build -quiet \
  CODE_SIGN_IDENTITY="$DEVELOPER_ID" CODE_SIGN_STYLE=Manual \
  ENABLE_HARDENED_RUNTIME=YES OTHER_CODE_SIGN_FLAGS="--timestamp" \
  MARKETING_VERSION="$VERSION" AGENT_TILES_BUILD_NUMBER="$(git rev-list --count HEAD)" \
  AGENT_TILES_UPDATE_FEED_URL="$UPDATE_FEED_URL" AGENT_TILES_UPDATE_PUBLIC_KEY="$UPDATE_PUBLIC_KEY"

codesign --verify --deep --strict "$APP"

# Notarize, staple, then zip the stapled app for distribution.
ditto -c -k --keepParent "$APP" "$OUT/notarize.zip"
xcrun notarytool submit "$OUT/notarize.zip" --keychain-profile "$NOTARY_PROFILE" --wait
rm -f "$OUT/notarize.zip"
xcrun stapler staple "$APP"
ditto -c -k --keepParent "$APP" "$ZIP"

# Sign the zip and add it to the appcast (reads the EdDSA private key from your keychain).
GENERATE_APPCAST="$(find "$DERIVED/SourcePackages/artifacts" -path '*Sparkle*/bin/generate_appcast' -type f | head -1)"
[ -n "$GENERATE_APPCAST" ] || { echo "Sparkle's generate_appcast wasn't found in $DERIVED." >&2; exit 1; }
"$GENERATE_APPCAST" --download-url-prefix "$DOWNLOAD_URL_PREFIX" "$OUT"

echo "Release $VERSION is ready in $OUT. Upload the .zip and appcast.xml to the URLs above."
