import SwiftUI

/// One agent: its permission request (Allow, Always Allow, Deny), a prompt box when it's waiting, and Stop Session.
struct AgentDetailView: View {
    @Environment(RemoteClient.self) private var client
    @Environment(\.dismiss) private var dismiss
    let agentID: UUID
    @State private var prompt = ""
    @State private var busy = false
    @State private var error: String?
    @State private var confirmStop = false
    @FocusState private var promptFocused: Bool

    var body: some View {
        ScrollView {
            if let agent = client.agent(agentID) {
                content(agent)
            } else {
                VStack(spacing: 12) {
                    Text("This agent has stopped.").font(.system(size: 16)).foregroundStyle(Theme.muted)
                    Button("Close") { dismiss() }.buttonStyle(TileButtonStyle(compact: true))
                }
                .frame(maxWidth: .infinity).padding(.top, 60)
            }
        }
        .scrollDismissesKeyboard(.interactively)
        .background(Theme.panel.ignoresSafeArea())
    }

    private func content(_ agent: RemoteAgent) -> some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 8) {
                StateDot(state: agent.state)
                Text(agent.state.label)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Theme.color(for: agent.state))
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    Text("· " + Durations.timing(agent, now: context.date))
                        .font(.system(size: 14).monospacedDigit()).foregroundStyle(Theme.faint)
                }
                Spacer()
                Button { dismiss() } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(Theme.muted)
                        .frame(width: 32, height: 32)
                        .background(Circle().fill(Theme.raise))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Close")
            }

            VStack(alignment: .leading, spacing: 8) {
                Text(agent.title.isEmpty ? agent.project : agent.title)
                    .font(.system(size: 22, weight: .bold))
                    .foregroundStyle(Theme.fg)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 6) {
                    Badge(text: profileName(agent))
                    Badge(text: agent.project)
                    if let branch = agent.branch { Badge(text: branch, color: Theme.accent) }
                }
                HStack(spacing: 6) {
                    if agent.inWorktree { Badge(text: "Worktree") }
                    if agent.inBackground { Badge(text: "Background") }
                }
            }

            if let request = agent.request { requestCard(agent, request) }

            if agent.state == .idle || agent.state == .done { composer(agent) }

            if let error {
                Text(error).font(.system(size: 14)).foregroundStyle(Theme.error)
            }

            Button(confirmStop ? "Tap Again to Stop" : "Stop Session") {
                if confirmStop {
                    run(.stop(agentID: agent.id)) { dismiss() }
                } else {
                    confirmStop = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 3) { confirmStop = false }
                }
            }
            .buttonStyle(TileButtonStyle(kind: .destructive))
            .disabled(busy || client.status != .connected)

            Text("Stopping closes the agent's terminal on your Mac. The conversation stays saved and can be resumed there.")
                .font(.system(size: 12.5)).foregroundStyle(Theme.faint)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(20)
    }

    private func requestCard(_ agent: RemoteAgent, _ request: RemoteAgent.Request) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionLabel(title: request.isQuestion ? "Claude Is Asking" : "Permission Request")
            Text(request.summary)
                .font(request.isQuestion ? .system(size: 15) : Theme.mono)
                .foregroundStyle(Theme.fg)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
            if let message = request.message, !message.isEmpty, message != request.summary {
                Text(message).font(.system(size: 13.5)).foregroundStyle(Theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if request.isQuestion {
                Text("Questions are answered on your Mac, where you can see every option.")
                    .font(.system(size: 13.5)).foregroundStyle(Theme.muted)
            } else {
                VStack(spacing: 8) {
                    Button("Allow") { run(.answer(agentID: agent.id, decision: .allow)) }
                        .buttonStyle(TileButtonStyle(kind: .attention))
                    HStack(spacing: 8) {
                        Button("Always Allow") { run(.answer(agentID: agent.id, decision: .allowAlways)) }
                            .buttonStyle(TileButtonStyle())
                        Button("Deny") { run(.answer(agentID: agent.id, decision: .deny)) }
                            .buttonStyle(TileButtonStyle(kind: .destructive))
                    }
                }
                .disabled(busy || client.status != .connected)
            }
        }
        .card(highlight: Theme.attention.opacity(0.55))
    }

    private func composer(_ agent: RemoteAgent) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionLabel(title: "Send a Prompt")
            TextField("Ask Claude to…", text: $prompt, axis: .vertical)
                .lineLimit(3...8)
                .font(.system(size: 15.5))
                .foregroundStyle(Theme.fg)
                .tint(Theme.accent)
                .focused($promptFocused)
                .padding(12)
                .background(RoundedRectangle(cornerRadius: 10).fill(Theme.raise))
                .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(promptFocused ? Theme.accent : Theme.line2))
            Button("Send") {
                let text = prompt
                run(.sendPrompt(agentID: agent.id, text: text)) {
                    prompt = ""
                    promptFocused = false
                }
            }
            .buttonStyle(TileButtonStyle(kind: .primary))
            .disabled(busy || prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || client.status != .connected)
        }
        .card()
    }

    private func profileName(_ agent: RemoteAgent) -> String {
        client.profile(agent.profileID)?.name ?? "Profile"
    }

    private func run(_ action: RemoteAction, then done: @escaping () -> Void = {}) {
        busy = true
        error = nil
        Task {
            do {
                try await client.perform(action)
                UINotificationFeedbackGenerator().notificationOccurred(.success)
                done()
            } catch {
                self.error = error.localizedDescription
                UINotificationFeedbackGenerator().notificationOccurred(.error)
            }
            busy = false
        }
    }
}
