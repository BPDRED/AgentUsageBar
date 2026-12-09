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
            guard window.isSession, !window.isDisabled else { return false }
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
            func arguments(ignoreRules: Bool) -> [String] {
                ["-c", "features.plugins=false", "-c", "model_reasoning_effort=\"low\"", "exec",
                 "--ephemeral", "--skip-git-repo-check"] + (ignoreRules ? ["--ignore-rules"] : [])
                    + ["-s", "read-only", "-C", folder.path, prompt]
            }
            let environment = CodexReader.environment(for: exe, home: home)
            var rejectedFlags = false
            let first = run(exe, arguments(ignoreRules: true), environment, in: folder) { status, _, _ in
                rejectedFlags = status == 2
                return status == 0 ? nil : "Codex couldn't send the starting message (exit \(status))."
            }
            // Exit 2 is a command-line usage error (nothing was sent): older Codex builds lack `--ignore-rules`.
            guard rejectedFlags else { return first }
            return run(exe, arguments(ignoreRules: false), environment, in: folder) { status, _, _ in
                status == 0 ? nil : "Codex couldn't send the starting message (exit \(status))."
            }
        case .antigravity:
            guard let exe = AntigravityReader.cliExecutable(home: home) else { return .failure("Antigravity CLI (agy) not found.") }
            guard let model = antigravityModels[windowID] else { return .failure("No model to start this window with.") }
            var env = ProcessInfo.processInfo.environment
            env["PATH"] = [exe.deletingLastPathComponent().path, "/opt/homebrew/bin", "/usr/local/bin",
                           env["PATH"] ?? "/usr/bin:/bin"].joined(separator: ":")
            let arguments = ["-p", prompt, "--model", model, "--output-format", "json", "--print-timeout", "100s"]
            return run(exe, arguments, env, in: folder) { status, stdout, _ in
                antigravityConfirmed(status, stdout) ? nil : "Antigravity couldn't confirm the starting message."
            }
        case .claude:
            guard let exe = ClaudeReader.executable(home: home) else {
                return .failure(ClaudeReader.missingCLI)
            }
            let arguments = ["-p", prompt, "--model", "haiku", "--tools", "", "--no-session-persistence",
                             "--strict-mcp-config", "--mcp-config", "{\"mcpServers\":{}}", "--setting-sources", "",
                             "--settings", "{\"disableAllHooks\":true}", "--output-format", "json"]
            return run(exe, arguments, ClaudeReader.environment(for: exe, home: home), in: folder,
                       includeStderr: true, check: claudeStartProblem)
        }
    }

    static func claudeStartProblem(_ status: Int32, _ stdout: Data, _ stderr: Data = Data()) -> String? {
        let result = CLIDiagnostic.object(stdout)
        if status == 0, result?["type"] as? String == "result", result?["is_error"] as? Bool == false { return nil }
        if CLIDiagnostic.requiresSignIn(stdout) || CLIDiagnostic.requiresSignIn(stderr) { return ClaudeReader.signedOut }
        return status == 0 ? "Claude Code didn't confirm the starting message."
            : "Claude Code couldn't send the starting message (exit \(status))."
    }

    static func antigravityConfirmed(_ status: Int32, _ stdout: Data) -> Bool {
        guard status == 0, let result = CLIDiagnostic.object(stdout), result["status"] as? String == "SUCCESS" else {
            return false
        }
        // An `agy` print-timeout can still answer SUCCESS with no reply; that sent nothing.
        return ["response", "result", "text", "output"].contains { key in
            guard let text = result[key] as? String else { return false }
            return !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
    }

    /// `--test-autostart` checks for the subscription expiry helpers and per-card hiding.
    /// Saved subscription display settings are restored afterwards.
    @MainActor
    static func runSubscriptionSelfTests(store: UsageStore, _ check: (String, Bool) -> Void) {
        let calendar = Calendar.current
        let now = calendar.date(from: DateComponents(year: 2026, month: 12, day: 8, hour: 12))!
        func label(inDays days: Int) -> (date: Date, result: (days: Int, text: String, isUrgent: Bool)) {
            let date = calendar.date(byAdding: .day, value: days, to: now)!
            return (date, Format.subscriptionExpiryLabel(until: date, now: now, calendar: calendar))
        }

        let ten = label(inDays: 10)
        check("Subscription 10 days: not urgent", ten.result.days == 10 && !ten.result.isUrgent
              && ten.result.text == "10 days · \(Format.day(ten.date))")
        let seven = label(inDays: 7)
        check("Subscription 7 days: not urgent", seven.result.days == 7 && !seven.result.isUrgent)
        let six = label(inDays: 6)
        check("Subscription 6 days: urgent", six.result.days == 6 && six.result.isUrgent)
        let three = label(inDays: 3)
        check("Subscription 3 days label", three.result.isUrgent && three.result.text == "3 days · \(Format.day(three.date))")
        let one = label(inDays: 1)
        check("Subscription 1 day label", one.result.isUrgent && one.result.text == "1 day · \(Format.day(one.date))")
        let today = label(inDays: 0)
        check("Subscription today label", today.result.days == 0 && today.result.isUrgent
              && today.result.text == "Today · \(Format.day(today.date))")
        let lateToday = calendar.date(bySettingHour: 23, minute: 30, second: 0, of: now)!
        check("Subscription later today counts as today",
              Format.subscriptionDaysRemaining(until: lateToday, now: now, calendar: calendar) == 0)
        let expired = label(inDays: -2)
        check("Subscription expired label", expired.result.days == -2 && expired.result.isUrgent
              && expired.result.text == "Expired · \(Format.day(expired.date))")

        // A synthetic ID token: header.payload.signature, payload base64url without padding.
        let payload = #"{"sub":"test","https://api.openai.com/auth":{"chatgpt_plan_type":"plus","chatgpt_subscription_active_until":"2026-12-18T09:30:00Z"}}"#
        let encoded = Data(payload.utf8).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        let parsed = CodexReader.parseSubscriptionExpiryFromJWT("eyJhbGciOiJub25lIn0.\(encoded).sig")
        check("Codex JWT subscription expiry is decoded", parsed == ISO8601DateFormatter().date(from: "2026-12-18T09:30:00Z"))
        check("Codex JWT without the claim gives nil", CodexReader.parseSubscriptionExpiryFromJWT("a.eyJzdWIiOiJ4In0.b") == nil)
        check("Codex malformed JWT gives nil", CodexReader.parseSubscriptionExpiryFromJWT("not-a-jwt") == nil)

        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(identifier: "UTC") ?? .gmt
        func day(_ y: Int, _ m: Int, _ d: Int) -> Date { utc.date(from: DateComponents(year: y, month: m, day: d, hour: 12))! }
        check("Claude renewal: Nov 6 start, Dec 8 → Jan 6",
              ClaudeResets.nextMonthlyRenewal(from: day(2026, 11, 6), now: day(2026, 12, 8), calendar: utc) == day(2027, 1, 6))
        check("Claude renewal on the anniversary day is today",
              ClaudeResets.nextMonthlyRenewal(from: day(2026, 11, 8), now: day(2026, 12, 8), calendar: utc) == day(2026, 12, 8))
        check("Claude renewal from the 31st does not drift",
              ClaudeResets.nextMonthlyRenewal(from: day(2026, 1, 31), now: day(2026, 3, 2), calendar: utc) == day(2026, 3, 31))

        // Recurring monthly due day: results are the start of the due day.
        func due(_ dayOfMonth: Int, at now: Date) -> (date: Date, label: (days: Int, text: String, isUrgent: Bool)) {
            let date = Format.nextMonthlyDueDate(dayOfMonth: dayOfMonth, now: now, calendar: utc)
            return (date, Format.subscriptionExpiryLabel(until: date, now: now, calendar: utc))
        }
        func midnight(_ y: Int, _ m: Int, _ d: Int) -> Date { utc.startOfDay(for: day(y, m, d)) }
        let dec8 = day(2026, 12, 8)
        let due4 = due(4, at: dec8)
        check("Due day 4 on Dec 8 → Jan 4, 27 days, not urgent",
              due4.date == midnight(2027, 1, 4) && due4.label.days == 27 && !due4.label.isUrgent)
        let due28 = due(28, at: dec8)
        check("Due day 28 on Dec 8 → Dec 28, 20 days, not urgent",
              due28.date == midnight(2026, 12, 28) && due28.label.days == 20 && !due28.label.isUrgent)
        let due11 = due(11, at: dec8)
        check("Due day 11 on Dec 8 → Dec 11, 3 days, urgent",
              due11.date == midnight(2026, 12, 11) && due11.label.days == 3 && due11.label.isUrgent)
        check("Due day 31 in February clamps to Feb 28",
              due(31, at: day(2026, 2, 10)).date == midnight(2026, 2, 28))
        check("Due day equal to today is today",
              due(8, at: dec8).date == midnight(2026, 12, 8))
        check("Due day 31 past Feb 28 rolls to Mar 31",
              due(31, at: day(2026, 3, 1)).date == midnight(2026, 3, 31) && due(30, at: day(2026, 1, 31)).date == midnight(2026, 2, 28))
        check("Due day out of range is clamped",
              due(0, at: dec8).date == midnight(2027, 1, 1) && due(45, at: dec8).date == midnight(2026, 12, 31))

        // Per-card hiding. Debounce is per account, so each account is toggled once per step.
        let defaults = store.defaults
        let savedShow = defaults.object(forKey: "showSubscriptionDates")
        let savedHidden = defaults.object(forKey: "hiddenSubscriptionAccountIds.v1")
        defer {
            if let savedShow { defaults.set(savedShow, forKey: "showSubscriptionDates") }
            else { defaults.removeObject(forKey: "showSubscriptionDates") }
            if let savedHidden { defaults.set(savedHidden, forKey: "hiddenSubscriptionAccountIds.v1") }
            else { defaults.removeObject(forKey: "hiddenSubscriptionAccountIds.v1") }
        }
        let savedShowFlag = store.showSubscriptionDates
        let savedHiddenSet = store.hiddenSubscriptionAccountIds
        let accA = ConnectedAccount(id: "selftest.a", provider: .claude, label: "A", sandboxDir: "/tmp/selftest-a")
        let accB = ConnectedAccount(id: "selftest.b", provider: .claude, label: "B", sandboxDir: "/tmp/selftest-b")
        store.showSubscriptionDates = false
        store.showSubscriptionDates = true
        check("Master switch ON leaves all cards visible",
              store.hiddenSubscriptionAccountIds.isEmpty
              && store.isSubscriptionDateVisible(for: accA) && store.isSubscriptionDateVisible(for: accB))
        store.toggleSubscriptionDate(for: accA)
        check("Hiding one card leaves the other visible",
              !store.isSubscriptionDateVisible(for: accA) && store.isSubscriptionDateVisible(for: accB))
        check("Hidden card is saved",
              (defaults.stringArray(forKey: "hiddenSubscriptionAccountIds.v1") ?? []) == ["selftest.a"])
        store.toggleSubscriptionDate(for: accA)
        check("Immediate repeat on the same card is ignored", !store.isSubscriptionDateVisible(for: accA))
        store.toggleSubscriptionDate(for: accB)
        check("Another card is not blocked by the debounce",
              !store.isSubscriptionDateVisible(for: accB))
        Thread.sleep(forTimeInterval: 0.6)
        store.toggleSubscriptionDate(for: accA)
        check("Toggling again reveals the card", store.isSubscriptionDateVisible(for: accA))
        store.showSubscriptionDates = false
        check("Master switch OFF hides every card",
              !store.isSubscriptionDateVisible(for: accA) && !store.isSubscriptionDateVisible(for: accB))
        store.showSubscriptionDates = true
        check("Master switch ON clears per-card hides",
              store.hiddenSubscriptionAccountIds.isEmpty
              && (defaults.stringArray(forKey: "hiddenSubscriptionAccountIds.v1") ?? []).isEmpty
              && store.isSubscriptionDateVisible(for: accB))
        Thread.sleep(forTimeInterval: 0.6)
        store.showSubscriptionDates = false
        store.toggleSubscriptionDate(for: accA)
        check("Gesture with master OFF reveals only that card",
              store.showSubscriptionDates && store.isSubscriptionDateVisible(for: accA)
              && store.accounts.allSatisfy { $0.id == accA.id || !store.isSubscriptionDateVisible(for: $0) })
        store.showSubscriptionDates = savedShowFlag
        store.restoreHiddenSubscriptionsForTest(savedHiddenSet)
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
                            includeStderr: Bool = false, check: (Int32, Data, Data) -> String?) -> Result<Void, String> {
        guard let output = Shell.run(exe, arguments, environment: environment, in: folder, timeout: timeout, includeStderr: includeStderr) else {
            return .failure("Couldn't launch the CLI or it timed out sending the starting message.")
        }
        if let problem = check(output.status, output.stdout, output.stderr) { return .failure(problem) }
        return .success(())
    }
}

enum CLIDiagnostic {
    static func object(_ data: Data) -> [String: Any]? {
        func decode(_ data: Data) -> [String: Any]? {
            (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        }
        return decode(data) ?? data.split(separator: 0x0A).reversed().lazy.compactMap { decode(Data($0)) }.first
    }

    static func requiresSignIn(_ data: Data) -> Bool {
        if let fields = object(data) { return requiresSignIn(fields) }
        return String(decoding: data, as: UTF8.self).split(whereSeparator: \.isNewline).contains { line in
            let text = line.trimmingCharacters(in: .whitespaces)
            return !text.hasPrefix("{") && !text.hasPrefix("[") && isAuthMessage(text)
        }
    }

    static func requiresSignIn(_ fields: [String: Any]) -> Bool {
        for key in ["error", "errors", "result", "message", "status", "statusCode", "status_code", "code", "type"] {
            if let nested = fields[key] as? [String: Any], requiresSignIn(nested) { return true }
            if let errors = fields[key] as? [String], errors.contains(where: isAuthMessage) { return true }
            if let message = fields[key] as? String, isAuthMessage(message) { return true }
            if ["status", "statusCode", "status_code", "code"].contains(key),
               let value = fields[key] as? NSNumber, value.intValue == 401 { return true }
        }
        return false
    }

    private static func isAuthMessage(_ message: String) -> Bool {
        let text = message.trimmingCharacters(in: .whitespacesAndNewlines)
        if ["401", "unauthenticated", "unauthorized", "authentication_error", "auth_required",
            "not_authenticated", "login_required", "signed_out", "not_logged_in"].contains(text.lowercased()) { return true }
        return text.range(
            of: #"(?i)\b(not (?:logged in|signed in|authenticated)|signed out|unauthenticated|unauthorized|authentication (?:failed|required)|login required|(?:please|must) (?:log[ -]?in|sign[ -]?in)|invalid (?:api key|oauth token)|(?:expired|missing) (?:access |oauth )?token|(?:HTTP(?: error)?|API error:?)\s*401)\b|/login\b"#,
            options: .regularExpression
        ) != nil
    }
}

enum Shell {
    struct Output {
        let status: Int32
        let stdout: Data
        let stderr: Data
    }

    private static let maxOutputBytes = 4 << 20

    static func run(_ executable: URL, _ arguments: [String], environment: [String: String], in folder: URL,
                    timeout: TimeInterval, includeStderr: Bool = false) -> Output? {
        let process = Process()
        let stdout = Pipe()
        let stderr = includeStderr ? Pipe() : nil
        let pipes = [stdout] + (stderr.map { [$0] } ?? [])
        process.executableURL = executable
        process.arguments = arguments
        process.environment = environment
        process.currentDirectoryURL = folder
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = stdout
        if let stderr { process.standardError = stderr } else { process.standardError = FileHandle.nullDevice }

        // Each pipe drains on its own, so a chatty stderr never blocks or truncates stdout.
        // Semaphores (not a group) so returning early never leaves an unbalanced wait behind.
        let lock = NSLock()
        var buffers = Array(repeating: Data(), count: pipes.count)
        let drained = pipes.map { _ in DispatchSemaphore(value: 0) }
        for (index, pipe) in pipes.enumerated() {
            let done = drained[index]
            pipe.fileHandleForReading.readabilityHandler = { handle in
                let chunk = handle.availableData
                if chunk.isEmpty {
                    handle.readabilityHandler = nil
                    done.signal()
                } else {
                    lock.withLock {
                        let room = max(0, maxOutputBytes - buffers[index].count)
                        if room > 0 { buffers[index].append(chunk.prefix(room)) }
                    }
                }
            }
        }
        defer {
            for pipe in pipes {
                pipe.fileHandleForReading.readabilityHandler = nil
                try? pipe.fileHandleForReading.close()
                try? pipe.fileHandleForWriting.close()
            }
        }

        let exited = DispatchSemaphore(value: 0)
        let deadline = DispatchTime.now() + timeout
        process.terminationHandler = { _ in exited.signal() }
        do { try process.run() } catch { return nil }
        let pid = process.processIdentifier
        let group = getpgid(pid) == pid ? -pid : nil
        ActiveChildProcesses.register(pid)
        for pipe in pipes { try? pipe.fileHandleForWriting.close() }

        guard exited.wait(timeout: deadline) == .success else {
            if let group { kill(group, SIGTERM) } else if process.isRunning { process.terminate() }
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 0.75) {
                if let group { kill(group, SIGKILL) } else if process.isRunning { kill(pid, SIGKILL) }
                ActiveChildProcesses.unregister(pid)
            }
            return nil
        }
        ActiveChildProcesses.unregister(pid)
        // After exit, wait for every pipe to reach EOF so the output is complete. A background
        // child that inherited a pipe can hold it open; then keep what was written by exit.
        // Callers parse that strictly, so a cut-off answer still reads as unconfirmed.
        let grace = min(deadline, .now() + 2)
        for done in drained { _ = done.wait(timeout: grace) }
        return lock.withLock {
            Output(status: process.terminationStatus, stdout: buffers[0], stderr: stderr == nil ? Data() : buffers[1])
        }
    }
}
