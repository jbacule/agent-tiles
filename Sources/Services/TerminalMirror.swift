import Foundation
import SwiftTerm

/// Redraws a terminal elsewhere: `snapshot` turns its scrollback and screen into escape sequences that rebuild
/// them on a terminal of the same size (the iPhone's mirror). After that the mirror gets the program's output as is.
enum TerminalMirror {
    /// Scrollback lines sent when mirroring starts.
    static let maxLines = 1500

    static func snapshot(_ terminal: Terminal) -> Data {
        var out = "\u{1B}[0m\u{1B}[H\u{1B}[2J\u{1B}[3J"
        if terminal.isCurrentBufferAlternate { out += "\u{1B}[?1049h\u{1B}[H\u{1B}[2J" }
        if let range = lineRange(terminal) {
            let start = max(range.lowerBound, range.upperBound - maxLines)
            for row in start..<range.upperBound {
                guard let line = terminal.getScrollInvariantLine(row: row) else { continue }
                out += render(line, terminal: terminal)
                out += "\u{1B}[0m"
                if row < range.upperBound - 1 { out += "\r\n" }
            }
        }
        let buffer = terminal.buffer
        out += "\u{1B}[\(buffer.y + 1);\(buffer.x + 1)H"
        // Claude Code draws its own cursor; the shell's comes back when the shell shows it again.
        out += "\u{1B}[?25l"
        return Data(out.utf8)
    }

    /// Scroll-invariant rows that exist now. Old rows drop off the top as scrollback fills, so the first one is found by
    /// probing: the buffer always holds at least `rows` lines, so steps of `rows` can't jump over it.
    private static func lineRange(_ terminal: Terminal) -> Range<Int>? {
        let step = max(terminal.rows, 1)
        var probe = 0
        var tries = 0
        while terminal.getScrollInvariantLine(row: probe) == nil {
            probe += step
            tries += 1
            if tries > 2_000_000 { return nil }
        }
        // First row: the lowest valid one in (probe - step, probe].
        var lo = max(0, probe - step + 1), hi = probe
        while lo < hi {
            let mid = (lo + hi) / 2
            if terminal.getScrollInvariantLine(row: mid) != nil { hi = mid } else { lo = mid + 1 }
        }
        let first = lo
        // Last row: gallop up, then narrow down.
        var good = probe, jump = step
        while terminal.getScrollInvariantLine(row: good + jump) != nil { good += jump; jump *= 2 }
        var bad = good + jump
        while bad - good > 1 {
            let mid = (good + bad) / 2
            if terminal.getScrollInvariantLine(row: mid) != nil { good = mid } else { bad = mid }
        }
        return first..<(good + 1)
    }

    /// One line's text with its colors and styles, trailing blank cells left out.
    private static func render(_ line: BufferLine, terminal: Terminal) -> String {
        let cols = terminal.cols
        var last = -1
        for col in stride(from: cols - 1, through: 0, by: -1) {
            let cell = line[col]
            let ch = terminal.getCharacter(for: cell)
            if (ch != " " && ch != "\0") || cell.attribute.bg != .defaultColor
                || cell.attribute.style.contains(.inverse) {
                last = col
                break
            }
        }
        guard last >= 0 else { return "" }
        var out = ""
        var current: Attribute?
        for col in 0...last {
            let cell = line[col]
            if cell.width == 0 { continue }   // the right half of a wide character
            if cell.attribute != current {
                out += sgr(cell.attribute)
                current = cell.attribute
            }
            let ch = terminal.getCharacter(for: cell)
            out.append(ch == "\0" ? " " : ch)
        }
        return out
    }

    private static func sgr(_ a: Attribute) -> String {
        var codes = ["0"]
        let s = a.style
        if s.contains(.bold) { codes.append("1") }
        if s.contains(.dim) { codes.append("2") }
        if s.contains(.italic) { codes.append("3") }
        if s.contains(.underline) { codes.append("4") }
        if s.contains(.blink) { codes.append("5") }
        if s.contains(.inverse) { codes.append("7") }
        if s.contains(.invisible) { codes.append("8") }
        if s.contains(.crossedOut) { codes.append("9") }
        codes.append(color(a.fg, foreground: true))
        codes.append(color(a.bg, foreground: false))
        return "\u{1B}[" + codes.filter { !$0.isEmpty }.joined(separator: ";") + "m"
    }

    private static func color(_ c: Attribute.Color, foreground: Bool) -> String {
        switch c {
        case .ansi256(let code):
            if code < 8 { return String((foreground ? 30 : 40) + Int(code)) }
            if code < 16 { return String((foreground ? 90 : 100) + Int(code) - 8) }
            return (foreground ? "38;5;" : "48;5;") + String(code)
        case .trueColor(let r, let g, let b):
            return (foreground ? "38;2;" : "48;2;") + "\(r);\(g);\(b)"
        case .defaultColor, .defaultInvertedColor:
            return ""
        }
    }
}
