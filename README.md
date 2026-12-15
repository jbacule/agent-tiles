# Agent Tiles

A native macOS workspace for Claude Code. Manage profiles (e.g. personal and client work), add project folders and resume their Claude sessions, run terminals in tabs and resizable splits, and see at a glance which agents need you or have finished. Terminals keep running in the background.

Design reference: `docs/design/mockup.html` (open in a browser).

## Sessions and status bar

- **Session lists:** each project shows its 10 most recent Claude sessions, with **Show N more** to see the rest. Older sessions that are focused or have a running terminal stay visible.
- **Automated runs:** headless sessions (scheduled tasks, `claude -p`, SDK scripts) are grouped under a collapsed **Automated runs** row per project. They're detected by the transcript's `entrypoint` (`sdk-cli`, `sdk-py`), not by prompt text.
- **Status bar:** terminal, working, background and awaiting-approval counts cover only the window's profile. Usage meters show that profile's Claude account.

## Notifications

macOS notifications fire when an agent **needs you** (permission prompt or question) or **completes** a turn, for agents you can't see: while you're in another app, or in a background tab, another profile or the background list. Approval notifications have **Allow** and **Deny** buttons; clicking one opens its terminal. "Completed" shows the turn's duration and Claude's reply. A notification is removed once the agent is answered, seen or busy again. Choose events, sounds, details and the Dock badge in **Settings ▸ Notifications**.

## Windows

Each profile can have its own window (⌥-click a profile in the switcher, or **File ▸ New Agent Tiles Window**, which opens a profile that doesn't have a window yet). Each profile's window remembers its own size and position. When Agent Tiles opens, the windows that were open come back, each on the desktop (Space) it was on last time; windows you open later open on the desktop you're on. Turn this off in **Settings ▸ General**.

## Agent Tiles Assistant

A chat for the whole app: the brain button in the sidebar, ⌘B, or Assistant in the Agent Tiles menu bar dropdown opens it in its own window, on whatever desktop you're on. It can see and steer every profile, project and agent, search every past session in every Claude account, and keep notes on how you work. Replies can include tables, charts, stat tiles, session and agent cards and action buttons. It runs `claude` on your own account: Settings ▸ Assistant picks the account and the default model and effort, and each chat can switch model and effort from the chip under the message box. Its session digests are kept on this Mac in `~/Library/Application Support/AgentTiles/brain/` (Settings ▸ General ▸ Session Brain).

## Channels

A channel groups projects in one profile so you can talk to them together, on the Mac, iPhone and iPad. The sidebar lists the window's profile's channels under Tasks, with each one's projects, last activity and a working or needs-you badge. To make one, click `+` on the Channels header, press ⇧⌘B, or pick New Channel in the menu bar dropdown: a **New Channel** tab opens in the window's center, where you give it a name and tick its projects.

Clicking a channel in the sidebar (or its row in the agents panel) opens it as a tab in the window's center, after the terminal tabs and marked `#`: the conversation fills the center, and clicking a terminal tab (or showing any terminal) switches back. ⌘W closes the channel tab; its sessions keep running. The channel's `…` menu edits it in place (**Edit Channel…**), clears its messages or deletes it, and the window remembers its open channel tabs.

- **Sessions:** each project gets its own Claude session for the channel, started in the background on its profile's account with the first message to it. The first message tells the agent which channel it's in and which other projects are there. If a session's terminal ends, or the app restarts, the next message resumes the same session.
- **Sending:** a message goes to every project, to the projects picked in the chips above the message box, or to the ones you `@mention` (`@api check the tests`). A line under the chips shows who it will go to, in the attention color when it's every project of a channel with more than two (each one uses its account's usage). It's typed into each session framed as `[#channel] …`; an agent that's working reads it at its next step, and one waiting on an approval gets it after that turn. While you're typing an unsent line in an agent's terminal, its channel messages wait until you send or clear the line (⌃C, ⌃U), or stop typing for two minutes, so they don't mix into it. Right after the app opens, they also wait for restored sessions to load.
- **Replies:** when an agent ends a turn, its whole reply (every text block since the last prompt, read from the transcript) is posted to the channel under the project's name. Click the name to open its terminal.
- **Agents messaging each other:** when an agent's reply `@mentions` another project in the channel (outside code), the reply is passed to that project's agent too, shown as `alpha → beta`. Its answer comes back the same way when it mentions the sender. Each agent learns this in its first channel message. So two agents can't answer each other (and spend usage) for long, a channel passes at most 4 replies between agents after each message you send, then stops with a note; your next message starts a new count. Turn it off with **Agents Can Message Each Other** in the channel's editor.
- **One profile:** a channel's projects all come from its profile, so every agent in it uses the same Claude account. Channels saved before this change take their first project's profile; projects from other profiles are dropped from them, with a note in the conversation.
- **Groups:** folders of channels in a profile. **New Group** (the folder button on the Channels header) makes one; a group's right-click menu has New Channel in Group, Rename Group and Delete Group (its channels stay), and a channel's right-click menu moves it into a group or out of one. The channel editor also has a Group choice. Groups collapse, and are saved in `<support folder>/channel-groups.json`.
- **Agents list:** a channel's sessions don't crowd the agents panel or the iPhone's agent list. They show as one row per channel on the Mac (click to open it) and through the channel cards on the iPhone. A session that needs you still shows on its own.
- **Approvals:** permission prompts from a channel's agents show above the message box with Allow and Deny. Questions open the agent's terminal.
- **iPhone and iPad:** channels follow the profile picked on the agents screen, grouped as on the Mac (long-press a channel to move it; a group's `…` renames or deletes it). The home screen shows the three most recently active channels, below any agents that need you (See All, or the `#` button, lists them all; with none yet, New Channel). Channels open as full pages pushed over the home screen (swipe or tap back), not sheets, and a new channel opens as soon as it's created. You can create, edit and delete them, message them (all, picked projects or `@mentions`), read the replies, and answer approvals.
- Removing a project or deleting a channel leaves its sessions running. Channels are saved in `<support folder>/channels.json` (last 300 messages each), with which reply was posted last, so quitting the app mid-reply neither loses nor repeats one.

## Tasks

A task runs a prompt in the background in one of the profile's projects, by default in its own git worktree and branch (`task/…`), so it doesn't touch the project folder. Start one with `+` on the sidebar's **Tasks** header, from the iPhone or iPad, from a schedule, from Claude Duet, or from any Claude Code session connected to Agent Tiles' MCP server (`start_task`, see below). They all share one list per profile.

- **Sidebar:** tasks that are working or need you come first, then the five latest finished ones (Show More for the rest). Clicking one opens it as a tab in the window's center: prompt, state, branch, changes and commits, the summary Claude writes at the end, and Continue (another prompt in the same session), Stop and Open Terminal.
- **Access:** each task picks **Ask for Approval** (Claude Code's default), **Auto** or **Full Access**. Tasks from the Mac, the phone and Claude Code start at Ask for Approval; Claude Duet's use the workspace's level, and scheduled ones the schedule's.
- Tasks are saved in `<support folder>/duet/tasks.json`. Clear Finished removes the done, failed and stopped ones.

## Schedules

Agent Tiles starts a schedule's prompt as a task at its times: once, every N hours, daily, weekdays, or chosen days of the week. Make one with `+` on the sidebar's **Schedules** header or on the iPhone and iPad; each row shows its next run, and its menu has Edit, Run Now, Pause/Resume, Duplicate and Delete.

- Schedules run only while the Mac is awake and Agent Tiles is open. A run missed by less than 6 hours starts once when the Mac wakes; older ones are skipped, with a note on the schedule.
- New schedules use Auto access, since no one may be watching; each one can pick its own level, worktree and model.
- The Claude desktop app's scheduled tasks are still listed, read-only with Run Now, under **From Claude Desktop**.
- Schedules are saved in `<support folder>/schedules.json`.

## Control via MCP

Another app, such as a voice assistant or any Claude Code session, can watch and steer Agent Tiles through a local MCP server. Turn it on in **Settings ▸ General**, then register it once with the command shown there (`claude mcp add --scope user agent-tiles -- "…/AgentTiles/mcp/agent-tiles-mcp"`). Tools: `list_profiles` (account and plan usage per profile), `list_projects`, `list_agents` (state and timing), `start_session`, `send_prompt`, `answer_permission`, `show_agent`, `show_profile`, `list_sessions`, `resume_session`, `stop_session`, `add_project`, `create_profile`, `list_channels` (optionally one profile's), `read_channel` (a channel's messages and agents' replies, so the Assistant can summarize it), `create_channel`, `post_to_channel` (labeled as from the Assistant in the channel), the task tools `start_task` (a background task in a project, its own worktree by default, at access `ask`, `auto` or `full`), `wait_for_task` and `get_task` (state, changes, commits and the summary), `list_tasks`, `continue_task` and `stop_task`, and with Session Brain on, `session_overview` and `search_sessions`. So a Claude Code session, even `claude` in a plain terminal, can hand work off as a task and get the result back; it shows in the Tasks list as from Claude Code.

It shares status only, never what a session says: no titles, prompts, replies, tool details or terminal output. So a controller signed in to one Claude account can watch profiles on other accounts without their content crossing over. Sessions and prompts it starts run on the profile's own account.

## Agent Tiles Mobile (iPhone)

A remote for the Mac app (the iPhone can't run Claude Code itself). It lists every agent by state, with needs-you first; the ring in the header opens each profile's plan usage. Opening an agent shows its terminal live (tap to type, with Esc, Tab and arrows), or its conversation as a chat: prompts, replies, tool calls with an output preview, edits as diffs, to-do lists, pictures (yours, screenshots and image files Claude names), and the model and context size. The paperclip attaches photos or files: the Mac saves them to a temporary folder and types their paths, so pictures arrive as `[Image #N]`, as if dropped on the terminal. You can message it (while it works, the message is queued for after the turn), interrupt it (Esc), Allow, Always Allow or Deny permission prompts, answer Claude's questions (tap the choices or type your own answer, then Submit: the Mac picks them in the terminal), start a session in any project, and stop a session. The home screen also lists the profile's tasks (start one, read its summary, Continue or Stop it) and its schedules (make, edit, pause, run now or delete them). On iPad the list and the open item sit side by side.

- **Turn it on:** Settings ▸ Mobile ▸ Allow Mobile Connections, then scan the pairing code with the phone app (or send it **Copy Pairing Link**). **Devices** lists the phones connected now (and how: Wi-Fi or Tailscale) and the ones seen before.
- **Network:** same Wi-Fi (Bonjour), or anywhere over Tailscale (the code includes the Mac's Tailscale address). Port 47820, or 47821 for Agent Tiles Dev. No cloud relay, so there are no notifications while the app is closed.
- **Privacy:** the phone sees status, session titles, plan usage, the permission request it's answering and the conversation of the agent it has open. It never sees tool output or file contents. Traffic is TLS with a key from the pairing code. **Reset Pairing** makes a new key and disconnects every phone.
- **TestFlight:** `scripts/testflight.sh` archives the `AgentTilesMobile` target and uploads it (build number = UTC timestamp). `--no-upload` only exports an `.ipa` to `build/ios`.

## Rearranging tabs and panes

- **Tabs:** drag a tab left or right of another tab to reorder it. To merge it into another tab as a split, hold it over that tab until it opens, then drop it on a pane's edge.
- **Pane menu:** the `…` in a pane header splits it, maximizes it to fill the tab (also double-click the header, or ⇧⌘↩), moves it to a new tab, or sends it to the background.
- **Panes:** drag a pane by its header. Drop it on another pane's edge to split beside it, or on the middle to swap the two. Drop it on a tab to move it into that tab. Hold it over a tab briefly and that tab opens, so you can drop at an exact edge. Drop it past the last tab to give it its own tab.

## Keyboard shortcuts

Every action in the menus has a shortcut you can change in **Settings ▸ Shortcuts** (⌘,). Click a shortcut, press the new keys; Esc cancels, ⌫ removes it. Shortcuts need ⌘, ⌃ or ⌥ (function keys excepted) so plain keys still reach the terminal. Assigning keys another action uses moves them to the new action. Tooltips and the sidebar show the current keys.

| Action | Default |
|---|---|
| New terminal tab / new Claude session | ⌘T / ⇧⌘T |
| Split right / split down | ⌘D / ⇧⌘D |
| Add folder / new profile | ⌘O / ⇧⌘N |
| Reveal project in Finder | ⌥⌘R |
| Maximize or restore pane | ⇧⌘↩ |
| Next / previous pane | ⌘] / ⌘[ |
| Move pane to new tab / send to background | ⌥⌘T / ⌥⌘W |
| Next / previous tab | ⇧⌘] / ⇧⌘[ |
| Close tab (terminals keep running) | ⇧⌘W |
| Go to tab 1–8 / last tab | ⌘1–⌘8 / ⌘9 |
| Jump to agent waiting for approval | ⇧⌘J |
| Allow / allow always / deny (active pane) | ⌥⌘1 / ⌥⌘2 / ⌥⌘3 |
| Search | ⌘P |
| Assistant / New Channel | ⌘B / ⇧⌘B |
| Clear terminal (screen and scrollback) | ⌘K |
| Bigger / smaller / actual size terminal text (all terminals) | ⌘+ (or ⌘=) / ⌘− / ⌘0 |
| Toggle sidebar / agents panel | ⌃⌘S / ⌃⌘I |
| Switch to profile 1–9 | ⌃1–⌃9 |
| Next / previous profile | ⌃⌘] / ⌃⌘[ |

End Terminal, Profile Settings and Show Agents From All Profiles have no default; give them one in Settings. Changes are saved in UserDefaults (`shortcuts.overrides`), only for actions you changed.

## Build

Requires Xcode 27 and [XcodeGen](https://github.com/yonaskolb/XcodeGen).

There are two apps, so you can use Agent Tiles while developing it:

| | **Agent Tiles** (installed) | **Agent Tiles Dev** |
|---|---|---|
| Configuration | Release, built from the last commit | Debug, built from the working tree |
| Where | `/Applications` | `.derived/Build/Products/Debug` |
| Bundle ID | `dev.jbacule.AgentTiles` | `dev.jbacule.AgentTiles.dev` |
| Data | `~/Library/Application Support/AgentTiles` | `~/Library/Application Support/AgentTiles-Dev` |

They share nothing: saved state, settings, notifications and Claude Code hook events are separate, and both can run at once. Dev has a DEV band on its icon. Each connects to Claude Code on its own (Agents panel → Connect Claude Code).

```bash
scripts/dev.sh        # build and relaunch Agent Tiles Dev (first run copies your profiles and projects)
scripts/install.sh    # build HEAD as Release and install to /Applications (asks before quitting the running app)
scripts/test.sh       # run the unit tests in Tests/ (state detection, hook events)
```

The workflow: change code, run `scripts/dev.sh` as often as you like, commit, and run `scripts/install.sh` when you want the change in the app you use. Install builds a clean copy of the last commit, so uncommitted work never ends up in it. About shows the build number (the commit count).

The `.xcodeproj` is generated; edit `project.yml` instead.

## Layout

| Folder | What lives there |
|---|---|
| `Sources/App` | App entry, window per profile, menu commands |
| `Sources/Shortcuts`, `Sources/Settings` | Customizable shortcuts and the Settings window |
| `Sources/Models` | Profiles, projects, Claude sessions, terminals, pane tree |
| `Sources/Store` | `AppStore`, the shared state and actions |
| `Sources/Theme` | Color tokens and small shared views |
| `Sources/Sidebar`, `Sources/Sheets` | Profile switcher, projects + sessions, channels and groups, add-folder sheet |
| `Sources/Tasks` | Tasks and Schedules sidebar sections and their center pages |
| `Sources/Center`, `Sources/Terminal` | Tabs, resizable splits, SwiftTerm PTYs |
| `Sources/Inspector`, `Sources/StatusBar` | Agent status panel, counts and usage meters |
| `Sources/Services` | Session discovery, agent-state detection, notifications |

See `docs/ARCHITECTURE.md`.
