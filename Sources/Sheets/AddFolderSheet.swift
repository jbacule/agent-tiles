import SwiftUI
import AppKit

/// "Add folder" sheet: pick a folder and profile, preview where its Claude sessions come from, scan, add.
struct AddFolderSheet: View {
    @Environment(AppStore.self) private var store
    @Environment(WindowContext.self) private var context
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openWindow) private var openWindow

    @State private var path = "~/projects/"
    @State private var profileID: UUID?
    @State private var scan: ScanState = .idle
    @State private var scanTask: Task<Void, Never>?

    private enum ScanState: Equatable {
        case idle
        case scanning
        case found([ScannedSession])
        case message(String)
    }

    var body: some View {
        SheetChrome(title: "Add folder",
                    subtitle: "Agent Tiles looks for Claude Code transcripts for this folder and lists them as sessions you can resume.") {
            SheetField(label: "Folder path") {
                HStack(spacing: 8) {
                    SheetTextField(placeholder: "~/projects/my-app", text: $path, onSubmit: add)
                    Button("Choose…", action: choose)
                        .buttonStyle(SidebarButtonStyle())
                }
            }
            SheetField(label: "Profile") {
                Picker("Profile", selection: Binding(get: { profileID ?? context.profileID }, set: { profileID = $0 })) {
                    ForEach(store.profiles) { Text($0.name).tag($0.id) }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .frame(maxWidth: 220, alignment: .leading)
            }
            SheetField(label: "Session source") {
                sessionSource
            }
            results
        } footer: {
            Button("Cancel") { dismiss() }
                .buttonStyle(SidebarButtonStyle())
                .keyboardShortcut(.cancelAction)
            Button("Scan for sessions", action: runScan)
                .buttonStyle(SidebarButtonStyle())
                .disabled(scan == .scanning)
            Button("Add project", action: add)
                .buttonStyle(SidebarButtonStyle(primary: true))
                .keyboardShortcut(.defaultAction)
                .disabled(cleanPath.isEmpty || duplicate != nil)
        }
        .onChange(of: path) {
            scanTask?.cancel()
            scan = .idle
        }
        .onDisappear { scanTask?.cancel() }
    }

    // MARK: Pieces

    private var sessionSource: some View {
        let encoded = cleanPath.isEmpty ? "…" : Project.encodedClaudePath(cleanPath)
        let account = ClaudeAccounts.displayPath(store.claudeDirectory(forProfile: profileID ?? context.profileID))
        return Text("\(account)/projects/\(Text(encoded).foregroundStyle(Theme.accent))/")
            .font(.system(size: 11.5, design: .monospaced))
            .foregroundStyle(Theme.muted)
            .textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 10).padding(.vertical, 8)
            .background(RoundedRectangle(cornerRadius: 6).fill(Theme.pane))
            .overlay(RoundedRectangle(cornerRadius: 6)
                .strokeBorder(Theme.line2, style: StrokeStyle(lineWidth: 1, dash: [4, 3])))
    }

    @ViewBuilder private var results: some View {
        if let duplicate {
            note("This folder is already in \(store.profile(duplicate.profileID)?.name ?? "a profile"). Pick a different folder.",
                 color: Theme.error)
        } else {
            switch scan {
            case .idle:
                EmptyView()
            case .scanning:
                note("Scanning \(displayPath)…")
            case .message(let text):
                note(text, color: Theme.error)
            case .found(let sessions) where sessions.isEmpty:
                note("No Claude sessions here yet. The folder can still be added so you can open terminals in it; sessions appear once you run claude there.")
            case .found(let sessions):
                VStack(alignment: .leading, spacing: 4) {
                    ScrollView {
                        VStack(spacing: 4) {
                            ForEach(sessions, id: \.id) { s in
                                HStack(spacing: 8) {
                                    Circle().fill(Theme.idle).frame(width: 7, height: 7)
                                    Text(s.title).font(.system(size: 12.5)).foregroundStyle(Theme.fg).lineLimit(1)
                                    Spacer(minLength: 4)
                                    Text(RelativeTime.short(s.lastActivity)).font(Theme.monoSmall).foregroundStyle(Theme.faint)
                                }
                                .padding(.horizontal, 8).padding(.vertical, 5)
                                .background(RoundedRectangle(cornerRadius: 5).fill(Theme.raise))
                            }
                        }
                    }
                    .frame(maxHeight: 180)
                    .fixedSize(horizontal: false, vertical: true)
                    note("\(sessions.count) session\(sessions.count == 1 ? "" : "s") found.")
                }
            }
        }
    }

    private func note(_ text: String, color: Color = Theme.muted) -> some View {
        Text(text)
            .font(.system(size: 12.5))
            .foregroundStyle(color)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: Logic

    private var cleanPath: String {
        let t = path.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty ? "" : AppStore.standardizedPath(t)
    }

    private var displayPath: String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return cleanPath.hasPrefix(home) ? "~" + cleanPath.dropFirst(home.count) : cleanPath
    }

    private var duplicate: Project? {
        cleanPath.isEmpty ? nil : store.project(atPath: cleanPath)
    }

    /// Nil when the path is usable, otherwise why not.
    private var pathProblem: String? {
        guard cleanPath.hasPrefix("/") else { return "Enter an absolute path, for example ~/projects/my-app." }
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: cleanPath, isDirectory: &isDir) else {
            return "No folder at \(displayPath)."
        }
        return isDir.boolValue ? nil : "\(displayPath) is a file, not a folder."
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = true
        panel.prompt = "Choose"
        var isDir: ObjCBool = false
        if FileManager.default.fileExists(atPath: cleanPath, isDirectory: &isDir), isDir.boolValue {
            panel.directoryURL = URL(fileURLWithPath: cleanPath)
        }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        path = url.path.hasPrefix(home) ? "~" + url.path.dropFirst(home.count) : url.path
        runScan()
    }

    private func runScan() {
        guard duplicate == nil else { return }
        if let problem = pathProblem { scan = .message(problem); return }
        let directory = store.claudeDirectory(forProfile: profileID ?? context.profileID)
            .appendingPathComponent("projects").appendingPathComponent(Project.encodedClaudePath(cleanPath))
        scan = .scanning
        scanTask?.cancel()
        scanTask = Task {
            let found = await SessionScanner.shared.scan(directory: directory)
            guard !Task.isCancelled else { return }
            scan = .found(found)
        }
    }

    private func add() {
        guard duplicate == nil else { return }
        if let problem = pathProblem { scan = .message(problem); return }
        let target = profileID ?? context.profileID
        guard store.addProject(path: cleanPath, to: target) != nil else {
            scan = .message("This folder is already in a profile. Pick a different folder.")
            return
        }
        dismiss()
        guard target != context.profileID else { return }
        if store.profilesWithOpenWindow.contains(target) {
            openWindow(value: target)
        } else {
            context.profileID = target
        }
    }
}
