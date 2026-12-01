import SwiftUI
import AppKit
import CoreImage.CIFilterBuiltins

/// Settings → iPhone: turn on the server the Agent Tiles iPhone app connects to, and show its pairing code.
struct iPhoneSettingsView: View {
    @State private var server = RemoteServer.shared
    @State private var copied = false
    @State private var confirmReset = false

    var body: some View {
        @Bindable var server = server
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                SectionLabel(title: "Agent Tiles for iPhone")
                    .padding(.horizontal, 10).padding(.top, 14).padding(.bottom, 4)
                VStack(alignment: .leading, spacing: 0) {
                    SettingsSwitchRow(
                        title: "Allow iPhone Connections",
                        detail: "Your iPhone can see agents, plan usage and each agent's conversation (prompts, "
                            + "replies and tool calls, never tool output), chat with agents, answer permission "
                            + "prompts and start or stop sessions. Works on the same Wi-Fi, or anywhere over "
                            + "Tailscale. Traffic is encrypted with the key in the pairing code.",
                        dot: nil, isOn: $server.isEnabled)
                    if server.isEnabled { status }
                }
                .background(RoundedRectangle(cornerRadius: 8).fill(Theme.pane))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.line))

                if server.isEnabled, let pairing = server.pairing {
                    SectionLabel(title: "Pair an iPhone")
                        .padding(.horizontal, 10).padding(.top, 18).padding(.bottom, 4)
                    pairingCard(pairing)
                }
            }
            .padding(.horizontal, 20).padding(.bottom, 16)
        }
        .onAppear { if server.isEnabled { server.refreshPairing() } }
    }

    private var status: some View {
        VStack(alignment: .leading, spacing: 0) {
            Theme.line.frame(height: 1)
            HStack(spacing: 8) {
                Circle()
                    .fill(server.problem != nil ? Theme.error : server.isListening ? Theme.done : Theme.faint)
                    .frame(width: 7, height: 7)
                Text(statusText)
                    .font(.system(size: 11)).foregroundStyle(server.problem != nil ? Theme.error : Theme.muted)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, 12).padding(.vertical, 10)
        }
    }

    private var statusText: String {
        if let problem = server.problem { return problem }
        guard server.isListening else { return "Starting…" }
        if server.connectedDevices.isEmpty { return "Waiting for an iPhone. No iPhone is connected." }
        return "Connected: " + server.connectedDevices.joined(separator: ", ")
    }

    private func pairingCard(_ pairing: RemotePairing) -> some View {
        HStack(alignment: .top, spacing: 16) {
            if let image = Self.qrImage(pairing.url.absoluteString) {
                Image(nsImage: image)
                    .interpolation(.none)
                    .resizable()
                    .frame(width: 168, height: 168)
                    .padding(8)
                    .background(RoundedRectangle(cornerRadius: 8).fill(.white))
                    .accessibilityLabel("Pairing code")
            }
            VStack(alignment: .leading, spacing: 8) {
                Text("Open Agent Tiles on your iPhone and scan this code.")
                    .font(.system(size: 12.5)).foregroundStyle(Theme.fg)
                Text("Anyone with this code can control your agents. Reset Pairing makes a new code and "
                     + "disconnects every paired iPhone.")
                    .font(.system(size: 11)).foregroundStyle(Theme.faint)
                    .fixedSize(horizontal: false, vertical: true)
                VStack(alignment: .leading, spacing: 3) {
                    detail("Name", pairing.service)
                    detail("Addresses", pairing.hosts.isEmpty ? "None found" : pairing.hosts.joined(separator: ", "))
                    detail("Port", String(pairing.port))
                }
                .padding(.top, 2)
                Spacer(minLength: 4)
                HStack(spacing: 8) {
                    Button(copied ? "Copied" : "Copy Pairing Link") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(pairing.url.absoluteString, forType: .string)
                        copied = true
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { copied = false }
                    }
                    .buttonStyle(SidebarButtonStyle(compact: true))
                    Button("Refresh Addresses") { server.refreshPairing() }
                        .buttonStyle(SidebarButtonStyle(compact: true))
                    Spacer()
                    Button(confirmReset ? "Click Again to Reset" : "Reset Pairing") {
                        if confirmReset {
                            server.resetPairing()
                            confirmReset = false
                        } else {
                            confirmReset = true
                            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { confirmReset = false }
                        }
                    }
                    .buttonStyle(SidebarButtonStyle(compact: true))
                    .foregroundStyle(Theme.error)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 8).fill(Theme.pane))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.line))
    }

    private func detail(_ label: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(label).font(.system(size: 11)).foregroundStyle(Theme.faint).frame(width: 64, alignment: .leading)
            Text(value).font(Theme.monoSmall).foregroundStyle(Theme.muted).textSelection(.enabled)
        }
    }

    static func qrImage(_ text: String) -> NSImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage?.transformed(by: CGAffineTransform(scaleX: 8, y: 8)),
              let cg = CIContext().createCGImage(output, from: output.extent) else { return nil }
        return NSImage(cgImage: cg, size: NSSize(width: output.extent.width, height: output.extent.height))
    }
}
