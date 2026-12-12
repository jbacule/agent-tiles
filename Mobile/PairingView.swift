import SwiftUI
import VisionKit

/// First run (and "Pair a Different Mac"): scan the code from Agent Tiles ▸ Settings ▸ Mobile, or paste its link.
struct PairingView: View {
    @Environment(RemoteClient.self) private var client
    @Environment(\.dismiss) private var dismiss
    /// Shown as a sheet from Settings (has a Cancel button) rather than as the first screen.
    var isSheet = false
    @State private var scanning = false
    @State private var error: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                if isSheet {
                    HStack {
                        Spacer()
                        Button("Cancel") { dismiss() }
                            .buttonStyle(TileButtonStyle(compact: true))
                    }
                }
                VStack(alignment: .leading, spacing: 10) {
                    AppGlyph().frame(width: 64, height: 64)
                    Text("Pair with Your Mac")
                        .font(.system(size: 30, weight: .bold))
                        .foregroundStyle(Theme.fg)
                    Text("Watch your Claude agents, answer permission prompts and start sessions from your \(Device.name). "
                         + "Agent Tiles keeps running on your Mac; this app is its remote.")
                        .font(.system(size: 15.5))
                        .foregroundStyle(Theme.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.top, isSheet ? 0 : 28)

                VStack(alignment: .leading, spacing: 14) {
                    step(1, "On your Mac, open Agent Tiles ▸ Settings ▸ Mobile.")
                    step(2, "Turn on Allow Mobile Connections.")
                    step(3, "Scan the pairing code shown there.")
                }
                .card(padding: 16)

                VStack(spacing: 10) {
                    Button {
                        error = nil
                        scanning = true
                    } label: {
                        Label("Scan Pairing Code", systemImage: "qrcode.viewfinder")
                    }
                    .buttonStyle(TileButtonStyle(kind: .primary))

                    Button {
                        paste()
                    } label: {
                        Label("Paste Pairing Link", systemImage: "doc.on.clipboard")
                    }
                    .buttonStyle(TileButtonStyle())
                }

                if let error {
                    Text(error).font(.system(size: 14)).foregroundStyle(Theme.error)
                }

                Text("Your \(Device.name) and Mac need to be on the same Wi-Fi, or both on Tailscale. The conversation of the "
                     + "agent you open is shared (prompts, replies and tool calls), never tool output or files.")
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.faint)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .readableWidth(560)
            .padding(.horizontal, 20).padding(.vertical, 16)
        }
        .scrollBounceBehavior(.basedOnSize)
        .background(Theme.bg.ignoresSafeArea())
        .fullScreenCover(isPresented: $scanning) {
            ScannerSheet { text in
                scanning = false
                use(text)
            }
        }
    }

    private func step(_ n: Int, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text("\(n)")
                .font(.system(size: 13, weight: .bold))
                .foregroundStyle(Theme.accentInk)
                .frame(width: 22, height: 22)
                .background(Circle().fill(Theme.accent))
            Text(text).font(.system(size: 15)).foregroundStyle(Theme.fg)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func paste() {
        guard let text = UIPasteboard.general.string else {
            error = "The clipboard is empty. On your Mac, click Copy Pairing Link and send it to this \(Device.name)."
            return
        }
        use(text)
    }

    private func use(_ text: String) {
        guard let pairing = RemotePairing(string: text) else {
            error = "That isn't an Agent Tiles pairing code."
            return
        }
        client.pair(with: pairing)
        if isSheet { dismiss() }
    }
}

/// The camera, full screen, with a Cancel button.
private struct ScannerSheet: View {
    let onCode: (String) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ZStack(alignment: .top) {
            if DataScannerViewController.isSupported, DataScannerViewController.isAvailable {
                QRScanner(onCode: onCode).ignoresSafeArea()
            } else {
                VStack(spacing: 12) {
                    Image(systemName: "camera.fill").font(.system(size: 36)).foregroundStyle(Theme.faint)
                    Text("The camera isn't available. Allow camera access in Settings, or paste the pairing link instead.")
                        .font(.system(size: 15)).foregroundStyle(Theme.muted).multilineTextAlignment(.center)
                }
                .padding(32)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Theme.bg.ignoresSafeArea())
            }
            HStack {
                Text("Scan the code on your Mac")
                    .font(.system(size: 15, weight: .semibold)).foregroundStyle(.white)
                Spacer()
                Button("Cancel") { dismiss() }
                    .buttonStyle(TileButtonStyle(compact: true))
            }
            .padding(.horizontal, 20).padding(.vertical, 12)
            .background(.ultraThinMaterial)
        }
    }
}

private struct QRScanner: UIViewControllerRepresentable {
    let onCode: (String) -> Void

    func makeUIViewController(context: Context) -> DataScannerViewController {
        let vc = DataScannerViewController(recognizedDataTypes: [.barcode(symbologies: [.qr])],
                                           qualityLevel: .balanced, isHighlightingEnabled: true)
        vc.delegate = context.coordinator
        try? vc.startScanning()
        return vc
    }

    func updateUIViewController(_ vc: DataScannerViewController, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(onCode: onCode) }

    final class Coordinator: NSObject, DataScannerViewControllerDelegate {
        let onCode: (String) -> Void
        private var handled = false

        init(onCode: @escaping (String) -> Void) { self.onCode = onCode }

        func dataScanner(_ scanner: DataScannerViewController, didAdd items: [RecognizedItem], allItems: [RecognizedItem]) {
            guard !handled else { return }
            for item in items {
                if case .barcode(let code) = item, let text = code.payloadStringValue,
                   RemotePairing(string: text) != nil {
                    handled = true
                    scanner.stopScanning()
                    UINotificationFeedbackGenerator().notificationOccurred(.success)
                    onCode(text)
                    return
                }
            }
        }
    }
}

/// The app icon's tiles, drawn small: a terminal pane and two status panes.
struct AppGlyph: View {
    var body: some View {
        GeometryReader { geo in
            let s = geo.size.width
            let gap = s * 0.07
            HStack(spacing: gap) {
                RoundedRectangle(cornerRadius: s * 0.12)
                    .fill(Theme.pane)
                    .overlay(RoundedRectangle(cornerRadius: s * 0.12).strokeBorder(Theme.accent.opacity(0.6), lineWidth: 1.5))
                    .overlay(
                        Image(systemName: "chevron.right")
                            .font(.system(size: s * 0.2, weight: .heavy))
                            .foregroundStyle(Theme.accent))
                VStack(spacing: gap) {
                    RoundedRectangle(cornerRadius: s * 0.12).fill(Theme.working)
                    RoundedRectangle(cornerRadius: s * 0.12).fill(Theme.attention)
                }
                .frame(width: s * 0.36)
            }
            .padding(s * 0.1)
            .background(RoundedRectangle(cornerRadius: s * 0.24).fill(Theme.raise))
            .overlay(RoundedRectangle(cornerRadius: s * 0.24).strokeBorder(Theme.line2))
        }
        .aspectRatio(1, contentMode: .fit)
        .accessibilityHidden(true)
    }
}
