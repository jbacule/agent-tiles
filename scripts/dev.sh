#!/bin/sh
# Build and (re)launch "Agent Tiles Dev", the Debug build of this working tree.
# It has its own bundle ID and data folder (~/Library/Application Support/AgentTiles-Dev), so it runs next to
# the installed Agent Tiles without touching its state, settings or hook events.
#
# Usage: scripts/dev.sh [--no-open | --background]
#   --background relaunches Dev without bringing it to the front, so typing elsewhere isn't taken over.
#   The first run copies your profiles and projects (state.json) from the installed app so Dev isn't empty.
#   To start Dev from a clean slate: rm -rf ~/Library/Application\ Support/AgentTiles-Dev
set -eu
cd "$(dirname "$0")/.."

APP_NAME="Agent Tiles Dev"
BUNDLE_ID="dev.jbacule.AgentTiles.dev"
SUPPORT="$HOME/Library/Application Support"
DERIVED=".derived"
APP="$DERIVED/Build/Products/Debug/$APP_NAME.app"

xcodegen generate --quiet
xcodebuild -project AgentTiles.xcodeproj -scheme AgentTiles -configuration Debug \
  -derivedDataPath "$DERIVED" build -quiet

if [ ! -f "$SUPPORT/AgentTiles-Dev/state.json" ] && [ -f "$SUPPORT/AgentTiles/state.json" ]; then
  mkdir -p "$SUPPORT/AgentTiles-Dev"
  cp "$SUPPORT/AgentTiles/state.json" "$SUPPORT/AgentTiles-Dev/state.json"
  echo "Copied profiles and projects from the installed app."
fi

[ "${1-}" = "--no-open" ] && { echo "Built $APP"; exit 0; }

# Quit the running Dev app (only Dev: the installed app has a different bundle ID).
if pgrep -f "$APP_NAME.app/Contents/MacOS/" >/dev/null; then
  osascript -e "tell application id \"$BUNDLE_ID\" to quit" >/dev/null 2>&1 || true
  i=0
  while pgrep -f "$APP_NAME.app/Contents/MacOS/" >/dev/null && [ $i -lt 40 ]; do sleep 0.25; i=$((i + 1)); done
  pkill -f "$APP_NAME.app/Contents/MacOS/" 2>/dev/null || true
fi

if [ "${1-}" = "--background" ]; then
  open -g "$APP"
  echo "Launched $APP_NAME in the background."
else
  open "$APP"
  echo "Launched $APP_NAME."
fi
