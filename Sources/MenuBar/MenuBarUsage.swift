import SwiftUI
import AppKit

// Usage rows and the usage details popup in the menu bar dropdown.

/// One Claude account's 5-hour and weekly meters. Hovering opens `MenuBarUsageDetails` beside the dropdown.
struct MenuBarUsageRow: View {
    /// Shown above the meters when there is more than one account.
    let title: String?
    let account: String
    let folder: String
    let status: UsageStatus?
    let local: LocalUsage?
    /// Runs `/limit-reset` on this account. Nil when no profile using it has a project to run it in.
    var onReset: (() -> Void)? = nil
    @State private var hovering = false
    @State private var open = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let title {
                Text(title).font(.system(size: 11)).foregroundStyle(Theme.muted).lineLimit(1)
            }
            HStack(spacing: 6) {
                switch status {
                case .loaded(let usage):
                    HStack(spacing: 14) {
                        UsageMeter(label: "5-hour", percent: usage.fiveHourPercent, resetsAt: nil)
                        UsageMeter(label: "Weekly", percent: usage.weeklyPercent, resetsAt: nil)
                    }
                case .unavailable:
                    Text("Usage unavailable").foregroundStyle(Theme.faint)
                case nil:
                    Text("Loading usage…").foregroundStyle(Theme.faint)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(hovering || open ? Theme.muted : Theme.faint)
            }
        }
        .font(Theme.monoSmall)
        .foregroundStyle(Theme.muted)
        .monospacedDigit()
        .padding(.horizontal, 8).padding(.vertical, 5)
        .frame(maxWidth: .infinity, alignment: .leading)
        .hoverRow(hovering || open)
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .hoverSubmenu(isOpen: $open) {
            MenuBarUsageDetails(account: account, folder: folder, status: status, local: local, onReset: onReset)
        }
        .onChange(of: open) { _, isOpen in
            if isOpen { Task { await AgentMonitoring.refreshLocalUsage(maxAge: 60) } }
        }
        .accessibilityElement(children: .combine)
        .accessibilityHint("Hover for usage details")
    }
}

/// Plan limits from Anthropic (with exact reset times, per-model weekly limits and extra usage) and the last
/// 7 days of tokens from this Mac's session logs.
struct MenuBarUsageDetails: View {
    let account: String
    let folder: String
    let status: UsageStatus?
    let local: LocalUsage?
    var onReset: (() -> Void)? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 1) {
                Text(account).font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.fg).lineLimit(1)
                Text(folder).font(Theme.monoSmall).foregroundStyle(Theme.faint).lineLimit(1).truncationMode(.middle)
            }
            .padding(.bottom, 8)

            SectionLabel(title: "Plan limits").padding(.bottom, 6)
            limits
            MenuDivider().padding(.horizontal, -6).padding(.vertical, 4)
            SectionLabel(title: "Last 7 days · this Mac").padding(.bottom, 6)
            recent
        }
        .font(Theme.monoSmall)
        .foregroundStyle(Theme.muted)
        .monospacedDigit()
        .padding(8)
        .frame(width: 290, alignment: .leading)
    }

    // MARK: Plan limits

    @ViewBuilder
    private var limits: some View {
        switch status {
        case .loaded(let usage):
            VStack(alignment: .leading, spacing: 10) {
                UsageLimitRow(title: "Current session", percent: usage.fiveHourPercent, resetsAt: usage.fiveHourResetsAt)
                UsageLimitRow(title: "Week · all models", percent: usage.weeklyPercent, resetsAt: usage.weeklyResetsAt)
                ForEach(usage.scopedWeekly ?? [], id: \.self) { limit in
                    UsageLimitRow(title: "Week · \(limit.label)", percent: limit.percent, resetsAt: limit.resetsAt)
                }
                if let extra = usage.extraUsage { extraUsage(extra) }
                if let onReset { LimitResetRow(resets: usage.limitResets, action: onReset) }
            }
            .padding(.bottom, 4)
        case .unavailable(let reason):
            Text(reason).font(.system(size: 11.5)).foregroundStyle(Theme.faint)
                .fixedSize(horizontal: false, vertical: true).padding(.bottom, 4)
        case nil:
            Text("Loading usage…").foregroundStyle(Theme.faint).padding(.bottom, 4)
        }
    }

    @ViewBuilder
    private func extraUsage(_ extra: ExtraUsage) -> some View {
        if extra.isEnabled, let used = extra.usedCredits {
            let spent = Self.money(used, extra.currency)
            let detail = extra.monthlyLimit.map { "\(spent) of \(Self.money($0, extra.currency))" } ?? "\(spent) spent"
            UsageLimitRow(title: "Extra usage", percent: extra.percent, detail: detail, caption: "This month")
        } else {
            HStack {
                Text("Extra usage").foregroundStyle(Theme.fg)
                Spacer()
                Text("Off").foregroundStyle(Theme.faint)
            }
        }
    }

    /// Amounts arrive in minor units (cents for USD).
    private static func money(_ minor: Double, _ currency: String?) -> String {
        (minor / 100).formatted(.currency(code: currency ?? "USD"))
    }

    // MARK: Last 7 days

    @ViewBuilder
    private var recent: some View {
        if let local, local.total > 0 {
            VStack(alignment: .leading, spacing: 10) {
                DayBars(days: local.days)
                HStack(alignment: .firstTextBaseline) {
                    stat("Tokens", Self.tokens(local.total))
                    Spacer()
                    stat("Sessions", "\(local.sessions)")
                }
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(local.models.prefix(3), id: \.self) { model in
                        HStack {
                            Text(model.name).foregroundStyle(model == local.models.first ? Theme.fg : Theme.muted)
                            Spacer()
                            Text(Self.tokens(model.tokens)).foregroundStyle(Theme.faint)
                            Text("\(Int((Double(model.tokens) / Double(local.total) * 100).rounded()))%")
                                .frame(minWidth: 34, alignment: .trailing)
                        }
                    }
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text("In \(Self.tokens(local.input)) · Out \(Self.tokens(local.output))")
                    Text("Cache \(Self.tokens(local.cacheRead)) read · \(Self.tokens(local.cacheWrite)) write")
                }
                .foregroundStyle(Theme.faint)
            }
        } else if local != nil {
            Text("No Claude sessions in the last 7 days.").foregroundStyle(Theme.faint)
        } else {
            Text("Reading session logs…").foregroundStyle(Theme.faint)
        }
    }

    private func stat(_ label: String, _ value: String) -> some View {
        HStack(spacing: 6) {
            Text(label)
            Text(value).fontWeight(.medium).foregroundStyle(Theme.fg)
        }
    }

    static func tokens(_ n: Int) -> String { TokenCount.short(n) }
}

enum TokenCount {
    /// "980", "12.4k", "3.1m", "4.2b" (like `/stats`).
    static func short(_ n: Int) -> String {
        let v = Double(n)
        func short(_ x: Double, _ unit: String) -> String {
            (x >= 100 ? String(format: "%.0f", x) : String(format: "%.1f", x)) + unit
        }
        if v >= 1e9 { return short(v / 1e9, "b") }
        if v >= 1e6 { return short(v / 1e6, "m") }
        if v >= 1e3 { return short(v / 1e3, "k") }
        return "\(n)"
    }
}

/// "5-hour reset · 1 left" with a button that runs Claude Code's `/limit-reset` in a new tab, where Claude asks
/// before it uses one. Without reset counts from Anthropic the button still shows: Claude says if none is left.
struct LimitResetRow: View {
    let resets: LimitResets?
    let action: () -> Void

    var body: some View {
        HStack(alignment: .center, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text("5-hour reset").foregroundStyle(Theme.fg)
                    if let resets {
                        Text(resets.left == 1 ? "1 left" : "\(resets.left) left")
                            .foregroundStyle(resets.left > 0 ? Theme.muted : Theme.faint)
                    }
                }
                Text(caption).foregroundStyle(Theme.faint).lineLimit(1)
            }
            Spacer(minLength: 8)
            Button("Reset Now", action: action)
                .buttonStyle(SidebarButtonStyle(compact: true))
                .disabled(!usable)
                .help("Runs /limit-reset in a new tab. Claude asks before it uses a reset.")
        }
        .accessibilityElement(children: .combine)
    }

    private var waitUntil: Date? {
        guard let resets, resets.usableNow == false, let at = resets.availableAt, at > .now else { return nil }
        return at
    }

    private var usable: Bool {
        guard let resets else { return true }
        return resets.left > 0 && waitUntil == nil
    }

    private var caption: String {
        if let resets, resets.left == 0 { return "None left this week" }
        if let at = waitUntil {
            return "Usable " + at.formatted(.dateTime.weekday(.abbreviated).hour().minute())
        }
        return "Counts toward your weekly limit"
    }
}

/// "Current session        22%", a full-width bar, then "Resets 10:59 AM · in 2h 14m".
struct UsageLimitRow: View {
    let title: String
    var percent: Double?
    var resetsAt: Date? = nil
    /// Replaces the percentage on the right.
    var detail: String? = nil
    /// Replaces the reset line.
    var caption: String? = nil

    var body: some View {
        let value = Int(min(100, max(0, percent ?? 0)).rounded())
        let color = value >= 90 ? Theme.error : value >= 75 ? Theme.attention : Theme.accent
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title).foregroundStyle(Theme.fg).lineLimit(1)
                Spacer(minLength: 8)
                Text(detail ?? "\(value)%")
                    .fontWeight(.medium)
                    .foregroundStyle(value >= 75 ? color : Theme.fg)
            }
            if percent != nil {
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        RoundedRectangle(cornerRadius: 3).fill(Theme.raise)
                        RoundedRectangle(cornerRadius: 3).fill(color)
                            .frame(width: geo.size.width * CGFloat(value) / 100)
                    }
                }
                .frame(height: 5)
            }
            if let text = caption ?? resetsAt.map(Self.resetText) {
                Text(text).foregroundStyle(Theme.faint).lineLimit(1)
            }
        }
        .accessibilityElement(children: .combine)
    }

    /// "Resets 10:59 AM · in 2h 14m" today or within a day, else "Resets Thu, Nov 13, 4:59 AM".
    static func resetText(_ date: Date) -> String {
        let secs = Int(date.timeIntervalSinceNow)
        guard secs > 0 else { return "Resets soon" }
        if secs < 86_400 {
            let h = secs / 3600, m = secs % 3600 / 60
            let time = date.formatted(date: .omitted, time: .shortened)
            return "Resets \(time) · in " + (h > 0 ? "\(h)h \(m)m" : "\(m)m")
        }
        return "Resets " + date.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day().hour().minute())
    }
}

/// Tokens per day as seven columns, today last and in full color.
struct DayBars: View {
    let days: [LocalUsage.Day]
    private let height: CGFloat = 40

    var body: some View {
        let peak = max(1, days.map(\.tokens).max() ?? 1)
        HStack(alignment: .bottom, spacing: 6) {
            ForEach(Array(days.enumerated()), id: \.offset) { index, day in
                let isToday = index == days.count - 1
                VStack(spacing: 3) {
                    Text(day.tokens > 0 ? MenuBarUsageDetails.tokens(day.tokens) : "")
                        .font(.system(size: 9, design: .monospaced))
                        .foregroundStyle(Theme.faint)
                        .lineLimit(1).fixedSize()
                    RoundedRectangle(cornerRadius: 2)
                        .fill(isToday ? Theme.accent : Theme.accent.opacity(0.45))
                        .frame(height: day.tokens > 0 ? max(2, height * CGFloat(day.tokens) / CGFloat(peak)) : 1)
                        .frame(maxWidth: .infinity)
                    Text(day.date.formatted(.dateTime.weekday(.narrow)))
                        .font(.system(size: 9.5, design: .monospaced))
                        .foregroundStyle(isToday ? Theme.fg : Theme.faint)
                }
                .frame(maxWidth: .infinity)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("\(day.date.formatted(.dateTime.weekday(.wide))): \(MenuBarUsageDetails.tokens(day.tokens)) tokens")
            }
        }
    }
}

// MARK: - Agent row
