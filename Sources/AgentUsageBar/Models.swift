// SPDX-License-Identifier: GPL-3.0-or-later
// Adapted from vorssaint-utils (https://github.com/vorssaint/vorssaint-utils),
// Copyright (C) 2026 Vorssaint. Modifications (C) 2026 the Agent Usage Bar author.

import AppKit
import Darwin
import Foundation

enum Provider: String, CaseIterable, Identifiable {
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
        switch self {
        case .claude: return "Claude"
        case .codex: return "Codex"
        case .antigravity: return "AGY"
        }
    }

    var cliBinaryName: String {
        switch self {
        case .claude: return "claude"
        case .codex: return "codex"
        case .antigravity: return "agy"
        }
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

struct ConnectedAccount: Identifiable, Codable, Equatable, Hashable {
    let id: String           // "default.<provider>" or "sandbox.<provider>.<slug>"
    let provider: Provider
    var label: String        // "Default", "Personal", "Work", custom label, etc.
    let sandboxDir: String?  // nil for default home CLI; full path under ~/.config/agent-usage-bar/ for sandboxed
    var isDefault: Bool { sandboxDir == nil }
}

extension Provider: Codable {}

enum DepletedTimeMode: String, CaseIterable, Identifiable {
    case clock, remaining
    var id: String { rawValue }
    var label: String { self == .clock ? "Clock" : "Remaining" }
}

enum AppearanceMode: String, CaseIterable, Identifiable {
    case system, dark, light
    var id: String { rawValue }
    var label: String { rawValue.capitalized }
}

enum PanelTab: String, CaseIterable, Identifiable {
    case priority, allUsage
    var id: String { rawValue }
    var label: String { self == .priority ? "Priority" : "All Usage" }
}

/// A banked reset kept on the account until used or expired.
struct BankedReset: Hashable {
    let title: String
    let expiresAt: Date?

    /// Less than a week before it expires: shown in red.
    func expiresSoon(now: Date = Date()) -> Bool {
        expiresAt.map { $0.timeIntervalSince(now) < 7 * 86_400 } ?? false
    }
}

/// One limit with a percentage and (maybe) a renewal time.
struct UsageWindow: Identifiable, Hashable {
    let id: String
    let title: String
    /// 0...100, how much of the allowance is spent.
    let usedPercent: Double
    let resetsAt: Date?
    /// True when the renewal is inferred from history rather than reported.
    var resetIsEstimate = false
    /// True for a 5-hour style window (used for the menu bar figure).
    var isSession = false
    /// True when the provider marks this bucket disabled (e.g. 5h bucket disabled while weekly is depleted).
    var isDisabled = false
}

struct ProviderReport: Identifiable {
    let provider: Provider
    var id: String { provider.rawValue }
    var plan: String?
    /// Where the numbers came from, shown in small print.
    var source: String?
    var windows: [UsageWindow] = []
    /// Extra facts, e.g. banked resets.
    var notes: [String] = []
    /// Banked resets (only Codex has them), soonest to expire first.
    var bankedResets: [BankedReset] = []
    /// Why there are no numbers (or why they may be off).
    var problem: String?
    var observedAt = Date()

    static func failed(_ provider: Provider, _ problem: String) -> ProviderReport {
        ProviderReport(provider: provider, problem: problem)
    }

    static func isAntigravityThirdParty(_ w: UsageWindow) -> Bool {
        let lowerTitle = w.title.lowercased()
        let lowerId = w.id.lowercased()
        return lowerTitle.contains("claude")
            || lowerTitle.contains("gpt")
            || lowerId.contains("3p")
    }

    /// Filters windows for display (on Antigravity, Claude & GPT limits stay hidden unless toggled).
    func visibleWindows(showAgyThirdParty: Bool) -> [UsageWindow] {
        guard provider == .antigravity, !showAgyThirdParty else { return windows }
        let filtered = windows.filter { !Self.isAntigravityThirdParty($0) }
        return filtered.isEmpty ? windows : filtered
    }

    /// Primary account-level windows used for the menu bar, Priority pinned row, and depleted-account status.
    /// On Antigravity, native Gemini limits always drive the primary status so expanding optional Claude & GPT
    /// limits in All Usage cannot hijack the weekly bar or gray out the account while Gemini still has quota.
    var primaryWindows: [UsageWindow] {
        guard provider == .antigravity else { return windows }
        let native = windows.filter { !Self.isAntigravityThirdParty($0) }
        return native.isEmpty ? windows : native
    }

    /// Primary 5-hour / session window shown in the menu bar.
    var sessionWindow: UsageWindow? {
        sessionWindow(showAgyThirdParty: false)
    }

    func sessionWindow(showAgyThirdParty: Bool) -> UsageWindow? {
        let pool = primaryWindows
        let activeSessions = pool.filter { $0.isSession && !$0.isDisabled }
        if let best = activeSessions.max(by: { $0.usedPercent < $1.usedPercent }) {
            return best
        }
        return pool.filter(\.isSession).max(by: { $0.usedPercent < $1.usedPercent })
            ?? pool.max(by: { $0.usedPercent < $1.usedPercent })
    }

    /// Primary weekly window (drives the weekly bar, Priority ring, and weekly corner dot).
    var weeklyWindow: UsageWindow? {
        weeklyWindow(showAgyThirdParty: false)
    }

    func weeklyWindow(showAgyThirdParty: Bool) -> UsageWindow? {
        let nonSession = primaryWindows.filter { !$0.isSession }
        let primaryWeekly = nonSession.filter {
            !$0.id.contains("scoped") && (
                $0.title.localizedCaseInsensitiveContains("week")
                || $0.title.localizedCaseInsensitiveContains("7")
                || $0.id.localizedCaseInsensitiveContains("week")
                || $0.id.localizedCaseInsensitiveContains("seven")
            )
        }
        return (primaryWeekly.isEmpty ? nonSession : primaryWeekly).max(by: { $0.usedPercent < $1.usedPercent })
    }

    /// Soonest banked reset expiring within 6 days (shown at far left of the menu bar).
    func urgentBankedReset(now: Date = Date()) -> BankedReset? {
        bankedResets.compactMap { reset -> (BankedReset, TimeInterval)? in
            guard let expires = reset.expiresAt else { return nil }
            let remaining = expires.timeIntervalSince(now)
            guard remaining > 0, remaining < 6 * 86_400 else { return nil }
            return (reset, remaining)
        }
        .min(by: { $0.1 < $1.1 })?
        .0
    }

    /// Shows all banked resets expiring in < 5 days if 2+ qualify; otherwise only the soonest single reset.
    func displayedBankedResets(now: Date = Date()) -> [BankedReset] {
        guard !bankedResets.isEmpty else { return [] }
        let sorted = bankedResets.sorted { ($0.expiresAt ?? .distantFuture) < ($1.expiresAt ?? .distantFuture) }
        let under5 = sorted.filter { reset in
            guard let expires = reset.expiresAt else { return false }
            let remaining = expires.timeIntervalSince(now)
            return remaining > 0 && remaining < 5 * 86_400
        }
        if under5.count >= 2 { return under5 }
        return sorted.first.map { [$0] } ?? []
    }
}

// MARK: - Small helpers shared by readers

enum JSONValue {
    private static let isoLock = NSLock()
    private static let isoFractional: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()
    private static let isoPlain: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()

    static func double(_ value: Any?) -> Double? {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else {
            if let text = value as? String { return Double(text) }
            return nil
        }
        let raw = number.doubleValue
        return raw.isFinite ? raw : nil
    }

    static func int(_ value: Any?) -> Int? { double(value).map { Int($0) } }

    /// Epoch seconds or milliseconds.
    static func epoch(_ value: Any?) -> Date? {
        guard let raw = double(value), raw > 0 else { return nil }
        return Date(timeIntervalSince1970: raw > 100_000_000_000 ? raw / 1000 : raw)
    }

    static func iso(_ value: Any?) -> Date? {
        guard let text = value as? String else { return epoch(value) }
        return isoLock.withLock {
            if let date = isoFractional.date(from: text) { return date }
            return isoPlain.date(from: text)
        }
    }
}

/// Tracks child PIDs spawned by AgentUsageBar so running-app detection ignores our own polling CLIs.
enum ActiveChildProcesses {
    private static let lock = NSLock()
    private static var pids: Set<pid_t> = []

    static func register(_ pid: pid_t) {
        guard pid > 0 else { return }
        lock.withLock { _ = pids.insert(pid) }
    }

    static func unregister(_ pid: pid_t) {
        guard pid > 0 else { return }
        lock.withLock { _ = pids.remove(pid) }
    }

    static func snapshot() -> Set<pid_t> {
        lock.withLock { pids }
    }
}

/// Fast, zero-subprocess detection of which AI desktop apps or CLI tools are currently open on this Mac.
enum RunningApps {
    static func activeProviders() -> Set<Provider> {
        var active: Set<Provider> = []

        // 1. Desktop GUI apps via NSWorkspace (instant in-memory list).
        for app in NSWorkspace.shared.runningApplications {
            let bundle = (app.bundleIdentifier ?? "").lowercased()
            let name = (app.localizedName ?? "").lowercased()
            if bundle.contains("anthropic.claude") || name == "claude" {
                active.insert(.claude)
            }
            if bundle.contains("openai.codex") || bundle.contains("openai.chat") || name == "codex" || name == "chatgpt" {
                active.insert(.codex)
            }
            if bundle.contains("antigravity") || name.contains("antigravity") {
                active.insert(.antigravity)
            }
        }

        if active.count == Provider.allCases.count {
            return active
        }

        // 2. CLI processes via Darwin libproc (in-process syscall, ~0.3ms, 0 child processes).
        let ownPid = getpid()
        let ignored = ActiveChildProcesses.snapshot()
        let byteCount = proc_listallpids(nil, 0)
        guard byteCount > 0 else { return active }
        let capacity = Int(byteCount) + 64
        var pids = [pid_t](repeating: 0, count: capacity)
        let actualCount = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.stride))
        guard actualCount > 0 else { return active }

        var pathBuffer = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
        for i in 0..<Int(actualCount) {
            let pid = pids[i]
            if pid <= 0 || pid == ownPid || ignored.contains(pid) { continue }
            let len = proc_pidpath(pid, &pathBuffer, UInt32(pathBuffer.count))
            guard len > 0 else { continue }
            let fullPath = String(cString: pathBuffer)
            let base = URL(fileURLWithPath: fullPath).lastPathComponent.lowercased()
            if !active.contains(.claude) && (base == "claude" || fullPath.contains("/.local/share/claude/versions/")) {
                active.insert(.claude)
            }
            if !active.contains(.codex) && base == "codex" {
                active.insert(.codex)
            }
            if !active.contains(.antigravity) && (base == "agy" || base.contains("antigravity")) {
                active.insert(.antigravity)
            }
            if active.count == Provider.allCases.count { break }
        }

        return active
    }
}

enum Executables {
    /// Multi-week cache (14 days) for CLI paths & tool folders; overridden on manual Refresh.
    static let cacheTTL: TimeInterval = 14 * 86_400
    private static let lock = NSLock()
    private static let execCacheKey = "executables.paths.v1"
    private static let toolFoldersKey = "executables.toolFolders.v1"
    private static let toolFoldersTimeKey = "executables.toolFoldersAt.v1"

    private static var memExecutables: [String: (path: String, fetchedAt: TimeInterval)] = [:]
    private static var memToolFolders: [String: (folders: [String], fetchedAt: TimeInterval)] = [:]
    private static var loadedFromDisk = false

    private static func loadDiskIfNeededLocked() {
        guard !loadedFromDisk else { return }
        loadedFromDisk = true
        if let raw = UserDefaults.standard.dictionary(forKey: execCacheKey) as? [String: [String: Any]] {
            for (k, v) in raw {
                if let path = v["path"] as? String, let ts = v["at"] as? Double {
                    memExecutables[k] = (path, ts)
                }
            }
        }
    }

    private static func persistExecutablesLocked() {
        var encoded: [String: [String: Any]] = [:]
        for (k, v) in memExecutables {
            encoded[k] = ["path": v.path, "at": v.fetchedAt]
        }
        UserDefaults.standard.set(encoded, forKey: execCacheKey)
    }

    /// Clears all cached executable paths and tool folders (called on manual Refresh).
    static func invalidateCache() {
        lock.withLock {
            memExecutables.removeAll()
            memToolFolders.removeAll()
            loadedFromDisk = true
            UserDefaults.standard.removeObject(forKey: execCacheKey)
            UserDefaults.standard.removeObject(forKey: toolFoldersKey)
            UserDefaults.standard.removeObject(forKey: toolFoldersTimeKey)
        }
    }

    static func cachedExecutable(key: String, forceRescan: Bool = false, finder: () -> URL?) -> URL? {
        let now = Date().timeIntervalSince1970
        if !forceRescan {
            let cached: (path: String, fetchedAt: TimeInterval)? = lock.withLock {
                loadDiskIfNeededLocked()
                return memExecutables[key]
            }
            if let cached, now - cached.fetchedAt < cacheTTL {
                if cached.path.isEmpty { return nil }
                if FileManager.default.isExecutableFile(atPath: cached.path) {
                    return URL(fileURLWithPath: cached.path)
                }
            }
        }
        let found = finder()
        lock.withLock {
            loadDiskIfNeededLocked()
            memExecutables[key] = (found?.path ?? "", now)
            persistExecutablesLocked()
        }
        return found
    }

    /// First existing, executable, non-directory file in `paths`.
    static func first(_ paths: [String]) -> URL? {
        let manager = FileManager.default
        for path in paths {
            var isDirectory: ObjCBool = false
            if manager.fileExists(atPath: path, isDirectory: &isDirectory), !isDirectory.boolValue,
               manager.isExecutableFile(atPath: path) {
                return URL(fileURLWithPath: path)
            }
        }
        return nil
    }

    /// Version-named sub-folders (v22.1.0, 22.1.0), newest first.
    static func newestVersions(in folder: String) -> [String] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []
        return names.compactMap { name -> ([Int], String)? in
            let parts = (name.hasPrefix("v") ? String(name.dropFirst()) : name).split(separator: ".").map { Int($0) }
            guard !parts.isEmpty, !parts.contains(nil) else { return nil }
            return (parts.compactMap { $0 }, folder + "/" + name)
        }
        .sorted { $1.0.lexicographicallyPrecedes($0.0) }
        .map(\.1)
    }

    /// Where Node-based global tools usually live (nvm, fnm, volta, bun, pnpm…), cached for 14 days.
    static func toolFolders(home: String, forceRescan: Bool = false) -> [String] {
        let now = Date().timeIntervalSince1970
        if !forceRescan {
            let cached: [String]? = lock.withLock {
                if let entry = memToolFolders[home], now - entry.fetchedAt < cacheTTL {
                    return entry.folders
                }
                if home == NSHomeDirectory(),
                   let saved = UserDefaults.standard.stringArray(forKey: toolFoldersKey) {
                    let savedAt = UserDefaults.standard.double(forKey: toolFoldersTimeKey)
                    if savedAt > 0, now - savedAt < cacheTTL {
                        memToolFolders[home] = (saved, savedAt)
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

        lock.withLock {
            memToolFolders[home] = (folders, now)
            if home == NSHomeDirectory() {
                UserDefaults.standard.set(folders, forKey: toolFoldersKey)
                UserDefaults.standard.set(now, forKey: toolFoldersTimeKey)
            }
        }
        return folders
    }
}

/// A user-facing reason a reader got no numbers.
extension String: @retroactive Error {}
