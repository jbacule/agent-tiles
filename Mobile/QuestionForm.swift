import SwiftUI

/// Claude's questions (`AskUserQuestion`), one page per question: tap the choices, or type your own answer, then
/// Submit. The Mac picks them in the terminal (`RemoteAction.answerQuestions`). Decline presses Esc there.
struct QuestionForm: View {
    let questions: [RemoteQuestion]
    var busy: Bool
    var submit: ([RemoteQuestionAnswer]) -> Void
    var decline: () -> Void

    @State private var page = 0
    @State private var picked: [Set<Int>] = []
    @State private var texts: [String] = []
    @FocusState private var typing: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            header
            if questions.indices.contains(page), picked.count == questions.count {
                ScrollView {
                    questionPage(questions[page], index: page)
                }
                .frame(maxHeight: 330)
                .fixedSize(horizontal: false, vertical: true)
                .scrollBounceBehavior(.basedOnSize)
            }
            buttons
        }
        .onAppear(perform: reset)
        .onChange(of: questions) { _, _ in reset() }
    }

    private func reset() {
        page = 0
        picked = Array(repeating: [], count: questions.count)
        texts = Array(repeating: "", count: questions.count)
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 8) {
            SectionLabel(title: questions.count == 1 ? "Claude Is Asking" : "Claude Is Asking · \(page + 1) of \(questions.count)")
            if questions.count > 1 {
                HStack(spacing: 5) {
                    ForEach(questions.indices, id: \.self) { i in
                        Button { page = i } label: {
                            Circle()
                                .fill(i == page ? Theme.attention : answered(i) ? Theme.muted : Theme.line2)
                                .frame(width: 7, height: 7)
                                .padding(4)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Question \(i + 1)\(answered(i) ? ", answered" : "")")
                    }
                }
            }
        }
    }

    // MARK: One question

    private func questionPage(_ q: RemoteQuestion, index: Int) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if let header = q.header, !header.isEmpty {
                Text(header.uppercased())
                    .font(.system(size: 11, weight: .semibold)).kerning(0.5)
                    .foregroundStyle(Theme.attention)
            }
            Text(q.question)
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(Theme.fg)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
            if q.multiSelect {
                Text("Choose any that apply.").font(.system(size: 12.5)).foregroundStyle(Theme.faint)
            }
            ForEach(q.options.indices, id: \.self) { o in
                optionRow(q, index: index, option: o)
            }
            otherField(q, index: index)
        }
        .padding(.bottom, 2)
    }

    private func optionRow(_ q: RemoteQuestion, index: Int, option o: Int) -> some View {
        let on = picked[index].contains(o)
        let detail = q.descriptions.flatMap { $0.indices.contains(o) ? $0[o] : nil } ?? ""
        return Button {
            toggle(index, o, multi: q.multiSelect)
        } label: {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: q.multiSelect ? (on ? "checkmark.square.fill" : "square")
                                                : (on ? "largecircle.fill.circle" : "circle"))
                    .font(.system(size: 17))
                    .foregroundStyle(on ? Theme.attention : Theme.faint)
                VStack(alignment: .leading, spacing: 2) {
                    Text(q.options[o])
                        .font(.system(size: 14.5, weight: on ? .semibold : .regular))
                        .foregroundStyle(Theme.fg)
                    if !detail.isEmpty, detail != q.options[o] {
                        Text(detail).font(.system(size: 12.5)).foregroundStyle(Theme.muted)
                    }
                }
                .multilineTextAlignment(.leading)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 12).padding(.vertical, 10)
            .background(RoundedRectangle(cornerRadius: 10).fill(on ? Theme.attention.opacity(0.12) : Theme.raise))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(on ? Theme.attention.opacity(0.6) : Theme.line2))
            .contentShape(RoundedRectangle(cornerRadius: 10))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    /// Claude Code's "Type something": your own answer, instead of a choice (or, for multi-select, as well).
    private func otherField(_ q: RemoteQuestion, index: Int) -> some View {
        let text = Binding(
            get: { texts.indices.contains(index) ? texts[index] : "" },
            set: { value in
                guard texts.indices.contains(index) else { return }
                texts[index] = value
                // A single-select question takes one answer: your text replaces the choice.
                if !q.multiSelect, !value.trimmingCharacters(in: .whitespaces).isEmpty { picked[index] = [] }
            })
        let filled = !text.wrappedValue.trimmingCharacters(in: .whitespaces).isEmpty
        return TextField(q.multiSelect ? "Add your own answer…" : "Or type your own answer…", text: text)
            .font(.system(size: 14.5))
            .foregroundStyle(Theme.fg)
            .tint(Theme.accent)
            .focused($typing)
            .submitLabel(.done)
            .padding(.horizontal, 12).padding(.vertical, 10)
            .background(RoundedRectangle(cornerRadius: 10).fill(filled ? Theme.attention.opacity(0.12) : Theme.raise))
            .overlay(RoundedRectangle(cornerRadius: 10)
                .strokeBorder(typing ? Theme.accent : filled ? Theme.attention.opacity(0.6) : Theme.line2))
    }

    // MARK: Buttons

    private var buttons: some View {
        let last = page >= questions.count - 1
        return HStack(spacing: 8) {
            Button("Decline", action: decline)
                .buttonStyle(TileButtonStyle(kind: .destructive, compact: true))
                .accessibilityHint("Presses Esc: Claude goes on without your answers.")
            Spacer(minLength: 0)
            if page > 0 {
                Button("Back") { typing = false; page -= 1 }
                    .buttonStyle(TileButtonStyle(compact: true))
            }
            if last {
                Button(questions.count == 1 ? "Submit" : "Submit Answers") {
                    typing = false
                    if let first = questions.indices.first(where: { !answered($0) }) {
                        page = first
                    } else {
                        submit(answers)
                    }
                }
                .buttonStyle(TileButtonStyle(kind: .attention, compact: true))
                .disabled(busy || !questions.indices.allSatisfy(answered))
            } else {
                Button("Next") { typing = false; page += 1 }
                    .buttonStyle(TileButtonStyle(kind: .attention, compact: true))
                    .disabled(!answered(page))
            }
        }
    }

    // MARK: State

    private func toggle(_ index: Int, _ option: Int, multi: Bool) {
        typing = false
        if multi {
            if picked[index].contains(option) { picked[index].remove(option) } else { picked[index].insert(option) }
        } else {
            picked[index] = [option]
            texts[index] = ""
        }
        UISelectionFeedbackGenerator().selectionChanged()
    }

    private func trimmed(_ index: Int) -> String {
        texts.indices.contains(index) ? texts[index].trimmingCharacters(in: .whitespacesAndNewlines) : ""
    }

    private func answered(_ index: Int) -> Bool {
        guard picked.indices.contains(index) else { return false }
        return !picked[index].isEmpty || !trimmed(index).isEmpty
    }

    private var answers: [RemoteQuestionAnswer] {
        questions.indices.map { i in
            let text = trimmed(i)
            return RemoteQuestionAnswer(options: picked[i].sorted(), text: text.isEmpty ? nil : text)
        }
    }
}
