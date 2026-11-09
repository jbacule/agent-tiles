# Agent Tiles

A native macOS workspace for Claude Code. Manage profiles (e.g. personal and client work), add project folders and resume their Claude sessions, run terminals in tabs and resizable splits, and see at a glance which agents need you or have finished. Terminals keep running in the background.

Design reference: `docs/design/mockup.html` (open in a browser).

## Build

Requires Xcode 27 and [XcodeGen](https://github.com/yonaskolb/XcodeGen).

```bash
xcodegen generate
xcodebuild -project AgentTiles.xcodeproj -scheme AgentTiles -derivedDataPath .derived build
open ".derived/Build/Products/Debug/Agent Tiles.app"
```

The `.xcodeproj` is generated; edit `project.yml` instead.

## Layout

| Folder | What lives there |
|---|---|
| `Sources/App` | App entry, window per profile, menu commands |
| `Sources/Models` | Profiles, projects, Claude sessions, terminals, pane tree |
| `Sources/Store` | `AppStore`, the shared state and actions |
| `Sources/Theme` | Color tokens and small shared views |
| `Sources/Sidebar`, `Sources/Sheets` | Profile switcher, projects + sessions, Artifacts, Schedules, add-folder sheet |
| `Sources/Center`, `Sources/Terminal` | Tabs, resizable splits, SwiftTerm PTYs |
| `Sources/Inspector`, `Sources/StatusBar` | Agent status panel, counts and usage meters |
| `Sources/Services` | Session discovery, agent-state detection, notifications |

See `docs/ARCHITECTURE.md`.
