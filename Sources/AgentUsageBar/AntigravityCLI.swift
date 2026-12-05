import Darwin
import Foundation

/// Antigravity's own CLI answers the read-only slash command `/usage` in print
/// mode without running a model turn (0 tokens, no conversation), using its own
/// sign-in. It works whether or not the Antigravity app is open:
///
///     agy -p /usage --output-format json
///     → command.data.groups[] { name, buckets[] { window: "5h"|"weekly",
///                                                remaining_fraction, reset_time } }
extension AntigravityReader {
    static let cliTimeout: TimeInterval = 30

    static func cliExecutable(home: String) -> URL? {
        Executables.first([home + "/.local/bin/agy", "/opt/homebrew/bin/agy", "/usr/local/bin/agy"])
    }

    static func readCLI(_ agy: URL, home: String) -> Result<ProviderReport, String> {
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = [agy.deletingLastPathComponent().path, "/opt/homebrew/bin", "/usr/local/bin",
                       env["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin"].joined(separator: ":")
        // `agy usage --json` (agy 1.5.22+, as T3 Code reads it); older agy answers `-p /usage`.
        var output = runOnce(agy, arguments: ["usage", "--json"], environment: env, timeout: cliTimeout)
        if output.map({ !String(decoding: $0, as: UTF8.self).contains("\"command\"") }) ?? true {
            output = runOnce(agy, arguments: ["-p", "/usage", "--output-format", "json", "--print-timeout", "25s"],
                             environment: env, timeout: cliTimeout)
        }
        guard let output else {
            return .failure("The Antigravity CLI didn't answer in time.")
        }
        // The CLI may log lines before the JSON result; take the last object.
        let lines = output.split(separator: 0x0A).reversed()
        guard let json = lines.lazy.compactMap({ (try? JSONSerialization.jsonObject(with: Data($0))) as? [String: Any] }).first else {
            let text = String(decoding: output.prefix(300), as: UTF8.self).lowercased()
            if text.contains("login") || text.contains("sign in") || text.contains("auth") {
                return .failure("Sign in to the Antigravity CLI (run `agy`).")
            }
            return .failure("The Antigravity CLI answered in an unknown format.")
        }
        guard json["status"] as? String == "SUCCESS",
              let data = (json["command"] as? [String: Any])?["data"] as? [String: Any],
              let groups = data["groups"] as? [[String: Any]] else {
            return .failure("The Antigravity CLI couldn't read usage (\(json["status"] as? String ?? "no status")).")
        }
        return .success(report(groups: groups))
    }

    static func report(groups: [[String: Any]], now: Date = Date()) -> ProviderReport {
        var report = ProviderReport(provider: .antigravity, source: "Antigravity CLI (live)")
        for group in groups {
            let name = shortGroupName(group["name"] as? String ?? "Models")
            let buckets = (group["buckets"] as? [[String: Any]] ?? [])
                .sorted { ($0["window"] as? String == "5h" ? 0 : 1) < ($1["window"] as? String == "5h" ? 0 : 1) }
            for bucket in buckets {
                let window = bucket["window"] as? String ?? ""
                // proto3 JSON omits zero: a bucket without a fraction is empty.
                let remaining = JSONValue.double(bucket["remaining_fraction"]) ?? 0
                let used = min(100, max(0, (1 - remaining) * 100))
                // An unused bucket reports the epoch: no timer is running.
                // An untouched bucket reports the epoch, or a reset that keeps rolling
                // to "now + window": either way no timer is running yet.
                let reset = used < 0.5 ? nil
                    : JSONValue.iso(bucket["reset_time"]).flatMap { $0.timeIntervalSince1970 > 86_400 && $0 > now ? $0 : nil }
                let title = window == "5h" ? "\(name) · 5-hour" : window == "weekly" ? "\(name) · Weekly" : "\(name) · \(window)"
                report.windows.append(UsageWindow(id: "ag.\(bucket["id"] as? String ?? title)", title: title,
                                                  usedPercent: used, resetsAt: reset, isSession: window == "5h"))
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

    /// Runs a command to completion and returns its stdout, or nil on timeout.
    static func runOnce(_ executable: URL, arguments: [String], environment: [String: String],
                        timeout: TimeInterval) -> Data? {
        let process = Process()
        let output = Pipe()
        process.executableURL = executable
        process.arguments = arguments
        process.environment = environment
        process.currentDirectoryURL = URL(fileURLWithPath: "/", isDirectory: true)
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        let lock = NSLock()
        var data = Data()
        output.fileHandleForReading.readabilityHandler = { handle in
            let chunk = handle.availableData
            if chunk.isEmpty { handle.readabilityHandler = nil } else { lock.withLock { data.append(chunk) } }
        }
        let exited = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in exited.signal() }
        do { try process.run() } catch { return nil }
        if exited.wait(timeout: .now() + timeout) == .timedOut {
            process.terminate()
            DispatchQueue.global().asyncAfter(deadline: .now() + 1) {
                if process.isRunning { kill(process.processIdentifier, SIGKILL) }
            }
            return nil
        }
        output.fileHandleForReading.readabilityHandler = nil
        let rest = output.fileHandleForReading.readDataToEndOfFile()
        return lock.withLock { data + rest }
    }
}
