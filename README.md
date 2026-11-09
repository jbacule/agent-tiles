# Agent Tiles

A native macOS workspace for Claude Code. Manage profiles (e.g. personal and client work), add project folders and resume their Claude sessions, run terminals in tabs and resizable splits, and see at a glance which agents need you or have finished. Terminals keep running in the background.

Design reference: `docs/design/mockup.html` (open in a browser).

## Sessions and status bar

- **Session lists:** each project shows its 10 most recent Claude sessions, with **Show N more** to see the rest. Older sessions that are focused or have a running terminal stay visible.
- **Automated runs:** headless sessions (scheduled tasks, `claude -p`, SDK scripts) are grouped under a collapsed **Automated runs** row per project. They're detected by the transcript's `entrypoint` (`sdk-cli`, `sdk-py`), not by prompt text.
- **Status bar:** terminal, working, background and awaiting-approval counts cover only the window's profile. Usage meters show that profile's Claude account.

## Rearranging tabs and panes

- **Tabs:** drag a tab left or right of another tab to reorder it. To merge it into another tab as a split, hold it over that tab until it opens, then drop it on a pane's edge.
- **Pane menu:** the `…` in a pane header splits it, maximizes it to fill the tab (also double-click the header, or ⇧⌘↩), moves it to a new tab, or sends it to the background.
- **Panes:** drag a pane by its header. Drop it on another pane's edge to split beside it, or on the middle to swap the two. Drop it on a tab to move it into that tab. Hold it over a tab briefly and that tab opens, so you can drop at an exact edge. Drop it past the last tab to give it its own tab.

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
| `Sources/Sidebar`, `Sources/Sheets` | Profile switcher, projects + sessions, Schedules, add-folder sheet |
| `Sources/Center`, `Sources/Terminal` | Tabs, resizable splits, SwiftTerm PTYs |
| `Sources/Inspector`, `Sources/StatusBar` | Agent status panel, counts and usage meters |
| `Sources/Services` | Session discovery, agent-state detection, notifications |

See `docs/ARCHITECTURE.md`.
