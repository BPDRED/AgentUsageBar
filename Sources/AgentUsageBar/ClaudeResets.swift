import Foundation

/// Claude's held limit resets ("One full limit reset (November 2026)").
///
/// Claude Code's `get_usage` answer leaves them out; Claude Code itself asks
/// `GET /api/oauth/usage?cedar_ember=1` and reads `cedar_ember.grants`. The
/// server only lists them to Claude Code, so the request carries Claude Code's
/// own `x-app: cli` and User-Agent.
///
/// The sign-in is Claude Code's: its "Claude Code-credentials" Keychain entry,
/// read with macOS's `security` tool for this request only. The token is never
/// saved, refreshed or logged. Claude Code keeps it fresh itself, and the app
/// runs Claude Code on every check just before this read. Read-only: nothing
/// here can spend a reset.
enum ClaudeResets {
    static let timeout: TimeInterval = 15

    static func read(cliExecutable: URL) -> [BankedReset]? {
        guard let token = accessToken() else { return nil }
        var request = URLRequest(url: URL(string: "https://api.anthropic.com/api/oauth/usage?cedar_ember=1&skip_spend=1")!)
        request.timeoutInterval = timeout
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("oauth-2025-04-20", forHTTPHeaderField: "anthropic-beta")
        request.setValue("cli", forHTTPHeaderField: "x-app")
        request.setValue("claude-cli/\(version(of: cliExecutable)) (external, cli)", forHTTPHeaderField: "User-Agent")

        let done = DispatchSemaphore(value: 0)
        var body: Data?
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        URLSession(configuration: config).dataTask(with: request) { data, response, _ in
            if (response as? HTTPURLResponse)?.statusCode == 200 { body = data }
            done.signal()
        }.resume()
        guard done.wait(timeout: .now() + timeout + 2) == .success, let body,
              let json = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any],
              let status = json["cedar_ember"] as? [String: Any] else { return nil }
        return grants(status)
    }

    /// One row per reset left in each grant, soonest to expire first.
    static func grants(_ status: [String: Any], now: Date = Date()) -> [BankedReset] {
        var resets: [BankedReset] = []
        for grant in status["grants"] as? [[String: Any]] ?? [] {
            let left = JSONValue.int(grant["resets_left"]) ?? 0
            let ends = JSONValue.iso(grant["ends_at"])
            guard left > 0, ends.map({ $0 > now }) ?? true else { continue }
            let label = (grant["label"] as? String).map(shortLabel) ?? "Full limit reset"
            for _ in 0..<left { resets.append(BankedReset(title: label, expiresAt: ends)) }
        }
        return resets.sorted { ($0.expiresAt ?? .distantFuture) < ($1.expiresAt ?? .distantFuture) }
    }

    /// "One full limit reset (November 2026)" → "Full limit reset (November 2026)".
    static func shortLabel(_ label: String) -> String {
        label.hasPrefix("One ") ? String(label.dropFirst(4)).prefix(1).uppercased() + String(label.dropFirst(5)) : label
    }

    /// Claude Code's version from its install path (~/.local/share/claude/versions/<v>).
    static func version(of executable: URL) -> String {
        let resolved = executable.resolvingSymlinksInPath().lastPathComponent
        return resolved.first?.isNumber == true ? resolved : "2.1.337"
    }

    /// Claude Code's own access token, held in memory for one request.
    private static func accessToken() -> String? {
        let security = URL(fileURLWithPath: "/usr/bin/security")
        guard let (status, output) = Shell.run(security, ["find-generic-password", "-s", "Claude Code-credentials", "-w"],
                                               environment: ["PATH": "/usr/bin:/bin"],
                                               in: URL(fileURLWithPath: "/"), timeout: 30),
              status == 0,
              let json = (try? JSONSerialization.jsonObject(with: output)) as? [String: Any],
              let oauth = json["claudeAiOauth"] as? [String: Any],
              let token = oauth["accessToken"] as? String, !token.isEmpty else { return nil }
        // An expired token would only fail; Claude Code renews it on its next run.
        if let expires = JSONValue.epoch(oauth["expiresAt"]), expires <= Date() { return nil }
        return token
    }
}
