import Testing
@testable import Agent_Tiles_Dev

/// Screen-reading fallback for terminals without hook events. Fixtures are trimmed copies of what Claude Code
/// draws; when Claude Code changes its UI, add the new screen here first.
@MainActor
struct AgentOutputHeuristicsTests {
    typealias H = AgentOutputHeuristics

    // MARK: ANSI stripping

    @Test func stripsColorsCursorMovesAndTitles() {
        let raw = "\u{1B}]0;✳ Claude\u{07}\u{1B}[1;32mDone\u{1B}[0m\u{1B}[3Cnext\u{1B}[?25l"
        #expect(H.stripANSI(raw) == "Done next")
    }

    @Test func cursorForwardBecomesASpace() {
        #expect(H.stripANSI("esc\u{1B}[1Cto\u{1B}[1Cinterrupt") == "esc to interrupt")
    }

    @Test func keepsPlainText() {
        #expect(H.stripANSI("plain text ✻ ok") == "plain text ✻ ok")
    }

    // MARK: Claude detection

    @Test(arguments: ["? for shortcuts", "⏵⏵ accept edits on (shift+tab to cycle)", "✻ Thinking… (esc to interrupt)",
                      "╭ Claude Code v2.1.0"])
    func recognisesClaudeUI(_ text: String) {
        #expect(H.looksLikeClaude(text))
    }

    @Test func ignoresPlainShellOutput() {
        #expect(!H.looksLikeClaude("~/projects main ❯ ls\nREADME.md Sources"))
    }

    // MARK: Permission prompts

    static let bashPrompt = """
    ╭──────────────────────────────────────────╮
    │ Bash command                             │
    │                                          │
    │   git push origin main                   │
    │   Push the branch                        │
    │                                          │
    │ Do you want to proceed?                  │
    │ ❯ 1. Yes                                 │
    │   2. Yes, and don't ask again            │
    │   3. No, and tell Claude what to do      │
    ╰──────────────────────────────────────────╯
    """

    @Test func bashPromptSummarisesTheCommand() throws {
        let p = try #require(H.permissionPrompt(newText: Self.bashPrompt, context: Self.bashPrompt))
        #expect(p.summary == "Bash(git push origin main)")
        #expect(p.message == "Do you want to proceed?")
        #expect(!p.isQuestion)
    }

    @Test func editPromptSummarisesTheFile() throws {
        let screen = """
        Edit file
          Sources/App/AgentTilesApp.swift
        Do you want to make this edit to AgentTilesApp.swift?
        ❯ 1. Yes
          2. Yes, allow all edits during this session
          3. No
        """
        let p = try #require(H.permissionPrompt(newText: screen, context: screen))
        #expect(p.summary == "Edit(Sources/App/AgentTilesApp.swift)")
    }

    @Test func numberedChoicesAloneCountAsAPrompt() throws {
        let screen = "❯ 1. Yes\n  2. No"
        let p = try #require(H.permissionPrompt(newText: screen, context: screen))
        #expect(p.summary == "Permission prompt")
    }

    @Test func askUserQuestionIsAQuestionNotAPermission() throws {
        let screen = """
        ☐ Approach
        Which approach should we take?
        ❯ 1. Yes, refactor first
          2. Ship as is
          3. Type something.
        Enter to select · Tab/Arrow keys to navigate · Esc to cancel
        """
        let p = try #require(H.permissionPrompt(newText: screen, context: screen))
        #expect(p.isQuestion)
        #expect(p.summary == "Claude has questions for you")
    }

    /// Claude Code 2.x asks before it opens a folder it hasn't been trusted with (trimmed screen).
    static let trustScreen = """
    Accessing workspace:
    /Users/me/projects/sample/duet-git-test/.claude/worktrees/create-file-task-test-3f57
    Quick safety check: Is this a project you created or one you trust? (Like your own code, a well-known open \
    source project, or work from your team). If not, take a moment to review what's in this folder first.
    Claude Code'll be able to read, edit, and execute files here.
    This folder is part of the repository at:
    /Users/me/projects/sample/duet-git-test
    Saying yes trusts that whole repository, including anything added there later, and its settings can run commands.
    ❯ No, exit
      Yes, I trust this folder and its repository
    enter to confirm · esc to cancel
    """

    @Test func folderTrustScreenNeedsYou() throws {
        #expect(H.isTrustPrompt(Self.trustScreen))
        let p = try #require(H.trustPrompt)
        #expect(p.questions?.isEmpty == true)
        #expect(p.summary == "Claude asks whether to trust this folder")
    }

    @Test func folderTrustScreenDrawnWithCursorMovesNeedsYou() {
        let drawn = "Accessing\u{1B}[1Cworkspace:\u{1B}[2;1HYes,\u{1B}[1CI\u{1B}[1Ctrust\u{1B}[3;5Hthis\u{1B}[1Cfolder"
        #expect(H.isTrustPrompt(H.stripANSI(drawn)))
        #expect(H.isTrustPrompt("Accessingworkspace: Yes, I trustthisfolder"))
    }

    @Test func trustWordsInOrdinaryOutputAreNotTheScreen() {
        #expect(!H.isTrustPrompt("I trust this folder is fine. Do you trust me?"))
        #expect(!H.isTrustPrompt("enter to confirm · esc to cancel"))
    }

    @Test func ordinaryOutputIsNotAPrompt() {
        let screen = "⏺ Updated 3 files\n  1. Theme.swift\n  2. ProjectsSection.swift"
        #expect(H.permissionPrompt(newText: screen, context: screen) == nil)
    }

    @Test func longCommandsAreClipped() throws {
        let long = String(repeating: "x", count: 300)
        let screen = "Bash command\n  \(long)\nDo you want to proceed?\n❯ 1. Yes\n  2. No"
        let p = try #require(H.permissionPrompt(newText: screen, context: screen))
        #expect(p.summary.count == "Bash()".count + 160)
        #expect(p.summary.hasSuffix("…)"))
    }

    // MARK: Heads-up notes

    @Test func readsAHeadsUpNoteOnOneLine() throws {
        let screen = """
        ✦ Heads up · Customers on the free plan
          hit rate limits sooner.   1: Learn more  2: Knew this already  0: Dismiss
        """
        let (tag, note) = try #require(H.headsUp(in: screen))
        #expect(tag == "Heads up")
        #expect(note == "Customers on the free plan hit rate limits sooner.")
    }

    @Test func incompleteHeadsUpIsIgnored() {
        #expect(H.headsUp(in: "✦ Heads up · Customers on the free plan") == nil)
    }

    // MARK: Activity line

    @Test func lastMeaningfulLineSkipsChrome() {
        let screen = """
        ⏺ Running the test suite
        ╰──────────────╯
        ✻ Thinking… (esc to interrupt)
        >
        ? for shortcuts
        """
        #expect(H.lastMeaningfulLine(screen) == "Running the test suite")
    }

    @Test func lastMeaningfulLineIsNilForChromeOnly() {
        #expect(H.lastMeaningfulLine("╭────╮\n│    │\n╰────╯") == nil)
    }
}
