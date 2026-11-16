import AppKit
import Testing
@testable import Agent_Tiles_Dev

@MainActor
struct TerminalFileDropTests {
    @Test func plainPathsAreUnchanged() {
        #expect(TerminalFileDrop.escape("/Users/me/app/Sources/main.swift") == "/Users/me/app/Sources/main.swift")
    }

    @Test func escapesSpacesAndShellCharacters() {
        #expect(TerminalFileDrop.escape("/Users/me/My File (1).png") == #"/Users/me/My\ File\ \(1\).png"#)
        #expect(TerminalFileDrop.escape("/tmp/it's $HOME & more") == #"/tmp/it\'s\ \$HOME\ \&\ more"#)
    }

    @Test func pathsWithNewlinesAreSingleQuoted() {
        #expect(TerminalFileDrop.escape("/tmp/a\nb's") == #"'/tmp/a"# + "\n" + #"b'\''s'"#)
    }

    @Test func filesBecomeSpaceSeparatedPathsWithATrailingSpace() {
        let pb = NSPasteboard(name: NSPasteboard.Name("agent-tiles-test-\(UUID().uuidString)"))
        pb.clearContents()
        pb.writeObjects([URL(fileURLWithPath: "/tmp/a b.txt") as NSURL, URL(fileURLWithPath: "/tmp/c.png") as NSURL])
        #expect(TerminalFileDrop.text(from: pb) == #"/tmp/a\ b.txt /tmp/c.png "#)
        pb.releaseGlobally()
    }

    @Test func textIsTypedAsIs() {
        let pb = NSPasteboard(name: NSPasteboard.Name("agent-tiles-test-\(UUID().uuidString)"))
        pb.clearContents()
        pb.setString("echo hi", forType: .string)
        #expect(TerminalFileDrop.text(from: pb) == "echo hi")
        pb.releaseGlobally()
    }
}
