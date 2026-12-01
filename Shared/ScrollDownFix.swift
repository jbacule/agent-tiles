/// Works around a SwiftTerm 1.11 bug that garbled Claude Code's fullscreen view while scrolling.
///
/// Claude Code scrolls its transcript with a scroll region and SU/SD (`CSI n S` / `CSI n T`). SwiftTerm's SD
/// always shifts only the columns between the left and right margins, even when left/right margin mode
/// (DECLRMM) is off. The alternate screen's right margin starts at column 0 and is never set, so SD moved a
/// single column and left every other cell in place: scrolling back up showed stale lines mixed with new ones,
/// or a mostly blank screen. (Fixed upstream in SwiftTerm 1.14, which needs the Metal toolchain to build.)
///
/// This splits terminal output just before each SD so the view can reset the current screen's margins to the
/// full width first. Margins only matter while DECLRMM is on, so it tracks that mode and leaves margins a
/// program set itself alone.
struct ScrollDownFix {
    enum Piece: Equatable {
        case bytes(ArraySlice<UInt8>)
        /// Set the current buffer's margins to 0 and cols-1 before feeding the next bytes.
        case resetMargins
    }

    /// The start of an escape sequence cut off at the end of the last chunk.
    private var carry: [UInt8] = []
    /// DECLRMM (`CSI ? 69 h`), as last set by the program.
    private(set) var marginModeOn = false

    private static let esc: UInt8 = 0x1B
    /// Longest cut-off sequence held back; anything longer can't be a plain SD.
    private static let maxCarry = 32

    mutating func split(_ slice: ArraySlice<UInt8>) -> [Piece] {
        if carry.isEmpty, !slice.contains(Self.esc) { return [.bytes(slice)] }
        let bytes: ArraySlice<UInt8> = carry.isEmpty ? slice : ArraySlice(carry + slice)
        carry = []

        var pieces: [Piece] = []
        var pieceStart = bytes.startIndex
        var i = bytes.startIndex
        while let e = bytes[i...].firstIndex(of: Self.esc) {
            switch scan(bytes, at: e) {
            case .incomplete:
                if bytes.endIndex - e <= Self.maxCarry {
                    carry = Array(bytes[e...])
                    if pieceStart < e { pieces.append(.bytes(bytes[pieceStart..<e])) }
                    return pieces
                }
                i = e + 1
            case .scrollDown(let end):
                if !marginModeOn {
                    if pieceStart < e { pieces.append(.bytes(bytes[pieceStart..<e])) }
                    pieces.append(.resetMargins)
                    pieceStart = e
                }
                i = end
            case .other(let end):
                i = end
            }
            if i >= bytes.endIndex { break }
        }
        if pieceStart < bytes.endIndex { pieces.append(.bytes(bytes[pieceStart...])) }
        return pieces
    }

    private enum Scan {
        case incomplete
        /// `CSI Ps T` with at most one numeric parameter; `end` is just past the final byte.
        case scrollDown(end: Int)
        case other(end: Int)
    }

    /// Reads the escape sequence starting at `start` (an ESC), noting DECLRMM and RIS on the way.
    private mutating func scan(_ b: ArraySlice<UInt8>, at start: Int) -> Scan {
        var i = start + 1
        guard i < b.endIndex else { return .incomplete }
        if b[i] == UInt8(ascii: "c") { marginModeOn = false; return .other(end: i + 1) }   // RIS
        guard b[i] == UInt8(ascii: "[") else { return .other(end: i) }
        i += 1
        var privateMarker: UInt8?
        if i < b.endIndex, (0x3C...0x3F).contains(b[i]) { privateMarker = b[i]; i += 1 }
        var params: [Int] = []
        var current: Int?
        var other = false
        while i < b.endIndex {
            let c = b[i]
            switch c {
            case UInt8(ascii: "0")...UInt8(ascii: "9"):
                current = min((current ?? 0) * 10 + Int(c - UInt8(ascii: "0")), 99_999)
            case UInt8(ascii: ";"):
                params.append(current ?? 0); current = nil
            case 0x20...0x2F, UInt8(ascii: ":"), 0x3C...0x3F:
                other = true   // intermediates or sub-parameters: not a sequence we act on
            case 0x40...0x7E:
                if let current { params.append(current) }
                if !other, privateMarker == UInt8(ascii: "?"), c == UInt8(ascii: "h") || c == UInt8(ascii: "l"),
                   params.contains(69) {
                    marginModeOn = c == UInt8(ascii: "h")
                }
                if !other, privateMarker == nil, c == UInt8(ascii: "T"), params.count <= 1 {
                    return .scrollDown(end: i + 1)
                }
                return .other(end: i + 1)
            default:
                return .other(end: i)   // a control byte or ESC cuts the sequence off
            }
            i += 1
        }
        return .incomplete
    }
}
