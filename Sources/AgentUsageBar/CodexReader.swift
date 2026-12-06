// SPDX-License-Identifier: GPL-3.0-or-later
// Adapted from vorssaint-utils (https://github.com/vorssaint/vorssaint-utils),
// Copyright (C) 2026 Vorssaint. Modifications (C) 2026 the Agent Usage Bar author.

import Foundation

/// Asks Codex's own `app-server` (JSON-RPC over stdio) for the account's
/// limits. Codex signs in with its own credentials; we never read them.
/// Read-only: `account/read` (no token refresh) and `account/rateLimits/read`.
/// We never call `account/rateLimitResetCredit/consume`.
enum CodexReader {
    static let timeout: TimeInterval = 20

    static func executable(home: String, forceRescan: Bool = false) -> URL? {
        Executables.cachedExecutable(key: "codex.\(home)", forceRescan: forceRescan) {
            let apps = ["/Applications/Codex.app", "/Applications/ChatGPT.app",
                        home + "/Applications/Codex.app", home + "/Applications/ChatGPT.app"]
            let bundled = apps.flatMap { [$0 + "/Contents/Resources/codex-cli/bin/codex", $0 + "/Contents/Resources/codex"] }
            let folders = [home + "/.local/bin", "/opt/homebrew/bin", "/usr/local/bin"] + Executables.toolFolders(home: home, forceRescan: forceRescan)
            return Executables.first(bundled + folders.map { $0 + "/codex" })
        }
    }

    static func environment(for executable: URL, home: String, codexHome: String? = nil) -> [String: String] {
        var env = ProcessInfo.processInfo.environment
        // A Finder-launched app only has the system PATH; an npm-installed
        // codex needs `node`, which usually sits beside it.
        let path = [executable.deletingLastPathComponent().path, "/opt/homebrew/bin", "/usr/local/bin"]
            + Executables.toolFolders(home: home) + [env["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin"]
        env["PATH"] = path.joined(separator: ":")
        env["LANG"] = "en_US.UTF-8"
        if let codexHome { env["CODEX_HOME"] = codexHome }
        return env
    }

    static func read(home: String = NSHomeDirectory(), codexHome: String? = nil, forceRescan: Bool = false) -> ProviderReport {
        guard let exe = executable(home: home, forceRescan: forceRescan) else {
            return .failed(.codex, "Codex not found. Install the Codex CLI or the ChatGPT/Codex app.")
        }
        guard let channel = LineChannel(executable: exe, arguments: ["-c", "features.plugins=false", "app-server"],
                                        environment: environment(for: exe, home: home, codexHome: codexHome), timeout: timeout) else {
            return .failed(.codex, "Couldn't start Codex.")
        }
        defer { channel.close() }

        var lastID = 0
        func ask(_ method: String, _ params: [String: Any] = [:]) -> Result<[String: Any], String> {
            lastID += 1
            let id = lastID
            guard channel.send(["id": id, "method": method, "params": params]) else { return .failure("Codex stopped answering.") }
            while let message = channel.next() {
                guard message["method"] == nil, JSONValue.int(message["id"]) == id else { continue }
                if let result = message["result"] as? [String: Any] { return .success(result) }
                let error = message["error"] as? [String: Any]
                let text = (error?["message"] as? String ?? "").lowercased()
                if JSONValue.int(error?["code"]) == -32601 || text.contains("unknown variant") || text.contains("method not found") {
                    return .failure("This Codex is too old to report limits. Update Codex.")
                }
                if text.contains("auth") || text.contains("not logged in") {
                    return .failure("Sign in to Codex with ChatGPT (run `codex login`).")
                }
                return .failure("Codex refused: \(error?["message"] as? String ?? "unknown error")")
            }
            return .failure("Codex didn't answer in time.")
        }

        let client: [String: Any] = ["name": "agent-usage-bar", "title": "Agent Usage Bar", "version": "1.0"]
        if case .failure(let problem) = ask("initialize", ["clientInfo": client, "capabilities": NSNull()]) {
            return .failed(.codex, problem)
        }
        _ = channel.send(["method": "initialized"])

        let account: [String: Any]
        switch ask("account/read", ["refreshToken": false]) {
        case .failure(let problem): return .failed(.codex, problem)
        case .success(let value): account = value
        }
        let info = account["account"] as? [String: Any]
        guard info?["type"] as? String == "chatgpt" else {
            return .failed(.codex, "Codex is signed out or uses an API key (no plan limits). Run `codex login` with ChatGPT.")
        }

        switch ask("account/rateLimits/read") {
        case .failure(let problem): return .failed(.codex, problem)
        case .success(let result): return report(result, plan: info?["planType"] as? String)
        }
    }

    static func report(_ result: [String: Any], plan: String?, now: Date = Date()) -> ProviderReport {
        var report = ProviderReport(provider: .codex, plan: plan.map { $0.prefix(1).uppercased() + $0.dropFirst() },
                                    source: "Codex app-server (live)")
        let snapshot = ((result["rateLimitsByLimitId"] as? [String: Any])?["codex"] as? [String: Any])
            ?? (result["rateLimits"] as? [String: Any])
        for slot in ["primary", "secondary"] {
            guard let window = snapshot?[slot] as? [String: Any], let used = JSONValue.double(window["usedPercent"]) else { continue }
            let minutes = JSONValue.int(window["windowDurationMins"])
            var resets = JSONValue.epoch(window["resetsAt"])
            if let end = resets, end <= now { resets = nil }
            // An unused window's reset rolls forward with time; it isn't a real date yet.
            if used < 0.5 { resets = nil }
            report.windows.append(UsageWindow(id: "codex.\(slot)", title: title(minutes: minutes, fallback: slot),
                                              usedPercent: min(100, max(0, used)), resetsAt: resets,
                                              isSession: (minutes ?? 0) > 0 && (minutes ?? 0) <= 12 * 60))
        }
        if report.windows.isEmpty, let individual = snapshot?["individualLimit"] as? [String: Any],
           let remaining = JSONValue.double(individual["remainingPercent"]) {
            report.windows.append(UsageWindow(id: "codex.individual", title: "Limit", usedPercent: min(100, max(0, 100 - remaining)),
                                              resetsAt: JSONValue.epoch(individual["resetsAt"])))
        }
        report.windows.sort { ($0.isSession ? 0 : 1) < ($1.isSession ? 0 : 1) }

        if let credits = snapshot?["credits"] as? [String: Any], credits["hasCredits"] as? Bool == true,
           let balance = credits["balance"] {
            report.notes.append("Credit balance: \(balance)")
        }
        if let banked = result["rateLimitResetCredits"] as? [String: Any] {
            let list = (banked["credits"] as? [[String: Any]] ?? []).filter {
                ($0["status"] as? String ?? "available") == "available"
                    && (JSONValue.epoch($0["expiresAt"]).map { $0 > now } ?? true)
            }
            let count = max(list.count, JSONValue.int(banked["availableCount"]) ?? 0)
            var resets = list.map { credit in
                BankedReset(title: credit["title"] as? String ?? "Full reset", expiresAt: JSONValue.epoch(credit["expiresAt"]))
            }
            .sorted { ($0.expiresAt ?? .distantFuture) < ($1.expiresAt ?? .distantFuture) }
            // The account can report more than it lists.
            while resets.count < count { resets.append(BankedReset(title: "Full reset", expiresAt: nil)) }
            ResetLedger.reconcile(provider: .codex, fresh: resets, now: now)
            report.bankedResets = ResetLedger.activeResets(provider: .codex, now: now)
        } else {
            report.bankedResets = ResetLedger.activeResets(provider: .codex, now: now)
        }
        if report.windows.isEmpty { report.problem = "Codex answered without limits." }
        return report
    }

    static func title(minutes: Int?, fallback: String) -> String {
        guard let minutes, minutes > 0 else { return fallback.capitalized }
        if minutes <= 12 * 60 { return minutes % 60 == 0 ? "\(minutes / 60)-hour session" : "\(minutes)-min session" }
        if (6 * 1440...8 * 1440).contains(minutes) { return "Weekly" }
        if minutes % 1440 == 0 { return "\(minutes / 1440)-day window" }
        return "\(minutes)-min window"
    }
}
