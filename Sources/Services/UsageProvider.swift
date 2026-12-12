import Foundation
import os

private let usageLog = Logger(subsystem: "dev.jbacule.AgentTiles", category: "usage")

/// Source of the 5-hour / weekly usage shown in the status bar, per Claude account folder.
protocol UsageProvider {
    func loadUsage(accountDirectory: URL) async -> UsageStatus
}

/// Reads plan usage the same way the Claude Code CLI's `/usage` does: the account's OAuth sign-in from the
/// macOS keychain (item named like the CLI's, see `ClaudeAccounts.keychainService`) and
/// `GET https://api.anthropic.com/api/oauth/usage`.
///
/// - This endpoint is not a documented public API; it can change with Claude Code releases.
/// - The item is read through `/usr/bin/security` like the CLI does, so macOS doesn't ask for keychain access.
/// - The token is only held in memory for the request. It is never logged, stored, or refreshed here:
///   refreshing would rotate the CLI's tokens, so an expired sign-in is reported instead.
struct ClaudeOAuthUsageProvider: UsageProvider {
    /// `cedar_ember=1` adds the 5-hour limit resets, as the CLI asks for them for `/limit-reset`.
    private static let endpoint = URL(string: "https://api.anthropic.com/api/oauth/usage?cedar_ember=1")!

    func loadUsage(accountDirectory: URL) async -> UsageStatus {
        let service = ClaudeAccounts.keychainService(for: accountDirectory)
        let token: String
        switch Self.readAccessToken(service: service) {
        case .success(let t): token = t
        case .failure(let message):
            usageLog.error("usage sign-in: \(message, privacy: .public)")
            return .unavailable(message)
        }

        var request = URLRequest(url: Self.endpoint, timeoutInterval: 10)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("oauth-2025-04-20", forHTTPHeaderField: "anthropic-beta")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("AgentTiles/0.1", forHTTPHeaderField: "User-Agent")
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard status == 200 else {
                if status == 429 {
                    let retry = (response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Retry-After").flatMap(Double.init) ?? 600
                    let at = Date().addingTimeInterval(max(retry, 300))
                    UsageBackoff.set(at, for: accountDirectory)
                    usageLog.error("usage HTTP 429, retry after \(at, privacy: .public)")
                    return .unavailable("Anthropic rate-limited usage checks. Retrying at \(at.formatted(date: .omitted, time: .shortened)).")
                }
                usageLog.error("usage HTTP \(status, privacy: .public): \(String(decoding: data.prefix(200), as: UTF8.self), privacy: .public)")
                return .unavailable(status == 401
                    ? "Sign-in expired. Run claude in a terminal to refresh it."
                    : "Usage request failed (HTTP \(status)).")
            }
            return Self.parse(data).map(UsageStatus.loaded) ?? .unavailable("Couldn't read the usage response.")
        } catch {
            return .unavailable("Couldn't reach Anthropic: \(error.localizedDescription)")
        }
    }

    /// `{"five_hour": {"utilization": 38.0, "resets_at": "…"}, "seven_day": {…}, "seven_day_sonnet": {…},
    ///   "limits": [{"kind": "weekly_scoped", "percent": 0, "resets_at": "…", "scope": {"model": {"display_name": "Fable"}}}],
    ///   "extra_usage": {"is_enabled": true, "monthly_limit": 5000, "used_credits": 1240, "utilization": 24.8, "currency": "USD"}}`
    static func parse(_ data: Data) -> UsageSnapshot? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        func window(_ key: String) -> (Double, Date?)? {
            guard let w = json[key] as? [String: Any], let u = number(w["utilization"]) else { return nil }
            return (u, (w["resets_at"] as? String).flatMap(parseDate))
        }
        guard let five = window("five_hour") else { return nil }
        let week = window("seven_day")
        return UsageSnapshot(fiveHourPercent: five.0, fiveHourResetsAt: five.1,
                             weeklyPercent: week?.0 ?? 0, weeklyResetsAt: week?.1,
                             scopedWeekly: scopedWeekly(json, legacy: window),
                             extraUsage: extraUsage(json["extra_usage"]),
                             limitResets: limitResets(json))
    }

    /// The resets' block isn't documented, so it is found by its `resets_left_total` field wherever it sits:
    /// `{…, "resets_total": 1, "resets_left_total": 1, "usable_now": true, "cooldown_until": null, …}`.
    private static func limitResets(_ json: [String: Any]) -> LimitResets? {
        func find(_ value: Any, depth: Int) -> [String: Any]? {
            if let dict = value as? [String: Any] {
                if dict["resets_left_total"] != nil { return dict }
                guard depth < 4 else { return nil }
                for v in dict.values { if let hit = find(v, depth: depth + 1) { return hit } }
            } else if let list = value as? [Any], depth < 4 {
                for v in list { if let hit = find(v, depth: depth + 1) { return hit } }
            }
            return nil
        }
        guard let block = find(json, depth: 0), let left = number(block["resets_left_total"]) else { return nil }
        return LimitResets(left: Int(left), total: number(block["resets_total"]).map(Int.init),
                           usableNow: block["usable_now"] as? Bool,
                           availableAt: (block["cooldown_until"] as? String).flatMap(parseDate))
    }

    /// Per-model weekly rows. Newer replies list them in `limits[]` with the server's own label; older ones
    /// only have fixed `seven_day_<model>` keys.
    private static func scopedWeekly(_ json: [String: Any], legacy: (String) -> (Double, Date?)?) -> [UsageLimit] {
        if let rows = json["limits"] as? [[String: Any]] {
            return rows.compactMap { row in
                guard row["kind"] as? String == "weekly_scoped",
                      let percent = number(row["percent"]) ?? number(row["utilization"]) else { return nil }
                let scope = row["scope"] as? [String: Any]
                let label = ((scope?["model"] ?? scope?["surface"]) as? [String: Any])?["display_name"] as? String
                return UsageLimit(label: label ?? "Other", percent: percent,
                                  resetsAt: (row["resets_at"] as? String).flatMap(parseDate))
            }
        }
        return [("seven_day_opus", "Opus"), ("seven_day_sonnet", "Sonnet")].compactMap { key, label in
            legacy(key).map { UsageLimit(label: label, percent: $0.0, resetsAt: $0.1) }
        }
    }

    private static func extraUsage(_ value: Any?) -> ExtraUsage? {
        guard let e = value as? [String: Any], let enabled = e["is_enabled"] as? Bool else { return nil }
        return ExtraUsage(isEnabled: enabled, monthlyLimit: number(e["monthly_limit"]),
                          usedCredits: number(e["used_credits"]), percent: number(e["utilization"]),
                          currency: e["currency"] as? String)
    }

    private static func number(_ value: Any?) -> Double? {
        // JSON booleans also arrive as NSNumber.
        guard let n = value as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID() else { return nil }
        return n.doubleValue
    }

    private static func parseDate(_ s: String) -> Date? {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = f.date(from: s) { return d }
        f.formatOptions = [.withInternetDateTime]
        return f.date(from: s)
    }

    enum TokenResult { case success(String), failure(String) }

    /// The CLI stores `{"claudeAiOauth": {"accessToken": …, "expiresAt": <ms>, …}}` under account = $USER.
    ///
    /// Read through `/usr/bin/security`, as the CLI itself does, not `SecItemCopyMatching`: the CLI writes the
    /// item with that tool, so the item's access list trusts it. The CLI rewrites the item on every token
    /// refresh, which reset any "Always Allow" given to Agent Tiles and brought the keychain prompt back.
    static func readAccessToken(service: String) -> TokenResult {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/security")
        process.arguments = ["find-generic-password", "-s", service, "-a", NSUserName(), "-w"]
        let out = Pipe()
        process.standardOutput = out
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch {
            return .failure("Couldn't read the Claude Code sign-in (\(error.localizedDescription)).")
        }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        switch process.terminationStatus {
        case 0: break
        case 44: return .failure("Not signed in to Claude Code for this account.")  // errSecItemNotFound
        default: return .failure("Couldn't read the Claude Code sign-in (security exit \(process.terminationStatus)).")
        }
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let oauth = json["claudeAiOauth"] as? [String: Any],
              let token = oauth["accessToken"] as? String, !token.isEmpty
        else { return .failure("This account isn't signed in with a Claude subscription.") }
        if let expires = oauth["expiresAt"] as? Double, Date(timeIntervalSince1970: expires / 1000) < .now {
            return .failure("Sign-in expired. Run claude in a terminal to refresh it.")
        }
        return .success(token)
    }
}

/// When the next usage request for an account may be sent. Kept in UserDefaults so relaunching the app
/// doesn't add requests: the endpoint is rate-limited per account, and every running `claude` also polls it.
enum UsageBackoff {
    static let interval: TimeInterval = 280  // just under the 5-minute refresh timer

    private static func key(_ dir: URL) -> String { "usage.nextAllowed." + dir.standardizedFileURL.path }

    static func nextAllowed(for dir: URL) -> Date? { UserDefaults.standard.object(forKey: key(dir)) as? Date }

    static func set(_ date: Date, for dir: URL) { UserDefaults.standard.set(date, forKey: key(dir)) }

    static func canRequest(_ dir: URL) -> Bool { (nextAllowed(for: dir) ?? .distantPast) <= .now }
}
