import Foundation

/// Reads a folder's current git branch straight from `.git/HEAD` (no `git` process).
enum GitBranchReader {
    /// The branch name, a short commit hash when detached, or nil when the folder is not a git checkout.
    static func currentBranch(at path: String) -> String? {
        guard let headURL = headFile(for: path),
              let raw = try? String(contentsOf: headURL, encoding: .utf8) else { return nil }
        let head = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if head.hasPrefix("ref:") {
            let ref = head.dropFirst(4).trimmingCharacters(in: .whitespaces)
            let prefix = "refs/heads/"
            return ref.hasPrefix(prefix) ? String(ref.dropFirst(prefix.count)) : ref
        }
        return head.isEmpty ? nil : String(head.prefix(7))
    }

    /// `.git` is a directory in a normal checkout, or a file (`gitdir: <path>`) in a worktree or submodule.
    private static func headFile(for path: String) -> URL? {
        let dotGit = URL(fileURLWithPath: path).appendingPathComponent(".git")
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: dotGit.path, isDirectory: &isDir) else { return nil }
        if isDir.boolValue { return dotGit.appendingPathComponent("HEAD") }

        guard let text = try? String(contentsOf: dotGit, encoding: .utf8),
              let line = text.split(whereSeparator: \.isNewline).first(where: { $0.hasPrefix("gitdir:") })
        else { return nil }
        let gitDir = line.dropFirst("gitdir:".count).trimmingCharacters(in: .whitespaces)
        let base = gitDir.hasPrefix("/")
            ? URL(fileURLWithPath: gitDir)
            : URL(fileURLWithPath: path).appendingPathComponent(gitDir).standardizedFileURL
        return base.appendingPathComponent("HEAD")
    }
}
