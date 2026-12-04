import Foundation
import Testing
@testable import Agent_Tiles_Dev

/// The keys pressed to answer `AskUserQuestion` from the phone. Sequences were checked against Claude Code 2.1.336.
@MainActor
struct QuestionAnswererTests {
    private let down = QuestionAnswerer.down
    private let color = AgentQuestion(header: "Color", question: "Pick a color?", options: ["Red", "Green", "Blue"],
                                      multiSelect: false)
    private let fruits = AgentQuestion(header: "Fruits", question: "Pick fruits?", options: ["Apple", "Pear", "Plum"],
                                       multiSelect: true)

    private func keys(_ qs: [AgentQuestion], _ answers: [RemoteQuestionAnswer]) -> [String]? {
        try? QuestionAnswerer.keys(for: qs, answers: answers).get()
    }

    @Test func singleSelectPressesTheOptionsDigit() {
        #expect(keys([color], [.init(options: [1])]) == ["2"])
    }

    @Test func singleSelectTextUsesTypeSomething() {
        #expect(keys([color], [.init(options: [], text: " hot\npink ")]) == ["4", "hot pink", "\r"])
    }

    @Test func multiSelectTicksThenGoesToNext() {
        #expect(keys([fruits], [.init(options: [2, 0])]) == ["1", "3", down, down, down, down, "\r"])
    }

    @Test func multiSelectTextIsTypedOnItsRow() {
        #expect(keys([fruits], [.init(options: [0], text: "kiwi")])
            == ["1", down, down, down, "kiwi", down, "\r"])
    }

    @Test func answersEachQuestionInOrder() {
        #expect(keys([color, fruits], [.init(options: [2]), .init(options: [1])])
            == ["3", "2", down, down, down, down, "\r"])
    }

    @Test func rejectsMissingOrBadAnswers() {
        #expect(keys([color, fruits], [.init(options: [0])]) == nil)
        #expect(keys([color], [.init(options: [])]) == nil)
        #expect(keys([color], [.init(options: [0, 1])]) == nil)
        #expect(keys([color], [.init(options: [3])]) == nil)
        #expect(keys([fruits], [.init(options: [], text: "  ")]) == nil)
    }
}
