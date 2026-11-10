import Foundation

/// Paths and the hook script Agent Tiles uses to receive Claude Code hook events.
///
/// Flow: every terminal is started with `AGENT_TILES_TERMINAL_ID`. Claude Code runs our hook script for each
/// registered event; the script writes the hook JSON plus the terminal id into `events/` (temp file, then rename).
/// `HookEventWatcher` picks the files up in order, hands them to `AgentMonitoring`, and deletes them.
enum HookPaths {
    static var supportDirectory: URL { AppPaths.supportDirectory }
    static var hooksDirectory: URL { supportDirectory.appendingPathComponent("hooks", isDirectory: true) }
    static var eventsDirectory: URL { supportDirectory.appendingPathComponent("events", isDirectory: true) }
    static var scriptURL: URL { hooksDirectory.appendingPathComponent("agent-tiles-hook") }

    /// Marker used to recognise this build's entries in `~/.claude/settings.json`. The Dev build's
    /// (`AgentTiles-Dev/hooks/…`) doesn't contain the installed app's, so each manages only its own.
    static var marker: String { AppPaths.folderName + "/hooks/agent-tiles-hook" }

    /// Shell command registered in settings.json. Quoted because the path contains a space; `|| true` keeps
    /// Claude unaffected if the app (and script) is removed.
    static var hookCommand: String {
        "'\(scriptURL.path.replacingOccurrences(of: "'", with: "'\\''"))' 2>/dev/null || true"
    }

    /// The hook script. Never prints to stdout, never blocks for long, always exits 0.
    /// Both the installed app's and the Dev build's scripts run for every hook; each one only forwards events
    /// from terminals its own app started (`AGENT_TILES_APP`; terminals started before it existed count as
    /// the installed app's).
    static var script: String { #"""
    #!/bin/sh
    # Agent Tiles hook: forwards Claude Code hook events to the Agent Tiles app.
    # Installed by Agent Tiles. Safe to delete; remove the entries from ~/.claude/settings.json too.
    exec >/dev/null 2>&1
    [ -n "${AGENT_TILES_TERMINAL_ID-}" ] || exit 0
    [ "${AGENT_TILES_APP:-AgentTiles}" = "\#(AppPaths.folderName)" ] || exit 0
    dir="$HOME/Library/Application Support/\#(AppPaths.folderName)/events"
    mkdir -p "$dir" || exit 0
    name="$(date +%s)-$$-${RANDOM:-0}$(od -An -N4 -tu4 /dev/urandom 2>/dev/null | tr -d ' \n')"
    tmp="$dir/.tmp-$name"
    {
      printf 'AGENT_TILES_TERMINAL_ID=%s\n' "$AGENT_TILES_TERMINAL_ID"
      cat
    } > "$tmp" || { rm -f "$tmp"; exit 0; }
    mv -f "$tmp" "$dir/$name.event" || rm -f "$tmp"
    exit 0
    """# }

    /// Write (or refresh) the hook script and make it executable.
    static func writeScript() {
        let fm = FileManager.default
        try? fm.createDirectory(at: hooksDirectory, withIntermediateDirectories: true)
        try? fm.createDirectory(at: eventsDirectory, withIntermediateDirectories: true)
        let data = Data((script + "\n").utf8)
        if (try? Data(contentsOf: scriptURL)) != data {
            try? data.write(to: scriptURL, options: .atomic)
        }
        try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: scriptURL.path)
    }
}

/// A parsed hook event file.
struct HookEvent {
    var terminalID: UUID
    var name: String
    var payload: [String: Any]

    var sessionID: String? { payload["session_id"] as? String }
    func string(_ key: String) -> String? { payload[key] as? String }

    /// File format: first line `AGENT_TILES_TERMINAL_ID=<uuid>`, then the hook JSON from stdin.
    static func parse(_ data: Data) -> HookEvent? {
        guard let nl = data.firstIndex(of: UInt8(ascii: "\n")) else { return nil }
        let header = String(decoding: data[data.startIndex..<nl], as: UTF8.self)
        let prefix = "AGENT_TILES_TERMINAL_ID="
        guard header.hasPrefix(prefix),
              let id = UUID(uuidString: header.dropFirst(prefix.count).trimmingCharacters(in: .whitespaces))
        else { return nil }
        let body = data[data.index(after: nl)...]
        let json = (try? JSONSerialization.jsonObject(with: Data(body))) as? [String: Any] ?? [:]
        let name = json["hook_event_name"] as? String ?? ""
        return HookEvent(terminalID: id, name: name, payload: json)
    }
}

/// Watches the events directory (DispatchSource + timer fallback) and delivers events in order on the main queue.
final class HookEventWatcher {
    private let directory: URL
    private let handler: (HookEvent) -> Void
    private var source: DispatchSourceFileSystemObject?
    private var timer: Timer?
    private let queue = DispatchQueue(label: "AgentTiles.HookEventWatcher")
    private var scanScheduled = false

    init(directory: URL, handler: @escaping (HookEvent) -> Void) {
        self.directory = directory
        self.handler = handler
    }

    func start() {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        // Drop stale events left from a previous run; their terminals no longer exist.
        queue.async { [weak self] in self?.scan(discard: true) }

        let fd = open(directory.path, O_EVTONLY)
        if fd >= 0 {
            let src = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .rename], queue: queue)
            src.setEventHandler { [weak self] in self?.scheduleScan() }
            src.setCancelHandler { close(fd) }
            src.resume()
            source = src
        }
        // Fallback in case a filesystem event is missed.
        let t = Timer(timeInterval: 1.5, repeats: true) { [weak self] _ in
            self?.queue.async { self?.scheduleScan() }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    private func scheduleScan() {
        guard !scanScheduled else { return }
        scanScheduled = true
        queue.asyncAfter(deadline: .now() + 0.03) { [weak self] in
            self?.scanScheduled = false
            self?.scan(discard: false)
        }
    }

    private func scan(discard: Bool) {
        let fm = FileManager.default
        let keys: [URLResourceKey] = [.creationDateKey]
        guard let urls = try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: keys,
                                                     options: [.skipsHiddenFiles]) else { return }
        let keySet = Set(keys)
        var files: [(url: URL, date: Date)] = []
        for url in urls where url.pathExtension == "event" {
            let date: Date = (try? url.resourceValues(forKeys: keySet))?.creationDate ?? .distantPast
            files.append((url, date))
        }
        files.sort { a, b in
            if a.date != b.date { return a.date < b.date }
            return a.url.lastPathComponent < b.url.lastPathComponent
        }

        var events: [HookEvent] = []
        for (url, _) in files {
            if !discard, let data = try? Data(contentsOf: url), let event = HookEvent.parse(data) {
                events.append(event)
            }
            try? fm.removeItem(at: url)
        }
        // Remove abandoned temp files (older than a minute).
        if let all = try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: keys) {
            for url in all where url.lastPathComponent.hasPrefix(".tmp-") {
                if let d = try? url.resourceValues(forKeys: Set(keys)).creationDate, d < Date(timeIntervalSinceNow: -60) {
                    try? fm.removeItem(at: url)
                }
            }
        }
        guard !events.isEmpty else { return }
        DispatchQueue.main.async { [handler] in events.forEach(handler) }
    }
}
