import SwiftUI

/// Row of theme swatches for a profile sheet. Each swatch is a tiny window drawn in its own theme.
struct ThemePicker: View {
    @Binding var selection: AppTheme

    var body: some View {
        HStack(spacing: 8) {
            ForEach(AppTheme.allCases) { theme in
                ThemeSwatch(theme: theme, isSelected: selection == theme) { selection = theme }
            }
        }
    }
}

private struct ThemeSwatch: View {
    let theme: AppTheme
    let isSelected: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 6) {
                ThemePreview()
                    .appTheme(theme)
                    .frame(height: 54)
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                    .overlay(RoundedRectangle(cornerRadius: 6)
                        .strokeBorder(isSelected ? Theme.accent : (hovering ? Theme.line2 : Theme.line),
                                      lineWidth: isSelected ? 2 : 1))
                HStack(spacing: 4) {
                    Text(theme.title)
                        .font(.system(size: 12, weight: isSelected ? .semibold : .regular))
                        .foregroundStyle(isSelected || hovering ? Theme.fg : Theme.muted)
                    Spacer(minLength: 0)
                    if isSelected {
                        Image(systemName: "checkmark")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(Theme.accent)
                    }
                }
                .padding(.horizontal, 2)
            }
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityLabel("\(theme.title) theme")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// Miniature of the main window: sidebar strip, a terminal card and agent-state dots.
private struct ThemePreview: View {
    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                Capsule().fill(Theme.accent).frame(width: 14, height: 3)
                Capsule().fill(Theme.faint).frame(width: 16, height: 3)
                Capsule().fill(Theme.faint).frame(width: 11, height: 3)
                Spacer(minLength: 0)
            }
            .padding(6)
            .frame(width: 30)
            .frame(maxHeight: .infinity, alignment: .topLeading)
            .background(Theme.panel)
            .overlay(alignment: .trailing) { Theme.line.frame(width: 1) }

            VStack(alignment: .leading, spacing: 4) {
                Capsule().fill(Theme.fg).frame(width: 34, height: 3)
                Capsule().fill(Theme.muted).frame(width: 24, height: 3)
                Spacer(minLength: 0)
                HStack(spacing: 3) {
                    Circle().fill(Theme.working).frame(width: 5, height: 5)
                    Circle().fill(Theme.attention).frame(width: 5, height: 5)
                    Circle().fill(Theme.done).frame(width: 5, height: 5)
                }
            }
            .padding(6)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(RoundedRectangle(cornerRadius: 4).fill(Theme.pane))
            .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(Theme.line, lineWidth: 1))
            .padding(5)
            .background(Theme.bg)
        }
    }
}
