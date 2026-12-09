// SPDX-License-Identifier: MIT

import Foundation

enum CodexReader {
    static let signedOut = "Codex is signed out. Run codex login."
    static let timeout: TimeInterval = 20

    static func executable(home: String, forceRescan: Bool = false) -> URL? {
        Executables.cachedExecutable(key: "codex.\(home)", forceRescan: forceRescan) {
            let apps = [
                "/Applications/Codex.app",
                "/Applications/ChatGPT.app",
                home + "/Applications/Codex.app",
                home + "/Applications/ChatGPT.app"
            ]
            let bundled = apps.flatMap {
                [$0 + "/Contents/Resources/codex-cli/bin/codex", $0 + "/Contents/Resources/codex"]
            }
            let folders = [home + "/.local/bin", "/opt/homebrew/bin", "/usr/local/bin"]
                + Executables.toolFolders(home: home, forceRescan: forceRescan)
            return Executables.first(bundled + folders.map { $0 + "/codex" })
        }
    }

    static func environment(for executable: URL, home: String, codexHome: String? = nil) -> [String: String] {
        var env = ProcessInfo.processInfo.environment
        let pathParts = [executable.deletingLastPathComponent().path, "/opt/homebrew/bin", "/usr/local/bin"]
            + Executables.toolFolders(home: home)
            + [env["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin"]
        env["PATH"] = pathParts.joined(separator: ":")
        env["LANG"] = "en_US.UTF-8"
        if let codexHome { env["CODEX_HOME"] = codexHome }
        return env
    }

    static func read(home: String = NSHomeDirectory(), codexHome: String? = nil, forceRescan: Bool = false) -> ProviderReport {
        guard let exe = executable(home: home, forceRescan: forceRescan) else {
            return ProviderReport(provider: .codex, problem: "Codex not found. Install the Codex CLI or the ChatGPT/Codex app.", cliConnection: .missing)
        }
        guard let channel = LineChannel(
            executable: exe,
            arguments: ["-c", "features.plugins=false", "app-server"],
            environment: environment(for: exe, home: home, codexHome: codexHome),
            timeout: timeout
        ) else {
            return .failed(.codex, "Couldn't start Codex.")
        }
        defer { channel.close() }

        var nextId = 0
        func ask(_ method: String, _ params: [String: Any] = [:]) -> Result<[String: Any], String> {
            nextId += 1
            let id = nextId
            guard channel.send(["id": id, "method": method, "params": params]) else {
                return .failure("Codex stopped answering.")
            }
            while let message = channel.next() {
                guard message["method"] == nil, JSONValue.int(message["id"]) == id else { continue }
                if let result = message["result"] as? [String: Any] {
                    return .success(result)
                }
                let error = message["error"] as? [String: Any]
                let text = (error?["message"] as? String ?? "").lowercased()
                if JSONValue.int(error?["code"]) == -32601 || text.contains("unknown variant") || text.contains("method not found") {
                    return .failure("This Codex is too old to report limits. Update Codex.")
                }
                if let error, CLIDiagnostic.requiresSignIn(error) {
                    return .failure(signedOut)
                }
                return .failure("Codex refused: \(error?["message"] as? String ?? "unknown error")")
            }
            return .failure("Codex didn't answer in time.")
        }

        let client: [String: Any] = ["name": "agent-usage-bar", "title": "Agent Usage Bar", "version": "1.0"]
        if case .failure(let problem) = ask("initialize", ["clientInfo": client, "capabilities": NSNull()]) {
            return failure(problem)
        }
        _ = channel.send(["method": "initialized"])

        let account: [String: Any]
        switch ask("account/read", ["refreshToken": false]) {
        case .failure(let problem): return failure(problem)
        case .success(let value): account = value
        }

        let info = account["account"] as? [String: Any]
        let connection = accountConnection(account)
        guard info?["type"] as? String == "chatgpt" else {
            if connection == .signedOut { return failure(signedOut) }
            return ProviderReport(provider: .codex, problem: "Codex plan limits require a ChatGPT account.", cliConnection: connection)
        }

        switch ask("account/rateLimits/read") {
        case .failure(let problem): return failure(problem)
        case .success(let result):
            var built = report(result, plan: info?["planType"] as? String)
            built.subscriptionExpiresAt = readSubscriptionExpiry(home: home, codexHome: codexHome)
            built.subscriptionDateIsEstimate = false
            return built
        }
    }

    static func accountConnection(_ account: [String: Any]) -> CLIConnection {
        if account["account"] is [String: Any] { return .connected }
        if account["account"] is NSNull, account["requiresOpenaiAuth"] as? Bool != false { return .signedOut }
        return .unknown
    }

    private static func failure(_ problem: String) -> ProviderReport {
        ProviderReport(provider: .codex, problem: problem, cliConnection: problem == signedOut ? .signedOut : .unknown)
    }

    /// The paid plan's end date from the sign-in Codex keeps in `auth.json`.
    /// Decoded locally; nothing from the file is logged or sent anywhere.
    static func readSubscriptionExpiry(home: String, codexHome: String?) -> Date? {
        let path = (codexHome ?? (home + "/.codex")) + "/auth.json"
        guard let data = FileManager.default.contents(atPath: path), data.count <= 1 << 20,
              let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let tokens = json["tokens"] as? [String: Any],
              let idToken = tokens["id_token"] as? String else { return nil }
        return parseSubscriptionExpiryFromJWT(idToken)
    }

    /// Reads `chatgpt_subscription_active_until` from an ID token's payload (signature not checked).
    static func parseSubscriptionExpiryFromJWT(_ jwt: String) -> Date? {
        let parts = jwt.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count >= 2 else { return nil }
        var base64 = String(parts[1])
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        let remainder = base64.count % 4
        if remainder > 0 { base64 += String(repeating: "=", count: 4 - remainder) }
        guard let payload = Data(base64Encoded: base64),
              let json = (try? JSONSerialization.jsonObject(with: payload)) as? [String: Any],
              let auth = json["https://api.openai.com/auth"] as? [String: Any] else { return nil }
        return JSONValue.iso(auth["chatgpt_subscription_active_until"])
    }

    static func report(_ result: [String: Any], plan: String?, now: Date = Date()) -> ProviderReport {
        var report = ProviderReport(
            provider: .codex,
            plan: plan.map { $0.prefix(1).uppercased() + $0.dropFirst() },
            source: "Codex app-server (live)",
            cliConnection: .connected,
            observedAt: now
        )
        let snapshot = ((result["rateLimitsByLimitId"] as? [String: Any])?["codex"] as? [String: Any])
            ?? (result["rateLimits"] as? [String: Any])

        for slot in ["primary", "secondary"] {
            guard let window = snapshot?[slot] as? [String: Any],
                  let used = JSONValue.double(window["usedPercent"]) else { continue }
            let minutes = JSONValue.int(window["windowDurationMins"])
            var resets = JSONValue.epoch(window["resetsAt"])
            if let end = resets, end <= now { resets = nil }
            if used < 0.5 { resets = nil }
            report.windows.append(UsageWindow(
                id: "codex.\(slot)",
                title: title(minutes: minutes, fallback: slot),
                usedPercent: min(100, max(0, used)),
                resetsAt: resets,
                isSession: (minutes ?? 0) > 0 && (minutes ?? 0) <= 12 * 60
            ))
        }

        if report.windows.isEmpty,
           let individual = snapshot?["individualLimit"] as? [String: Any],
           let remaining = JSONValue.double(individual["remainingPercent"]) {
            report.windows.append(UsageWindow(
                id: "codex.individual",
                title: "Limit",
                usedPercent: min(100, max(0, 100 - remaining)),
                resetsAt: JSONValue.epoch(individual["resetsAt"])
            ))
        }
        report.windows.sort { ($0.isSession ? 0 : 1) < ($1.isSession ? 0 : 1) }

        if let credits = snapshot?["credits"] as? [String: Any],
           credits["hasCredits"] as? Bool == true,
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
                BankedReset(
                    title: credit["title"] as? String ?? "Full reset",
                    expiresAt: JSONValue.epoch(credit["expiresAt"])
                )
            }
            .sorted { ($0.expiresAt ?? .distantFuture) < ($1.expiresAt ?? .distantFuture) }
            while resets.count < count {
                resets.append(BankedReset(title: "Full reset", expiresAt: nil))
            }
            ResetLedger.reconcile(provider: .codex, fresh: resets, now: now)
            report.bankedResets = ResetLedger.activeResets(provider: .codex, now: now)
        } else {
            report.bankedResets = ResetLedger.activeResets(provider: .codex, now: now)
        }

        if report.windows.isEmpty {
            report.problem = "Codex answered without limits."
        }
        return report
    }

    static func title(minutes: Int?, fallback: String) -> String {
        guard let minutes, minutes > 0 else { return fallback.capitalized }
        if minutes <= 12 * 60 {
            return minutes % 60 == 0 ? "\(minutes / 60)-hour session" : "\(minutes)-min session"
        }
        if (6 * 1440...8 * 1440).contains(minutes) { return "Weekly" }
        if minutes % 1440 == 0 { return "\(minutes / 1440)-day window" }
        return "\(minutes)-min window"
    }
}
