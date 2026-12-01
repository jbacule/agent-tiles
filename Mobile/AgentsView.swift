import SwiftUI

/// The main screen: every agent on the Mac, grouped by state (needs you first), with usage per profile.
struct AgentsView: View {
    @Environment(RemoteClient.self) private var client
    @Binding var profileFilter: String
    @State private var selected: RemoteAgent.ID?
    @State private var showNewSession = false
    @State private var showSettings = false

    var body: some View {
        VStack(spacing: 0) {
            header
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    if let snapshot = client.snapshot {
                        if snapshot.profiles.count > 1 { profileChips(snapshot) }
                        if case .offline(let why) = client.status { banner(why) }
                        usage(snapshot)
                        agentSections(snapshot)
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
        .background(Theme.bg.ignoresSafeArea())
        .sheet(item: Binding(get: { selected.map(AgentRef.init) }, set: { selected = $0?.id })) { ref in
            AgentDetailView(agentID: ref.id)
                .presentationDetents([.medium, .large])
                .presentationBackground { Theme.panel }
        }
        .sheet(isPresented: $showNewSession) {
            NewSessionView(initialProfile: UUID(uuidString: profileFilter))
                .presentationBackground { Theme.panel }
        }
        .sheet(isPresented: $showSettings) {
            MobileSettingsView()
                .presentationBackground { Theme.panel }
        }
        .sensoryFeedback(.warning, trigger: needsYouCount) { old, new in new > old }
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
        switch client.status {
        case .connected: return "Connected to \(mac)"
        case .connecting: return "Connecting to \(mac)…"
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

    @ViewBuilder private func usage(_ snapshot: RemoteSnapshot) -> some View {
        // All Profiles shows only profiles with usage; one profile also shows why it has none.
        let profiles = snapshot.profiles.filter { filterID == nil ? $0.usage != nil : $0.id == filterID }
        if !profiles.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                ForEach(profiles) { p in UsageRow(profile: p, showName: profiles.count > 1 || snapshot.profiles.count > 1) }
            }
            .card()
        }
    }

    // MARK: Agents

    @ViewBuilder private func agentSections(_ snapshot: RemoteSnapshot) -> some View {
        let agents = snapshot.agents.filter { filterID == nil || $0.profileID == filterID }
        if agents.isEmpty {
            VStack(spacing: 12) {
                Text("No agents are running.")
                    .font(.system(size: 15)).foregroundStyle(Theme.muted)
                Button("Start a Session") { showNewSession = true }
                    .buttonStyle(TileButtonStyle(kind: .primary, compact: true))
                    .disabled(client.status != .connected)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 40)
        } else {
            TimelineView(.periodic(from: .now, by: 1)) { context in
                VStack(alignment: .leading, spacing: 18) {
                    ForEach(RemoteAgentState.allCases, id: \.self) { state in
                        let group = agents.filter { $0.state == state }
                        if !group.isEmpty {
                            VStack(alignment: .leading, spacing: 8) {
                                SectionLabel(title: state.label, count: group.count)
                                ForEach(group) { agent in
                                    AgentRow(agent: agent, showProfile: filterID == nil && snapshot.profiles.count > 1,
                                             profileName: snapshot.profiles.first { $0.id == agent.profileID }?.name,
                                             now: context.date) { selected = agent.id }
                                }
                            }
                        }
                    }
                }
            }
        }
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
                    Text("Claude is asking a question. Answer it on your Mac.")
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
        .card(highlight: agent.state == .needsYou ? Theme.attention.opacity(0.55) : nil)
        .accessibilityElement(children: .contain)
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
        let color = percent >= 90 ? Theme.error : percent >= 70 ? Theme.attention : Theme.accent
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
}
