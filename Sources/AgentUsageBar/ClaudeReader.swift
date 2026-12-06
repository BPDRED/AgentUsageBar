// SPDX-License-Identifier: GPL-3.0-or-later
// Adapted from vorssaint-utils (https://github.com/vorssaint/vorssaint-utils),
// Copyright (C) 2026 Vorssaint. Modifications (C) 2026 the Agent Usage Bar author.

import Foundation

/// Claude limits, in the same two tiers vorssaint-utils uses:
/// 1. A standalone, signed-in `claude` CLI, asked through its stream-json
///    control protocol (`get_usage`) — the same data as `/usage`. No prompt,
///    tool, MCP server or hook runs, and Claude Code handles its own sign-in.
/// 2. Otherwise, the percentages the Claude desktop app saves every few
///    minutes in `plan-usage-history.json` (only while its menu bar icon is
///    on). That file has no reset times, so those are estimated from history.
enum ClaudeReader {
    static let timeout: TimeInterval = 25

    static func read(home: String = NSHomeDirectory(), configDir: String? = nil, now: Date = Date(),
                     forceResets: Bool = false, forceRescan: Bool = false) -> ProviderReport {
        var cliProblem: String?
        if let exe = executable(home: home, forceRescan: forceRescan) {
            switch askCLI(exe, home: home, configDir: configDir) {
            case .success(var report):
                // Held resets come from a second, read-only request (checked at most once/day; manual Refresh overrides).
                if configDir == nil, let resets = ClaudeResets.read(cliExecutable: exe, now: now, force: forceResets) {
                    report.bankedResets = resets
                }
                return report
            case .failure(let problem): cliProblem = problem
            }
        }
        if configDir != nil {
            return .failed(.claude, cliProblem ?? "Sign in to this Claude CLI account.")
        }
        var report = fromAppHistory(home: home, now: now)
        let cachedResets = ClaudeResets.cached(now: now)
        if !cachedResets.isEmpty { report.bankedResets = cachedResets }
        if let cliProblem, report.windows.isEmpty {
            report.problem = [cliProblem, report.problem].compactMap { $0 }.joined(separator: " ")
        }
        return report
    }

    // MARK: Tier 1 — Claude Code CLI

    /// Installer, Homebrew, npm and Node version-manager locations. The copy
    /// bundled inside the Claude desktop app is skipped: it has no sign-in.
    static func executable(home: String, forceRescan: Bool = false) -> URL? {
        Executables.cachedExecutable(key: "claude.\(home)", forceRescan: forceRescan) {
            let folders = [home + "/.local/bin", home + "/.claude/local", "/opt/homebrew/bin", "/usr/local/bin"]
                + Executables.toolFolders(home: home, forceRescan: forceRescan)
            return Executables.first(folders.map { $0 + "/claude" })
        }
    }

    static func environment(for executable: URL, home: String, configDir: String? = nil) -> [String: String] {
        let keep = ["DISABLE_TELEMETRY", "DISABLE_ERROR_REPORTING", "CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC"]
        // Tokens/routing inherited from whoever launched us must not replace
        // Claude Code's own sign-in.
        var env = ProcessInfo.processInfo.environment.filter {
            keep.contains($0.key) || (!$0.key.hasPrefix("CLAUDE") && !$0.key.hasPrefix("ANTHROPIC_"))
        }
        env["DISABLE_AUTOUPDATER"] = "1"
        if let configDir { env["CLAUDE_CONFIG_DIR"] = configDir }
        let path = [executable.deletingLastPathComponent().path, "/opt/homebrew/bin", "/usr/local/bin"]
            + Executables.toolFolders(home: home) + [env["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin"]
        env["PATH"] = path.joined(separator: ":")
        return env
    }

    static func askCLI(_ exe: URL, home: String, configDir: String? = nil) -> Result<ProviderReport, String> {
        let arguments = ["--print", "--input-format", "stream-json", "--output-format", "stream-json", "--verbose",
                         "--no-session-persistence", "--tools", "", "--strict-mcp-config",
                         "--mcp-config", "{\"mcpServers\":{}}", "--setting-sources", "",
                         "--settings", "{\"disableAllHooks\":true}"]
        guard let channel = LineChannel(executable: exe, arguments: arguments,
                                        environment: environment(for: exe, home: home, configDir: configDir), timeout: timeout) else {
            return .failure("Couldn't start Claude Code.")
        }
        defer { channel.close() }

        func ask(_ id: String, _ request: [String: Any]) -> Result<[String: Any], String> {
            guard channel.send(["type": "control_request", "request_id": id, "request": request]) else {
                return .failure("Claude Code stopped answering.")
            }
            while let message = channel.next() {
                guard message["type"] as? String == "control_response",
                      let response = message["response"] as? [String: Any],
                      response["request_id"] as? String == id else { continue }
                guard response["subtype"] as? String == "success" else {
                    let error = (response["error"] as? String ?? "").lowercased()
                    if error.contains("supported") || error.contains("unknown") { return .failure("Update Claude Code to read limits.") }
                    if error.contains("auth") || error.contains("login") { return .failure("Claude Code is signed out.") }
                    return .failure("Claude Code couldn't read usage.")
                }
                return .success(response["response"] as? [String: Any] ?? [:])
            }
            return .failure("Claude Code didn't answer in time.")
        }

        if case .failure(let problem) = ask("initialize", ["subtype": "initialize"]) { return .failure(problem) }
        switch ask("usage", ["subtype": "get_usage", "skip_behaviors": true]) {
        case .failure(let problem): return .failure(problem)
        case .success(let result):
            guard result["rate_limits_available"] as? Bool == true, let limits = result["rate_limits"] as? [String: Any] else {
                return .failure("Claude Code CLI isn't signed in to a Claude plan (run `claude` then /login).")
            }
            var report = ProviderReport(provider: .claude, plan: (result["subscription_type"] as? String)?.capitalized,
                                        source: "Claude Code (live)")
            let now = Date()
            let keys: [(String, String, Bool)] = [("five_hour", "5-hour session", true), ("seven_day", "Weekly", false),
                                                  ("seven_day_opus", "Weekly · Opus", false),
                                                  ("seven_day_sonnet", "Weekly · Sonnet", false)]
            for (key, title, session) in keys {
                guard let window = limits[key] as? [String: Any], let used = JSONValue.double(window["utilization"]) else { continue }
                let resets = JSONValue.iso(window["resets_at"])
                if let resets, resets <= now { continue } // renewed since; the old figure no longer applies
                report.windows.append(UsageWindow(id: "claude.\(key)", title: title, usedPercent: min(100, max(0, used)),
                                                  resetsAt: resets, isSession: session))
            }
            // Newer Claude Code lists per-model weekly allowances here (as T3 Code reads them).
            for entry in limits["model_scoped"] as? [[String: Any]] ?? [] {
                guard let name = entry["display_name"] as? String, let used = JSONValue.double(entry["utilization"]) else { continue }
                let resets = JSONValue.iso(entry["resets_at"])
                if let resets, resets <= now { continue }
                if report.windows.contains(where: { $0.title == "Weekly · \(name)" }) { continue }
                report.windows.append(UsageWindow(id: "claude.scoped.\(name)", title: "Weekly · \(name)",
                                                  usedPercent: min(100, max(0, used)), resetsAt: resets))
            }
            if let extra = limits["extra_usage"] as? [String: Any], extra["is_enabled"] as? Bool == true,
               let used = JSONValue.double(extra["used_credits"]), let cap = JSONValue.double(extra["monthly_limit"]), cap > 0 {
                report.notes.append("Extra usage this month: \(Int((used / cap * 100).rounded()))% of your cap")
            }
            if report.windows.isEmpty { return .failure("Claude Code reported no limits.") }
            return .success(report)
        }
    }

    // MARK: Tier 2 — Claude desktop app history

    struct Sample {
        let date: Date
        let org: String?
        let used: [String: Double]
    }

    static let windowKeys: [(key: String, title: String, session: Bool)] = [
        ("fh", "5-hour session", true), ("sd", "Weekly", false), ("so", "Weekly · Opus", false), ("sn", "Weekly · Sonnet", false)]

    static func historyURL(home: String) -> URL {
        URL(fileURLWithPath: home + "/Library/Application Support/Claude/plan-usage-history.json")
    }

    static func samples(_ data: Data) -> [Sample]? {
        guard data.count <= 4 << 20,
              let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let version = JSONValue.int(json["version"]), version == 1 || version == 2,
              let entries = json["samples"] as? [[String: Any]] else { return nil }
        return entries.compactMap { entry -> Sample? in
            guard let ms = JSONValue.double(entry["t"]), ms > 0 else { return nil }
            let values = version == 1 ? entry : (entry["u"] as? [String: Any] ?? [:])
            var used: [String: Double] = [:]
            for window in windowKeys {
                if let value = JSONValue.double(values[window.key]) { used[window.key] = min(100, max(0, value)) }
            }
            return Sample(date: Date(timeIntervalSince1970: ms / 1000), org: entry["org"] as? String, used: used)
        }
        .sorted { $0.date < $1.date }
    }

    static func fromAppHistory(home: String, now: Date) -> ProviderReport {
        let appInstalled = FileManager.default.fileExists(atPath: "/Applications/Claude.app")
        guard let data = try? Data(contentsOf: historyURL(home: home)), let all = samples(data), let latest = all.last else {
            return .failed(.claude, appInstalled
                ? "No limits yet. Turn on the Claude app's menu bar icon (Claude ▸ Settings) — it only checks limits while that icon is on."
                : "Install and sign in to Claude Code, or install the Claude app.")
        }
        let history = all.filter { $0.org == latest.org }
        let age = now.timeIntervalSince(latest.date)
        var report = ProviderReport(provider: .claude, source: "Claude app history · resets estimated", observedAt: latest.date)

        if age < 7 * 86_400 {
            for window in windowKeys {
                guard let used = latest.used[window.key] else { continue }
                if window.session {
                    let length: TimeInterval = 5 * 3600
                    guard age < length else { continue }
                    let reset = used > 0 ? sessionStart(history, length: length).map { $0.addingTimeInterval(length) } : nil
                    if let reset, reset <= now { continue }
                    report.windows.append(UsageWindow(id: "claude.fh", title: window.title, usedPercent: used,
                                                      resetsAt: reset, resetIsEstimate: true, isSession: true))
                } else {
                    let reset = weeklyRenewal(history, key: window.key, after: latest.date)
                    if let reset, reset <= now { continue }
                    if reset == nil, age >= 86_400 { continue }
                    report.windows.append(UsageWindow(id: "claude.\(window.key)", title: window.title, usedPercent: used,
                                                      resetsAt: reset, resetIsEstimate: true))
                }
            }
        }

        let lastCheck = "The Claude app last checked \(Format.relative(latest.date, now: now))."
        let hint = "It only checks while its menu bar icon is on (Claude ▸ Settings). Or install and sign in to the Claude Code CLI for live numbers."
        if report.windows.isEmpty {
            report.problem = "\(lastCheck) That reading is too old to trust. \(hint)"
        } else if age > 30 * 60 {
            report.notes.append("\(lastCheck) \(hint)")
        }
        return report
    }

    /// Start of the current run of non-zero session readings: the session
    /// began at (or just before) the first reading that saw it.
    static func sessionStart(_ history: [Sample], length: TimeInterval) -> Date? {
        guard var index = history.indices.last, (history[index].used["fh"] ?? 0) > 0 else { return nil }
        while index > 0, let before = history[index - 1].used["fh"], before > 0,
              before <= (history[index].used["fh"] ?? 0) + 1,
              history[index].date.timeIntervalSince(history[index - 1].date) < length {
            index -= 1
        }
        return history[index].date
    }

    /// A week renews every 7 days on a fixed schedule; the last visible drop
    /// in the readings places it. Allowances renew on the hour (UTC).
    static func weeklyRenewal(_ history: [Sample], key: String, after reading: Date) -> Date? {
        var lastDrop: (earliest: Date, latest: Date)?
        for index in history.indices.dropFirst() {
            guard let before = history[index - 1].used[key], let after = history[index].used[key], after + 1 < before else { continue }
            lastDrop = (history[index - 1].date, history[index].date)
        }
        guard let drop = lastDrop else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .gmt
        let hour = calendar.dateInterval(of: .hour, for: drop.earliest)?.start ?? drop.earliest
        let next = hour.addingTimeInterval(3600)
        var moment = next <= drop.latest ? next : drop.latest
        while moment <= reading { moment.addTimeInterval(7 * 86_400) }
        return moment
    }
}
