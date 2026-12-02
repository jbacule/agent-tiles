import SwiftUI
import Charts

// Views for each kind of block in an assistant reply (tables, charts, stats, sessions, agents, usage, callouts).
// Cleanup blocks (worktrees, files) are in BrainCleanupBlocks.swift.

struct BrainTable: View {
    let header: [String]
    let rows: [[String]]

    var body: some View {
        let columns = max(header.count, rows.map(\.count).max() ?? 0)
        ScrollView(.horizontal, showsIndicators: false) {
            Grid(alignment: .leading, horizontalSpacing: 0, verticalSpacing: 0) {
                GridRow {
                    ForEach(0..<columns, id: \.self) { c in
                        cell(c < header.count ? header[c] : "", bold: true)
                    }
                }
                .background(Theme.raise)
                ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                    Theme.line.frame(height: 1).gridCellUnsizedAxes(.horizontal)
                    GridRow {
                        ForEach(0..<columns, id: \.self) { c in cell(c < row.count ? row[c] : "", bold: false) }
                    }
                }
            }
        }
        .background(RoundedRectangle(cornerRadius: 8).fill(Theme.pane))
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.line))
    }

    private func cell(_ text: String, bold: Bool) -> some View {
        Text(BrainBlock.inline(text))
            .font(.system(size: 12, weight: bold ? .semibold : .regular))
            .foregroundStyle(bold ? Theme.muted : Theme.fg)
            .textSelection(.enabled)
            .lineLimit(3)
            .frame(minWidth: 40, maxWidth: 260, alignment: .leading)
            .padding(.vertical, 6).padding(.horizontal, 9)
    }
}

// MARK: - UI blocks

struct BrainUIBlock: View {
    let spec: [String: Any]

    var body: some View {
        switch spec["type"] as? String {
        case "buttons": BrainButtons(items: spec["items"] as? [[String: Any]] ?? [])
        case "chart": BrainChart(spec: spec)
        case "stats": BrainStats(items: spec["items"] as? [[String: Any]] ?? [])
        case "sessions": BrainSessions(items: spec["items"] as? [[String: Any]] ?? [])
        case "agents": BrainAgents(ids: spec["ids"] as? [String])
        case "usage": BrainUsage()
        case "callout": BrainCallout(spec: spec)
        case "worktrees": BrainWorktrees(paths: spec["paths"] as? [String])
        case "files": BrainFiles(paths: spec["paths"] as? [String], imagesOnly: spec["images_only"] as? Bool ?? false)
        default: EmptyView()
        }
    }
}

/// `{"type":"buttons","items":[{"label":"…","action":"prompt","text":"…","style":"primary"}]}`
struct BrainButtons: View {
    let items: [[String: Any]]
    @Environment(AppStore.self) private var store
    @State private var used: Set<Int> = []

    var body: some View {
        FlowLayout(spacing: 6) {
            ForEach(Array(items.enumerated()), id: \.offset) { index, item in
                let label = item["label"] as? String ?? "Go"
                let style = item["style"] as? String
                Button {
                    used.insert(index)
                    BrainActions.perform(item, store: store)
                } label: {
                    Text(label).font(.system(size: 12, weight: .medium)).lineLimit(1)
                }
                .buttonStyle(SidebarButtonStyle(primary: style == "primary", compact: true))
                .opacity(used.contains(index) && item["action"] as? String == "prompt" ? 0.55 : 1)
            }
        }
    }
}

/// `{"type":"chart","kind":"bar|line|area","title":"…","labels":[…],"series":[{"name":"…","values":[…]}],"unit":"…"}`
struct BrainChart: View {
    let spec: [String: Any]

    private struct Point: Identifiable {
        let id: Int
        let label: String
        let series: String
        let value: Double
    }

    var body: some View {
        let labels = (spec["labels"] as? [Any])?.map { "\($0)" } ?? []
        let series = (spec["series"] as? [[String: Any]]) ?? []
        let names = series.enumerated().map { ($0.element["name"] as? String) ?? "Series \($0.offset + 1)" }
        let points: [Point] = series.enumerated().flatMap { s, item in
            ((item["values"] as? [Any]) ?? []).enumerated().compactMap { i, v -> Point? in
                guard i < labels.count, let n = (v as? NSNumber)?.doubleValue else { return nil }
                return Point(id: s * 10_000 + i, label: labels[i], series: names[s], value: n)
            }
        }
        let kind = spec["kind"] as? String ?? "bar"
        let unit = spec["unit"] as? String

        VStack(alignment: .leading, spacing: 8) {
            if let title = spec["title"] as? String {
                Text(title).font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.fg)
            }
            Chart(points) { p in
                switch kind {
                case "line":
                    LineMark(x: .value("Label", p.label), y: .value("Value", p.value))
                        .foregroundStyle(by: .value("Series", p.series))
                        .symbol(Circle())
                case "area":
                    AreaMark(x: .value("Label", p.label), y: .value("Value", p.value))
                        .foregroundStyle(by: .value("Series", p.series))
                default:
                    BarMark(x: .value("Label", p.label), y: .value("Value", p.value))
                        .foregroundStyle(by: .value("Series", p.series))
                        .position(by: .value("Series", p.series))
                        .cornerRadius(3)
                }
            }
            .chartForegroundStyleScale(domain: names, range: names.indices.map { Self.colors[$0 % Self.colors.count] })
            .chartLegend(.hidden)
            .chartXAxis {
                AxisMarks { _ in
                    AxisValueLabel().foregroundStyle(Theme.faint).font(.system(size: 10))
                }
            }
            .chartYAxis {
                AxisMarks { value in
                    AxisGridLine().foregroundStyle(Theme.line)
                    AxisValueLabel {
                        if let n = value.as(Double.self) {
                            Text(n.formatted(.number.notation(.compactName)) + (unit.map { " \($0)" } ?? ""))
                        }
                    }
                    .foregroundStyle(Theme.faint).font(.system(size: 10))
                }
            }
            .frame(height: 170)
            if names.count > 1 {
                HStack(spacing: 12) {
                    ForEach(Array(names.enumerated()), id: \.offset) { i, name in
                        HStack(spacing: 5) {
                            RoundedRectangle(cornerRadius: 2).fill(Self.colors[i % Self.colors.count]).frame(width: 8, height: 8)
                            Text(name).font(.system(size: 11)).foregroundStyle(Theme.muted)
                        }
                    }
                }
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 8).fill(Theme.pane))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.line))
    }

    private static let colors: [ThemeColor] = [Theme.accent, Theme.working, Theme.done, Theme.attention, Theme.idle]
}

/// `{"type":"stats","items":[{"label":"…","value":"…","detail":"…","tone":"accent|working|done|attention|error"}]}`
struct BrainStats: View {
    let items: [[String: Any]]

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 110), spacing: 8)], alignment: .leading, spacing: 8) {
            ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                VStack(alignment: .leading, spacing: 3) {
                    Text((item["label"] as? String ?? "").uppercased())
                        .font(.system(size: 10, weight: .medium)).foregroundStyle(Theme.faint)
                        .lineLimit(1)
                    Text(item["value"].map { "\($0)" } ?? "–")
                        .font(.system(size: 18, weight: .semibold, design: .rounded))
                        .foregroundStyle(tone(item["tone"] as? String))
                        .lineLimit(1).minimumScaleFactor(0.6)
                    if let detail = item["detail"] as? String {
                        Text(detail).font(.system(size: 11)).foregroundStyle(Theme.muted).lineLimit(2)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(10)
                .background(RoundedRectangle(cornerRadius: 8).fill(Theme.pane))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.line))
            }
        }
    }
}

/// `{"type":"sessions","items":[{"id":"<session id>","title":"…","project":"…","account":"…","when":"…","detail":"…"}]}`
struct BrainSessions: View {
    let items: [[String: Any]]
    @Environment(AppStore.self) private var store

    var body: some View {
        VStack(spacing: 0) {
            ForEach(Array(items.enumerated()), id: \.offset) { index, item in
                if index > 0 { Theme.line.frame(height: 1) }
                let id = item["id"] as? String ?? ""
                let session = store.sessions.first { $0.id == id || (id.count >= 8 && $0.id.hasPrefix(id)) }
                let live = session.flatMap { store.terminal(forClaudeSession: $0.id) }
                HStack(alignment: .center, spacing: 10) {
                    Circle().fill(live.map { Theme.color(for: $0.state) } ?? Theme.faint).frame(width: 7, height: 7)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item["title"] as? String ?? session?.title ?? "Untitled")
                            .font(.system(size: 12.5, weight: .medium)).foregroundStyle(Theme.fg).lineLimit(1)
                        Text([item["project"] as? String, item["account"] as? String, item["when"] as? String]
                                .compactMap { $0 }.joined(separator: " · "))
                            .font(.system(size: 11)).foregroundStyle(Theme.faint).lineLimit(1)
                        if let detail = item["detail"] as? String {
                            Text(BrainBlock.inline(detail)).font(.system(size: 11.5)).foregroundStyle(Theme.muted).lineLimit(2)
                        }
                    }
                    Spacer(minLength: 6)
                    if let session {
                        Button(live == nil ? "Resume" : "Show") { BrainActions.open(session, store: store) }
                            .buttonStyle(SidebarButtonStyle(compact: true))
                    } else {
                        Text("Not in a Profile").font(.system(size: 10.5)).foregroundStyle(Theme.faint)
                            .help("Add its folder to a profile to resume it here")
                    }
                }
                .padding(.vertical, 8).padding(.horizontal, 10)
            }
        }
        .background(RoundedRectangle(cornerRadius: 8).fill(Theme.pane))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.line))
    }
}

/// `{"type":"agents","ids":["<agent id>", …]}` (omit ids for every agent). Live.
struct BrainAgents: View {
    let ids: [String]?
    @Environment(AppStore.self) private var store

    var body: some View {
        let agents = store.agents(in: nil).filter { ids == nil || ids!.contains($0.id.uuidString) }
        VStack(spacing: 0) {
            if agents.isEmpty {
                Text("No agents running").font(.system(size: 12)).foregroundStyle(Theme.faint)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(10)
            }
            ForEach(Array(agents.enumerated()), id: \.element.id) { index, t in
                if index > 0 { Theme.line.frame(height: 1) }
                HStack(spacing: 10) {
                    Circle().fill(Theme.color(for: t.state)).frame(width: 7, height: 7)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(store.project(t.projectID)?.name ?? "Agent")
                            .font(.system(size: 12.5, weight: .medium)).foregroundStyle(Theme.fg).lineLimit(1)
                        Text([store.profile(t.profileID)?.name, Self.stateTitle(t)].compactMap { $0 }.joined(separator: " · "))
                            .font(.system(size: 11)).foregroundStyle(Theme.faint).lineLimit(1)
                    }
                    Spacer(minLength: 6)
                    if t.state == .needsYou, let p = t.pendingPermission, !p.isQuestion {
                        Button("Deny") { store.answer(t.id, .no) }.buttonStyle(SidebarButtonStyle(compact: true))
                        Button("Allow") { store.answer(t.id, .yes) }.buttonStyle(SidebarButtonStyle(primary: true, compact: true))
                    }
                    Button("Show") { ControlTools.reveal(t, store) }.buttonStyle(SidebarButtonStyle(compact: true))
                }
                .padding(.vertical, 8).padding(.horizontal, 10)
            }
        }
        .background(RoundedRectangle(cornerRadius: 8).fill(Theme.pane))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.line))
    }

    private static func stateTitle(_ t: TerminalSession) -> String {
        switch t.state {
        case .shell: "Shell"
        case .idle: "Idle"
        case .working: "Working"
        case .needsYou: t.pendingPermission?.isQuestion == true ? "Asking a question" : "Needs permission"
        case .done: "Done"
        }
    }
}

/// `{"type":"usage"}`: plan usage per Claude account. Live.
struct BrainUsage: View {
    @Environment(AppStore.self) private var store

    var body: some View {
        let accounts: [(names: String, status: UsageStatus?)] = {
            var order: [String] = []
            var names: [String: [String]] = [:]
            for p in store.profiles {
                let key = store.claudeDirectory(forProfile: p.id).standardizedFileURL.path
                if names[key] == nil { order.append(key) }
                names[key, default: []].append(p.name)
            }
            return order.map { (names[$0]!.joined(separator: ", "), store.usage[$0]) }
        }()
        VStack(spacing: 0) {
            ForEach(Array(accounts.enumerated()), id: \.offset) { index, account in
                if index > 0 { Theme.line.frame(height: 1) }
                HStack(spacing: 12) {
                    Text(account.names).font(.system(size: 12.5, weight: .medium)).foregroundStyle(Theme.fg)
                        .lineLimit(1)
                    Spacer(minLength: 6)
                    switch account.status {
                    case .loaded(let u)?:
                        UsageMeter(label: "5-hour", percent: u.fiveHourPercent, resetsAt: u.fiveHourResetsAt)
                        UsageMeter(label: "Weekly", percent: u.weeklyPercent, resetsAt: u.weeklyResetsAt)
                    case .unavailable(let why)?:
                        Text(why).font(.system(size: 11)).foregroundStyle(Theme.faint).lineLimit(1)
                    case nil:
                        Text("Loading…").font(.system(size: 11)).foregroundStyle(Theme.faint)
                    }
                }
                .font(.system(size: 11))
                .foregroundStyle(Theme.muted)
                .padding(.vertical, 8).padding(.horizontal, 10)
            }
        }
        .background(RoundedRectangle(cornerRadius: 8).fill(Theme.pane))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.line))
    }
}

/// `{"type":"callout","tone":"info|success|warning","title":"…","text":"…"}`
struct BrainCallout: View {
    let spec: [String: Any]

    var body: some View {
        let toneName = spec["tone"] as? String ?? "info"
        let color = toneName == "warning" ? Theme.attention : toneName == "success" ? Theme.done : Theme.accent
        let icon = toneName == "warning" ? "exclamationmark.triangle" : toneName == "success" ? "checkmark.circle" : "lightbulb"
        HStack(alignment: .top, spacing: 9) {
            Image(systemName: icon).font(.system(size: 12, weight: .medium)).foregroundStyle(color).padding(.top, 1)
            VStack(alignment: .leading, spacing: 3) {
                if let title = spec["title"] as? String {
                    Text(title).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(Theme.fg)
                }
                if let text = spec["text"] as? String {
                    Text(BrainBlock.inline(text)).font(.system(size: 12.5)).foregroundStyle(Theme.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 8).fill(Theme.pane))
        .overlay(alignment: .leading) { color.frame(width: 3).clipShape(RoundedRectangle(cornerRadius: 1.5)) }
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.line))
    }
}

private func tone(_ name: String?) -> ThemeColor {
    switch name {
    case "working": Theme.working
    case "done", "success": Theme.done
    case "attention", "warning": Theme.attention
    case "error": Theme.error
    case "accent": Theme.accent
    default: Theme.fg
    }
}

// MARK: - Actions
