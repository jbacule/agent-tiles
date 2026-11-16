#!/bin/sh
# Run the unit tests (Tests/). They run inside a Debug build of Agent Tiles Dev, which skips its startup
# wiring (terminals, hooks, MCP server) while tests run.
set -eu
cd "$(dirname "$0")/.."
xcodegen generate --quiet
xcodebuild -project AgentTiles.xcodeproj -scheme AgentTiles -configuration Debug \
  -derivedDataPath .derived-test -destination 'platform=macOS,arch=arm64' test -quiet "$@"
