import SwiftUI

/// Footer: terminal / agent counts and 5-hour / weekly usage meters (mockup `.foot`).
struct StatusBarView: View {
    @Environment(AppStore.self) private var store
    @Environment(WindowContext.self) private var context

    var body: some View {
        // Only this window's profile; other profiles' terminals belong to their own windows.
        let terminals = store.terminals.values.filter { $0.profileID == context.profileID }
        let working = terminals.filter { $0.state == .working }.count
        let background = terminals.filter { store.isBackground($0.id) }.count
        let waiting = store.attentionCount(in: context.profileID)

        HStack(spacing: 14) {
            Text("\(terminals.count) terminal\(terminals.count == 1 ? "" : "s")")
            Text("\(working) agent\(working == 1 ? "" : "s") working")
            Text("\(background) in background")
            if waiting > 0 {
                Text("● \(waiting) awaiting approval").foregroundStyle(Theme.attention)
            }
            Spacer(minLength: 8)
            // Usage of this window's profile's Claude account.
            let account = store.claudeDirectory(forProfile: context.profileID)
            switch store.usage[account.standardizedFileURL.path] {
            case .loaded(let usage):
                UsageMeter(label: "5-hour", percent: usage.fiveHourPercent, resetsAt: usage.fiveHourResetsAt)
                UsageMeter(label: "Weekly", percent: usage.weeklyPercent, resetsAt: usage.weeklyResetsAt)
            case .unavailable(let reason):
                Text("Usage —").foregroundStyle(Theme.faint)
                    .help("\(ClaudeAccounts.displayPath(account)): \(reason)")
            case nil:
                Text("Usage …").foregroundStyle(Theme.faint)
                    .help("Loading usage for \(ClaudeAccounts.displayPath(account))")
            }
        }
        .font(Theme.monoSmall)
        .foregroundStyle(Theme.muted)
        .lineLimit(1)
        .monospacedDigit()
        .padding(.horizontal, 12)
        .frame(height: 26)
        .frame(maxWidth: .infinity)
        .background(Theme.panel)
        .overlay(alignment: .top) { Rectangle().fill(Theme.line).frame(height: 1) }
        .clipped()
    }
}

/// "5-hour [bar] 38%" (mockup `.use` / `.mtr`). Accent below 75%, attention from 75%, error from 90%.
struct UsageMeter: View {
    var label: String
    var percent: Double
    var resetsAt: Date?

    var body: some View {
        let value = Int(min(100, max(0, percent)).rounded())
        let color = value >= 90 ? Theme.error : value >= 75 ? Theme.attention : Theme.accent
        HStack(spacing: 6) {
            Text(label).fixedSize()   // Never "5-h…": spare room goes to the percentage instead.
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 3).fill(Theme.raise)
                RoundedRectangle(cornerRadius: 3).fill(color)
                    .frame(width: 56 * CGFloat(value) / 100)
            }
            .frame(width: 56, height: 5)
            Text("\(value)%")
                .fontWeight(.medium)
                .foregroundStyle(value >= 75 ? color : Theme.fg)
                .frame(minWidth: 28, alignment: .trailing)
        }
        .help(tooltip(value))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(label) usage \(value) percent")
    }

    private func tooltip(_ value: Int) -> String {
        var s = "\(label) usage: \(value)% used"
        if let resetsAt { s += ", " + Self.resetText(resetsAt) }
        return s
    }

    /// "resets in 2h 14m" within a day, otherwise "resets Thu 09:00".
    static func resetText(_ date: Date, now: Date = .now) -> String {
        let secs = Int(date.timeIntervalSince(now))
        if secs <= 0 { return "resets soon" }
        if secs < 86_400 {
            let h = secs / 3600, m = (secs % 3600) / 60
            return h > 0 ? "resets in \(h)h \(m)m" : "resets in \(m)m"
        }
        return "resets " + date.formatted(.dateTime.weekday(.abbreviated).hour(.twoDigits(amPM: .omitted)).minute(.twoDigits))
    }
}
