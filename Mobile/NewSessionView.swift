import SwiftUI

/// Start a Claude session in a project on the Mac. It runs in the background there, on the profile's account.
struct NewSessionView: View {
    @Environment(RemoteClient.self) private var client
    @Environment(\.dismiss) private var dismiss
    let initialProfile: UUID?
    @State private var profileID: UUID?
    @State private var projectID: UUID?
    @State private var prompt = ""
    @State private var worktree = false
    @State private var busy = false
    @State private var error: String?

    var body: some View {
        let snapshot = client.snapshot
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack {
                    Text("New Session")
                        .font(.system(size: 22, weight: .bold)).foregroundStyle(Theme.fg)
                    Spacer()
                    Button("Cancel") { dismiss() }.buttonStyle(TileButtonStyle(compact: true))
                }

                if let snapshot {
                    if snapshot.profiles.count > 1 {
                        VStack(alignment: .leading, spacing: 8) {
                            SectionLabel(title: "Profile")
                            ScrollView(.horizontal, showsIndicators: false) {
                                HStack(spacing: 8) {
                                    ForEach(snapshot.profiles) { p in
                                        choice(p.name, on: profileID == p.id) {
                                            profileID = p.id
                                            projectID = nil
                                        }
                                    }
                                }
                            }
                        }
                    }

                    VStack(alignment: .leading, spacing: 8) {
                        SectionLabel(title: "Project")
                        let projects = snapshot.projects.filter { profileID == nil || $0.profileID == profileID }
                        if projects.isEmpty {
                            Text("This profile has no projects. Add a folder in Agent Tiles on your Mac.")
                                .font(.system(size: 14)).foregroundStyle(Theme.muted)
                        }
                        VStack(spacing: 0) {
                            ForEach(projects) { p in
                                projectRow(p, last: p.id == projects.last?.id)
                            }
                        }
                        .background(RoundedRectangle(cornerRadius: 14).fill(Theme.pane))
                        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(Theme.line))
                    }

                    VStack(alignment: .leading, spacing: 8) {
                        SectionLabel(title: "First Prompt")
                        TextField("Optional. Leave empty to start Claude waiting.", text: $prompt, axis: .vertical)
                            .lineLimit(3...8)
                            .font(.system(size: 15.5))
                            .foregroundStyle(Theme.fg)
                            .tint(Theme.accent)
                            .padding(12)
                            .background(RoundedRectangle(cornerRadius: 10).fill(Theme.raise))
                            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Theme.line2))
                        Toggle(isOn: $worktree) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Work in a New Worktree").font(.system(size: 15)).foregroundStyle(Theme.fg)
                                Text("A git worktree on its own branch.")
                                    .font(.system(size: 12.5)).foregroundStyle(Theme.faint)
                            }
                        }
                        .tint(Theme.accent)
                        .padding(.top, 4)
                    }

                    if let error { Text(error).font(.system(size: 14)).foregroundStyle(Theme.error) }

                    Button("Start Session") { start() }
                        .buttonStyle(TileButtonStyle(kind: .primary))
                        .disabled(projectID == nil || busy || client.status != .connected)
                } else {
                    Text("Not connected to your Mac.").foregroundStyle(Theme.muted)
                }
            }
            .readableWidth()
            .padding(20)
        }
        .background(Theme.panel.ignoresSafeArea())
        .onAppear {
            profileID = initialProfile ?? client.snapshot?.profiles.first?.id
        }
    }

    private func choice(_ title: String, on: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(on ? Theme.accentInk : Theme.fg)
                .padding(.horizontal, 14).frame(height: 34)
                .background(Capsule().fill(on ? Theme.accent : Theme.raise))
                .overlay(Capsule().strokeBorder(on ? ThemeColor.clear : Theme.line2))
        }
        .buttonStyle(.plain)
    }

    private func projectRow(_ p: RemoteProject, last: Bool) -> some View {
        let on = projectID == p.id
        return Button { projectID = p.id } label: {
            HStack(spacing: 12) {
                Image(systemName: on ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 19))
                    .foregroundStyle(on ? Theme.accent : Theme.faint)
                VStack(alignment: .leading, spacing: 2) {
                    Text(p.name).font(.system(size: 15.5, weight: .medium)).foregroundStyle(Theme.fg)
                    if let branch = p.branch {
                        Text(branch).font(.system(size: 12.5)).foregroundStyle(Theme.muted)
                    }
                }
                Spacer()
            }
            .padding(.horizontal, 14).frame(minHeight: 52)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .overlay(alignment: .bottom) { if !last { Theme.line.frame(height: 1).padding(.leading, 45) } }
    }

    private func start() {
        guard let projectID else { return }
        busy = true
        error = nil
        let text = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        Task {
            do {
                try await client.perform(.start(projectID: projectID, prompt: text.isEmpty ? nil : text, worktree: worktree))
                UINotificationFeedbackGenerator().notificationOccurred(.success)
                dismiss()
            } catch {
                self.error = error.localizedDescription
            }
            busy = false
        }
    }
}

/// The paired Mac, and pairing a different one or forgetting it.
struct MobileSettingsView: View {
    @Environment(RemoteClient.self) private var client
    @Environment(\.dismiss) private var dismiss
    @State private var repairing = false
    @State private var confirmForget = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack {
                    Text("Settings").font(.system(size: 22, weight: .bold)).foregroundStyle(Theme.fg)
                    Spacer()
                    Button("Done") { dismiss() }.buttonStyle(TileButtonStyle(compact: true))
                }

                if let pairing = client.pairing {
                    VStack(alignment: .leading, spacing: 10) {
                        SectionLabel(title: "Paired Mac")
                        Text(pairing.macName).font(.system(size: 17, weight: .semibold)).foregroundStyle(Theme.fg)
                        row("Bonjour Name", pairing.service)
                        row("Addresses", pairing.hosts.isEmpty ? "None" : pairing.hosts.joined(separator: ", "))
                        row("Port", String(pairing.port))
                    }
                    .card()
                }

                Button("Pair a Different Mac") { repairing = true }
                    .buttonStyle(TileButtonStyle())

                Button(confirmForget ? "Tap Again to Forget" : "Forget This Mac") {
                    if confirmForget {
                        client.forget()
                        dismiss()
                    } else {
                        confirmForget = true
                        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { confirmForget = false }
                    }
                }
                .buttonStyle(TileButtonStyle(kind: .destructive))

                Text(version)
                    .font(.system(size: 12)).foregroundStyle(Theme.faint)
                    .frame(maxWidth: .infinity)
                    .padding(.top, 8)
            }
            .readableWidth()
            .padding(20)
        }
        .background(Theme.panel.ignoresSafeArea())
        .fullScreenCover(isPresented: $repairing) {
            PairingView(isSheet: true)
        }
    }

    private func row(_ label: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(label).font(.system(size: 13)).foregroundStyle(Theme.faint).frame(width: 110, alignment: .leading)
            Text(value).font(Theme.monoSmall).foregroundStyle(Theme.muted).textSelection(.enabled)
        }
    }

    private var version: String {
        let info = Bundle.main.infoDictionary
        return "Agent Tiles \(info?["CFBundleShortVersionString"] as? String ?? "") (\(info?["CFBundleVersion"] as? String ?? ""))"
    }
}
