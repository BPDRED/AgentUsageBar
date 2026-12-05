import Darwin
import Foundation

/// A 5-hour window only starts with its first message. To keep windows on a
/// fixed rhythm (each new one starting the moment the last one ends), the app
/// sends one tiny "reply OK" message through each agent's own CLI as soon as a
/// window is free, and remembers when it did. It costs a sliver of the window.
enum AutoStart {
    static let window: TimeInterval = 5 * 3600
    static let prompt = "Reply with exactly: OK"
    static let timeout: TimeInterval = 120

    /// The model each Antigravity 5-hour group is started with (its lightest).
    static let antigravityModels = ["ag.gemini-5h": "gemini-4-neon-low", "ag.3p-5h": "claude-sonnet-5-5-low"]

    /// The session windows this app can start for a report.
    static func startable(_ report: ProviderReport) -> [UsageWindow] {
        report.windows.filter { window in
            guard window.isSession else { return false }
            if report.provider == .antigravity { return antigravityModels[window.id] != nil }
            return true
        }
    }

    /// A window is free when nothing is running in it: unused with no reset
    /// time, or its reset time has passed.
    static func isFree(_ window: UsageWindow, now: Date) -> Bool {
        // Unused: some agents still report a reset that just rolls forward.
        if window.usedPercent < 0.5 { return true }
        if let resets = window.resetsAt { return resets <= now }
        return false
    }

    /// Sends the starting message. Blocking; run off the main thread.
    static func start(_ provider: Provider, windowID: String, home: String = NSHomeDirectory()) -> Result<Void, String> {
        let folder = workFolder()
        switch provider {
        case .codex:
            guard let exe = CodexReader.executable(home: home) else { return .failure("Codex not found.") }
            let arguments = ["-c", "features.plugins=false", "-c", "model_reasoning_effort=\"low\"", "exec",
                             "--ephemeral", "--skip-git-repo-check", "--ignore-rules", "-s", "read-only",
                             "-C", folder.path, prompt]
            return run(exe, arguments, CodexReader.environment(for: exe, home: home), in: folder) { status, _ in
                status == 0 ? nil : "Codex couldn't send the starting message (exit \(status))."
            }
        case .antigravity:
            guard let exe = AntigravityReader.cliExecutable(home: home) else { return .failure("Antigravity CLI (agy) not found.") }
            guard let model = antigravityModels[windowID] else { return .failure("No model to start this window with.") }
            var env = ProcessInfo.processInfo.environment
            env["PATH"] = [exe.deletingLastPathComponent().path, "/opt/homebrew/bin", "/usr/local/bin",
                           env["PATH"] ?? "/usr/bin:/bin"].joined(separator: ":")
            let arguments = ["-p", prompt, "--model", model, "--output-format", "json", "--print-timeout", "100s"]
            return run(exe, arguments, env, in: folder) { status, output in
                let text = String(decoding: output, as: UTF8.self)
                return status == 0 && text.contains("\"SUCCESS\"") ? nil : "Antigravity couldn't send the starting message."
            }
        case .claude:
            guard let exe = ClaudeReader.executable(home: home) else {
                return .failure("Needs a Claude sign-in this app can use: the Claude Code CLI, or the Keychain sign-in (option C).")
            }
            let arguments = ["-p", prompt, "--model", "haiku", "--tools", "", "--no-session-persistence",
                             "--strict-mcp-config", "--mcp-config", "{\"mcpServers\":{}}", "--setting-sources", "",
                             "--settings", "{\"disableAllHooks\":true}"]
            return run(exe, arguments, ClaudeReader.environment(for: exe, home: home), in: folder) { status, _ in
                status == 0 ? nil : "Claude Code couldn't send the starting message (exit \(status))."
            }
        }
    }

    /// An empty folder of our own, so no agent picks up a project's files or rules.
    static func workFolder() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        let folder = base.appending(path: "AgentUsageBar/auto-start", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    private static func run(_ exe: URL, _ arguments: [String], _ environment: [String: String], in folder: URL,
                            check: (Int32, Data) -> String?) -> Result<Void, String> {
        guard let (status, output) = Shell.run(exe, arguments, environment: environment, in: folder, timeout: timeout) else {
            return .failure("The starting message timed out.")
        }
        if let problem = check(status, output) { return .failure(problem) }
        return .success(())
    }
}

enum Shell {
    /// Runs to completion; nil on timeout. Returns the exit status and stdout.
    static func run(_ executable: URL, _ arguments: [String], environment: [String: String], in folder: URL,
                    timeout: TimeInterval) -> (Int32, Data)? {
        let process = Process()
        let output = Pipe()
        process.executableURL = executable
        process.arguments = arguments
        process.environment = environment
        process.currentDirectoryURL = folder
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
        return (process.terminationStatus, lock.withLock { data + rest })
    }
}
