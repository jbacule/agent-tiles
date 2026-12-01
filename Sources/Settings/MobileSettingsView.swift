import SwiftUI
import AppKit
import CoreImage.CIFilterBuiltins

/// Settings → Mobile: turn on the server the Agent Tiles phone app connects to, see which phones are connected (and
/// which have been), and show the pairing code.
struct MobileSettingsView: View {
    @State private var server = RemoteServer.shared
    @State private var copied = false
    @State private var confirmReset = false

    var body: some View {
        @Bindable var server = server
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                SectionLabel(title: "Agent Tiles Mobile")
                    .padding(.horizontal, 10).padding(.top, 14).padding(.bottom, 4)
                VStack(alignment: .leading, spacing: 0) {
                    SettingsSwitchRow(
                        title: "Allow Mobile Connections",
                        detail: "Your phone can see agents, plan usage and each agent's terminal and conversation "
                            + "(prompts, replies and tool calls), chat with agents, answer permission prompts and "
                            + "start or stop sessions. Works on the same Wi-Fi, or anywhere over Tailscale. Traffic "
                            + "is encrypted with the key in the pairing code.",
                        dot: nil, isOn: $server.isEnabled)
                    if server.isEnabled { status }
                }
                .background(RoundedRectangle(cornerRadius: 8).fill(Theme.pane))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.line))

                if server.isEnabled {
                    SectionLabel(title: "Devices")
                        .padding(.horizontal, 10).padding(.top, 18).padding(.bottom, 4)
                    devices
                }

                if server.isEnabled, let pairing = server.pairing {
                    SectionLabel(title: "Pair a Phone")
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
        let count = server.connectedDevices.count
        if count == 0 { return "Listening on port \(server.pairing.map { String($0.port) } ?? "…"). No phone is connected." }
        return "Listening. \(count) phone\(count == 1 ? " is" : "s are") connected."
    }

    // MARK: Devices

    /// Phones connected now (green, how they connect and since when), then ones seen before (last seen).
    private var devices: some View {
        let connectedNames = Set(server.connectedDevices.map(\.name))
        let earlier = server.knownDevices.filter { !connectedNames.contains($0.name) }
        return VStack(alignment: .leading, spacing: 0) {
            if server.connectedDevices.isEmpty && earlier.isEmpty {
                Text("No phone has connected yet. Scan the code below with Agent Tiles on your phone.")
                    .font(.system(size: 11.5)).foregroundStyle(Theme.faint)
                    .padding(.horizontal, 12).padding(.vertical, 11)
            }
            ForEach(Array(server.connectedDevices.enumerated()), id: \.element.id) { i, device in
                if i > 0 { Theme.line.frame(height: 1) }
                deviceRow(name: device.name, connected: true,
                          detail: "Connected via \(device.via) · since \(device.since.formatted(date: .omitted, time: .shortened))")
            }
            ForEach(Array(earlier.enumerated()), id: \.element.id) { i, device in
                if i > 0 || !server.connectedDevices.isEmpty { Theme.line.frame(height: 1) }
                deviceRow(name: device.name, connected: false,
                          detail: "Last seen \(device.lastSeen.formatted(.relative(presentation: .named))) via \(device.via)",
                          forget: { server.forgetDevice(device.name) })
            }
        }
        .background(RoundedRectangle(cornerRadius: 8).fill(Theme.pane))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.line))
    }

    private func deviceRow(name: String, connected: Bool, detail: String, forget: (() -> Void)? = nil) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "iphone")
                .font(.system(size: 15))
                .foregroundStyle(connected ? Theme.fg : Theme.faint)
                .frame(width: 18)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(name).font(.system(size: 12.5, weight: .medium)).foregroundStyle(Theme.fg)
                    if connected { Circle().fill(Theme.done).frame(width: 6, height: 6) }
                }
                Text(detail).font(.system(size: 11)).foregroundStyle(Theme.muted)
            }
            Spacer()
            if let forget {
                Button("Remove", action: forget)
                    .buttonStyle(SidebarButtonStyle(compact: true))
                    .help("Removes it from this list. To stop a phone from connecting, use Reset Pairing.")
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 9)
    }

    // MARK: Pairing

    private func pairingCard(_ pairing: RemotePairing) -> some View {
        VStack(alignment: .leading, spacing: 12) {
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
                    Text("Open Agent Tiles on your phone and scan this code.")
                        .font(.system(size: 12.5)).foregroundStyle(Theme.fg)
                    Text("Anyone with this code can control your agents. Reset Pairing makes a new code and "
                         + "disconnects every paired phone. A paired phone picks up new addresses on its own.")
                        .font(.system(size: 11)).foregroundStyle(Theme.faint)
                        .fixedSize(horizontal: false, vertical: true)
                    VStack(alignment: .leading, spacing: 3) {
                        detail("Name", pairing.service)
                        detail("Addresses", pairing.hosts.isEmpty ? "None found" : pairing.hosts.joined(separator: ", "))
                        detail("Port", String(pairing.port))
                    }
                    .padding(.top, 2)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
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
