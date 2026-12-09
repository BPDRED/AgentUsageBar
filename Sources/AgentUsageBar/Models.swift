// SPDX-License-Identifier: MIT

import AppKit
import Darwin
import Foundation

enum Provider: String, CaseIterable, Identifiable, Codable, Sendable {
    case claude, codex, antigravity

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .claude: return "Claude"
        case .codex: return "Codex"
        case .antigravity: return "Antigravity"
        }
    }

    var shortName: String {
        self == .antigravity ? "AGY" : displayName
    }

    var cliBinaryName: String {
        self == .antigravity ? "agy" : rawValue
    }

    var sandboxPrefix: String { cliBinaryName }

    func isCLIInstalled(home: String = NSHomeDirectory()) -> Bool {
        switch self {
        case .claude: return ClaudeReader.executable(home: home) != nil
        case .codex: return CodexReader.executable(home: home) != nil
        case .antigravity: return AntigravityReader.cliExecutable(home: home) != nil
        }
    }
}

struct ConnectedAccount: Identifiable, Codable, Equatable, Hashable, Sendable {
    let id: String
    let provider: Provider
    var label: String
    let sandboxDir: String?

    var isDefault: Bool { sandboxDir == nil }
}

enum DepletedTimeMode: String, CaseIterable, Identifiable, Sendable {
    case clock, remaining

    var id: String { rawValue }
    var label: String { self == .clock ? "Clock" : "Remaining" }
}

enum AppearanceMode: String, CaseIterable, Identifiable, Sendable {
    case system, dark, light

    var id: String { rawValue }
    var label: String { rawValue.capitalized }
}

enum PanelTab: String, CaseIterable, Identifiable, Sendable {
    case priority, allUsage

    var id: String { rawValue }
    var label: String { self == .priority ? "Priority" : "All Usage" }
}

struct BankedReset: Hashable, Sendable {
    let title: String
    let expiresAt: Date?

    func expiresSoon(now: Date = Date()) -> Bool {
        guard let expiresAt else { return false }
        let remaining = expiresAt.timeIntervalSince(now)
        return remaining < 7 * 86_400
    }
}

struct UsageWindow: Identifiable, Hashable, Sendable {
    let id: String
    let title: String
    let usedPercent: Double
    let resetsAt: Date?
    var resetIsEstimate = false
    var isSession = false
    var isDisabled = false
}

enum CLIConnection: Equatable, Sendable {
    case unknown, connected, signedOut, missing
}

struct ProviderReport: Identifiable, Sendable {
    let provider: Provider
    var id: String { provider.rawValue }
    var plan: String?
    var source: String?
    var windows: [UsageWindow] = []
    var notes: [String] = []
    var bankedResets: [BankedReset] = []
    var problem: String?
    var autoStartProblem: String?
    var cliConnection: CLIConnection = .unknown
    var observedAt = Date()
    /// When the paid plan runs out or renews, if the provider says so.
    var subscriptionExpiresAt: Date? = nil
    /// True when the date is projected (e.g. a monthly renewal) rather than reported.
    var subscriptionDateIsEstimate: Bool = false

    static func failed(_ provider: Provider, _ problem: String) -> ProviderReport {
        ProviderReport(provider: provider, problem: problem)
    }

    static func isAntigravityThirdParty(_ window: UsageWindow) -> Bool {
        let lowerTitle = window.title.lowercased()
        let lowerId = window.id.lowercased()
        return lowerTitle.contains("claude") || lowerTitle.contains("gpt") || lowerId.contains("3p")
    }

    func visibleWindows(showAgyThirdParty: Bool) -> [UsageWindow] {
        guard provider == .antigravity, !showAgyThirdParty else { return windows }
        let native = windows.filter { !Self.isAntigravityThirdParty($0) }
        return native.isEmpty ? windows : native
    }

    var primaryWindows: [UsageWindow] {
        visibleWindows(showAgyThirdParty: false)
    }

    private func mostUsed(_ candidates: [UsageWindow]) -> UsageWindow? {
        candidates.max { $0.usedPercent < $1.usedPercent }
    }

    var sessionWindow: UsageWindow? {
        let primary = primaryWindows
        let sessions = primary.filter(\.isSession)
        return mostUsed(sessions.filter { !$0.isDisabled }) ?? mostUsed(sessions) ?? mostUsed(primary)
    }

    func sessionWindow(showAgyThirdParty _: Bool) -> UsageWindow? {
        sessionWindow
    }

    var weeklyWindow: UsageWindow? {
        let candidates = primaryWindows.filter { !$0.isSession }
        let weekly = candidates.filter { window in
            let lowerId = window.id.lowercased()
            let lowerTitle = window.title.lowercased()
            return !lowerId.contains("scoped")
                && (lowerTitle.contains("week") || lowerTitle.contains("7") || lowerId.contains("week") || lowerId.contains("seven"))
        }
        return mostUsed(weekly) ?? mostUsed(candidates)
    }

    func weeklyWindow(showAgyThirdParty _: Bool) -> UsageWindow? {
        weeklyWindow
    }

    /// When a used-up weekly limit that also gates `session` comes back, or nil if none does.
    /// Starting a session then would only bill paid extra usage (Claude) or fail.
    /// Antigravity groups have separate pools, so only the session's own group counts.
    func exhaustedWeeklyReset(for session: UsageWindow, now: Date) -> Date? {
        windows.compactMap { window -> Date? in
            guard !window.isSession, !window.isDisabled, window.usedPercent >= 100,
                  let reset = window.resetsAt, reset > now else { return nil }
            switch provider {
            case .claude: return window.id == "claude.seven_day" ? reset : nil
            case .codex: return reset
            case .antigravity: return Self.modelGroup(window) == Self.modelGroup(session) ? reset : nil
            }
        }.max()
    }

    /// "Gemini · Weekly" → "Gemini". Antigravity names each window after its model group.
    static func modelGroup(_ window: UsageWindow) -> String {
        window.title.components(separatedBy: " · ").first ?? window.title
    }

    /// The window Priority leads with and its label: the weekly limit, or the session
    /// (named as such) when no weekly limit was read.
    var priorityHeadline: (window: UsageWindow, title: String)? {
        if let weekly = weeklyWindow {
            let isWeekly = (weekly.id + " " + weekly.title).lowercased().contains("week") || weekly.id.contains("seven")
            return (weekly, isWeekly ? "Weekly" : weekly.title)
        }
        guard let session = sessionWindow else { return nil }
        return (session, session.isSession ? "Session" : session.title)
    }

    func urgentBankedReset(now: Date = Date()) -> BankedReset? {
        bankedResets.filter { reset in
            guard let remaining = reset.expiresAt?.timeIntervalSince(now) else { return false }
            return remaining > 0 && remaining < 6 * 86_400
        }.min { ($0.expiresAt ?? .distantFuture) < ($1.expiresAt ?? .distantFuture) }
    }

    func displayedBankedResets(now: Date = Date()) -> [BankedReset] {
        let sorted = bankedResets.sorted {
            ($0.expiresAt ?? .distantFuture) < ($1.expiresAt ?? .distantFuture)
        }
        guard let soonest = sorted.first else { return [] }
        let upcoming = sorted.filter { reset in
            guard let remaining = reset.expiresAt?.timeIntervalSince(now) else { return false }
            return remaining > 0 && remaining < 5 * 86_400
        }
        return upcoming.count >= 2 ? upcoming : [soonest]
    }
}

extension Format {
    /// Whole calendar days from today to the expiry day (negative once it has passed).
    static func subscriptionDaysRemaining(until expiresAt: Date, now: Date = Date(), calendar: Calendar = .current) -> Int {
        calendar.dateComponents([.day], from: calendar.startOfDay(for: now), to: calendar.startOfDay(for: expiresAt)).day ?? 0
    }

    /// "3 days · Dec 11", "Today · Dec 11", "Expired · Dec 11". Urgent under a week.
    static func subscriptionExpiryLabel(until expiresAt: Date, now: Date = Date(),
                                        calendar: Calendar = .current) -> (days: Int, text: String, isUrgent: Bool) {
        let days = subscriptionDaysRemaining(until: expiresAt, now: now, calendar: calendar)
        let dateStr = day(expiresAt)
        let text: String
        if days < 0 {
            text = "Expired · \(dateStr)"
        } else if days == 0 {
            text = "Today · \(dateStr)"
        } else if days == 1 {
            text = "1 day · \(dateStr)"
        } else {
            text = "\(days) days · \(dateStr)"
        }
        return (days, text, days < 7)
    }

    /// The next time a monthly bill falls on `dayOfMonth`, today included, at the start of that day.
    /// Days past a month's end use its last day (31 → Feb 28/29, Apr 30).
    static func nextMonthlyDueDate(dayOfMonth: Int, now: Date = Date(), calendar: Calendar = .current) -> Date {
        let target = min(31, max(1, dayOfMonth))
        let today = calendar.startOfDay(for: now)

        func dueDay(inMonthOf monthStart: Date) -> Date? {
            let parts = calendar.dateComponents([.year, .month], from: monthStart)
            let length = calendar.range(of: .day, in: .month, for: monthStart)?.count ?? 28
            return calendar.date(from: DateComponents(year: parts.year, month: parts.month, day: min(target, length)))
                .map { calendar.startOfDay(for: $0) }
        }

        let parts = calendar.dateComponents([.year, .month], from: now)
        guard let thisMonth = calendar.date(from: DateComponents(year: parts.year, month: parts.month, day: 1)) else {
            return today
        }
        if let candidate = dueDay(inMonthOf: thisMonth), candidate >= today {
            return candidate
        }
        guard let nextMonth = calendar.date(byAdding: .month, value: 1, to: thisMonth),
              let candidate = dueDay(inMonthOf: nextMonth) else { return today }
        return candidate
    }
}

enum JSONValue {
    private final class DateParsers: @unchecked Sendable {
        private let lock = NSLock()
        private let plain = ISO8601DateFormatter()
        private let fractional = ISO8601DateFormatter()

        init() {
            plain.formatOptions = [.withInternetDateTime]
            fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        }

        func parse(_ text: String) -> Date? {
            lock.withLock {
                fractional.date(from: text) ?? plain.date(from: text)
            }
        }
    }

    private static let parsers = DateParsers()

    static func double(_ value: Any?) -> Double? {
        let result: Double
        if let number = value as? NSNumber {
            guard CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
            result = number.doubleValue
        } else if let text = value as? String,
                  let parsed = Double(text.trimmingCharacters(in: .whitespacesAndNewlines)) {
            result = parsed
        } else {
            return nil
        }
        return result.isFinite ? result : nil
    }

    static func int(_ value: Any?) -> Int? {
        double(value).flatMap { Int(exactly: $0.rounded(.towardZero)) }
    }

    static func epoch(_ value: Any?) -> Date? {
        guard let number = double(value), number > 0 else { return nil }
        return Date(timeIntervalSince1970: number > 100_000_000_000 ? number / 1_000 : number)
    }

    static func iso(_ value: Any?) -> Date? {
        guard let raw = value as? String else { return epoch(value) }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return parsers.parse(trimmed)
    }
}

enum ActiveChildProcesses {
    private final class Registry: @unchecked Sendable {
        let lock = NSLock()
        var pids: Set<pid_t> = []
    }

    private static let registry = Registry()

    static func register(_ pid: pid_t) {
        guard pid > 0 else { return }
        _ = registry.lock.withLock { registry.pids.insert(pid) }
    }

    static func unregister(_ pid: pid_t) {
        guard pid > 0 else { return }
        _ = registry.lock.withLock { registry.pids.remove(pid) }
    }

    static func snapshot() -> Set<pid_t> {
        registry.lock.withLock { registry.pids }
    }
}

enum RunningApps {
    private static func provider(for app: NSRunningApplication) -> Provider? {
        let bundle = (app.bundleIdentifier ?? "").lowercased()
        let name = (app.localizedName ?? "").lowercased()
        if bundle.contains("anthropic.claude") || name == "claude" { return .claude }
        if bundle.contains("openai.codex") || bundle.contains("openai.chat") || name == "codex" || name == "chatgpt" { return .codex }
        if bundle.contains("antigravity") || name.contains("antigravity") { return .antigravity }
        return nil
    }

    static func activeProviders() -> Set<Provider> {
        var excluded = ActiveChildProcesses.snapshot()
        excluded.insert(getpid())
        var found = Set<Provider>()

        for app in NSWorkspace.shared.runningApplications where !excluded.contains(app.processIdentifier) {
            if let match = provider(for: app) { found.insert(match) }
        }
        let total = Provider.allCases.count
        guard found.count < total else { return found }

        let estimate = proc_listallpids(nil, 0)
        guard estimate > 0 else { return found }
        var pids = [pid_t](repeating: 0, count: Int(estimate) + 128)
        let count = pids.withUnsafeMutableBytes { buffer in
            proc_listallpids(buffer.baseAddress, Int32(clamping: buffer.count))
        }
        guard count > 0 else { return found }

        var path = [UInt8](repeating: 0, count: 4 * Int(MAXPATHLEN))
        for pid in pids.prefix(Int(count)) where pid > 0 && !excluded.contains(pid) {
            let length = path.withUnsafeMutableBytes { buffer in
                proc_pidpath(pid, buffer.baseAddress, UInt32(buffer.count))
            }
            guard length > 0 else { continue }
            let fullPath = String(decoding: path.prefix(Int(length)).prefix { $0 != 0 }, as: UTF8.self)
            let base = URL(fileURLWithPath: fullPath).lastPathComponent.lowercased()

            if !found.contains(.claude) && (base == "claude" || fullPath.contains("/.local/share/claude/versions/")) {
                found.insert(.claude)
            }
            if !found.contains(.codex) && base == "codex" {
                found.insert(.codex)
            }
            if !found.contains(.antigravity) && (base == "agy" || base.contains("antigravity")) {
                found.insert(.antigravity)
            }
            if found.count == total { break }
        }
        return found
    }
}

enum Executables {
    static let cacheTTL: TimeInterval = 14 * 86_400

    private static let pathsKey = "executables.paths.v1"
    private static let foldersKey = "executables.toolFolders.v1"
    private static let foldersAtKey = "executables.toolFoldersAt.v1"

    private final class Cache: @unchecked Sendable {
        let lock = NSLock()
        var generation = 0
        var paths: [String: (path: String, fetchedAt: TimeInterval)] = [:]
        var toolFolders: [String: (folders: [String], fetchedAt: TimeInterval)] = [:]
        var diskLoaded = false

        func loadDiskLocked() {
            guard !diskLoaded else { return }
            diskLoaded = true
            if let raw = UserDefaults.standard.dictionary(forKey: Executables.pathsKey) as? [String: [String: Any]] {
                for (key, value) in raw {
                    if let path = value["path"] as? String, let at = value["at"] as? Double {
                        paths[key] = (path, at)
                    }
                }
            }
        }

        func persistPathsLocked() {
            var encoded: [String: [String: Any]] = [:]
            for (key, value) in paths {
                encoded[key] = ["path": value.path, "at": value.fetchedAt]
            }
            UserDefaults.standard.set(encoded, forKey: Executables.pathsKey)
        }
    }

    private static let cache = Cache()

    static func invalidateCache() {
        cache.lock.withLock {
            cache.generation &+= 1
            cache.paths.removeAll()
            cache.toolFolders.removeAll()
            cache.diskLoaded = true
            UserDefaults.standard.removeObject(forKey: pathsKey)
            UserDefaults.standard.removeObject(forKey: foldersKey)
            UserDefaults.standard.removeObject(forKey: foldersAtKey)
        }
    }

    static func cachedExecutable(key: String, forceRescan: Bool = false, finder: () -> URL?) -> URL? {
        let now = Date().timeIntervalSince1970
        let generation: Int = cache.lock.withLock {
            cache.loadDiskLocked()
            return cache.generation
        }

        if !forceRescan, let entry = cache.lock.withLock({ cache.paths[key] }),
           now - entry.fetchedAt >= 0 && now - entry.fetchedAt < cacheTTL {
            if entry.path.isEmpty { return nil }
            if let valid = first([entry.path]) { return valid }
        }

        let found = finder().flatMap { $0.isFileURL ? first([$0.path]) : nil }
        cache.lock.withLock {
            guard cache.generation == generation else { return }
            cache.loadDiskLocked()
            cache.paths[key] = (found?.path ?? "", now)
            cache.persistPathsLocked()
        }
        return found
    }

    static func first(_ paths: [String]) -> URL? {
        let manager = FileManager.default
        for path in paths {
            var directory: ObjCBool = false
            if manager.fileExists(atPath: path, isDirectory: &directory),
               !directory.boolValue,
               manager.isExecutableFile(atPath: path) {
                return URL(fileURLWithPath: path)
            }
        }
        return nil
    }

    static func newestVersions(in folder: String) -> [String] {
        let manager = FileManager.default
        guard let names = try? manager.contentsOfDirectory(atPath: folder) else { return [] }

        return names.compactMap { name -> ([Int], String)? in
            let stripped = name.hasPrefix("v") ? String(name.dropFirst()) : name
            let parts = stripped.split(separator: ".").map { Int($0) }
            guard !parts.isEmpty, !parts.contains(nil) else { return nil }
            return (parts.compactMap { $0 }, folder + "/" + name)
        }
        .sorted { $1.0.lexicographicallyPrecedes($0.0) }
        .map(\.1)
    }

    static func toolFolders(home: String, forceRescan: Bool = false) -> [String] {
        let now = Date().timeIntervalSince1970
        let generation: Int = cache.lock.withLock { cache.generation }

        if !forceRescan {
            let cached: [String]? = cache.lock.withLock {
                if let entry = cache.toolFolders[home],
                   now - entry.fetchedAt >= 0 && now - entry.fetchedAt < cacheTTL {
                    return entry.folders
                }
                if home == NSHomeDirectory(),
                   let saved = UserDefaults.standard.stringArray(forKey: foldersKey) {
                    let savedAt = UserDefaults.standard.double(forKey: foldersAtKey)
                    if savedAt > 0, now - savedAt >= 0 && now - savedAt < cacheTTL {
                        cache.toolFolders[home] = (saved, savedAt)
                        return saved
                    }
                }
                return nil
            }
            if let cached { return cached }
        }

        var folders = [home + "/.volta/bin"]
        folders += newestVersions(in: home + "/.nvm/versions/node").map { $0 + "/bin" }
        for root in [home + "/Library/Application Support/fnm", home + "/.local/share/fnm", home + "/.fnm"] {
            folders.append(root + "/aliases/default/bin")
            folders += newestVersions(in: root + "/node-versions").map { $0 + "/installation/bin" }
        }
        folders += newestVersions(in: home + "/.asdf/installs/nodejs").map { $0 + "/bin" }
        folders += newestVersions(in: home + "/.local/share/mise/installs/node").map { $0 + "/bin" }
        folders += [home + "/.bun/bin", home + "/Library/pnpm", home + "/.local/share/pnpm", home + "/.npm-global/bin"]

        cache.lock.withLock {
            guard cache.generation == generation else { return }
            cache.toolFolders[home] = (folders, now)
            if home == NSHomeDirectory() {
                UserDefaults.standard.set(folders, forKey: foldersKey)
                UserDefaults.standard.set(now, forKey: foldersAtKey)
            }
        }
        return folders
    }
}

extension String: @retroactive Error {}
