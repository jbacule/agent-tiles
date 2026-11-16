import AppKit
import SwiftTerm

/// Dropping files (from Finder or anywhere else) onto a terminal types their paths, shell-escaped and separated
/// by spaces, like Terminal.app. Dropped text or a web link is typed as is. It goes in as a paste, so Claude
/// Code treats a dropped image path as an attached image.
///
/// Only files, links and text are accepted here; tab and pane drags (`WorkspaceDrag`) pass through to the
/// pane's SwiftUI drop target.
enum TerminalFileDrop {
    static let types: [NSPasteboard.PasteboardType] = [.fileURL, .URL, .string]

    /// The text a drop types into the terminal, or nil when the pasteboard has nothing it takes.
    static func text(from pasteboard: NSPasteboard) -> String? {
        if pasteboard.types?.contains(NSPasteboard.PasteboardType(WorkspaceDrag.type.identifier)) == true { return nil }
        let options: [NSPasteboard.ReadingOptionKey: Any] = [.urlReadingFileURLsOnly: true]
        if let files = pasteboard.readObjects(forClasses: [NSURL.self], options: options) as? [URL], !files.isEmpty {
            return files.map { escape($0.path) }.joined(separator: " ") + " "
        }
        if let url = pasteboard.readObjects(forClasses: [NSURL.self])?.first as? URL {
            return url.absoluteString
        }
        if let string = pasteboard.string(forType: .string), !string.isEmpty { return string }
        return nil
    }

    /// Backslash-escapes characters the shell treats specially (`My File (1).png` → `My\ File\ \(1\).png`).
    /// A path with a newline is single-quoted instead, since a backslash-newline would join lines.
    static func escape(_ path: String) -> String {
        if path.contains("\n") || path.contains("\r") {
            return "'" + path.replacingOccurrences(of: "'", with: #"'\''"#) + "'"
        }
        let special = Set(" \t!\"#$&'()*,;<>=?[\\]^`{|}~")
        var out = ""
        for c in path {
            if special.contains(c) { out.append("\\") }
            out.append(c)
        }
        return out
    }
}

extension AgentTerminalView {
    /// Call once after init.
    func registerForFileDrops() {
        registerForDraggedTypes(TerminalFileDrop.types)
    }

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        TerminalFileDrop.text(from: sender.draggingPasteboard) == nil ? [] : .copy
    }

    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
        draggingEntered(sender)
    }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        guard let text = TerminalFileDrop.text(from: sender.draggingPasteboard) else { return false }
        window?.makeFirstResponder(self)
        pasteText(text)
        return true
    }

    /// Sends text as a paste: wrapped in bracketed-paste markers when the program asked for them (Claude Code
    /// and zsh do), so it is inserted rather than run line by line.
    func pasteText(_ text: String) {
        let bracketed = getTerminal().bracketedPasteMode
        if bracketed { send(txt: "\u{1B}[200~") }
        send(txt: text)
        if bracketed { send(txt: "\u{1B}[201~") }
    }
}
