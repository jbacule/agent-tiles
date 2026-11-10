#!/bin/sh
# Build Agent Tiles (Release) from the last commit and install it to /Applications.
#
# Builds a clean copy of HEAD, never the working tree, so uncommitted work (yours or another session's) is
# never shipped into the app you use every day. The installed app keeps its data in
# ~/Library/Application Support/AgentTiles; installing a new build doesn't change it.
#
# Usage: scripts/install.sh [--yes] [--no-open]
#   --yes      quit the running Agent Tiles without asking
#   --no-open  don't launch it after installing
#   INSTALL_DIR=~/Applications scripts/install.sh   installs somewhere else
set -eu
cd "$(dirname "$0")/.."
ROOT="$(pwd)"

YES=0; OPEN=1
for arg in "$@"; do
  case "$arg" in
    --yes|-y) YES=1 ;;
    --no-open) OPEN=0 ;;
    *) echo "Unknown option: $arg" >&2; exit 2 ;;
  esac
done

APP_NAME="Agent Tiles"
BUNDLE_ID="dev.jbacule.AgentTiles"
INSTALL_DIR="${INSTALL_DIR:-/Applications}"
TARGET="$INSTALL_DIR/$APP_NAME.app"
SRC="$ROOT/.build/release-src"
DERIVED="$ROOT/.build/release-dd"

COMMIT="$(git rev-parse --short HEAD)"
BUILD_NUMBER="$(git rev-list --count HEAD)"
if [ -n "$(git status --porcelain --untracked-files=no)" ]; then
  echo "Note: uncommitted changes aren't included. Installing $COMMIT."
fi

echo "Building $APP_NAME $COMMIT (build $BUILD_NUMBER)…"
rm -rf "$SRC"
mkdir -p "$SRC"
git archive HEAD | tar -x -C "$SRC"
(cd "$SRC" && xcodegen generate --quiet)
xcodebuild -project "$SRC/AgentTiles.xcodeproj" -scheme AgentTiles -configuration Release \
  -derivedDataPath "$DERIVED" AGENT_TILES_BUILD_NUMBER="$BUILD_NUMBER" build -quiet
BUILT="$DERIVED/Build/Products/Release/$APP_NAME.app"
[ -d "$BUILT" ] || { echo "Build output not found: $BUILT" >&2; exit 1; }

# The running app must quit before it's replaced. Its terminals end; Claude sessions can be resumed from the
# sidebar. Matches the installed app's bundle ID only, never Agent Tiles Dev.
running() { [ -n "$(lsappinfo find bundleid="$BUNDLE_ID" 2>/dev/null)" ]; }
if running; then
  if [ $YES -eq 0 ]; then
    printf "%s is running. Quit it to install? Its terminals will close. [y/N] " "$APP_NAME"
    read -r answer
    case "$answer" in y|Y|yes) ;; *) echo "Not installed. Built app: $BUILT"; exit 1 ;; esac
  fi
  osascript -e "tell application id \"$BUNDLE_ID\" to quit" >/dev/null 2>&1 || true
  i=0
  while running && [ $i -lt 80 ]; do sleep 0.25; i=$((i + 1)); done
  if running; then echo "$APP_NAME didn't quit. Quit it and run this again." >&2; exit 1; fi
fi

mkdir -p "$INSTALL_DIR"
rm -rf "$TARGET"
ditto "$BUILT" "$TARGET"
echo "Installed $TARGET ($COMMIT, build $BUILD_NUMBER)."

[ $OPEN -eq 1 ] && open "$TARGET"
exit 0
