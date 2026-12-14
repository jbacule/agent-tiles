import Foundation

/// Strips secrets and personal data from text before it leaves the Mac for Claude Duet. Every remote result
/// that carries text from Claude, git or a project goes through `redact`.
enum DuetRedactor {
    struct Output: Equatable {
        var text: String
        /// How many values were replaced (logged in the audit log; the values never are).
        var count: Int
    }

    private struct Pattern {
        let regex: NSRegularExpression
        let replacement: String
        init(_ pattern: String, _ replacement: String, options: NSRegularExpression.Options = []) {
            // Patterns are constants; a typo should fail loudly in tests, not silently pass text through.
            regex = try! NSRegularExpression(pattern: pattern, options: options)
            self.replacement = replacement
        }
    }

    private static let base: [Pattern] = [
        // Private keys (whole PEM blocks).
        Pattern(#"-----BEGIN [A-Z ]*PRIVATE KEY-----[\s\S]*?-----END [A-Z ]*PRIVATE KEY-----"#, "[private key]"),
        // Bearer tokens and Authorization headers.
        Pattern(#"(?i)\b(bearer|authorization:)\s+[A-Za-z0-9._~+/=-]{8,}"#, "$1 [token]"),
        // JWTs.
        Pattern(#"\beyJ[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{8,}\b"#, "[token]"),
        // API keys by prefix: Anthropic/OpenAI, GitHub, Slack, Stripe, Google, npm.
        Pattern(#"\bsk-[A-Za-z0-9_-]{16,}"#, "[key]"),
        Pattern(#"\b(gh[pousr]_[A-Za-z0-9]{20,}|github_pat_[A-Za-z0-9_]{20,})\b"#, "[key]"),
        Pattern(#"\bxox[abprs]-[A-Za-z0-9-]{10,}"#, "[key]"),
        Pattern(#"\b[rsp]k_(live|test)_[A-Za-z0-9]{16,}\b"#, "[key]"),
        Pattern(#"\bAIza[0-9A-Za-z_-]{30,}\b"#, "[key]"),
        Pattern(#"\bnpm_[A-Za-z0-9]{30,}\b"#, "[key]"),
        // AWS access key ids, and secrets assigned to a key-like name.
        Pattern(#"\b(AKIA|ASIA)[0-9A-Z]{16}\b"#, "[key]"),
        Pattern(#"(?i)\b([A-Z0-9_]*(secret|password|passwd|token|api_?key)[A-Z0-9_]*)\s*[:=]\s*["']?[^\s"']{6,}"#, "$1=[redacted]"),
        // Emails.
        Pattern(#"\b[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}\b"#, "[email]"),
        // Phone numbers (+1 555 123 4567, (555) 123-4567, 555-123-4567).
        Pattern(#"(?<!\w|\d\.)(\+?\d{1,3}[\s.-]?)?\(?\d{3}\)?[\s.-]\d{3}[\s.-]\d{4}(?!\w|\.\d)"#, "[phone]"),
        // SSN shapes.
        Pattern(#"\b\d{3}-\d{2}-\d{4}\b"#, "[id]"),
        // Long numbers that look like MRNs, account or card numbers (8+ digits, optionally grouped).
        Pattern(#"(?<!\w|\d\.)\d(?:[\s-]?\d){7,}(?!\w|\.\d)"#, "[number]"),
    ]

    private static let strict: [Pattern] = [
        // Any 6+ digit number.
        Pattern(#"(?<!\w|\d\.)\d{6,}(?!\w|\.\d)"#, "[number]"),
        // URLs with query strings (ids and tokens often ride in them).
        Pattern(#"\bhttps?://[^\s?#]+\?[^\s)]+"#, "[url]"),
        // Dates of birth and other dates written out (2024-01-31, 01/31/2024).
        Pattern(#"\b(\d{4}-\d{2}-\d{2}|\d{1,2}/\d{1,2}/\d{2,4})\b"#, "[date]"),
    ]

    private static let fencedCode = try! NSRegularExpression(pattern: "```[\\s\\S]*?(```|$)")

    /// `dropCode` removes fenced code blocks (summary mode); `strict` adds the stricter patterns (GUSI).
    static func redact(_ text: String, dropCode: Bool = false, strict isStrict: Bool = false) -> Output {
        var s = text
        var count = 0
        func apply(_ regex: NSRegularExpression, _ template: String) {
            let range = NSRange(s.startIndex..., in: s)
            let n = regex.numberOfMatches(in: s, range: range)
            guard n > 0 else { return }
            count += n
            s = regex.stringByReplacingMatches(in: s, range: range, withTemplate: template)
        }
        if dropCode { apply(fencedCode, "[code removed]") }
        for p in base { apply(p.regex, p.replacement) }
        if isStrict { for p in strict { apply(p.regex, p.replacement) } }
        return Output(text: s, count: count)
    }

    /// The text inside the last `<duet-summary>…</duet-summary>` block, if Claude wrote one.
    static func summaryBlock(in reply: String) -> String? {
        guard let open = reply.range(of: "<duet-summary>", options: .backwards) else { return nil }
        let rest = reply[open.upperBound...]
        let body = rest.range(of: "</duet-summary>").map { rest[..<$0.lowerBound] } ?? rest
        let text = body.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : String(text.prefix(1500))
    }
}
