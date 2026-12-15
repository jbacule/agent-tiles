import SwiftUI
import AppKit

/// Settings → Claude Duet: pair with the gateway, see the link's state, and choose per profile what Claude Duet may
/// do (`DuetAccess`). Remote tasks, guard rails and the audit log are in `DuetTasks`, `DuetGuard` and `DuetAudit`.
struct DuetSettingsView: View {
    @Environment(AppStore.self) private var store
    @State private var gateway = GatewayClient.shared
    @State private var tasks = DuetTasks.shared
    @State private var url = GatewayClient.shared.gatewayURL
    @State private var code = ""
    @State private var copied = false
    @State private var confirmUnpair = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                SectionLabel(title: "Gateway")
                    .padding(.horizontal, 10).padding(.top, 14).padding(.bottom, 4)
                gatewayCard

                if let connector = gateway.connectorURL, gateway.isPaired {
                    SectionLabel(title: "Add to Claude Duet")
                        .padding(.horizontal, 10).padding(.top, 18).padding(.bottom, 4)
                    connectorCard(connector)
                }

                SectionLabel(title: "Workspaces")
                    .padding(.horizontal, 10).padding(.top, 18).padding(.bottom, 4)
                Text("Each profile is a workspace in Claude Duet, on its own Claude account. Deploy and cloud commands "
                     + "are always blocked for remote tasks, and push and PRs too unless the workspace allows git; "
                     + "approve those on the Mac or the iPhone.")
                    .font(.system(size: 11)).foregroundStyle(Theme.faint)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 10).padding(.bottom, 8)
                VStack(spacing: 10) {
                    ForEach(store.profiles) { profile in
                        DuetProfileCard(profileID: profile.id)
                    }
                }

                SectionLabel(title: "Activity")
                    .padding(.horizontal, 10).padding(.top, 18).padding(.bottom, 4)
                activityCard
            }
            .padding(.horizontal, 20).padding(.bottom, 16)
        }
    }

    // MARK: Gateway

    private var gatewayCard: some View {
        VStack(alignment: .leading, spacing: 0) {
            if gateway.isPaired {
                SettingsSwitchRow(
                    title: "Connect to the Gateway",
                    detail: "Agent Tiles dials out to the gateway; nothing listens on this Mac. Claude Duet can then "
                        + "start and follow tasks in the workspaces turned on below.",
                    dot: nil,
                    isOn: Binding(get: { gateway.isEnabled }, set: { gateway.setEnabled($0) }))
                Theme.line.frame(height: 1)
                HStack(spacing: 8) {
                    Text(gateway.gatewayURL).font(Theme.monoSmall).foregroundStyle(Theme.muted)
                        .lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                    Spacer()
                    Button("Reconnect") { gateway.connect() }
                        .buttonStyle(SidebarButtonStyle(compact: true))
                        .disabled(!gateway.isEnabled)
                    Button(confirmUnpair ? "Click Again to Unpair" : "Unpair") {
                        if confirmUnpair { gateway.unpair(); confirmUnpair = false } else {
                            confirmUnpair = true
                            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { confirmUnpair = false }
                        }
                    }
                    .buttonStyle(SidebarButtonStyle(compact: true))
                    .foregroundStyle(Theme.error)
                    .help("Forgets this Mac's secret. Pair again with the pairing code to reconnect.")
                }
                .padding(.horizontal, 12).padding(.vertical, 9)
            } else {
                VStack(alignment: .leading, spacing: 4) {
                    SheetField(label: "Gateway Address") {
                        SheetTextField(placeholder: "https://agent-tiles-gateway.you.workers.dev", text: $url)
                    }
                    SheetField(label: "Pairing Code") {
                        SecureField("The MAC_PAIRING_CODE secret you set on the Worker", text: $code)
                            .textFieldStyle(.plain)
                            .font(.system(size: 12.5, design: .monospaced))
                            .foregroundStyle(Theme.fg)
                            .padding(.horizontal, 10).frame(height: 32)
                            .background(RoundedRectangle(cornerRadius: 6).fill(Theme.pane))
                            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Theme.line2, lineWidth: 1))
                    }
                    HStack {
                        Text("Deploy the gateway from the repo's gateway/ folder first (see its README).")
                            .font(.system(size: 11)).foregroundStyle(Theme.faint)
                        Spacer()
                        Button("Pair") { gateway.pair(url: url, code: code); code = "" }
                            .buttonStyle(SidebarButtonStyle(primary: true, compact: true))
                            .disabled(url.isEmpty || code.isEmpty)
                    }
                }
                .padding(12)
            }
            if gateway.status != .off {
                Theme.line.frame(height: 1)
                HStack(spacing: 8) {
                    Circle().fill(statusColor).frame(width: 7, height: 7)
                    Text(statusText).font(.system(size: 11)).foregroundStyle(statusTextColor)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(.horizontal, 12).padding(.vertical, 10)
            }
        }
        .background(RoundedRectangle(cornerRadius: 8).fill(Theme.pane))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.line))
    }

    private var statusColor: ThemeColor {
        switch gateway.status {
        case .off: Theme.faint
        case .connecting: Theme.working
        case .connected: Theme.done
        case .failed: Theme.error
        }
    }

    private var statusTextColor: ThemeColor {
        if case .failed = gateway.status { return Theme.error }
        return Theme.muted
    }

    private var statusText: String {
        switch gateway.status {
        case .off: return "Off."
        case .connecting: return "Connecting…"
        case .connected(let since):
            let calls = gateway.callCount == 0 ? "No calls yet." : "\(gateway.callCount) call\(gateway.callCount == 1 ? "" : "s") from Claude Duet."
            return "Connected since \(since.formatted(date: .omitted, time: .shortened)). \(calls)"
        case .failed(let why): return why
        }
    }

    private func connectorCard(_ connector: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("In Claude Duet, open Settings, then Connections, then Add Custom Connector. Name it Agent Tiles, "
                 + "paste this address and sign in with GitHub when asked.")
                .font(.system(size: 11.5)).foregroundStyle(Theme.muted)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                Text(connector).font(Theme.monoSmall).foregroundStyle(Theme.fg).textSelection(.enabled)
                    .lineLimit(1).truncationMode(.middle)
                Spacer()
                Button(copied ? "Copied" : "Copy Address") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(connector, forType: .string)
                    copied = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { copied = false }
                }
                .buttonStyle(SidebarButtonStyle(compact: true))
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 8).fill(Theme.pane))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.line))
    }

    // MARK: Activity

    private var activityCard: some View {
        let active = tasks.tasks.filter { $0.state == .working || $0.state == .queued || $0.state == .needs_you }
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Text(active.isEmpty ? "No remote task is running."
                     : "\(active.count) remote task\(active.count == 1 ? " is" : "s are") running"
                        + (tasks.isKeepingAwake ? "; this Mac stays awake until they finish." : "."))
                    .font(.system(size: 11.5)).foregroundStyle(Theme.muted)
                Spacer()
                Button("Show Audit Log") {
                    let url = DuetAudit.url
                    if FileManager.default.fileExists(atPath: url.path) {
                        NSWorkspace.shared.activateFileViewerSelecting([url])
                    } else {
                        NSWorkspace.shared.open(DuetTasks.directory)
                    }
                }
                .buttonStyle(SidebarButtonStyle(compact: true))
                .help("One line per remote call: time, tool, workspace, project, task, decision and redaction count.")
            }
            .padding(.horizontal, 12).padding(.vertical, 10)
            ForEach(Array(tasks.tasks.prefix(8))) { task in
                Theme.line.frame(height: 1)
                HStack(spacing: 8) {
                    Circle().fill(color(task.state)).frame(width: 6, height: 6)
                    Text(task.title).font(.system(size: 11.5)).foregroundStyle(Theme.fg).lineLimit(1)
                    Spacer()
                    Text("\(store.project(task.projectID)?.name ?? "") · \(task.state.rawValue.replacingOccurrences(of: "_", with: " "))")
                        .font(.system(size: 11)).foregroundStyle(Theme.faint)
                    if let t = tasks.terminal(for: task) {
                        SidebarIconButton(systemImage: "arrow.up.forward.square", help: "Show this task's terminal") {
                            ControlTools.reveal(t, store)
                        }
                    }
                }
                .padding(.horizontal, 12).padding(.vertical, 7)
            }
        }
        .background(RoundedRectangle(cornerRadius: 8).fill(Theme.pane))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.line))
    }

    private func color(_ state: DuetTask.State) -> ThemeColor {
        switch state {
        case .queued, .working: Theme.working
        case .needs_you: Theme.attention
        case .done: Theme.done
        case .stopped: Theme.faint
        case .failed: Theme.error
        }
    }
}

/// One profile's Claude Duet access.
private struct DuetProfileCard: View {
    @Environment(AppStore.self) private var store
    let profileID: UUID
    @State private var patterns = ""
    @State private var patternsLoaded = false

    var body: some View {
        if let profile = store.profile(profileID) {
            let access = profile.duetAccess
            VStack(alignment: .leading, spacing: 0) {
                SettingsSwitchRow(
                    title: profile.name,
                    detail: ClaudeAccounts.displayPath(store.claudeDirectory(forProfile: profile.id))
                        + (access.enabled ? "" : " · Not open to Claude Duet"),
                    dot: nil,
                    isOn: Binding(get: { access.enabled }, set: { on in change { $0.enabled = on } }))
                if access.enabled {
                    Theme.line.frame(height: 1)
                    SettingsPickerRow(
                        title: "Results",
                        detail: "What leaves the Mac when a task finishes. Everything is redacted first.",
                        selection: access.results.rawValue,
                        options: DuetAccess.Results.allCases.map { .init(value: $0.rawValue, title: $0.title) }) { value in
                        change { $0.results = DuetAccess.Results(rawValue: value) ?? .summary }
                    }
                    Theme.line.frame(height: 1)
                    SettingsPickerRow(
                        title: "Remote Approvals",
                        detail: "Which permission prompts Claude Duet may allow. Denying always works.",
                        selection: access.approvals.rawValue,
                        options: DuetAccess.Approvals.allCases.map { .init(value: $0.rawValue, title: $0.title) }) { value in
                        change { $0.approvals = DuetAccess.Approvals(rawValue: value) ?? .none }
                    }
                    Theme.line.frame(height: 1)
                    SettingsPickerRow(
                        title: "Permission Mode",
                        detail: "How remote tasks start. Accept Edits lets small tasks finish without stopping for each file edit.",
                        selection: access.permissionMode ?? "",
                        options: [.init(value: "", title: "Ask for Each Edit"),
                                  .init(value: "acceptEdits", title: "Accept Edits"),
                                  .init(value: "plan", title: "Plan Only")]) { value in
                        change { $0.permissionMode = value.isEmpty ? nil : value }
                    }
                    Theme.line.frame(height: 1)
                    SettingsSwitchRow(
                        title: "Allow Git Commands",
                        detail: "Remote tasks run git without asking: commit, pull, push, merge, rebase, branches, and "
                            + "gh pr create. Force pushes, deleting remote branches and merging PRs stay blocked.",
                        dot: nil,
                        isOn: Binding(get: { access.allowsGit }, set: { on in change { $0.allowGit = on ? true : nil } }))
                    Theme.line.frame(height: 1)
                    SettingsSwitchRow(
                        title: "Strict Redaction",
                        detail: "Also removes every number of 6 or more digits, dates and URLs with query strings. "
                            + "Use it for workspaces with patient or customer data.",
                        dot: nil,
                        isOn: Binding(get: { access.strictRedaction }, set: { on in change { $0.strictRedaction = on } }))
                    Theme.line.frame(height: 1)
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Extra Blocked Commands").font(.system(size: 12.5)).foregroundStyle(Theme.fg)
                        Text("One per line, as a command starts (psql, npm run release), \"deploy scripts\" for scripts "
                             + "named like deploys, or an MCP tool or server such as mcp__claude_ai_Atlassian.")
                            .font(.system(size: 11)).foregroundStyle(Theme.faint)
                            .fixedSize(horizontal: false, vertical: true)
                        TextEditor(text: $patterns)
                            .font(.system(size: 12, design: .monospaced))
                            .foregroundStyle(Theme.fg)
                            .scrollContentBackground(.hidden)
                            .frame(height: 64)
                            .padding(6)
                            .background(RoundedRectangle(cornerRadius: 6).fill(Theme.bg))
                            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Theme.line2))
                        HStack {
                            Spacer()
                            Button("Save Blocked Commands") {
                                let list = patterns.split(whereSeparator: \.isNewline)
                                    .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
                                change { $0.blockedPatterns = list }
                            }
                            .buttonStyle(SidebarButtonStyle(compact: true))
                            .disabled(patterns.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
                                .filter { !$0.isEmpty } == access.blockedPatterns)
                        }
                    }
                    .padding(.horizontal, 12).padding(.vertical, 10)
                    Theme.line.frame(height: 1)
                    worktreeCommands(profile)
                }
            }
            .background(RoundedRectangle(cornerRadius: 8).fill(Theme.pane))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.line))
            .onAppear {
                guard !patternsLoaded else { return }
                patterns = access.blockedPatterns.joined(separator: "\n")
                patternsLoaded = true
            }
        }
    }

    /// Per-project worktree command, for repos that keep worktrees in their own layout.
    private func worktreeCommands(_ profile: Profile) -> some View {
        let projects = store.projects.filter { $0.profileID == profile.id }
        return VStack(alignment: .leading, spacing: 6) {
            Text("Worktree Commands").font(.system(size: 12.5)).foregroundStyle(Theme.fg)
            Text("Optional, per project: a command that makes a task's worktree and prints its folder as the last line. "
                 + "It gets AGENT_TILES_BRANCH, AGENT_TILES_TICKET and AGENT_TILES_SLUG. Empty uses .claude/worktrees.")
                .font(.system(size: 11)).foregroundStyle(Theme.faint)
                .fixedSize(horizontal: false, vertical: true)
            ForEach(projects) { project in
                DuetWorktreeCommandRow(projectID: project.id)
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
    }

    private func change(_ edit: (inout DuetAccess) -> Void) {
        guard let i = store.profiles.firstIndex(where: { $0.id == profileID }) else { return }
        var access = store.profiles[i].duetAccess
        edit(&access)
        store.profiles[i].duet = access
        store.save()
        DuetGuard.installAll(store)
    }
}

private struct DuetWorktreeCommandRow: View {
    @Environment(AppStore.self) private var store
    let projectID: UUID
    @State private var text = ""
    @State private var loaded = false

    var body: some View {
        let saved = store.project(projectID)?.worktreeCommand ?? ""
        HStack(spacing: 8) {
            Text(store.project(projectID)?.name ?? "").font(.system(size: 11.5)).foregroundStyle(Theme.muted)
                .frame(width: 130, alignment: .leading).lineLimit(1)
            TextField("Default (.claude/worktrees)", text: $text)
                .textFieldStyle(.plain)
                .font(.system(size: 11.5, design: .monospaced))
                .foregroundStyle(Theme.fg)
                .padding(.horizontal, 8).frame(height: 26)
                .background(RoundedRectangle(cornerRadius: 5).fill(Theme.bg))
                .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(Theme.line2))
                .onSubmit(save)
            if text.trimmingCharacters(in: .whitespaces) != saved {
                Button("Save", action: save).buttonStyle(SidebarButtonStyle(compact: true))
            }
        }
        .onAppear {
            guard !loaded else { return }
            text = saved
            loaded = true
        }
    }

    private func save() {
        guard let i = store.projects.firstIndex(where: { $0.id == projectID }) else { return }
        let value = text.trimmingCharacters(in: .whitespaces)
        store.projects[i].worktreeCommand = value.isEmpty ? nil : value
        store.save()
    }
}
