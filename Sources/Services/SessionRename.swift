import Foundation

/// Renames a Claude session the way Claude Code's `/rename` does: by appending a `custom-title` record to its
/// transcript, so the new name also shows in `claude --resume` and in other apps that read the transcripts.
enum SessionRename {
    struct Failure: Error { let message: String }

    /// The record appended to the transcript (one JSON line).
    static func record(title: String, sessionID: String) -> Data? {
        let object: [String: Any] = ["type": "custom-title", "customTitle": title, "sessionId": sessionID]
        guard var data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]) else { return nil }
        data.append(0x0A)
        return data
    }

    /// `<account>/projects/<folder>/<sessionID>.jsonl`, searched across the account's project folders.
    static func transcript(sessionID: String, accountDirectory: URL) -> URL? {
        let root = accountDirectory.appendingPathComponent("projects", isDirectory: true)
        let fm = FileManager.default
        guard let folders = try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) else { return nil }
        for folder in folders {
            let url = folder.appendingPathComponent(sessionID + ".jsonl")
            if fm.fileExists(atPath: url.path) { return url }
        }
        return nil
    }

    /// Appends the record with a single `O_APPEND` write, so it never interleaves with Claude's own lines.
    static func append(_ record: Data, to url: URL) -> Result<Void, Failure> {
        // A transcript always ends a line before the next one starts; anything else means Claude is mid-write.
        if let handle = try? FileHandle(forReadingFrom: url) {
            defer { try? handle.close() }
            if let end = try? handle.seekToEnd(), end > 0 {
                try? handle.seek(toOffset: end - 1)
                if handle.readData(ofLength: 1) != Data([0x0A]) {
                    return .failure(Failure(message: "Claude is writing to this session. Try again in a moment."))
                }
            }
        }
        let fd = open(url.path, O_WRONLY | O_APPEND)
        guard fd >= 0 else { return .failure(Failure(message: "Couldn’t open the session’s transcript.")) }
        defer { close(fd) }
        let written = record.withUnsafeBytes { write(fd, $0.baseAddress, record.count) }
        return written == record.count ? .success(()) : .failure(Failure(message: "Couldn’t save the new name."))
    }
}

extension AppStore {
    /// Renames the session in its transcript and in the sidebar right away (the folder watcher confirms it).
    func renameSession(_ session: ClaudeSession, to newTitle: String) -> Result<Void, SessionRename.Failure> {
        let title = newTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty, title != session.title else { return .success(()) }
        guard let project = project(session.projectID) else { return .failure(.init(message: "The project was removed.")) }
        guard let url = SessionRename.transcript(sessionID: session.id,
                                                 accountDirectory: claudeDirectory(forProject: project)),
              let record = SessionRename.record(title: title, sessionID: session.id)
        else { return .failure(.init(message: "Couldn’t find this session’s transcript.")) }
        let result = SessionRename.append(record, to: url)
        if case .success = result {
            if let i = sessions.firstIndex(where: { $0.id == session.id }) { sessions[i].title = title }
            for t in terminals.values where t.claudeSessionID == session.id { t.title = title }
        }
        return result
    }
}
