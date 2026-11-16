# Agent Tiles

Native macOS app (SwiftUI + AppKit, SwiftTerm). Build steps and folder layout are in `README.md`; architecture is in `docs/ARCHITECTURE.md`.

## UI design pattern

Every surface uses the app's own dark-first look, never stock macOS chrome. Before adding UI, reuse what exists:

- **Colors and type:** only `Theme` tokens (`Sources/Theme/Theme.swift`, plus `Theme.accentSoft` / `attentionSoft`). No hard-coded colors or system colors like `.secondary`.
- **Themes:** each profile picks an `AppTheme` (Midnight, Graphite, Dusk, Ember). Tokens are `ThemeColor`s that resolve against `\.themePalette`, so type color properties as `ThemeColor` (not `Color`) and use `ThemeColor.clear` in ternaries. A view hosted outside the window (like a popup panel) must carry the palette over. AppKit views use `token.nsColor(in:dark:)`. Terminals take their own profile's theme from `PTYBackend`, not the hosting window's. New palettes go in `ThemePalette` and stay dark.
- **Menus and dropdowns:** never `Menu`, `.contextMenu`, `Picker(.menu)`, `NSMenu` or `.popover`. Use `Sources/Theme/ThemedPopup.swift`:
  - `ThemedMenu(items:) { EllipsisMenuLabel() }` for `…` and other button menus.
  - `.themedContextMenu { [...] }` for right-click (and ⌃-click) menus.
  - `ThemedDropdown` for a choice inside a form or sheet.
  - `.themedPopup(isPresented:)` with `ThemedMenuRow` / `MenuDivider` for custom content (see `ProfileSwitcher`).
  - Build items with `.button(title, icon:, shortcut:, destructive:, disabled:, checked:)` and `.divider`. Pass `shortcut:` so the row shows the user's current key binding. Destructive actions go last, after a divider.
  - Don't open a themed popup from inside another one. The inner popup takes focus and closes the outer one.
  - The app's top menu bar (`AppCommands`) stays native.
- **Windows:** hidden title bar via `WindowChromeConfigurator`. The top band is `WindowChrome.topBarHeight` (38pt) and is shared with the traffic lights. Drag areas use `WindowDragGesture`.
- **Layout:** sidebar-style lists sit on `Theme.panel`, main content on `Theme.bg`, and cards on `Theme.pane` with a `Theme.line` border. Sections are titled with `SectionLabel`. Rows use `.hoverRow(hovering, selected:)`.
- **Controls:** `SidebarButtonStyle` (and `primary:`) for buttons, `SidebarIconButton` for small icon buttons, and `SheetChrome` / `SheetField` / `SheetTextField` for sheets.
- **Settings:** add a page by adding a case to `SettingsView.Section`. It appears in the left section list.

## Workflow

- Edit `project.yml`, not the generated `.xcodeproj`, then run `xcodegen generate`.
- The user runs the installed app (`/Applications/Agent Tiles.app`, Release) while developing. To try a change, run `scripts/dev.sh`: it builds and relaunches **Agent Tiles Dev**, which has its own bundle ID and data. Use `scripts/dev.sh --background` when the user may be typing: it relaunches Dev without taking focus. Never quit, kill or relaunch the installed app, and never launch a Release build from the build folder. `scripts/install.sh` updates the installed app; only the user runs it, or you run it when they ask.
- Run `scripts/test.sh` after changing state detection (`AgentOutputHeuristics`, `AgentMonitoring`, `HookEvents`). When Claude Code's UI changes, add the new screen as a fixture in `Tests/` first.
- The app icon is drawn by `scripts/make-icon.swift`. Re-run it after changing the design.
- Commit and push finished changes to `main` without asking, but stage only that change's files. Other sessions often have work in progress in this repo.
