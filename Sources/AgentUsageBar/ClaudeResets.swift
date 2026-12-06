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
/// Persistent local ledger for banked resets across providers.
/// Records each reset's expiration date separately so remaining expiration time
/// is calculated locally without polling APIs — remote checks run at most once
/// per day (or when the user manually clicks Refresh) to reconcile newly added
/// or used resets against the log.
enum ResetLedger {
    struct Entry: Codable, Equatable {
        let id: String
        let provider: String
        let title: String
        let expiresAt: Double?
        let recordedAt: Double
        var status: String // "active", "used", "expired"
        var updatedAt: Double
    }

    private struct StoreFile: Codable {
        var lastChecked: [String: Double] = [:]
        var entries: [Entry] = []
    }

    private static let lock = NSLock()
    private static var loaded: StoreFile?

    private static var fileURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        let dir = base.appending(path: "AgentUsageBar", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appending(path: "resets-log.json")
    }

    private static func loadLocked() -> StoreFile {
        if let loaded { return loaded }
        if let data = try? Data(contentsOf: fileURL),
           let decoded = try? JSONDecoder().decode(StoreFile.self, from: data) {
            loaded = decoded
            return decoded
        }
        let empty = StoreFile()
        loaded = empty
        return empty
    }

    private static func saveLocked(_ store: StoreFile) {
        loaded = store
        if let data = try? JSONEncoder().encode(store) {
            try? data.write(to: fileURL, options: .atomic)
        }
    }

    static func lastChecked(provider: Provider) -> Date? {
        lock.withLock {
            loadLocked().lastChecked[provider.rawValue].map { Date(timeIntervalSince1970: $0) }
        }
    }

    /// Computes active banked resets locally from the logged expiration dates (auto-expiring past ones).
    static func activeResets(provider: Provider, now: Date = Date()) -> [BankedReset] {
        let nowEpoch = now.timeIntervalSince1970
        return lock.withLock {
            var store = loadLocked()
            var changed = false
            for idx in store.entries.indices {
                if store.entries[idx].provider == provider.rawValue,
                   store.entries[idx].status == "active",
                   let exp = store.entries[idx].expiresAt, exp <= nowEpoch {
                    store.entries[idx].status = "expired"
                    store.entries[idx].updatedAt = nowEpoch
                    changed = true
                }
            }
            if changed { saveLocked(store) }
            return store.entries
                .filter { $0.provider == provider.rawValue && $0.status == "active" }
                .map { BankedReset(title: $0.title, expiresAt: $0.expiresAt.map { Date(timeIntervalSince1970: $0) }) }
                .sorted { ($0.expiresAt ?? .distantFuture) < ($1.expiresAt ?? .distantFuture) }
        }
    }

    /// Reconciles freshly observed resets against the local log, marking consumed resets
    /// as "used", expired ones as "expired", and recording newly granted resets.
    static func reconcile(provider: Provider, fresh: [BankedReset], now: Date = Date()) {
        let nowEpoch = now.timeIntervalSince1970
        lock.withLock {
            var store = loadLocked()
            // 1. Mark expired active entries.
            for idx in store.entries.indices where store.entries[idx].provider == provider.rawValue && store.entries[idx].status == "active" {
                if let exp = store.entries[idx].expiresAt, exp <= nowEpoch {
                    store.entries[idx].status = "expired"
                    store.entries[idx].updatedAt = nowEpoch
                }
            }

            // 2. Match fresh resets against existing active entries (multiset match by title + rounded expiresAt).
            var unmatchedFresh = fresh
            for idx in store.entries.indices where store.entries[idx].provider == provider.rawValue && store.entries[idx].status == "active" {
                let entry = store.entries[idx]
                if let matchIdx = unmatchedFresh.firstIndex(where: { r in
                    r.title == entry.title && {
                        switch (r.expiresAt?.timeIntervalSince1970, entry.expiresAt) {
                        case (nil, nil): return true
                        case let (a?, b?): return abs(a - b) < 60
                        default: return false
                        }
                    }()
                }) {
                    unmatchedFresh.remove(at: matchIdx)
                } else {
                    store.entries[idx].status = "used"
                    store.entries[idx].updatedAt = nowEpoch
                }
            }

            // 3. Log newly seen resets.
            for added in unmatchedFresh {
                let entry = Entry(
                    id: UUID().uuidString,
                    provider: provider.rawValue,
                    title: added.title,
                    expiresAt: added.expiresAt?.timeIntervalSince1970,
                    recordedAt: nowEpoch,
                    status: "active",
                    updatedAt: nowEpoch
                )
                store.entries.append(entry)
            }

            // Keep log compact (retain all active entries + up to 40 most recent historical used/expired entries).
            let active = store.entries.filter { $0.status == "active" }
            let history = store.entries.filter { $0.status != "active" }
                .sorted { $0.updatedAt > $1.updatedAt }
                .prefix(40)
            store.entries = active + history
            store.lastChecked[provider.rawValue] = nowEpoch
            saveLocked(store)
        }
    }
}

enum ClaudeResets {
    static let timeout: TimeInterval = 15
    private static let cacheKey = "claude.bankedResets.cache.v1"
    private static let fetchedAtKey = "claude.bankedResets.fetchedAt.v1"
    private static let backoffUntilKey = "claude.bankedResets.backoffUntil.v1"
    /// Check remote resets at most once per day (24h); manual Refresh passes `force: true`.
    static let cacheTTL: TimeInterval = 86_400

    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.timeoutIntervalForRequest = timeout
        return URLSession(configuration: config)
    }()

    static func cached(now: Date = Date()) -> [BankedReset] {
        let logged = ResetLedger.activeResets(provider: .claude, now: now)
        if !logged.isEmpty || ResetLedger.lastChecked(provider: .claude) != nil {
            return logged
        }
        guard let raw = UserDefaults.standard.array(forKey: cacheKey) as? [[String: Any]] else { return [] }
        return raw.compactMap { item -> BankedReset? in
            guard let title = item["title"] as? String else { return nil }
            let expires = (item["expiresAt"] as? Double).map { Date(timeIntervalSince1970: $0) }
            if let expires, expires <= now { return nil }
            return BankedReset(title: title, expiresAt: expires)
        }
        .sorted { ($0.expiresAt ?? .distantFuture) < ($1.expiresAt ?? .distantFuture) }
    }

    private static func saveCache(_ resets: [BankedReset], now: Date) {
        ResetLedger.reconcile(provider: .claude, fresh: resets, now: now)
        let encoded: [[String: Any]] = resets.map { reset in
            var dict: [String: Any] = ["title": reset.title]
            if let expires = reset.expiresAt { dict["expiresAt"] = expires.timeIntervalSince1970 }
            return dict
        }
        UserDefaults.standard.set(encoded, forKey: cacheKey)
        UserDefaults.standard.set(now.timeIntervalSince1970, forKey: fetchedAtKey)
        UserDefaults.standard.removeObject(forKey: backoffUntilKey)
    }

    static func read(cliExecutable: URL, now: Date = Date(), force: Bool = false) -> [BankedReset]? {
        let existing = cached(now: now)
        let lastLedgerCheck = ResetLedger.lastChecked(provider: .claude)?.timeIntervalSince1970 ?? 0
        let fetchedAt = max(lastLedgerCheck, UserDefaults.standard.double(forKey: fetchedAtKey))
        let backoffUntil = UserDefaults.standard.double(forKey: backoffUntilKey)

        // Check at most once per day (both empty and non-empty responses), unless manual Refresh overrides.
        if !force, fetchedAt > 0, now.timeIntervalSince1970 - fetchedAt < cacheTTL {
            return existing
        }
        if !force, backoffUntil > now.timeIntervalSince1970 {
            return existing
        }

        guard let token = accessToken() else {
            if !force {
                UserDefaults.standard.set(now.addingTimeInterval(300).timeIntervalSince1970, forKey: backoffUntilKey)
            }
            return existing
        }
        var request = URLRequest(url: URL(string: "https://api.anthropic.com/api/oauth/usage?cedar_ember=1&skip_spend=1")!)
        request.timeoutInterval = timeout
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("oauth-2025-04-20", forHTTPHeaderField: "anthropic-beta")
        request.setValue("cli", forHTTPHeaderField: "x-app")
        request.setValue("claude-cli/\(version(of: cliExecutable)) (external, cli)", forHTTPHeaderField: "User-Agent")

        let done = DispatchSemaphore(value: 0)
        var body: Data?
        var statusCode = 0
        var retryAfterSeconds: TimeInterval?
        let task = session.dataTask(with: request) { data, response, _ in
            if let http = response as? HTTPURLResponse {
                statusCode = http.statusCode
                if let rawRetry = http.value(forHTTPHeaderField: "Retry-After"), let val = TimeInterval(rawRetry) {
                    retryAfterSeconds = val
                }
            }
            if statusCode == 200 { body = data }
            done.signal()
        }
        task.resume()
        if done.wait(timeout: .now() + timeout + 2) == .timedOut {
            task.cancel()
        }
        guard let body,
              let json = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any],
              let status = json["cedar_ember"] as? [String: Any] else {
            let defaultDelay: TimeInterval = statusCode == 429 ? 600 : 180
            let delay = statusCode == 429
                ? min(1800, max(60, retryAfterSeconds ?? 600))
                : defaultDelay
            UserDefaults.standard.set(now.addingTimeInterval(delay).timeIntervalSince1970, forKey: backoffUntilKey)
            return existing
        }
        let parsed = grants(status, now: now)
        saveCache(parsed, now: now)
        return parsed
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
