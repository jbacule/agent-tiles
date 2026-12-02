import Foundation
import SwiftTerm

/// Claude Code's suggested next prompt: the dimmed text it shows in an empty prompt box after a turn
/// (`❯ In one sentence, what does scripts/install.sh do?`). It isn't in the transcript, so it's read from the
/// terminal screen. Text you typed into the box is drawn normally, so a box with any of it has no suggestion.
enum PromptSuggestion {
    static func read(_ terminal: Terminal) -> String? {
        guard let row = promptRow(terminal) else { return nil }
        var parts: [String] = []
        // The suggestion can wrap onto the lines under `❯`, up to the box's bottom rule.
        for r in row..<terminal.rows {
            guard let line = terminal.getLine(row: r) else { break }
            if r > row, isRule(line, terminal) { break }
            guard let part = dimText(line, terminal, from: r == row ? 2 : 0) else { return nil }
            if !part.isEmpty { parts.append(part) }
        }
        let text = parts.joined(separator: " ").trimmingCharacters(in: .whitespaces)
        return text.isEmpty ? nil : text
    }

    /// The prompt box's `❯` line: the lowest one right under a rule line.
    private static func promptRow(_ terminal: Terminal) -> Int? {
        for row in stride(from: terminal.rows - 1, through: 1, by: -1) {
            guard let line = terminal.getLine(row: row), let above = terminal.getLine(row: row - 1),
                  terminal.getCharacter(for: line[0]) == "❯", isRule(above, terminal) else { continue }
            return row
        }
        return nil
    }

    private static func isRule(_ line: BufferLine, _ terminal: Terminal) -> Bool {
        terminal.cols > 4 && (0..<4).allSatisfy { terminal.getCharacter(for: line[$0]) == "─" }
    }

    /// The line's text from `start` when all of it is dimmed; nil when any of it isn't (typed text).
    private static func dimText(_ line: BufferLine, _ terminal: Terminal, from start: Int) -> String? {
        var text = ""
        for col in start..<terminal.cols {
            let cell = line[col]
            if cell.width == 0 { continue }
            let ch = terminal.getCharacter(for: cell)
            if ch == "\0" || ch == " " {
                text.append(" ")
                continue
            }
            guard cell.attribute.style.contains(.dim) else { return nil }
            text.append(ch)
        }
        return text.trimmingCharacters(in: .whitespaces)
    }
}
