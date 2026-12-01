# Architecture

## Shared state
`AppStore` (`Sources/Store/AppStore.swift`) is one `@Observable @MainActor` object shared by every window.

- `profiles`, `projects` are persisted to `~/Library/Application Support/AgentTiles/state.json`.
- `sessions` are Claude sessions discovered from `~/.claude/projects/<encoded path>/*.jsonl`. The encoded path replaces every non-alphanumeric character with `-` (`Project.encodedClaudePath`).
- `terminals` are live PTYs (`TerminalSession`). A terminal belongs to a profile and project and keeps running when no pane shows it ("background").
- `workspaces[profileID]` holds that profile's tabs. Each tab has a `PaneNode` tree with resizable split ratios.

## Windows
`WindowGroup(for: UUID.self)`: one window per profile. `WindowContext` (environment) holds the window's current profile. Switching profile changes `context.profileID`; opening a profile in a new window uses `openWindow(value:)`, which brings an existing window for that profile forward. `store.profilesWithOpenWindow` tracks which profiles have windows.

### Window placement
`WindowPlacement` (`Sources/App/WindowPlacement.swift`) saves each profile window's frame and desktop in UserDefaults (`window.placements`): every 3 s, when a window moves or resizes, and when the active Space changes. The frame is applied whenever a window for that profile opens (SwiftUI's own frame autosave is one frame for the whole `WindowGroup`). The desktop, saved as "display + desktop number", is applied only to the windows that come back at launch, with private SkyLight calls (`CGSMoveWindowsToManagedSpace`, looked up with `dlsym`; a missing symbol means no move). macOS window restoration isn't used: it saves nothing when "Close windows when quitting an application" is on, and on this setup it saved nothing even with `NSQuitAlwaysKeepsWindows`.

## Layers and how they plug in
`AgentTilesApp.init` calls three install hooks:

- `TerminalLayer.install(on:)` creates a `TerminalBackend` (SwiftTerm `LocalProcess`) and sets `store.backend`. It forwards PTY output to `store.terminalDidOutput` and exit to `store.terminalDidExit`.
- `SessionDiscovery.install(on:)` scans each project's Claude folder, fills `store.sessions`, reads the git branch, and watches for changes.
- `AgentMonitoring.install(on:)` decides each terminal's `AgentState` (idle / working / needsYou / done) from Claude Code hook events and terminal output, calls `store.update(_:state:permission:)`, posts notifications, and loads usage and schedules.

`ControlServer.install(on:)` (`Sources/Services/ControlServer.swift`) runs the MCP server when Settings → General turns it on (`mcp.enabled`). It listens on `<support folder>/mcp.sock` (0600), one JSON-RPC message per line. Claude Code starts `<support folder>/mcp/agent-tiles-mcp`, a script that pipes stdio to the socket with `nc -U`. Tools live in `ControlTools`; they return metadata only (no titles, prompts, replies, permission details or output), because the controller may use another Claude account. `start_session` starts terminals in the background (`newClaude(mode: nil)`); `resume_session` reopens a discovered session in a tab (`store.open`), `stop_session` kills an agent's terminal, and `add_project` / `create_profile` edit the store. `store.openProfileWindow` (set by `WindowRoot`) lets it open a profile window from outside a view.

## iPhone app
`Mobile/` is a separate iOS target (`AgentTilesMobile`, bundle ID `dev.jbacule.AgentTiles.ios`) that remote-controls the Mac app. `Shared/` is compiled into both apps: `RemoteProtocol.swift` (messages, pairing link, TLS-PSK parameters) and `ThemePalette.swift` (palettes and `ThemeColor`; each app keeps its own `Theme` enum).

`RemoteServer` (`Sources/Services/RemoteServer.swift`, Settings → iPhone, `remote.enabled`) is an `NWListener` on a fixed port (47820, or 47821 for Dev), advertised as `_agenttiles._tcp`. It uses TLS 1.2 PSK with a key derived from 32 random bytes in `<support folder>/remote/key` (0600). The pairing link (`agenttiles://pair?…`, shown as a QR code) carries the key, the Bonjour name and the LAN and Tailscale addresses. One JSON message per line: the phone sends `RemoteRequest`s (`hello`, `answer`, `sendPrompt`, `interrupt`, `watch`, `stop`, `start`). Start and stop go through `ControlTools`; answers, prompts (also while working, which Claude queues) and Esc go straight to the terminal. The Mac replies, then pushes a `RemoteSnapshot` whenever its (sorted-key) JSON changes, checked every half second. The snapshot has session titles, permission summaries and each working agent's activity line. For the agent a phone `watch`es, `RemoteTranscript` follows its `<sessionId>.jsonl` and sends `transcript` messages: the last 400 entries, then each new prompt, reply, tool call and tool result (a preview: first 40 lines) as Claude writes it, with edits as diffs, to-do lists and the model and context size. Thinking (redacted in transcripts) and subagent lines are left out. For `watchTerminal` it sends `screen` (`TerminalMirror.snapshot`: scrollback and screen as escape sequences, at the Mac terminal's size) and then raw `output`, redrawing on resize or a screen switch; `input` bytes go straight to the PTY.

`RemoteClient` (`Mobile/RemoteClient.swift`) keeps the pairing in the Keychain. It tries Bonjour first, then each address, connects while the app is active, and disconnects in the background. Debug builds pair at launch from `AGENT_TILES_PAIR` (`SIMCTL_CHILD_AGENT_TILES_PAIR=<link> xcrun simctl launch …`) for simulator testing.

## Session Brain and Agent Tiles Assistant
`SessionBrain` (`Sources/Services/SessionBrain.swift`) keeps a tiny digest of every session in every Claude account folder (title, first ask, folder, branch, times, turns, files edited, commits, last reply), with no AI. It refreshes at launch and every 5 minutes, reading only new transcript lines (offsets and partial digests in `<support folder>/brain-cache.json`), and writes `<support folder>/brain/`: `index.json.gz`, `README.md` and `<account>/<project>.md`. Worktree sessions count as their project; Claude scratchpads become `scratch`, and temp folders drop their trailing id. Accounts are named after the profile that uses them. Settings → General turns it off.

Agent Tiles Assistant (the Brain chat, `Sources/Brain`) is one `NSPanel` (normal window level) for the whole app (sidebar brain button, ⌘B, and an Assistant row in the menu bar dropdown). It moves to the active Space when shown. `BrainChat` runs `claude -p` in stream-json mode in `<support folder>/brain-chat/`, which has a generated `CLAUDE.md` and a `memory/` folder Claude may edit. Conversations are saved one file each in `brain-chat/conversations/` with an `index.json` (title, scope, Claude session id, user-message search text); the header's history popup (`BrainHistory.swift`) searches, groups by date and reopens them. The process keeps running between messages, is resumed with `--resume` after a restart or when an older conversation is reopened, and uses only the app's MCP tools (`--strict-mcp-config`, through the same bridge; `ControlServer.keepRunningForChat()` starts the server even when the setting is off), plus Read/Glob/Grep and edits to `memory/`. The scope is All Profiles or one profile (its account, with a focus prompt). Settings → Assistant (`AssistantSettings.swift`) picks the provider (Claude Code only for now), the account All Profiles chats run on, and the default model and effort; each chat stores its own model, effort and account folder (fixed once its session starts), and the composer's chip changes model and effort per chat (`--model`, `--effort`, applied on the next message with `--resume`). A ring next to it shows the chat account's 5-hour usage. Replies render Markdown plus fenced ```ui JSON blocks (`BrainBlocks.swift`): buttons, charts (Swift Charts), stats, sessions with Resume, live agents and usage, and callouts. `BrainInstructions.uiGuide` describes them to Claude.

## Transcript format (observed)
Each line of a session `.jsonl` is a JSON object with `type`. Useful types: `custom-title` (`customTitle`), `summary` (`summary`), `last-prompt` (`lastPrompt`), `user` (`message.content`, `cwd`, `gitBranch`, `timestamp`).

## Dev and installed builds
Debug builds are "Agent Tiles Dev" (bundle ID `dev.jbacule.AgentTiles.dev`); Release builds are "Agent Tiles". `AppPaths` reads the data folder name from `AgentTilesSupportFolder` in Info.plist (`AgentTiles-Dev` / `AgentTiles`); state, workspaces, the hook script and the events folder all live there. Terminals get `AGENT_TILES_APP=<folder>`, and each app's hook script forwards only events from its own terminals, so both apps can be connected to Claude Code at once. Hook entries in `settings.json` are recognised by `<folder>/hooks/agent-tiles-hook`.

## Build notes
- SwiftTerm is pinned to 1.11.2. Newer versions add a package build plugin (needs Xcode trust) and Metal shaders (needs the Metal toolchain).
- App Sandbox is off: the app spawns shells and reads `~/.claude`.
