import Foundation

/// Answers Claude's `AskUserQuestion` in its terminal from answers picked elsewhere (the iPhone), pressing the keys
/// you would. Claude Code's question screen (checked against 2.1.336):
///
/// - One tab per question; each opens with the cursor on option 1. Below the options are "Type something" and,
///   for multi-select, a "Next"/"Submit" row.
/// - Single-select: a digit picks that option and moves on. The "Type something" digit opens a text field;
///   Return there takes the text and moves on.
/// - Multi-select: a digit ticks or unticks an option, and the cursor stays put. Typing on the "Type something" row
///   fills and ticks it (digits and Tab then go into the text). Return on the "Next"/"Submit" row moves on.
/// - At the end a review screen asks "1. Submit answers / 2. Cancel", except after a lone single-select question,
///   which is sent right away.
enum QuestionAnswerer {
    static let down = "\u{1b}[B"
    /// The question screen's footer, present while it waits for keys.
    static let screenMarker = "Enter to select"
    static let reviewMarker = "Submit answers"

    enum Failure: Error, Equatable {
        case mismatch
        case unanswered(Int)
        case badOption(Int)
    }

    /// The key presses for these answers, one chunk per step (sent with a pause between them).
    static func keys(for questions: [AgentQuestion], answers: [RemoteQuestionAnswer]) -> Result<[String], Failure> {
        guard !questions.isEmpty, questions.count == answers.count else { return .failure(.mismatch) }
        var steps: [String] = []
        for (i, (q, a)) in zip(questions, answers).enumerated() {
            let text = clean(a.text)
            let n = q.options.count
            guard a.options.allSatisfy({ (0..<n).contains($0) }), n < 9 else { return .failure(.badOption(i)) }
            if q.multiSelect {
                guard !a.options.isEmpty || text != nil else { return .failure(.unanswered(i)) }
                for o in Set(a.options).sorted() { steps.append(String(o + 1)) }
                if let text {
                    // From option 1 down to "Type something", type, then down to "Next"/"Submit".
                    steps += Array(repeating: down, count: n)
                    steps.append(text)
                    steps.append(down)
                } else {
                    steps += Array(repeating: down, count: n + 1)
                }
                steps.append("\r")
            } else if let text, a.options.isEmpty {
                steps.append(String(n + 1))
                steps.append(text)
                steps.append("\r")
            } else {
                guard a.options.count == 1 else { return .failure(.unanswered(i)) }
                steps.append(String(a.options[0] + 1))
            }
        }
        return .success(steps)
    }

    /// One line: Return would submit the field early.
    private static func clean(_ text: String?) -> String? {
        guard let text else { return nil }
        let line = text.components(separatedBy: .newlines).joined(separator: " ")
            .filter { !$0.isASCII || $0.asciiValue! >= 0x20 }
            .trimmingCharacters(in: .whitespaces)
        return line.isEmpty ? nil : line
    }

    @MainActor private static var running: Set<UUID> = []

    /// Presses the keys for the answers in the agent's terminal, then submits on the review screen.
    /// Returns an error message, or nil once it has started.
    @MainActor
    static func answer(_ answers: [RemoteQuestionAnswer], for terminalID: UUID, store: AppStore) -> String? {
        guard let t = store.terminals[terminalID], t.isAgent else { return "That agent has stopped." }
        guard t.state == .needsYou, let questions = t.pendingPermission?.questions else {
            return "The agent isn't asking questions anymore."
        }
        guard !questions.isEmpty else { return "Answer these in the terminal." }
        guard !running.contains(terminalID) else { return "Already sending your answers." }
        guard let backend = store.backend, backend.screenText(terminalID)?.contains(screenMarker) == true else {
            return "The questions aren't showing in the terminal. Answer them there."
        }
        let steps: [String]
        switch keys(for: questions, answers: answers) {
        case .success(let s): steps = s
        case .failure(.mismatch): return "The questions changed. Try again."
        case .failure(.unanswered(let i)), .failure(.badOption(let i)):
            return "Answer question \(i + 1) first."
        }
        running.insert(terminalID)
        Task { @MainActor in
            defer { running.remove(terminalID) }
            for step in steps {
                guard store.terminals[terminalID] != nil else { return }
                backend.send(step, to: terminalID)
                try? await Task.sleep(for: .milliseconds(250))
            }
            // The review screen, unless the answers were sent already.
            for _ in 0..<8 {
                try? await Task.sleep(for: .milliseconds(250))
                guard let screen = backend.screenText(terminalID) else { return }
                if screen.contains(reviewMarker) {
                    backend.send("1", to: terminalID)
                    return
                }
                if !screen.contains(screenMarker) { return }
            }
        }
        return nil
    }
}
