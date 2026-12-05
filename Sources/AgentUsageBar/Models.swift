// SPDX-License-Identifier: GPL-3.0-or-later
// Adapted from vorssaint-utils (https://github.com/vorssaint/vorssaint-utils),
// Copyright (C) 2026 Vorssaint. Modifications (C) 2026 the Agent Usage Bar author.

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
}

// MARK: - Small helpers shared by readers

enum JSONValue {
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
        let full = ISO8601DateFormatter()
        full.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = full.date(from: text) { return date }
        let plain = ISO8601DateFormatter()
        plain.formatOptions = [.withInternetDateTime]
        return plain.date(from: text)
    }
}

enum Executables {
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

    /// Where Node-based global tools usually live (nvm, fnm, volta, bun, pnpm…).
    static func toolFolders(home: String) -> [String] {
        var folders = [home + "/.volta/bin"]
        folders += newestVersions(in: home + "/.nvm/versions/node").map { $0 + "/bin" }
        for root in [home + "/Library/Application Support/fnm", home + "/.local/share/fnm", home + "/.fnm"] {
            folders.append(root + "/aliases/default/bin")
            folders += newestVersions(in: root + "/node-versions").map { $0 + "/installation/bin" }
        }
        folders += newestVersions(in: home + "/.asdf/installs/nodejs").map { $0 + "/bin" }
        folders += newestVersions(in: home + "/.local/share/mise/installs/node").map { $0 + "/bin" }
        folders += [home + "/.bun/bin", home + "/Library/pnpm", home + "/.local/share/pnpm", home + "/.npm-global/bin"]
        return folders
    }
}

/// A user-facing reason a reader got no numbers.
extension String: @retroactive Error {}
