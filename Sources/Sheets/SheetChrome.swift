import SwiftUI

/// Shared frame for the small modal sheets (mockup `.modal`).
struct SheetChrome<Content: View, Footer: View>: View {
    let title: String
    let subtitle: String
    @ViewBuilder var content: () -> Content
    @ViewBuilder var footer: () -> Footer

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(title)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Theme.fg)
                .padding(.bottom, 4)
            Text(subtitle)
                .font(.system(size: 12.5))
                .foregroundStyle(Theme.muted)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.bottom, 14)
            content()
            HStack(spacing: 8) {
                Spacer(minLength: 0)
                footer()
            }
            .padding(.top, 16)
        }
        .padding(16)
        .frame(width: 480)
        .background(Theme.panel)
    }
}

/// Labeled field (mockup `.fld`).
struct SheetField<Content: View>: View {
    let label: String
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(label.uppercased())
                .font(.system(size: 11))
                .tracking(0.7)
                .foregroundStyle(Theme.faint)
            content()
        }
        .padding(.bottom, 12)
    }
}

/// Mono text field with the mockup's input look.
struct SheetTextField: View {
    let placeholder: String
    @Binding var text: String
    var onSubmit: () -> Void = {}
    @FocusState private var focused: Bool

    var body: some View {
        TextField(placeholder, text: $text)
            .textFieldStyle(.plain)
            .font(.system(size: 12.5, design: .monospaced))
            .foregroundStyle(Theme.fg)
            .focused($focused)
            .onSubmit(onSubmit)
            .padding(.horizontal, 10)
            .frame(height: 32)
            .background(RoundedRectangle(cornerRadius: 6).fill(Theme.pane))
            .overlay(RoundedRectangle(cornerRadius: 6)
                .strokeBorder(focused ? Theme.accent : Theme.line2, lineWidth: 1))
            .onAppear { focused = true }
    }
}
