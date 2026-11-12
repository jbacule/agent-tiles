import SwiftUI
import AppKit

/// Settings → General: app-wide behavior.
struct GeneralSettingsView: View {
    @State private var restoreWindows = WindowPlacement.isEnabled
    @State private var mcpEnabled = ControlServer.isEnabled
    @State private var copied = false
    @State private var brainEnabled = SessionBrain.isEnabled
    @State private var brainMenuBar = BrainStatusItem.isEnabled
    @State private var brainStatus = GeneralSettingsView.brainStatusText()

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                SectionLabel(title: "Windows")
                    .padding(.horizontal, 10).padding(.top, 14).padding(.bottom, 4)
                SettingsSwitchRow(
                    title: "Reopen profile windows where they were",
                    detail: "Each profile's window opens at its own size and position. When Agent Tiles opens, "
                        + "windows also go back to the desktop they were on. If that desktop is gone, they "
                        + "open where you are.",
                    dot: nil, isOn: $restoreWindows)
                    .background(RoundedRectangle(cornerRadius: 8).fill(Theme.pane))
                    .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.line))

                SectionLabel(title: "Control via MCP")
                    .padding(.horizontal, 10).padding(.top, 18).padding(.bottom, 4)
                VStack(alignment: .leading, spacing: 0) {
                    SettingsSwitchRow(
                        title: "Let Other Apps Control Agent Tiles",
                        detail: "Runs a local MCP server, so a Claude session (or Jasper) can list profiles, usage and "
                            + "agent states, start sessions, send prompts and answer permission prompts. Live agents "
                            + "share status only. With Session Brain on, it can also search past session digests.",
                        dot: nil, isOn: $mcpEnabled)
                    if mcpEnabled { mcpSetup }
                }
                .background(RoundedRectangle(cornerRadius: 8).fill(Theme.pane))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.line))

                SectionLabel(title: "Agent Tiles Assistant")
                    .padding(.horizontal, 10).padding(.top, 18).padding(.bottom, 4)
                SettingsSwitchRow(
                    title: "Show the Assistant in the Menu Bar",
                    detail: "An icon in the menu bar opens the assistant right under it, on whatever desktop "
                        + "you're on. The sidebar button and keyboard shortcut work either way.",
                    dot: nil, isOn: $brainMenuBar)
                    .background(RoundedRectangle(cornerRadius: 8).fill(Theme.pane))
                    .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.line))

                SectionLabel(title: "Session Brain")
                    .padding(.horizontal, 10).padding(.top, 18).padding(.bottom, 4)
                VStack(alignment: .leading, spacing: 0) {
                    SettingsSwitchRow(
                        title: "Keep a Digest of Every Session",
                        detail: "Reads the Claude Code transcripts of every account on this Mac and keeps a tiny "
                            + "record per session: title, first ask, files, commits and the last reply. No AI, "
                            + "nothing leaves this Mac. Updated every 5 minutes.",
                        dot: nil, isOn: $brainEnabled)
                    if brainEnabled { brainActions }
                }
                .background(RoundedRectangle(cornerRadius: 8).fill(Theme.pane))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.line))
            }
            .padding(.horizontal, 20).padding(.bottom, 16)
        }
        .onChange(of: brainEnabled) { _, on in SessionBrain.isEnabled = on }
        .onChange(of: brainMenuBar) { _, on in BrainStatusItem.isEnabled = on }
        .onReceive(NotificationCenter.default.publisher(for: .agentTilesBrainUpdated)) { _ in
            brainStatus = Self.brainStatusText()
        }
        .onChange(of: restoreWindows) { _, on in WindowPlacement.isEnabled = on }
        .onChange(of: mcpEnabled) { _, on in ControlServer.isEnabled = on }
    }

    private var brainActions: some View {
        VStack(alignment: .leading, spacing: 6) {
            Theme.line.frame(height: 1)
            HStack(spacing: 8) {
                Text(brainStatus)
                    .font(.system(size: 11)).foregroundStyle(Theme.faint)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Button("Refresh Now") { SessionBrain.refreshNow() }
                    .buttonStyle(SidebarButtonStyle(compact: true))
                Button("Show in Finder") {
                    try? FileManager.default.createDirectory(at: SessionBrain.folder, withIntermediateDirectories: true)
                    NSWorkspace.shared.activateFileViewerSelecting([SessionBrain.folder])
                }
                .buttonStyle(SidebarButtonStyle(compact: true))
            }
            .padding(.horizontal, 12).padding(.top, 4).padding(.bottom, 10)
        }
    }

    private static func brainStatusText() -> String {
        guard let updated = SessionBrain.lastUpdated else { return "Reading transcripts…" }
        let accounts = Set(SessionBrain.records.map(\.account)).count
        return "\(SessionBrain.records.count) sessions in \(accounts) accounts · updated "
            + updated.formatted(date: .omitted, time: .shortened)
    }

    /// The command that registers the server with Claude Code.
    private var mcpSetup: some View {
        VStack(alignment: .leading, spacing: 6) {
            Theme.line.frame(height: 1)
            Text("Add it to Claude Code once:")
                .font(.system(size: 11)).foregroundStyle(Theme.faint)
                .padding(.horizontal, 12).padding(.top, 4)
            HStack(spacing: 8) {
                Text(ControlServer.addCommand)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(Theme.fg)
                    .textSelection(.enabled)
                    .lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Button(copied ? "Copied" : "Copy") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(ControlServer.addCommand, forType: .string)
                    copied = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { copied = false }
                }
                .buttonStyle(SidebarButtonStyle(compact: true))
            }
            .padding(.horizontal, 12).padding(.bottom, 10)
        }
    }
}
