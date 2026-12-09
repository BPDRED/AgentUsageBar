// SPDX-License-Identifier: MIT

import Foundation

enum ClaudeReader {
    static let timeout: TimeInterval = 25

    static func read(
        home: String = NSHomeDirectory(),
        configDir: String? = nil,
        now: Date = Date(),
        forceResets: Bool = false,
        forceRescan: Bool = false,
        skipProfileFetch: Bool = false
    ) -> ProviderReport {
        var cliProblem = missingCLI
        var connection = CLIConnection.missing

        if let exe = executable(home: home, forceRescan: forceRescan) {
            connection = .unknown
            switch askCLI(exe, home: home, configDir: configDir) {
            case .success(var report):
                if configDir == nil {
                    // Both requests share one Keychain lookup, made only if either needs it.
                    let tokens = ClaudeResets.TokenLookup()
                    if let resets = ClaudeResets.read(cliExecutable: exe, now: now, force: forceResets, tokens: tokens) {
                        report.bankedResets = resets
                    }
                    // A billing day or date set by the user wins anyway, so skip the profile request.
                    let expiry = skipProfileFetch
                        ? ClaudeResets.cachedSubscriptionExpiry(now: now)
                        : ClaudeResets.subscriptionExpiry(cliExecutable: exe, now: now, force: forceResets, tokens: tokens)
                    if let expiry {
                        report.subscriptionExpiresAt = expiry.date
                        report.subscriptionDateIsEstimate = expiry.isEstimate
                    }
                }
                return report
            case .failure(let problem):
                cliProblem = problem
                if problem != signedOut,
                   let output = Shell.run(exe, ["auth", "status"], environment: environment(for: exe, home: home, configDir: configDir),
                                             in: URL(fileURLWithPath: home), timeout: 5),
                   let status = authConnection(output.stdout) {
                    connection = status
                }
                if cliProblem == signedOut { connection = .signedOut }
                if connection == .signedOut { cliProblem = signedOut }
            }
        }

        if configDir != nil {
            return ProviderReport(provider: .claude, problem: cliProblem, autoStartProblem: cliProblem, cliConnection: connection)
        }

        return historyReport(home: home, now: now, cliProblem: cliProblem, connection: connection)
    }

    static func historyReport(home: String, now: Date, cliProblem: String, connection: CLIConnection) -> ProviderReport {
        var report = fromAppHistory(home: home, now: now)
        if home == NSHomeDirectory() { report.bankedResets = ClaudeResets.cached(now: now) }
        report.autoStartProblem = cliProblem
        report.cliConnection = connection
        return report
    }

    static let missingCLI = "Install the Claude Code CLI to start a session."
    static let signedOut = "Claude Code is signed out — run claude auth login"

    static func authConnection(_ data: Data) -> CLIConnection? {
        guard let loggedIn = CLIDiagnostic.object(data)?["loggedIn"] as? Bool else { return nil }
        return loggedIn ? .connected : .signedOut
    }

    static func executable(home: String, forceRescan: Bool = false) -> URL? {
        Executables.cachedExecutable(key: "claude.\(home)", forceRescan: forceRescan) {
            let folders = [
                home + "/.local/bin",
                home + "/.claude/local",
                "/opt/homebrew/bin",
                "/usr/local/bin"
            ] + Executables.toolFolders(home: home, forceRescan: forceRescan)
            return Executables.first(folders.map { $0 + "/claude" })
        }
    }

    static func environment(for executable: URL, home: String, configDir: String? = nil) -> [String: String] {
        let keep: Set<String> = [
            "DISABLE_TELEMETRY",
            "DISABLE_ERROR_REPORTING",
            "CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC"
        ]
        var env = ProcessInfo.processInfo.environment.filter { key, _ in
            keep.contains(key) || (!key.hasPrefix("CLAUDE") && !key.hasPrefix("ANTHROPIC_"))
        }
        env["DISABLE_AUTOUPDATER"] = "1"
        if let configDir { env["CLAUDE_CONFIG_DIR"] = configDir }
        let pathParts = [executable.deletingLastPathComponent().path, "/opt/homebrew/bin", "/usr/local/bin"]
            + Executables.toolFolders(home: home)
            + [env["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin"]
        env["PATH"] = pathParts.joined(separator: ":")
        return env
    }

    static func askCLI(_ exe: URL, home: String, configDir: String? = nil) -> Result<ProviderReport, String> {
        let arguments = [
            "--print", "--input-format", "stream-json", "--output-format", "stream-json", "--verbose",
            "--no-session-persistence", "--tools", "", "--strict-mcp-config",
            "--mcp-config", "{\"mcpServers\":{}}", "--setting-sources", "",
            "--settings", "{\"disableAllHooks\":true}"
        ]
        guard let channel = LineChannel(
            executable: exe,
            arguments: arguments,
            environment: environment(for: exe, home: home, configDir: configDir),
            timeout: timeout
        ) else {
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
                    if error.contains("supported") || error.contains("unknown") {
                        return .failure("Update Claude Code to read limits.")
                    }
                    if CLIDiagnostic.requiresSignIn(response) {
                        return .failure(signedOut)
                    }
                    return .failure("Claude Code couldn't read usage.")
                }
                return .success(response["response"] as? [String: Any] ?? [:])
            }
            return .failure("Claude Code didn't answer in time.")
        }

        if case .failure(let problem) = ask("initialize", ["subtype": "initialize"]) {
            return .failure(problem)
        }
        switch ask("usage", ["subtype": "get_usage", "skip_behaviors": true]) {
        case .failure(let problem):
            return .failure(problem)
        case .success(let result):
            return liveReport(result, now: Date())
        }
    }

    static func liveReport(_ result: [String: Any], now: Date) -> Result<ProviderReport, String> {
        guard result["rate_limits_available"] as? Bool == true,
              let limits = result["rate_limits"] as? [String: Any] else {
            return .failure("Claude Code has no plan limits available. Check your account with claude /login.")
        }

        var report = ProviderReport(
            provider: .claude,
            plan: (result["subscription_type"] as? String)?.capitalized,
            source: "Claude Code (live)",
            cliConnection: .connected,
            observedAt: now
        )
        let standardKeys: [(String, String, Bool)] = [
            ("five_hour", "5-hour session", true),
            ("seven_day", "Weekly", false),
            ("seven_day_opus", "Weekly · Opus", false),
            ("seven_day_sonnet", "Weekly · Sonnet", false)
        ]
        for (key, title, isSession) in standardKeys {
            guard let window = limits[key] as? [String: Any],
                  let used = JSONValue.double(window["utilization"]) else { continue }
            let resets = JSONValue.iso(window["resets_at"])
            let expired = resets.map { $0 <= now } ?? false
            if expired && !isSession { continue }
            report.windows.append(UsageWindow(
                id: "claude.\(key)",
                title: title,
                usedPercent: expired ? 0 : min(100, max(0, used)),
                resetsAt: expired ? nil : resets,
                isSession: isSession
            ))
        }

        for entry in limits["model_scoped"] as? [[String: Any]] ?? [] {
            guard let name = entry["display_name"] as? String,
                  let used = JSONValue.double(entry["utilization"]) else { continue }
            let resets = JSONValue.iso(entry["resets_at"])
            if let resets, resets <= now { continue }
            if report.windows.contains(where: { $0.title == "Weekly · \(name)" }) { continue }
            report.windows.append(UsageWindow(
                id: "claude.scoped.\(name)",
                title: "Weekly · \(name)",
                usedPercent: min(100, max(0, used)),
                resetsAt: resets
            ))
        }

        if let extra = limits["extra_usage"] as? [String: Any],
           extra["is_enabled"] as? Bool == true,
           let used = JSONValue.double(extra["used_credits"]),
           let cap = JSONValue.double(extra["monthly_limit"]),
           cap > 0 {
            report.notes.append("Extra usage this month: \(Int((used / cap * 100).rounded()))% of your cap")
        }

        if report.windows.isEmpty {
            return .failure("Claude Code reported no limits.")
        }
        return .success(report)
    }

    struct Sample {
        let date: Date
        let org: String?
        let used: [String: Double]
    }

    static let windowKeys: [(key: String, title: String, session: Bool)] = [
        ("fh", "5-hour session", true),
        ("sd", "Weekly", false),
        ("so", "Weekly · Opus", false),
        ("sn", "Weekly · Sonnet", false)
    ]

    static func historyURL(home: String) -> URL {
        URL(fileURLWithPath: home + "/Library/Application Support/Claude/plan-usage-history.json")
    }

    static func samples(_ data: Data) -> [Sample]? {
        guard data.count <= 4 << 20,
              let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let version = JSONValue.int(json["version"]),
              version == 1 || version == 2,
              let entries = json["samples"] as? [[String: Any]] else { return nil }

        return entries.compactMap { entry -> Sample? in
            guard let ms = JSONValue.double(entry["t"]), ms > 0 else { return nil }
            let values = version == 1 ? entry : (entry["u"] as? [String: Any] ?? [:])
            var used: [String: Double] = [:]
            for window in windowKeys {
                if let value = JSONValue.double(values[window.key]) {
                    used[window.key] = min(100, max(0, value))
                }
            }
            return Sample(date: Date(timeIntervalSince1970: ms / 1000), org: entry["org"] as? String, used: used)
        }
        .sorted { $0.date < $1.date }
    }

    static func fromAppHistory(home: String, now: Date) -> ProviderReport {
        let appInstalled = FileManager.default.fileExists(atPath: "/Applications/Claude.app")
        guard let data = try? Data(contentsOf: historyURL(home: home)),
              let all = samples(data),
              let latest = all.last else {
            return .failed(
                .claude,
                appInstalled
                    ? "No limits yet. Turn on the Claude app's menu bar icon (Claude ▸ Settings) — it only checks limits while that icon is on."
                    : "Install and sign in to Claude Code, or install the Claude app."
            )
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
                    report.windows.append(UsageWindow(
                        id: "claude.five_hour",
                        title: window.title,
                        usedPercent: used,
                        resetsAt: reset,
                        resetIsEstimate: true,
                        isSession: true
                    ))
                } else {
                    let reset = weeklyRenewal(history, key: window.key, after: latest.date)
                    if let reset, reset <= now { continue }
                    if reset == nil, age >= 86_400 { continue }
                    report.windows.append(UsageWindow(
                        id: "claude.\(window.key)",
                        title: window.title,
                        usedPercent: used,
                        resetsAt: reset,
                        resetIsEstimate: true
                    ))
                }
            }
        }

        if let expiry = ClaudeResets.cachedSubscriptionExpiry(now: now) {
            report.subscriptionExpiresAt = expiry.date
            report.subscriptionDateIsEstimate = expiry.isEstimate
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

    static func sessionStart(_ history: [Sample], length: TimeInterval) -> Date? {
        guard var index = history.indices.last, (history[index].used["fh"] ?? 0) > 0 else { return nil }
        while index > 0,
              let before = history[index - 1].used["fh"],
              before > 0,
              before <= (history[index].used["fh"] ?? 0) + 1,
              history[index].date.timeIntervalSince(history[index - 1].date) < length {
            index -= 1
        }
        return history[index].date
    }

    static func weeklyRenewal(_ history: [Sample], key: String, after reading: Date) -> Date? {
        var lastDrop: (earliest: Date, latest: Date)?
        for index in history.indices.dropFirst() {
            guard let before = history[index - 1].used[key],
                  let after = history[index].used[key],
                  after + 1 < before else { continue }
            lastDrop = (history[index - 1].date, history[index].date)
        }
        guard let drop = lastDrop else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .gmt
        let hour = calendar.dateInterval(of: .hour, for: drop.earliest)?.start ?? drop.earliest
        let next = hour.addingTimeInterval(3600)
        var moment = next <= drop.latest ? next : drop.latest
        while moment <= reading {
            moment.addTimeInterval(7 * 86_400)
        }
        return moment
    }
}
