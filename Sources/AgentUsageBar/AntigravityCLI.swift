import Darwin
import Foundation

/// Antigravity's own CLI reports read-only usage limits without running a model
/// turn (0 tokens, no conversation), using its own sign-in:
///
///     agy usage --json
///     → command.data.groups[] { name, buckets[] { window: "5h"|"weekly",
///                                                remaining_fraction, reset_time } }
extension AntigravityReader {
    static let cliTimeout: TimeInterval = 30

    static func cliExecutable(home: String, forceRescan: Bool = false) -> URL? {
        Executables.cachedExecutable(key: "agy.\(home)", forceRescan: forceRescan) {
            Executables.first([home + "/.local/bin/agy", "/opt/homebrew/bin/agy", "/usr/local/bin/agy"])
        }
    }

    static func readCLI(_ agy: URL, home: String, sandboxHome: String? = nil) -> ProviderReport {
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = [agy.deletingLastPathComponent().path, "/opt/homebrew/bin", "/usr/local/bin",
                       env["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin"].joined(separator: ":")
        if let sandboxHome { env["HOME"] = sandboxHome }
        // Only invoke non-interactive `agy usage --json` (never fall back to `-p /usage`,
        // because print mode triggers an interactive browser OAuth flow when offline).
        guard let output = Shell.run(agy, ["usage", "--json"], environment: env,
                                     in: URL(fileURLWithPath: "/"), timeout: cliTimeout, includeStderr: true) else {
            return .failed(.antigravity, "The Antigravity CLI didn't answer in time.")
        }
        return usageReport(output)
    }

    static let signedOut = "Antigravity CLI is signed out. Run agy to reconnect."

    static func usageReport(_ output: Shell.Output) -> ProviderReport {
        let json = CLIDiagnostic.object(output.stdout)
        if output.status == 0, json?["status"] as? String == "SUCCESS",
           let data = (json?["command"] as? [String: Any])?["data"] as? [String: Any],
           let groups = data["groups"] as? [[String: Any]] {
            return report(groups: groups)
        }
        if CLIDiagnostic.requiresSignIn(output.stdout) || CLIDiagnostic.requiresSignIn(output.stderr) {
            return ProviderReport(provider: .antigravity, problem: signedOut, cliConnection: .signedOut)
        }
        return .failed(.antigravity, "The Antigravity CLI couldn't read usage.")
    }

    static func report(groups: [[String: Any]], now: Date = Date()) -> ProviderReport {
        var report = ProviderReport(provider: .antigravity, source: "Antigravity CLI (live)", cliConnection: .connected, observedAt: now)
        for group in groups {
            let name = shortGroupName(group["name"] as? String ?? "Models")
            let buckets = (group["buckets"] as? [[String: Any]] ?? [])
                .sorted { ($0["window"] as? String == "5h" ? 0 : 1) < ($1["window"] as? String == "5h" ? 0 : 1) }
            for bucket in buckets {
                let window = bucket["window"] as? String ?? ""
                let disabled = bucket["disabled"] as? Bool ?? false
                // proto3 JSON omits zero: a bucket without a fraction is empty.
                let remaining = JSONValue.double(bucket["remaining_fraction"]) ?? 0
                let used = min(100, max(0, (1 - remaining) * 100))
                // An unused bucket reports the epoch: no timer is running.
                // An untouched bucket reports the epoch, or a reset that keeps rolling
                // to "now + window": either way no timer is running yet.
                let reset = (disabled || used < 0.5) ? nil
                    : JSONValue.iso(bucket["reset_time"]).flatMap { $0.timeIntervalSince1970 > 86_400 && $0 > now ? $0 : nil }
                let title = window == "5h" ? "\(name) · 5-hour" : window == "weekly" ? "\(name) · Weekly" : "\(name) · \(window)"
                report.windows.append(UsageWindow(id: "ag.\(bucket["id"] as? String ?? title)", title: title,
                                                  usedPercent: used, resetsAt: reset, isSession: window == "5h",
                                                  isDisabled: disabled))
            }
        }
        if report.windows.isEmpty { report.problem = "The Antigravity CLI reported no limits." }
        return report
    }

    /// "Claude and GPT models" → "Claude & GPT", "Gemini Models" → "Gemini".
    static func shortGroupName(_ name: String) -> String {
        var short = name.replacingOccurrences(of: " models", with: "", options: .caseInsensitive)
        short = short.replacingOccurrences(of: " and ", with: " & ")
        return short.isEmpty ? name : short
    }

}
