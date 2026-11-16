import Testing
@testable import Agent_Tiles_Dev

struct WorktreeDiffTests {
    @Test func sumsNumstatAndCountsUntrackedFiles() {
        let numstat = "12\t3\tSources/A.swift\n0\t40\tSources/Old.swift\n-\t-\tResources/icon.png\n"
        let stat = WorktreeDiffStat.parse(numstat: numstat, untracked: "notes.md\nTests/New.swift\n", base: "main")
        #expect(stat == WorktreeDiffStat(files: 5, added: 12, removed: 43, untracked: 2, base: "main"))
    }

    @Test func emptyOutputIsEmpty() {
        #expect(WorktreeDiffStat.parse(numstat: "", untracked: "", base: "main").isEmpty)
    }

    @Test func pathsWithTabsStayOneFile() {
        let stat = WorktreeDiffStat.parse(numstat: "1\t1\tdir/a\tb.txt", untracked: "", base: "main")
        #expect(stat.files == 1)
    }
}
