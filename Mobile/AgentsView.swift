import SwiftUI

/// The main screen, an inbox of the Mac's agents: what needs you, channels, what's working and what finished.
/// Idle agents fold into one row at the bottom. Plan usage sits behind a small ring in the header so it doesn't
/// push the agents down.
///
/// On iPad (regular width) it's the sidebar of a two-column split: the selected agent or channel shows in the
/// detail column instead of a sheet or a pushed page.
struct AgentsView: View {
    @Environment(RemoteClient.self) private var client
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Binding var profileFilter: String
    @State private var selected: RemoteAgent.ID?
    @State private var showNewSession = false
    @State private var showSettings = false
    @State private var showUsage = false
    /// Idle agents are folded into one row until it's tapped.
    @State private var showsIdle = false
    /// Channel pages pushed over this screen (`ChannelRoute`), or over the detail column on iPad.
    @State private var path: [ChannelRoute] = []

    /// iPad and other wide windows: list on the left, the selection on the right.
    private var isSplit: Bool { sizeClass == .regular }
    /// A `/limit-reset` session started from Plan Usage: it opens in its terminal, where Claude asks to confirm.
    @State private var resetAgentID: UUID?

    var body: some View {
        if isSplit {
            NavigationSplitView(columnVisibility: .constant(.all)) {
                home
                    .toolbar(.hidden, for: .navigationBar)
                    .toolbar(removing: .sidebarToggle)
                    .navigationSplitViewColumnWidth(min: 360, ideal: 390, max: 420)
            } detail: {
                NavigationStack(path: $path) {
                    detail
                        .toolbar(.hidden, for: .navigationBar)
                        .navigationDestination(for: ChannelRoute.self) { route in
                            ChannelRouteView(route: route, path: $path)
                        }
                }
            }
            .navigationSplitViewStyle(.balanced)
            // Opening a channel replaces the agent, so Back from the channel lands on the empty state.
            .onChange(of: path) { _, new in if !new.isEmpty { selected = nil } }
            // Keep the selected row in sight: an idle agent unfolds the Idle group.
            .onChange(of: selected) { _, id in
                if let id, client.snapshot?.agents.first(where: { $0.id == id })?.state == .idle { showsIdle = true }
            }
        } else {
            NavigationStack(path: $path) {
                home
                    .toolbar(.hidden, for: .navigationBar)
                    .navigationDestination(for: ChannelRoute.self) { route in
                        ChannelRouteView(route: route, path: $path)
                    }
            }
        }
    }

    /// The detail column on iPad: the selected agent, or a prompt to pick one. Channels push over it.
    @ViewBuilder private var detail: some View {
        if let selected {
            AgentDetailView(agentID: selected, embedded: true, onClose: { self.selected = nil },
                            startsInTerminal: selected == resetAgentID)
                .id(selected)
                .background(Theme.bg.ignoresSafeArea())
        } else {
            VStack(spacing: 10) {
                Image(systemName: "rectangle.stack")
                    .font(.system(size: 34, weight: .light)).foregroundStyle(Theme.faint)
                Text("Select an Agent")
                    .font(.system(size: 18, weight: .semibold)).foregroundStyle(Theme.muted)
                Text("Pick an agent, task, schedule or channel from the list to see it here.")
                    .font(.system(size: 14)).foregroundStyle(Theme.faint)
                    .multilineTextAlignment(.center)
            }
            .padding(24)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Theme.bg.ignoresSafeArea())
        }
    }

    /// Opens an agent: in a sheet on iPhone, in the detail column (over any open channel) on iPad.
    private func open(_ id: RemoteAgent.ID) {
        if isSplit { path = [] }
        selected = id
    }

    private var home: some View {
        VStack(spacing: 0) {
            header
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    if let snapshot = client.snapshot {
                        if snapshot.profiles.count > 1 { profileChips(snapshot) }
                        if case .offline(let why) = client.status { banner(why) }
                        // Agents that need you stay on top; channels come before the rest so a long list of
                        // waiting agents doesn't bury them.
                        agentSections(snapshot, states: [.needsYou], showEmpty: false)
                        if snapshot.tasks != nil { tasksSection(snapshot) }
                        if snapshot.channels != nil { channelsSection(MobileChannels.visible(snapshot, profileFilter)) }
                        agentSections(snapshot, states: [.working, .done], showEmpty: true)
                        idleSection(snapshot)
                        if snapshot.schedules != nil { schedulesSection(snapshot) }
                    } else {
                        waiting
                    }
                }
                .padding(.horizontal, 16).padding(.top, 8).padding(.bottom, 32)
            }
            .refreshable {
                client.disconnect()
                client.connect()
            }
        }
        .background((isSplit ? Theme.panel : Theme.bg).ignoresSafeArea())
        // iPhone only: on iPad the agent opens in the detail column.
        .sheet(item: Binding(get: { isSplit ? nil : selected.map(AgentRef.init) },
                             set: { if !isSplit { selected = $0?.id } })) { ref in
            AgentDetailView(agentID: ref.id, startsInTerminal: ref.id == resetAgentID)
                .presentationDetents([.large])
                .presentationBackground { Theme.panel }
        }
        .sheet(isPresented: $showNewSession) {
            NewSessionView(initialProfile: UUID(uuidString: profileFilter))
                .presentationBackground { Theme.panel }
        }
        .sheet(isPresented: $showUsage) {
            UsageSheet(profileFilter: filterID) { id in
                resetAgentID = id
                // After the usage sheet has gone: one sheet can't open while another is closing.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { open(id) }
            }
                .presentationDetents([.medium, .large])
                .presentationBackground { Theme.panel }
        }
        .sheet(isPresented: $showSettings) {
            MobileSettingsView()
                .presentationBackground { Theme.panel }
        }
        .sensoryFeedback(.warning, trigger: needsYouCount) { old, new in new > old }
        #if DEBUG
        // Simulator testing: `SIMCTL_CHILD_AGENT_TILES_OPEN=usage` opens Plan Usage, `=settings` Settings,
        // `=agent[:<id>]` an agent.
        .onAppear {
            let open = ProcessInfo.processInfo.environment["AGENT_TILES_OPEN"]
            if open == "usage" { showUsage = true }
            if open == "channels" { DispatchQueue.main.asyncAfter(deadline: .now() + 3) { path = [.list] } }
            // `=new-channel` the channel editor, `=channel:<id>` a channel.
            if open == "new-channel" { DispatchQueue.main.asyncAfter(deadline: .now() + 3) { path = [.new] } }
            if let open, open.hasPrefix("channel:"), let id = UUID(uuidString: String(open.dropFirst(8))) {
                DispatchQueue.main.asyncAfter(deadline: .now() + 3) { path = [.channel(id)] }
            }
            if open == "settings" {
                // After the first snapshot, so learned addresses show.
                DispatchQueue.main.asyncAfter(deadline: .now() + 4) { showSettings = true }
            }
        }
        .onChange(of: client.snapshot?.agents.map(\.id)) { _, ids in
            // `=agent` opens the first agent, `=agent:<id>` that one.
            guard selected == nil, let open = ProcessInfo.processInfo.environment["AGENT_TILES_OPEN"],
                  open.hasPrefix("agent"), let ids else { return }
            let wanted = UUID(uuidString: String(open.dropFirst("agent:".count)))
            selected = wanted.flatMap { w in ids.first { $0 == w } } ?? (wanted == nil ? ids.first : nil)
        }
        #endif
    }

    private var needsYouCount: Int { client.snapshot?.agents.filter { $0.state == .needsYou }.count ?? 0 }

    private var filterID: UUID? { UUID(uuidString: profileFilter) }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                Text("Agents")
                    .font(.system(size: 28, weight: .bold))
                    .foregroundStyle(Theme.fg)
                HStack(spacing: 6) {
                    Circle().fill(statusColor).frame(width: 7, height: 7)
                    Text(statusText)
                        .font(.system(size: 13))
                        .foregroundStyle(Theme.muted)
                        .lineLimit(1)
                }
            }
            Spacer()
            if let snapshot = client.snapshot, let percent = usagePercent(snapshot) {
                UsageRingButton(percent: percent) { showUsage = true }
            }
            if client.snapshot?.channels != nil {
                iconButton("number", label: "Channels") { path = [.list] }
            }
            iconButton("plus", label: "New Session") { showNewSession = true }
                .disabled(client.status != .connected)
            iconButton("gearshape", label: "Settings") { showSettings = true }
        }
        .padding(.horizontal, 16).padding(.top, 8).padding(.bottom, 8)
    }

    private func iconButton(_ symbol: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(Theme.fg)
                .frame(width: 42, height: 42)
                .background(Circle().fill(Theme.raise))
                .overlay(Circle().strokeBorder(Theme.line2))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    private var statusColor: ThemeColor {
        switch client.status {
        case .connected: Theme.done
        case .connecting: Theme.attention
        case .offline, .unpaired: Theme.faint
        }
    }

    private var statusText: String {
        let mac = client.snapshot?.macName ?? client.pairing?.macName ?? "your Mac"
        // The iPad sidebar is too narrow for the Mac's name next to the header buttons.
        let compact = sizeClass == .regular
        switch client.status {
        case .connected: return compact ? "Connected" : "Connected to \(mac)"
        case .connecting: return compact ? "Connecting…" : "Connecting to \(mac)…"
        case .offline, .unpaired: return "Offline"
        }
    }

    private func banner(_ text: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "wifi.exclamationmark").foregroundStyle(Theme.attention)
            Text(text + " Showing the last known state.")
                .font(.system(size: 13.5)).foregroundStyle(Theme.muted)
                .fixedSize(horizontal: false, vertical: true)
        }
        .card(padding: 12, highlight: Theme.attention.opacity(0.4))
    }

    private var waiting: some View {
        VStack(spacing: 14) {
            if client.status == .connecting {
                ProgressView().tint(Theme.accent)
            } else {
                Image(systemName: "desktopcomputer").font(.system(size: 34)).foregroundStyle(Theme.faint)
            }
            Text(waitingText)
                .font(.system(size: 15)).foregroundStyle(Theme.muted)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            if case .offline = client.status {
                Button("Try Again") { client.connect() }
                    .buttonStyle(TileButtonStyle(compact: true))
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 80)
    }

    private var waitingText: String {
        if case .offline(let why) = client.status { return why }
        return "Connecting to \(client.pairing?.macName ?? "your Mac")…"
    }

    // MARK: Profiles and usage

    private func profileChips(_ snapshot: RemoteSnapshot) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                chip("All", id: "", attention: snapshot.agents.filter { $0.state == .needsYou }.count)
                ForEach(snapshot.profiles) { p in
                    chip(p.name, id: p.id.uuidString,
                         attention: snapshot.agents.filter { $0.profileID == p.id && $0.state == .needsYou }.count)
                }
            }
        }
    }

    private func chip(_ title: String, id: String, attention: Int) -> some View {
        let on = profileFilter == id
        return Button {
            profileFilter = id
        } label: {
            HStack(spacing: 6) {
                Text(title).font(.system(size: 14, weight: .medium))
                if attention > 0 {
                    Text("\(attention)")
                        .font(.system(size: 11.5, weight: .bold))
                        .foregroundStyle(Theme.accentInk)
                        .padding(.horizontal, 6).padding(.vertical, 1)
                        .background(Capsule().fill(Theme.attention))
                }
            }
            .foregroundStyle(on ? Theme.accentInk : Theme.fg)
            .padding(.horizontal, 14).frame(height: 34)
            .background(Capsule().fill(on ? Theme.accent : Theme.raise))
            .overlay(Capsule().strokeBorder(on ? ThemeColor.clear : Theme.line2))
        }
        .buttonStyle(.plain)
    }

    /// The highest 5-hour usage among the profiles in view, or nil when none report usage.
    private func usagePercent(_ snapshot: RemoteSnapshot) -> Double? {
        snapshot.profiles.filter { filterID == nil || $0.id == filterID }.compactMap { $0.usage?.fiveHourPercent }.max()
    }

    // MARK: Channels

    /// The most recently active channels in the picked profile. A card opens the channel.
    @ViewBuilder private func channelsSection(_ channels: [RemoteChannel]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                SectionLabel(title: "Channels", count: channels.isEmpty ? nil : channels.count)
                Button(channels.isEmpty ? "New Channel" : "See All") {
                    path = [channels.isEmpty ? .new : .list]
                }
                .font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.accent)
                .disabled(channels.isEmpty && client.status != .connected)
            }
            if channels.isEmpty {
                Text("Group a profile's projects and message them together.")
                    .font(.system(size: 14)).foregroundStyle(Theme.muted)
            }
            // The three most recently active; See All has the rest.
            ForEach(channels.sorted { ($0.lastDate ?? .distantPast) > ($1.lastDate ?? .distantPast) }.prefix(3)) { c in
                Button { path = [.channel(c.id)] } label: { ChannelCard(channel: c) }
                    .buttonStyle(.plain)
            }
        }
    }

    // MARK: Tasks and schedules

    /// Tasks that need you or are working, then the latest finished ones (three at most); See All has the rest.
    @ViewBuilder private func tasksSection(_ snapshot: RemoteSnapshot) -> some View {
        let tasks = MobileTasks.visible(snapshot, profileFilter)
        let active = tasks.filter(\.state.isActive)
        let shown = active.isEmpty ? Array(tasks.prefix(2)) : Array(active.prefix(4))
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                SectionLabel(title: "Tasks", count: active.isEmpty ? nil : active.count)
                Button(tasks.isEmpty ? "New Task" : "See All") { path = [tasks.isEmpty ? .newTask : .tasks] }
                    .font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.accent)
                    .disabled(tasks.isEmpty && client.status != .connected)
            }
            if tasks.isEmpty {
                Text("Run a prompt in the background on your Mac, in its own worktree.")
                    .font(.system(size: 14)).foregroundStyle(Theme.muted)
            }
            ForEach(shown) { task in
                Button { path = [.tasks, .task(task.id)] } label: { TaskCard(task: task) }
                    .buttonStyle(.plain)
            }
        }
    }

    /// The next schedules to run (three at most); See All has the rest.
    @ViewBuilder private func schedulesSection(_ snapshot: RemoteSnapshot) -> some View {
        let schedules = MobileSchedules.visible(snapshot, profileFilter)
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                SectionLabel(title: "Schedules", count: schedules.isEmpty ? nil : schedules.count)
                Button(schedules.isEmpty ? "New Schedule" : "See All") {
                    path = [schedules.isEmpty ? .newSchedule : .schedules]
                }
                .font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.accent)
                .disabled(schedules.isEmpty && client.status != .connected)
            }
            if schedules.isEmpty {
                Text("Have your Mac start a prompt as a task every morning, or on any schedule.")
                    .font(.system(size: 14)).foregroundStyle(Theme.muted)
            }
            ForEach(schedules.filter(\.enabled).prefix(3)) { spec in
                Button { path = [.schedules, .schedule(spec.id)] } label: { ScheduleCard(spec: spec) }
                    .buttonStyle(.plain)
            }
        }
    }

    // MARK: Agents

    /// The agents in `states`, a section per state. `showEmpty` shows the "No agents" prompt when none are running.
    /// Channel sessions are left to their channel's card unless they need you.
    @ViewBuilder private func agentSections(_ snapshot: RemoteSnapshot, states: [RemoteAgentState],
                                            showEmpty: Bool) -> some View {
        let inChannels = Set((snapshot.channels ?? []).flatMap { $0.members.compactMap(\.agentID) })
        let all = snapshot.agents.filter {
            (filterID == nil || $0.profileID == filterID) && ($0.state == .needsYou || !inChannels.contains($0.id))
        }
        let agents = all.filter { states.contains($0.state) }
        if all.isEmpty {
            if showEmpty { noAgents }
        } else if showEmpty, !all.contains(where: { $0.state != .idle }) {
            allQuiet
        }
        if !agents.isEmpty {
            TimelineView(.periodic(from: .now, by: 1)) { context in
                VStack(alignment: .leading, spacing: 18) {
                    ForEach(states, id: \.self) { state in
                        let group = agents.filter { $0.state == state }
                        if !group.isEmpty {
                            VStack(alignment: .leading, spacing: 8) {
                                SectionLabel(title: state.label, count: group.count)
                                ForEach(group) { agent in
                                    AgentRow(agent: agent, showProfile: filterID == nil && snapshot.profiles.count > 1,
                                             profileName: snapshot.profiles.first { $0.id == agent.profileID }?.name,
                                             now: context.date, isSelected: isSplit && selected == agent.id) {
                                        open(agent.id)
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    /// "IDLE 19 ›": tap to show or hide the agents waiting for a prompt.
    @ViewBuilder private func idleSection(_ snapshot: RemoteSnapshot) -> some View {
        let inChannels = Set((snapshot.channels ?? []).flatMap { $0.members.compactMap(\.agentID) })
        let idle = snapshot.agents.filter {
            $0.state == .idle && (filterID == nil || $0.profileID == filterID) && !inChannels.contains($0.id)
        }
        if !idle.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Button {
                    withAnimation(.easeInOut(duration: 0.2)) { showsIdle.toggle() }
                } label: {
                    HStack(spacing: 6) {
                        SectionLabel(title: "Idle", count: idle.count)
                        Image(systemName: "chevron.right")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(Theme.faint)
                            .rotationEffect(.degrees(showsIdle ? 90 : 0))
                    }
                    .frame(minHeight: 32)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(idle.count) idle agents")
                .accessibilityHint(showsIdle ? "Hides them" : "Shows them")
                if showsIdle {
                    TimelineView(.periodic(from: .now, by: 30)) { context in
                        VStack(spacing: 8) {
                            ForEach(idle) { agent in
                                AgentRow(agent: agent, showProfile: filterID == nil && snapshot.profiles.count > 1,
                                         profileName: snapshot.profiles.first { $0.id == agent.profileID }?.name,
                                         now: context.date, isSelected: isSplit && selected == agent.id) {
                                    open(agent.id)
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    /// Agents are running but none need you, work or just finished.
    private var allQuiet: some View {
        VStack(spacing: 8) {
            Image(systemName: "checkmark.circle").font(.system(size: 28, weight: .light)).foregroundStyle(Theme.faint)
            Text("All Quiet").font(.system(size: 16, weight: .semibold)).foregroundStyle(Theme.muted)
            Text("Nothing needs you right now.")
                .font(.system(size: 14)).foregroundStyle(Theme.faint)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 28)
    }

    private var noAgents: some View {
        VStack(spacing: 12) {
            Text("No agents are running.")
                .font(.system(size: 15)).foregroundStyle(Theme.muted)
            Button("Start a Session") { showNewSession = true }
                .buttonStyle(TileButtonStyle(kind: .primary, compact: true))
                .disabled(client.status != .connected)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 40)
    }
}

/// `sheet(item:)` needs an Identifiable value.
private struct AgentRef: Identifiable { let id: UUID }

/// One agent: state, title, project and branch, timing; Allow / Deny right in the row when it's asking.
struct AgentRow: View {
    @Environment(RemoteClient.self) private var client
    let agent: RemoteAgent
    let showProfile: Bool
    let profileName: String?
    let now: Date
    /// The agent showing in the iPad's detail column.
    var isSelected = false
    let open: () -> Void
    @State private var busy = false
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button(action: open) {
                HStack(alignment: .top, spacing: 12) {
                    StateDot(state: agent.state).padding(.top, 6)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(agent.title.isEmpty ? agent.project : agent.title)
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(Theme.fg)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                        Text(subtitle)
                            .font(.system(size: 13))
                            .foregroundStyle(Theme.muted)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 8)
                    Text(Durations.timing(agent, now: now))
                        .font(.system(size: 12.5).monospacedDigit())
                        .foregroundStyle(agent.state == .working ? Theme.working : Theme.faint)
                        .padding(.top, 3)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if let request = agent.request {
                Text(request.summary)
                    .font(Theme.monoSmall)
                    .foregroundStyle(Theme.fg)
                    .lineLimit(3)
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 8).fill(Theme.raise))
                if request.isQuestion {
                    Text(request.questions == nil ? "Claude is asking a question. Open it to answer in the terminal."
                                                  : "Claude is asking a question. Open it to answer.")
                        .font(.system(size: 13)).foregroundStyle(Theme.muted)
                } else {
                    HStack(spacing: 8) {
                        Button("Deny") { answer(.deny) }
                            .buttonStyle(TileButtonStyle(kind: .destructive, compact: true))
                        Spacer()
                        Button("Allow") { answer(.allow) }
                            .buttonStyle(TileButtonStyle(kind: .attention, compact: true))
                    }
                    .disabled(busy || client.status != .connected)
                }
                if let error {
                    Text(error).font(.system(size: 13)).foregroundStyle(Theme.error)
                }
            }
        }
        .card(highlight: isSelected ? Theme.accent
                                    : agent.state == .needsYou ? Theme.attention.opacity(0.55) : nil)
        .overlay(RoundedRectangle(cornerRadius: 14).fill(isSelected ? Theme.accent.opacity(0.08) : ThemeColor.clear)
            .allowsHitTesting(false))
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private var subtitle: String {
        var parts: [String] = []
        if showProfile, let profileName { parts.append(profileName) }
        parts.append(agent.project)
        if let branch = agent.branch { parts.append(branch) }
        return parts.joined(separator: " · ")
    }

    private func answer(_ decision: RemoteDecision) {
        busy = true
        error = nil
        Task {
            do {
                try await client.perform(.answer(agentID: agent.id, decision: decision))
                UINotificationFeedbackGenerator().notificationOccurred(.success)
            } catch {
                self.error = error.localizedDescription
            }
            busy = false
        }
    }
}

/// Header button: a ring filled to the 5-hour usage, with the percent inside. Opens `UsageSheet`.
struct UsageRingButton: View {
    let percent: Double
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            ZStack {
                Circle().fill(Theme.raise)
                Circle().stroke(Theme.line2, lineWidth: 3).padding(4)
                Circle()
                    .trim(from: 0, to: min(max(percent, 0), 100) / 100)
                    .stroke(UsageRow.color(percent), style: StrokeStyle(lineWidth: 3, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .padding(4)
                (Text("\(Int(percent.rounded()))")
                    + Text("%").font(.system(size: 8.5, weight: .bold)))
                    .font(.system(size: 12, weight: .bold).monospacedDigit())
                    .foregroundStyle(Theme.fg)
            }
            .frame(width: 42, height: 42)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Plan Usage")
        .accessibilityValue("\(Int(percent.rounded())) percent of the 5-hour limit")
    }
}

/// Every profile's plan usage (or only the filtered one), opened from the header ring.
struct UsageSheet: View {
    @Environment(RemoteClient.self) private var client
    @Environment(\.dismiss) private var dismiss
    let profileFilter: UUID?
    /// Opens the session a reset started, after this sheet closes.
    var onOpenAgent: (UUID) -> Void = { _ in }
    @State private var resetting: UUID?
    @State private var error: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack {
                    Text("Plan Usage").font(.system(size: 22, weight: .bold)).foregroundStyle(Theme.fg)
                    Spacer()
                    Button("Done") { dismiss() }.buttonStyle(TileButtonStyle(compact: true))
                }
                let profiles = (client.snapshot?.profiles ?? []).filter { profileFilter == nil || $0.id == profileFilter }
                ForEach(profiles) { p in
                    VStack(alignment: .leading, spacing: 14) {
                        UsageRow(profile: p, showName: true)
                        if let usage = p.usage, project(for: p) != nil {
                            Rectangle().fill(Theme.line).frame(height: 1)
                            LimitResetRow(usage: usage, busy: resetting == p.id,
                                          disabled: resetting != nil || client.status != .connected) { reset(p) }
                        }
                    }
                    .card()
                }
                if let error {
                    Text(error).font(.system(size: 13)).foregroundStyle(Theme.error)
                }
            }
            .padding(20)
        }
        .background(Theme.panel.ignoresSafeArea())
    }
}

extension UsageSheet {
    /// Where `/limit-reset` runs: the profile's first project, which runs Claude on the profile's account.
    private func project(for profile: RemoteProfile) -> RemoteProject? {
        client.snapshot?.projects.first { $0.profileID == profile.id }
    }

    /// Starts `/limit-reset` on the Mac and opens the new session, where Claude asks before it uses a reset.
    private func reset(_ profile: RemoteProfile) {
        guard let project = project(for: profile) else { return }
        let known = Set(client.snapshot?.agents.map(\.id) ?? [])
        resetting = profile.id
        error = nil
        Task {
            do {
                try await client.perform(.start(projectID: project.id, prompt: ClaudeCommand.limitReset, worktree: false))
                // The new session arrives with a following snapshot.
                var started: UUID?
                for _ in 0..<40 {
                    started = client.snapshot?.agents.first { !known.contains($0.id) && $0.projectID == project.id }?.id
                    if started != nil { break }
                    try? await Task.sleep(for: .milliseconds(100))
                }
                UINotificationFeedbackGenerator().notificationOccurred(.success)
                resetting = nil
                dismiss()
                if let started { onOpenAgent(started) }
            } catch {
                self.error = error.localizedDescription
                resetting = nil
            }
        }
    }
}

/// "5-Hour Reset · 1 left" and a button that runs Claude Code's `/limit-reset` on the Mac. Without reset counts
/// from the Mac the button still shows: Claude says if none is left.
struct LimitResetRow: View {
    let usage: RemoteUsage
    let busy: Bool
    let disabled: Bool
    let action: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text("5-Hour Reset").font(.system(size: 13.5, weight: .medium)).foregroundStyle(Theme.fg)
                    if let left = usage.resetsLeft {
                        Text("\(left) left").font(.system(size: 12.5).monospacedDigit())
                            .foregroundStyle(left > 0 ? Theme.muted : Theme.faint)
                    }
                }
                Text(caption).font(.system(size: 11.5)).foregroundStyle(Theme.faint)
            }
            Spacer(minLength: 8)
            Button(action: action) {
                if busy { ProgressView().tint(Theme.fg) } else { Text("Reset Now") }
            }
            .buttonStyle(TileButtonStyle(compact: true))
            .disabled(disabled || busy || !usable)
        }
        .accessibilityElement(children: .combine)
        .accessibilityHint("Runs /limit-reset on your Mac. Claude asks before it uses a reset.")
    }

    private var waitUntil: Date? {
        usage.resetAvailableAt.flatMap { $0 > .now ? $0 : nil }
    }

    private var usable: Bool {
        (usage.resetsLeft ?? 1) > 0 && waitUntil == nil
    }

    private var caption: String {
        if usage.resetsLeft == 0 { return "None left this week." }
        if let at = waitUntil { return "Usable \(at.formatted(.relative(presentation: .named)))." }
        return "Refills the 5-hour limit. Counts toward your weekly limit."
    }
}

/// A profile's 5-hour and weekly plan usage.
struct UsageRow: View {
    let profile: RemoteProfile
    let showName: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if showName {
                Text(profile.name).font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.fg)
            }
            if let u = profile.usage {
                HStack(spacing: 14) {
                    meter("5-Hour", u.fiveHourPercent, resets: u.fiveHourResetsAt)
                    meter("Weekly", u.weeklyPercent, resets: u.weeklyResetsAt)
                }
            } else {
                Text(profile.usageNote ?? "Usage isn't available.")
                    .font(.system(size: 13)).foregroundStyle(Theme.faint)
            }
        }
    }

    private func meter(_ label: String, _ percent: Double, resets: Date?) -> some View {
        let color = Self.color(percent)
        return VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text(label).font(.system(size: 12.5)).foregroundStyle(Theme.muted)
                Spacer()
                Text("\(Int(percent.rounded()))%").font(.system(size: 12.5, weight: .semibold).monospacedDigit())
                    .foregroundStyle(Theme.fg)
            }
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Theme.raise)
                    Capsule().fill(color).frame(width: geo.size.width * min(max(percent, 0), 100) / 100)
                }
            }
            .frame(height: 6)
            if let resets {
                Text("Resets \(resets.formatted(.relative(presentation: .named)))")
                    .font(.system(size: 11.5)).foregroundStyle(Theme.faint)
            }
        }
        .frame(maxWidth: .infinity)
    }

    static func color(_ percent: Double) -> ThemeColor {
        percent >= 90 ? Theme.error : percent >= 70 ? Theme.attention : Theme.accent
    }
}
