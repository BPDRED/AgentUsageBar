import Foundation
import SwiftUI

import AppKit
import Combine

final class FloatingPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

/// A plain NSStatusItem: its button renders a 2x colored bitmap tuned to the
/// menu bar's current appearance (light or dark), with a fixed, pointer-free
/// top-anchored floating panel that never shifts when navigating views.
/// - Click: opens/closes the panel. The panel's views exist only while open.
/// - Right-click or Option-click: shows or hides the icons left of the divider.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let store = UsageStore()
    private var item: NSStatusItem!
    private var panel: FloatingPanel?
    private var anchorX: CGFloat = 0
    private var anchorTopY: CGFloat = 0
    private var currentCardHeight: CGFloat = 320
    private var globalClickMonitor: Any?
    private var localClickMonitor: Any?
    private var localKeyMonitor: Any?
    private var resignObserver: NSObjectProtocol?
    private var changes: AnyCancellable?
    private var labelTimer: Timer?
    private var labelSleepObservers: [NSObjectProtocol] = []
    private var pendingLabelUpdate = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        MenuBarHider.seedPositions()
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.autosaveName = MenuBarHider.usageName
        item.button?.imagePosition = .imageOnly
        item.button?.target = self
        item.button?.action = #selector(clicked)
        item.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])
        store.applyHider()

        // Pause visual transition timer across sleep / screen lock; reschedule on wake.
        let wsnc = NSWorkspace.shared.notificationCenter
        let pauseTimer: @Sendable (Notification) -> Void = { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.labelTimer?.invalidate()
                self?.labelTimer = nil
            }
        }
        let resumeTimer: @Sendable (Notification) -> Void = { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.scheduleLabelUpdate()
            }
        }
        labelSleepObservers.append(wsnc.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main, using: pauseTimer))
        labelSleepObservers.append(wsnc.addObserver(forName: NSWorkspace.screensDidSleepNotification, object: nil, queue: .main, using: pauseTimer))
        labelSleepObservers.append(wsnc.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main, using: resumeTimer))
        labelSleepObservers.append(wsnc.addObserver(forName: NSWorkspace.screensDidWakeNotification, object: nil, queue: .main, using: resumeTimer))

        updateLabel(force: true)
        // Coalesce rapid objectWillChange bursts into a single update on the next runloop turn.
        changes = store.objectWillChange.sink { [weak self] _ in
            self?.scheduleLabelUpdate()
        }
        // A finished manual Refresh redraws the label, tooltip and transition timer in full.
        manualRefreshes = store.$manualRefreshRevision.dropFirst().removeDuplicates().sink { [weak self] _ in
            self?.forceNextLabelUpdate = true
            self?.scheduleLabelUpdate()
        }
    }

    private var lastSnapshot: MenuBarSnapshot?
    private var lastTooltip: String?
    private var manualRefreshes: AnyCancellable?
    private var forceNextLabelUpdate = false

    /// Runs on the next runloop turn, after the store has finished updating (publishers fire on willSet).
    private func scheduleLabelUpdate() {
        guard !pendingLabelUpdate else { return }
        pendingLabelUpdate = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.pendingLabelUpdate = false
            let force = self.forceNextLabelUpdate
            self.forceNextLabelUpdate = false
            self.updateLabel(force: force)
        }
    }

    /// Rebuilds the appearance-adaptive label image ONLY when its visual snapshot changes,
    /// and arms a one-shot timer for the next real visual boundary instead of waking every 60s.
    private func updateLabel(force: Bool = false) {
        let now = Date()
        let snapshot = store.menuBarSnapshot(now: now)
        if force || snapshot != lastSnapshot || item.button?.image == nil {
            lastSnapshot = snapshot
            item.button?.image = MenuBarLabel.renderAdaptive(snapshot)
        }
        // The tooltip can change while the bitmap stays the same.
        let tip = store.menuBarTooltip
        if force || tip != lastTooltip {
            lastTooltip = tip
            item.button?.toolTip = tip
        }
        scheduleNextLabelTick(now: now)
    }

    private func scheduleNextLabelTick(now: Date) {
        labelTimer?.invalidate()
        labelTimer = nil
        guard let nextDate = store.nextMenuBarTransitionDate(now: now) else { return }
        let delay = max(5.0, nextDate.timeIntervalSince(now))
        let timer = Timer(timeInterval: delay, repeats: false) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.updateLabel(force: false)
            }
        }
        timer.tolerance = max(5.0, min(60.0, delay * 0.1))
        RunLoop.main.add(timer, forMode: .common)
        labelTimer = timer
    }

    @objc private func clicked() {
        let event = NSApp.currentEvent
        if event?.type == .rightMouseUp || event?.modifierFlags.contains(.option) == true {
            store.toggleHiddenIcons()
            return
        }
        togglePanel()
    }

    private func togglePanel() {
        if panel != nil {
            closePanel()
        } else {
            openPanel()
        }
    }

    private func openPanel() {
        guard let button = item.button, let buttonWindow = button.window else { return }
        if store.panelTab != .priority { store.panelTab = .priority }
        store.isPanelOpen = true
        store.refreshIfStale()

        let buttonScreenRect = buttonWindow.convertToScreen(button.convert(button.bounds, to: nil))
        let screen = buttonWindow.screen ?? NSScreen.main
        let visibleFrame = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let fullFrame = screen?.frame ?? visibleFrame

        let panelWidth: CGFloat = 380
        let hostWidth = panelWidth

        // Fixed top-center anchor under the menu bar icon with a crisp 6pt gap and no pointer or shadow.
        let cardTopY = buttonScreenRect.minY - 6
        let cardX = min(
            max(round(buttonScreenRect.midX - panelWidth / 2), fullFrame.minX + 8),
            fullFrame.maxX - panelWidth - 8
        )
        let maxAvailH = max(280, cardTopY - visibleFrame.minY - 12)
        let hostHeight = maxAvailH

        anchorX = cardX
        anchorTopY = cardTopY
        currentCardHeight = min(320, maxAvailH)

        let root = VStack(spacing: 0) {
            UsagePanel(store: store, maxPanelHeight: maxAvailH, onHeightChange: { [weak self] height in
                DispatchQueue.main.async {
                    guard let self else { return }
                    self.currentCardHeight = min(max(120, ceil(height)), maxAvailH)
                }
            })
            Spacer(minLength: 0)
        }
        .frame(width: hostWidth, height: hostHeight, alignment: .top)

        let host = NSHostingView(rootView: root)
        let p = FloatingPanel(
            contentRect: NSRect(
                x: cardX,
                y: cardTopY - hostHeight,
                width: hostWidth,
                height: hostHeight
            ),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        p.isReleasedWhenClosed = false
        p.level = .statusBar
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false
        p.isMovable = false
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        host.wantsLayer = true
        p.contentView = host
        panel = p

        NSApp.activate(ignoringOtherApps: true)
        p.makeKeyAndOrderFront(nil)

        globalClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.panel != nil else { return }
                let loc = NSEvent.mouseLocation
                if self.cardScreenRect.contains(loc) { return }
                if let btn = self.item.button, let win = btn.window {
                    let rect = win.convertToScreen(btn.convert(btn.bounds, to: nil))
                    if rect.contains(loc) { return }
                }
                self.closePanel()
            }
        }

        localClickMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
            guard let self, let panel = self.panel, event.window === panel else { return event }
            let loc = NSEvent.mouseLocation
            if !self.cardScreenRect.contains(loc) {
                Task { @MainActor [weak self] in self?.closePanel() }
                return nil
            }
            return event
        }

        localKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            if event.keyCode == 53 {
                if self?.panel?.firstResponder is NSTextView {
                    return event
                }
                Task { @MainActor [weak self] in self?.closePanel() }
                return nil
            }
            return event
        }

        resignObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didResignActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in self?.closePanel() }
        }
    }

    private var cardScreenRect: NSRect {
        NSRect(x: anchorX, y: anchorTopY - currentCardHeight, width: 380, height: currentCardHeight)
    }

    /// Drop the panel's views when it closes, so nothing draws or ticks while hidden.
    private func closePanel() {
        store.isPanelOpen = false
        if let m = globalClickMonitor { NSEvent.removeMonitor(m); globalClickMonitor = nil }
        if let m = localClickMonitor { NSEvent.removeMonitor(m); localClickMonitor = nil }
        if let m = localKeyMonitor { NSEvent.removeMonitor(m); localKeyMonitor = nil }
        if let o = resignObserver { NotificationCenter.default.removeObserver(o); resignObserver = nil }
        panel?.orderOut(nil)
        panel?.contentView = nil
        panel?.close()
        panel = nil
    }
}

@MainActor func runApp() {
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.setActivationPolicy(.accessory)
    withExtendedLifetime(delegate) { app.run() }
}

/// `AgentUsageBar --dump` prints what the panel would show, then exits.
func dump() {
    let done = DispatchSemaphore(value: 0)
    Task.detached {
        let reports = await UsageStore.fetch(Provider.allCases)
        for report in reports {
            print("== \(report.provider.displayName)\(report.plan.map { " [\($0)]" } ?? "")  — \(report.source ?? "")")
            for window in report.windows {
                let reset = window.resetsAt.map { "resets \(window.resetIsEstimate ? "~" : "")\(Format.countdown(to: $0)) (\($0))" } ?? "no reset time"
                print(String(format: "   %-22@ %5.1f%% used   %@", window.title as NSString, window.usedPercent, reset as NSString))
            }
            for note in report.notes { print("   note: \(note)") }
            for reset in report.bankedResets {
                print("   banked reset: \(reset.title) · expires \(reset.expiresAt.map { Format.day($0) } ?? "?")\(reset.expiresSoon() ? "  [RED: under a week]" : "")")
            }
            if let expires = report.subscriptionExpiresAt {
                let label = Format.subscriptionExpiryLabel(until: expires).text
                print("   subscription: \(label)\(report.subscriptionDateIsEstimate ? " (est.)" : "")")
            }
            if let blocker = report.autoStartProblem, blocker != report.problem { print("   auto-start: \(blocker)") }
            if report.cliConnection == .signedOut, report.problem == nil, report.autoStartProblem == nil {
                print("   connection: signed out")
            }
            if let problem = report.problem { print("   problem: \(problem)") }
        }
        done.signal()
    }
    done.wait()
}

/// `--claude-history-at <epoch seconds>` tests the Claude app-history reader as of that moment.
if let flag = CommandLine.arguments.firstIndex(of: "--claude-history-at"), flag + 1 < CommandLine.arguments.count,
   let epoch = Double(CommandLine.arguments[flag + 1]) {
    let now = Date(timeIntervalSince1970: epoch)
    let report = ClaudeReader.fromAppHistory(home: NSHomeDirectory(), now: now)
    for window in report.windows {
        print(window.title, window.usedPercent, window.resetsAt.map { "\($0) (in \(Format.countdown(to: $0, now: now)))" } ?? "no reset")
    }
    report.notes.forEach { print("note:", $0) }
    if let problem = report.problem { print("problem:", problem) }
    exit(0)
}

/// `--render <file.png>` draws the panel offscreen with live data (for checking the UI).
if let flag = CommandLine.arguments.firstIndex(of: "--render"), flag + 1 < CommandLine.arguments.count {
    let path = CommandLine.arguments[flag + 1]
    let renderViewArg: String? = {
        guard let idx = CommandLine.arguments.firstIndex(of: "--render-view"), idx + 1 < CommandLine.arguments.count else { return nil }
        return CommandLine.arguments[idx + 1]
    }()
    let pinAll = CommandLine.arguments.contains("--render-pin-all")
    MainActor.assumeIsolated {
        _ = NSApplication.shared
        let store = UsageStore(runsAutoStart: false)
        let deadline = Date().addingTimeInterval(40)
        while (store.isRefreshing || store.lastRefresh == nil), Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        }
        if pinAll {
            store.overridePinnedForRender(store.activeAccounts.map(\.id))
        }
        let renderStartView: RenderPanelScreen
        switch renderViewArg {
        case "all":
            store.panelTab = .allUsage
            renderStartView = .dashboard
        case "settings":
            renderStartView = .settings
        default:
            store.panelTab = .priority
            renderStartView = .dashboard
        }
        let view = NSHostingView(rootView: UsagePanel(store: store, initialScreen: renderStartView).background(Color.clear))
        view.frame.size = view.fittingSize
        view.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.35))
        if let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
            view.cacheDisplay(in: view.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
        }
        // The status-bar label rendered on a light and a dark bar, at 2x.
        let snapshot = store.menuBarSnapshot()
        for (suffix, darkBar, background) in [("light", false, NSColor(white: 0.93, alpha: 1)),
                                              ("dark", true, NSColor(white: 0.10, alpha: 1))] {
            let label = MenuBarLabel.render(snapshot, dark: darkBar)
            let size = NSSize(width: label.size.width * 2 + 24, height: label.size.height * 2 + 8)
            let canvas = NSImage(size: size, flipped: false) { rect in
                background.setFill(); rect.fill()
                let target = NSRect(x: 12, y: 4, width: label.size.width * 2, height: label.size.height * 2)
                label.draw(in: target)
                return true
            }
            if let tiff = canvas.tiffRepresentation, let bitmap = NSBitmapImageRep(data: tiff) {
                let out = path.replacingOccurrences(of: ".png", with: "-menubar-\(suffix).png")
                try? bitmap.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: out))
            }
        }
    }
    exit(0)
}

/// `--start <claude|codex|antigravity> <window id>` sends one auto-start message and reports.
if let flag = CommandLine.arguments.firstIndex(of: "--start"), flag + 2 < CommandLine.arguments.count,
   let provider = Provider(rawValue: CommandLine.arguments[flag + 1]) {
    let started = Date()
    switch AutoStart.start(provider, windowID: CommandLine.arguments[flag + 2]) {
    case .success: print("started in \(Int(Date().timeIntervalSince(started)))s")
    case .failure(let problem): print("failed: \(problem)")
    }
    exit(0)
}

/// `--test-autostart`: feeds the scheduler fake readings and records what it would send. Sends nothing.
if CommandLine.arguments.contains("--test-autostart") {
    // Runs against a throwaway settings domain, so live preferences and history stay untouched.
    let suiteName = "AgentUsageBar.selftest.\(UUID().uuidString)"
    let failures = MainActor.assumeIsolated {
        guard let testDefaults = UserDefaults(suiteName: suiteName) else {
            print("FAIL couldn't create isolated settings"); return 1
        }
        let store = UsageStore(runsAutoStart: true, testDefaults: testDefaults)
        let sent = SentLog()
        store.sender = { provider, id in sent.add("\(provider.rawValue):\(id)"); return id == "claude.five_hour" ? .failure("no sign-in") : .success(()) }
        func pump() { RunLoop.main.run(until: Date().addingTimeInterval(0.6)) }
        func report(_ p: Provider, _ id: String, used: Double, resets: Date?, observedAt: Date = Date()) -> ProviderReport {
            ProviderReport(provider: p, windows: [UsageWindow(id: id, title: id, usedPercent: used, resetsAt: resets, isSession: true)],
                           observedAt: observedAt)
        }
        sent.clear(); store.resetAutoStartHistoryForTest()
        let t0 = Date()
        var failures = 0
        func check(_ name: String, _ ok: Bool) { print(ok ? "PASS" : "FAIL", name); if !ok { failures += 1 } }

        check("Starting, schedule and failures have distinct card indicators",
              AutoStartIndicator("Auto-start: starting 5-hour session…") == .starting
              && AutoStartIndicator("Auto-start: next window at 16:17") == .time("16:17")
              && AutoStartIndicator("Auto-start: started session at Wed 08:01") == .time("08:01")
              && AutoStartIndicator("Auto-start: couldn't send the starting message at 10:00") == .error
              && AutoStartIndicator(nil) == nil)
        let authMessage = ClaudeReader.signedOut
        let sh = URL(fileURLWithPath: "/bin/sh")
        let tmp = FileManager.default.temporaryDirectory
        for redirect in ["", ">&2"] {
            let output = Shell.run(sh, ["-c", "read -r line && exit 2; echo 'Not logged in' \(redirect); exit 1"],
                                   environment: [:], in: tmp, timeout: 5, includeStderr: true)
            check("Signed-out diagnostic on \(redirect.isEmpty ? "stdout" : "stderr") with stdin at EOF",
                  output.map { $0.status == 1 && AutoStart.claudeStartProblem($0.status, $0.stdout, $0.stderr) == authMessage } ?? false)
        }
        func resultProblem(_ status: Int32, _ text: String) -> String? {
            AutoStart.claudeStartProblem(status, Data(text.utf8))
        }
        check("Structured authentication error on exit zero",
              resultProblem(0, #"{"type":"result","is_error":true,"error":"authentication_error"}"#) == authMessage)
        check("Confirmed send accepts diagnostics and requires successful exit",
              resultProblem(0, "warning\n" + #"{"type":"result","is_error":false,"result":"OK"}"#) == nil
              && resultProblem(1, #"{"type":"result","is_error":false}"#) != nil
              && resultProblem(0, "") != nil)
        check("\"duration_ms\":401 in a failed result is not a sign-out",
              resultProblem(1, #"{"type":"result","is_error":true,"duration_ms":401,"result":"Overloaded"}"#) != authMessage
              && !CLIDiagnostic.requiresSignIn(Data(#"{"duration_ms":401,"num_turns":401}"#.utf8)))
        check("Structured 401 status and HTTP 401 text are sign-outs",
              CLIDiagnostic.requiresSignIn(Data(#"{"status":401}"#.utf8))
              && CLIDiagnostic.requiresSignIn(Data(#"{"error":{"message":"API Error: 401 invalid OAuth token"}}"#.utf8)))
        check("Network errors and timeouts are not sign-outs",
              !CLIDiagnostic.requiresSignIn(Data("Error: connect ECONNREFUSED 127.0.0.1:443\nRequest timed out".utf8))
              && !CLIDiagnostic.requiresSignIn(["message": "stream disconnected before completion: error sending request"])
              && !CLIDiagnostic.requiresSignIn(Data(#"{"status":"ERROR","error":"deadline exceeded"}"#.utf8)))

        // Process output: stdout and stderr stay apart, and output is complete at exit.
        let mixed = Shell.run(sh, ["-c", #"printf 'diag without newline' >&2; printf '{"type":"result","is_error":false,"result":"OK"}'; printf 'more' >&2"#],
                              environment: [:], in: tmp, timeout: 5, includeStderr: true)
        check("Stderr without a trailing newline never touches stdout JSON",
              mixed.map { AutoStart.claudeStartProblem($0.status, $0.stdout, $0.stderr) == nil
                  && String(decoding: $0.stderr, as: UTF8.self) == "diag without newlinemore" } ?? false)
        let flood = Shell.run(sh, ["-c", #"/usr/bin/head -c 5000000 /dev/zero >&2; printf '{"type":"result","is_error":false,"result":"OK"}'"#],
                              environment: [:], in: tmp, timeout: 15, includeStderr: true)
        check("Over 4 MiB of stderr can't hide the stdout result",
              flood.map { AutoStart.claudeStartProblem($0.status, $0.stdout, $0.stderr) == nil && $0.stderr.count == 4 << 20 } ?? false)
        let started = Date()
        check("A process past its deadline is stopped and reported as nil",
              Shell.run(URL(fileURLWithPath: "/bin/sleep"), ["5"], environment: [:], in: tmp, timeout: 0.3) == nil
              && Date().timeIntervalSince(started) < 3)
        let lingering = Date()
        let orphan = Shell.run(sh, ["-c", #"/bin/sleep 30 & printf '{"type":"result","is_error":false,"result":"OK"}'"#],
                               environment: [:], in: tmp, timeout: 10, includeStderr: true)
        check("A background child holding the pipe doesn't turn a finished send into a failure",
              orphan.map { AutoStart.claudeStartProblem($0.status, $0.stdout, $0.stderr) == nil } ?? false
              && Date().timeIntervalSince(lingering) < 5)
        check("A missing executable is reported as nil",
              Shell.run(tmp.appendingPathComponent("no-such-cli-\(UUID().uuidString)"), [], environment: [:], in: tmp, timeout: 2) == nil)
        func agyData(_ text: String) -> Data { Data(text.utf8) }
        check("Antigravity send needs SUCCESS and a non-empty reply",
              AutoStart.antigravityConfirmed(0, agyData(#"{"status":"SUCCESS","response":"OK"}"#))
              && !AutoStart.antigravityConfirmed(0, agyData(#"{"status":"SUCCESS","response":"  "}"#))
              && !AutoStart.antigravityConfirmed(0, agyData(#"{"status":"SUCCESS"}"#))
              && !AutoStart.antigravityConfirmed(1, agyData(#"{"status":"SUCCESS","response":"OK"}"#))
              && !AutoStart.antigravityConfirmed(0, agyData(#"{"status":"TIMEOUT","response":"OK"}"#)))

        let expired = ["utilization": 99, "resets_at": "2001-01-01T00:00:00Z"] as [String: Any]
        let limits = ["rate_limits_available": true, "rate_limits": ["five_hour": expired, "seven_day": expired]] as [String: Any]
        let renewed = try? ClaudeReader.liveReport(limits, now: t0).get()
        check("Expired live session remains startable, expired weekly limit drops",
              renewed?.windows.map(\.id) == ["claude.five_hour"] && renewed?.windows.first?.usedPercent == 0
              && renewed?.windows.first?.resetsAt == nil && renewed?.cliConnection == .connected)
        check("Priority labels a lone session as the session, never Weekly",
              renewed?.priorityHeadline?.title == "Session" && renewed?.priorityHeadline?.window.id == "claude.five_hour")
        do {
            let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: home) }
            let file = ClaudeReader.historyURL(home: home.path)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            let sample = #"{"version":2,"samples":[{"t":\#(t0.timeIntervalSince1970 * 1000),"u":{"fh":0,"sd":19}}]}"#
            try Data(sample.utf8).write(to: file)
            let history = ClaudeReader.historyReport(home: home.path, now: t0, cliProblem: authMessage, connection: .signedOut)
            check("History and live readings share the session ID", history.windows.first?.id == "claude.five_hour")
            check("Claude signed out with app-history numbers is still disconnected",
                  !history.windows.isEmpty && history.problem == nil && history.cliConnection == .signedOut)
            check("Priority keeps Weekly when the weekly window exists", history.priorityHeadline?.title == "Weekly")
            store.evaluateForTest([history], now: t0, force: true); pump()
            check("History-only free session shows the sign-in warning without sending",
                  sent.items.isEmpty && store.autoStartStatus[.claude] == "Auto-start: \(authMessage)")
        } catch {
            check("Read temporary app-history fixture: \(error.localizedDescription)", false)
        }

        // Disconnected detection for each CLI.
        check("Claude auth status: loggedIn false is signed out, true is connected, junk is unknown",
              ClaudeReader.authConnection(Data("{\n  \"loggedIn\": false,\n  \"authMethod\": \"none\",\n  \"apiProvider\": \"firstParty\",\n  \"loginExpiresAt\": null\n}\n".utf8)) == .signedOut
              && ClaudeReader.authConnection(Data(#"{"loggedIn":true}"#.utf8)) == .connected
              && ClaudeReader.authConnection(Data("fetch failed".utf8)) == nil)
        check("Codex: no account with OpenAI auth required is signed out",
              CodexReader.accountConnection(CLIDiagnostic.object(Data(#"{"account":null,"userId":null,"requiresOpenaiAuth":true,"workspaceRouting":null}"#.utf8)) ?? [:]) == .signedOut
              && CodexReader.accountConnection(["account": ["type": "chatgpt"]]) == .connected
              && CodexReader.accountConnection([:]) == .unknown)
        check("Codex: login errors are sign-outs, network errors are not",
              CLIDiagnostic.requiresSignIn(["code": -32600, "message": "codex account authentication required to read rate limits"])
              && !CLIDiagnostic.requiresSignIn(["message": "error sending request for url (https://chatgpt.com/backend-api/wham/usage)"]))
        func agyUsage(_ status: Int32, _ out: String, _ err: String = "") -> ProviderReport {
            AntigravityReader.usageReport(Shell.Output(status: status, stdout: Data(out.utf8), stderr: Data(err.utf8)))
        }
        let agyOK = agyUsage(0, #"{"status":"SUCCESS","command":{"data":{"groups":[{"name":"Gemini Models","buckets":[{"id":"gemini-5h","window":"5h","remaining_fraction":1}]}]}}}"#)
        check("Antigravity: live usage is connected", agyOK.cliConnection == .connected && agyOK.problem == nil)
        check("Antigravity: sign-in errors on stdout or stderr are signed out",
              agyUsage(1, "", "Error: Please sign in to view account usage. Launch the CLI without arguments to sign in.\n").cliConnection == .signedOut
              && agyUsage(0, #"{"status":"ERROR","error":{"message":"unauthenticated"}}"#).cliConnection == .signedOut)
        check("Antigravity: network failure is not signed out",
              agyUsage(1, "", "Error: dial tcp: lookup cloudcode-pa.googleapis.com: no such host").cliConnection == .unknown)

        // Reconnect: the exact Terminal command, quoted for the shell and then for AppleScript.
        let home = "/Users/jo"
        let claudeExe = URL(fileURLWithPath: "/Users/jo/.local/bin/claude")
        check("Reconnect command: default Claude account",
              CLIReconnect.command(provider: .claude, sandboxDir: nil, executable: claudeExe, home: home)
              == "export PATH='/Users/jo/.local/bin':'/opt/homebrew/bin':'/usr/local/bin':\"$PATH\"; '/Users/jo/.local/bin/claude' auth login")
        let odd = "/Users/jo/My \"Work\" Folder/it's\\here"
        let quotedOdd = #"'/Users/jo/My "Work" Folder/it'\''s\here'"#
        check("Reconnect command: sandboxed Claude with spaces, quotes, apostrophe, backslash",
              CLIReconnect.command(provider: .claude, sandboxDir: odd, executable: claudeExe, home: home)
              == "export PATH='/Users/jo/.local/bin':'/opt/homebrew/bin':'/usr/local/bin':\"$PATH\"; CLAUDE_CONFIG_DIR=\(quotedOdd) '/Users/jo/.local/bin/claude' auth login")
        check("Reconnect command: Codex default and sandboxed",
              CLIReconnect.command(provider: .codex, sandboxDir: nil, executable: URL(fileURLWithPath: "/usr/local/bin/codex"), home: home)
              == "export PATH='/usr/local/bin':'/opt/homebrew/bin':'/Users/jo/.local/bin':\"$PATH\"; '/usr/local/bin/codex' login"
              && CLIReconnect.command(provider: .codex, sandboxDir: odd, executable: nil, home: home)
              == "export PATH='/opt/homebrew/bin':'/Users/jo/.local/bin':'/usr/local/bin':\"$PATH\"; CODEX_HOME=\(quotedOdd) codex login")
        check("Reconnect command: Antigravity default and sandboxed HOME",
              CLIReconnect.command(provider: .antigravity, sandboxDir: nil, executable: nil, home: home)
              == "export PATH='/opt/homebrew/bin':'/Users/jo/.local/bin':'/usr/local/bin':\"$PATH\"; agy"
              && CLIReconnect.command(provider: .antigravity, sandboxDir: "/Users/jo/.config/agent-usage-bar/agy-work",
                                      executable: URL(fileURLWithPath: "/Users/jo/.local/bin/agy"), home: home)
              == "export PATH='/Users/jo/.local/bin':'/opt/homebrew/bin':'/usr/local/bin':\"$PATH\"; HOME='/Users/jo/.config/agent-usage-bar/agy-work' '/Users/jo/.local/bin/agy'")
        let script = CLIReconnect.terminalScript(#"CODEX_HOME='/a "b"\c' codex login"#)
        check("Terminal script activates and runs the command with AppleScript escaping",
              script == ["tell application \"Terminal\"", "activate",
                         #"do script "CODEX_HOME='/a \"b\"\\c' codex login""#, "end tell"])
        do {
            // The POSIX quoting round-trips through a real shell, byte for byte.
            let echoed = Shell.run(sh, ["-c", "printf %s \(CLIReconnect.shellQuote(odd))"], environment: [:], in: tmp, timeout: 5)
            check("Shell quoting round-trips a hostile path", echoed.map { String(decoding: $0.stdout, as: UTF8.self) == odd } ?? false)
        }
        var launched: [String] = []
        store.terminalLauncher = { launched.append($0) }
        let sandboxCodex = ConnectedAccount(id: "sandbox.codex.work", provider: .codex, label: "Work", sandboxDir: odd)
        store.reconnectAccount(sandboxCodex)
        check("Reconnect launches one Terminal command for the account",
              launched == ["export PATH='/opt/homebrew/bin':'\(NSHomeDirectory())/.local/bin':'/usr/local/bin':\"$PATH\"; CODEX_HOME=\(quotedOdd) codex login"])
        store.terminalLauncher = { _ in }

        // Part 1 regressions: weekly limit used up, stale cached readings.
        sent.clear(); store.resetAutoStartHistoryForTest()
        let weekEnd = t0.addingTimeInterval(2 * 86_400)
        var claudeWeekOut = report(.claude, "claude.five_hour", used: 0, resets: nil)
        claudeWeekOut.windows.append(UsageWindow(id: "claude.seven_day", title: "Weekly", usedPercent: 100, resetsAt: weekEnd))
        store.evaluateForTest([claudeWeekOut], now: t0); pump()
        check("Claude weekly at 100% blocks the 5-hour auto-start (no paid extra usage)",
              sent.items.isEmpty && store.autoStartStatus[.claude]?.contains("weekly limit used up") == true
              && store.nextCheckDate.map { abs($0.timeIntervalSince(weekEnd) - 15) < 1 } ?? false)
        var codexWeekOut = report(.codex, "codex.primary", used: 0, resets: nil)
        codexWeekOut.windows.append(UsageWindow(id: "codex.secondary", title: "Weekly", usedPercent: 100, resetsAt: weekEnd))
        store.evaluateForTest([codexWeekOut], now: t0); pump()
        check("Codex weekly at 100% blocks its session start", sent.items.isEmpty)
        var agThirdPartyOut = report(.antigravity, "ag.gemini-5h", used: 0, resets: nil)
        agThirdPartyOut.windows[0] = UsageWindow(id: "ag.gemini-5h", title: "Gemini · 5-hour", usedPercent: 0, resetsAt: nil, isSession: true)
        agThirdPartyOut.windows.append(UsageWindow(id: "ag.3p-weekly", title: "Claude & GPT · Weekly", usedPercent: 100, resetsAt: weekEnd))
        agThirdPartyOut.windows.append(UsageWindow(id: "ag.3p-5h", title: "Claude & GPT · 5-hour", usedPercent: 0, resetsAt: nil, isSession: true))
        store.evaluateForTest([agThirdPartyOut], now: t0); pump()
        check("Antigravity: a used-up Claude & GPT weekly blocks only its own group",
              sent.items == ["antigravity:ag.gemini-5h"])
        var weekReset = claudeWeekOut
        weekReset.windows[1] = UsageWindow(id: "claude.seven_day", title: "Weekly", usedPercent: 100, resetsAt: t0.addingTimeInterval(-60))
        check("A weekly limit whose reset has passed no longer blocks",
              weekReset.exhaustedWeeklyReset(for: weekReset.windows[0], now: t0) == nil)
        sent.clear(); store.resetAutoStartHistoryForTest()
        store.evaluateForTest([report(.codex, "codex.primary", used: 40, resets: t0.addingTimeInterval(-600),
                                      observedAt: t0.addingTimeInterval(-3600))], now: t0); pump()
        check("A cached reading whose reset passed after it was read can't trigger a send", sent.items.isEmpty)
        sent.clear(); store.resetAutoStartHistoryForTest()

        store.evaluateForTest([report(.codex, "codex.primary", used: 0, resets: nil)], now: t0); pump()
        check("free window is started", sent.items == ["codex:codex.primary"])

        store.evaluateForTest([report(.codex, "codex.primary", used: 0, resets: nil)], now: t0.addingTimeInterval(60)); pump()
        check("not started twice in the same 5 hours", sent.items.count == 1)

        let running = t0.addingTimeInterval(3 * 3600)
        store.evaluateForTest([report(.codex, "codex.primary", used: 40, resets: running)], now: t0.addingTimeInterval(120)); pump()
        check("running window is left alone", sent.items.count == 1)
        check("next check is 15 s after the reset", store.nextCheckDate.map { abs($0.timeIntervalSince(running) - 15) < 1 } ?? false)

        store.evaluateForTest([report(.codex, "codex.primary", used: 40, resets: running, observedAt: t0.addingTimeInterval(5 * 3600 + 30))],
                              now: t0.addingTimeInterval(5 * 3600 + 30)); pump()
        check("window whose reset has passed is started again", sent.items.count == 2)

        var ag = report(.antigravity, "ag.3p-5h", used: 0, resets: nil)
        ag.windows.append(UsageWindow(id: "ag.gemini-5h", title: "Gemini", usedPercent: 30,
                                      resetsAt: t0.addingTimeInterval(3600), isSession: true))
        store.evaluateForTest([ag], now: t0); pump()
        check("Antigravity: only the free group is started", sent.items.filter { $0.hasPrefix("antigravity") } == ["antigravity:ag.3p-5h"])

        store.evaluateForTest([report(.claude, "claude.five_hour", used: 0, resets: nil)], now: t0); pump()
        let afterFail = sent.items.count
        store.evaluateForTest([report(.claude, "claude.five_hour", used: 0, resets: nil)], now: t0.addingTimeInterval(60)); pump()
        check("a failure is not retried for 30 minutes", sent.items.count == afterFail)

        store.setAutoStart(.codex, false)
        store.evaluateForTest([report(.codex, "codex.primary", used: 0, resets: nil)], now: t0.addingTimeInterval(11 * 3600)); pump()
        check("turned-off agent is never started", sent.items.filter { $0.hasPrefix("codex") }.count == 2)
        store.setAutoStart(.codex, true)
        store.evaluateForTest([report(.antigravity, "ag.gemini-5h", used: 0, resets: t0.addingTimeInterval(5 * 3600))], now: t0); pump()
        check("unused window with a rolling reset counts as free", sent.items.last == "antigravity:ag.gemini-5h")
        let soon = BankedReset(title: "x", expiresAt: t0.addingTimeInterval(6 * 86_400 + 23 * 3600))
        let later = BankedReset(title: "x", expiresAt: t0.addingTimeInterval(7 * 86_400 + 3600))
        check("banked reset under a week is red", soon.expiresSoon(now: t0))
        check("banked reset over a week is not red", !later.expiresSoon(now: t0))
        check("banked reset without a date is not red", !BankedReset(title: "x", expiresAt: nil).expiresSoon(now: t0))
        let grants = ClaudeResets.grants(["grants": [["label": "One full limit reset (November 2026)", "resets_left": 1,
                                                       "ends_at": "2026-12-10T22:00:00+00:00"],
                                                      ["label": "Used up", "resets_left": 0, "ends_at": "2026-12-20T22:00:00+00:00"]]],
                                         now: ISO8601DateFormatter().date(from: "2026-12-05T14:00:00Z")!)
        check("Claude grant: one row per reset left, used-up grants hidden", grants.count == 1 && grants[0].title == "Full limit reset (November 2026)")
        check("Claude grant expiring in 5 days is red", grants.first?.expiresSoon(now: ISO8601DateFormatter().date(from: "2026-12-05T14:00:00Z")!) == true)

        // Verify Antigravity 5h depleted lockout hysteresis (1% tick stays grayed out until reset ends or reset used).
        let lockoutEnd = t0.addingTimeInterval(3 * 3600)
        let agFullOut = report(.antigravity, "ag.gemini-5h", used: 100, resets: lockoutEnd)
        store.updateDepletedLockout(accountId: "test.agy", report: agFullOut, now: t0)
        let agTicked1Pct = report(.antigravity, "ag.gemini-5h", used: 99, resets: lockoutEnd)
        store.updateDepletedLockout(accountId: "test.agy", report: agTicked1Pct, now: t0.addingTimeInterval(300))
        let stillDepleted = store.effectiveSessionDepletion(for: "test.agy", session: agTicked1Pct.windows.first, now: t0.addingTimeInterval(300)).isDepleted
        check("Antigravity 1% tick stays grayed out during 5h lockout", stillDepleted)

        let afterEnd = store.effectiveSessionDepletion(for: "test.agy", session: agTicked1Pct.windows.first, now: lockoutEnd.addingTimeInterval(5)).isDepleted
        check("Antigravity lockout clears once 5h timer ends", !afterEnd)

        store.updateDepletedLockout(accountId: "test.agy2", report: agFullOut, now: t0)
        let agResetUsed = report(.antigravity, "ag.gemini-5h", used: 4, resets: t0.addingTimeInterval(5 * 3600))
        store.updateDepletedLockout(accountId: "test.agy2", report: agResetUsed, now: t0.addingTimeInterval(600))
        let clearedByReset = !store.effectiveSessionDepletion(for: "test.agy2", session: agResetUsed.windows.first, now: t0.addingTimeInterval(600)).isDepleted
        check("Antigravity lockout clears when reset restores quota near 100%", clearedByReset)

        store.updateDepletedLockout(accountId: "test.codex.free", report: report(.codex, "codex.primary", used: 100, resets: lockoutEnd), now: t0)
        let codexFree = report(.codex, "codex.primary", used: 30, resets: nil)
        store.updateDepletedLockout(accountId: "test.codex.free", report: codexFree, now: t0.addingTimeInterval(600))
        check("Lockout clears when a fresh reading shows no running window",
              !store.effectiveSessionDepletion(for: "test.codex.free", session: codexFree.windows.first, now: t0.addingTimeInterval(600)).isDepleted)

        // Manual Refresh and the auto-start line.
        store.resetAutoStartHistoryForTest(); sent.clear()
        let realNow = Date()
        let codexFreeNow = report(.codex, "codex.primary", used: 0, resets: nil)

        // The real lookup: the default account's reading and its own switch. Saved switches are restored.
        if let defaultCodex = store.useDefaultReadingForTest(codexFreeNow), !store.isAccountHidden(defaultCodex) {
            let savedDisabled = store.disabledAutoStartAccountIdsForTest
            let savedCodexFlag = store.autoStartCodex
            store.autoStartCodex = true
            store.disabledAutoStartAccountIdsForTest = savedDisabled.subtracting([defaultCodex.id])
            store.evaluateAutoStart(now: Date()); pump()
            check("A reading not confirmed by this check can't trigger a send", sent.items.isEmpty)
            store.evaluateAutoStart(now: Date(), freshAccountIDs: [defaultCodex.id]); pump()
            check("Default account's free reading is started", sent.items == ["codex:codex.primary"])

            store.resetAutoStartHistoryForTest(); sent.clear()
            store.setReadFailedForTest(defaultCodex.id, true)
            store.evaluateAutoStart(now: Date(), freshAccountIDs: [defaultCodex.id]); pump()
            check("Kept free reading after a failed refresh cannot trigger a first send", sent.items.isEmpty)
            store.setLastStartForTest("codex.primary", at: Date().addingTimeInterval(-600))
            store.evaluateAutoStart(now: Date(), force: true, freshAccountIDs: [defaultCodex.id]); pump()
            check("Manual Refresh doesn't resend on a reading kept from before a failed read", sent.items.isEmpty)
            store.resetAutoStartHistoryForTest(); sent.clear()
            store.setLastFailureForTest("codex.primary", at: Date())
            store.evaluateAutoStart(now: Date(), force: true, freshAccountIDs: [defaultCodex.id]); pump()
            check("Manual Refresh keeps the failure backoff when the read failed",
                  sent.items.isEmpty && store.hasLastFailureForTest("codex.primary"))
            store.setReadFailedForTest(defaultCodex.id, false)

            store.resetAutoStartHistoryForTest(); sent.clear()
            store.setAutoStart(defaultCodex, false); pump()
            check("Default card's own switch stops auto-start and clears the line",
                  sent.items.isEmpty && store.autoStartStatus[.codex] == nil)
            store.autoStartCodex = false
            store.setLastStartForTest("codex.primary", at: Date())
            store.setAutoStart(defaultCodex, true); pump()
            check("Default card's switch turns auto-start back on", store.autoStarts(defaultCodex) && store.autoStartCodex)

            store.disabledAutoStartAccountIdsForTest = savedDisabled
            store.autoStartCodex = savedCodexFlag
            store.resetAutoStartHistoryForTest(); sent.clear()
        } else {
            print("SKIP default Codex account is removed or hidden; real auto-start lookup not checked")
        }

        store.setLastFailureForTest("codex.primary", at: realNow)
        store.evaluateForTest([codexFreeNow], now: realNow); pump()
        check("Automatic check keeps the 30-minute failure backoff", sent.items.isEmpty)
        store.evaluateForTest([codexFreeNow], now: realNow, force: true); pump()
        check("Manual Refresh clears the failure backoff and retries the free window",
              sent.items == ["codex:codex.primary"] && !store.hasLastFailureForTest("codex.primary"))
        check("Manual Refresh retry shows the fresh started line",
              store.autoStartStatus[.codex]?.hasPrefix("Auto-start: started ") == true)

        store.resetAutoStartHistoryForTest(); sent.clear()
        store.setLastStartForTest("codex.primary", at: realNow.addingTimeInterval(-600))
        store.evaluateForTest([codexFreeNow], now: realNow); pump()
        check("Automatic check trusts a recent start", sent.items.isEmpty)
        store.evaluateForTest([codexFreeNow], now: realNow, force: true); pump()
        check("Manual Refresh resends for a confirmed-free window despite a stale start", sent.items == ["codex:codex.primary"])

        store.resetAutoStartHistoryForTest(); sent.clear()
        store.setLastStartForTest("codex.primary", at: Date())
        store.evaluateForTest([codexFreeNow], now: realNow, force: true); pump()
        check("Manual Refresh doesn't resend within the grace after a start", sent.items.isEmpty)

        store.resetAutoStartHistoryForTest(); sent.clear()
        let runningReset = realNow.addingTimeInterval(3 * 3600)
        store.setLastStartForTest("codex.primary", at: realNow.addingTimeInterval(-600))
        store.evaluateForTest([report(.codex, "codex.primary", used: 40, resets: runningReset)], now: realNow, force: true); pump()
        check("Manual Refresh leaves a running window alone", sent.items.isEmpty)

        store.setAutoStartStatusForTest(.codex, "Auto-start: started 5-hour session at 09:00")
        store.evaluateForTest([report(.codex, "codex.primary", used: 40, resets: runningReset)], now: realNow); pump()
        check("Stale started line becomes the next window time",
              store.autoStartStatus[.codex] == "Auto-start: next window at \(Format.shortClock(runningReset))")
        store.setAutoStart(.codex, false)
        check("Turning auto-start off clears the line", store.autoStartStatus[.codex] == nil)
        store.setAutoStart(.codex, true)
        check("Turning auto-start back on shows the next window",
              store.autoStartStatus[.codex] == "Auto-start: next window at \(Format.shortClock(runningReset))")
        store.evaluateForTest([], now: realNow); pump()
        check("Agent without a reading has no stale line", store.autoStartStatus[.codex] == nil)
        store.resetAutoStartHistoryForTest(); sent.clear()

        store.setAutoStartStatusForTest(.codex, "Auto-start: Codex couldn't send the starting message (exit 1).")
        let weeklyOnly = ProviderReport(provider: .codex, windows: [UsageWindow(id: "codex.secondary", title: "Weekly",
                                                                                 usedPercent: 10, resetsAt: runningReset)])
        store.evaluateForTest([weeklyOnly], now: realNow); pump()
        check("Failure line mentioning \"starting\" clears when nothing is startable", store.autoStartStatus[.codex] == nil)

        store.resetAutoStartHistoryForTest(); sent.clear()
        store.setLastStartForTest("ag.gemini-5h", at: realNow.addingTimeInterval(-600))
        let lowUsageRunning = report(.antigravity, "ag.gemini-5h", used: 0.2, resets: realNow.addingTimeInterval(4 * 3600))
        store.evaluateForTest([lowUsageRunning], now: realNow, force: true); pump()
        check("Manual Refresh doesn't resend into a running window under 0.5%", sent.items.isEmpty)

        store.resetAutoStartHistoryForTest(); sent.clear()
        store.setAutoStartStatusForTest(.codex, "Auto-start: started 5-hour session at 09:00")
        store.setLastStartForTest("codex.primary", at: realNow.addingTimeInterval(-600))
        store.evaluateForTest([codexFreeNow], now: realNow); pump()
        check("Old started line clears when there is no reset time", sent.items.isEmpty && store.autoStartStatus[.codex] == nil)

        store.setAutoStartStatusForTest(.codex, "Auto-start: Codex not found.")
        store.setLastFailureForTest("codex.primary", at: realNow.addingTimeInterval(-31 * 60))
        store.evaluateForTest([codexFreeNow], now: realNow); pump()
        check("Failure line older than 30 minutes clears when there is no reset time",
              sent.items.isEmpty && store.autoStartStatus[.codex] == nil)
        store.resetAutoStartHistoryForTest(); sent.clear()

        // Queued manual Refresh while a background check runs (no real fetch in test mode).
        let revisionBefore = store.manualRefreshRevision
        store.beginRefreshForTest(forced: false)
        store.refresh(force: false)
        check("Background refresh during a refresh is not queued", !store.hasPendingForcedRefreshForTest)
        store.refresh(force: true)
        check("Manual Refresh during a background check is queued, not dropped",
              store.hasPendingForcedRefreshForTest && store.isManualRefreshActive)
        store.endRefreshForTest(wasForced: false)
        check("Queued manual Refresh runs when the check ends",
              store.queuedForcedRefreshRunsForTest == 1 && !store.hasPendingForcedRefreshForTest && !store.isManualRefreshActive)
        store.beginRefreshForTest(forced: true)
        store.refresh(force: true)
        check("Second manual Refresh during a manual one is not queued again", !store.hasPendingForcedRefreshForTest)
        store.endRefreshForTest(wasForced: true)
        check("Finished manual Refresh bumps the redraw revision",
              store.manualRefreshRevision == revisionBefore + 1 && store.queuedForcedRefreshRunsForTest == 1
              && !store.isRefreshing && !store.isManualRefreshActive)

        // Verify quantized MenuBarAgentSegment equality across different sub-minute timestamps.
        let segA = store.menuBarSnapshot(now: t0)
        let segB = store.menuBarSnapshot(now: t0.addingTimeInterval(0.5))
        check("MenuBarSnapshot compares equal across sub-second timestamps", segA == segB)

        // Test: Antigravity native Gemini limits drive menu bar & Priority even when 3rd-party Claude & GPT weekly is 0% left
        let agNow = Date()
        let agMixed = AntigravityReader.report(groups: [
            [
                "name": "Gemini Models",
                "buckets": [
                    ["id": "gemini-weekly", "window": "weekly", "remaining_fraction": 0.64, "reset_time": ISO8601DateFormatter().string(from: agNow.addingTimeInterval(6 * 86_400))],
                    ["id": "gemini-5h", "window": "5h", "remaining_fraction": 0.59, "reset_time": ISO8601DateFormatter().string(from: agNow.addingTimeInterval(4.5 * 3600))]
                ]
            ],
            [
                "name": "Claude and GPT models",
                "buckets": [
                    ["id": "3p-weekly", "window": "weekly", "remaining_fraction": 0.0, "reset_time": ISO8601DateFormatter().string(from: agNow.addingTimeInterval(2 * 86_400))],
                    ["id": "3p-5h", "window": "5h", "disabled": true, "remaining_fraction": 1.0]
                ]
            ]
        ], now: agNow)
        let agPrimaryWeekly = agMixed.weeklyWindow(showAgyThirdParty: true)
        let agPrimarySession = agMixed.sessionWindow(showAgyThirdParty: true)
        check("Antigravity primary weekly ignores depleted 3rd-party bucket", agPrimaryWeekly?.id == "ag.gemini-weekly" && Int((100 - (agPrimaryWeekly?.usedPercent ?? 100)).rounded()) == 64)
        check("Antigravity primary session uses Gemini 5h", agPrimarySession?.id == "ag.gemini-5h" && Int((100 - (agPrimarySession?.usedPercent ?? 100)).rounded()) == 59)
        check("AutoStart skips disabled 3p-5h bucket", !AutoStart.startable(agMixed).contains { $0.id == "ag.3p-5h" })

        // Test: Live (0) and 1m (1) poll all enabled accounts even when desktop app/CLI is closed,
        // whereas 5m+ throttles closed providers when panel is closed.
        let savedRefreshMinutes = store.refreshMinutes
        let savedPanelOpen = store.isPanelOpen
        store.isPanelOpen = false
        let recentCheck = Date().addingTimeInterval(-30)
        for acc in store.activeAccounts {
            store.setAccountLastCheckedForTest(acc.id, at: recentCheck)
        }
        let expectedIds = Set(store.activeAccounts.map(\.id))
        store.refreshMinutes = 0
        let liveDue = Set(store.accountsDueForRefresh(force: false, running: []).map(\.id))
        check("Live cadence polls closed providers without 15m throttle", liveDue == expectedIds)
        store.refreshMinutes = 1
        let oneMinDue = Set(store.accountsDueForRefresh(force: false, running: []).map(\.id))
        check("1m cadence polls closed providers without 15m throttle", oneMinDue == expectedIds)
        store.refreshMinutes = 5
        let fiveMinClosedDue = store.accountsDueForRefresh(force: false, running: [])
        check("5m cadence throttles closed providers when panel closed", fiveMinClosedDue.isEmpty)

        // Test: Opening and closing the panel preserves the active refresh timer without resetting it.
        store.refreshMinutes = 1
        let timerBeforePanel = store.scheduledTimerForTest
        store.isPanelOpen = true
        let timerWhileOpen = store.scheduledTimerForTest
        store.isPanelOpen = false
        let timerAfterClose = store.scheduledTimerForTest
        check("Opening/closing panel preserves running refresh timer", timerBeforePanel != nil && timerBeforePanel === timerWhileOpen && timerWhileOpen === timerAfterClose)

        // Test: Sleep + screen-lock wake order (screensDidWake during 20s didWake grace) does not leave isScreenLocked stuck.
        store.handleScreenSleepOrLock()
        store.handleWillSleep()
        store.handleScreenWakeOrUnlock(refreshNow: false)
        check("screensDidWake during sleep grace clears isScreenLocked", !store.isScreenLockedForTest && store.isSleepingForTest)
        store.finishWake(refreshNow: false, checkSystemLock: false)
        check("didWake completion restores unlocked state and active refresh timer", !store.isSleepingForTest && !store.isScreenLockedForTest && store.scheduledTimerForTest != nil)

        store.isPanelOpen = savedPanelOpen
        store.refreshMinutes = savedRefreshMinutes

        AutoStart.runSubscriptionSelfTests(store: store, check)

        print(failures == 0 ? "ALL PASSED" : "\(failures) FAILED")
        return failures
    }
    UserDefaults.standard.removePersistentDomain(forName: suiteName)
    CFPreferencesAppSynchronize(suiteName as CFString)
    let suiteFile = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask).first?
        .appending(path: "Preferences/\(suiteName).plist")
    if let suiteFile { try? FileManager.default.removeItem(at: suiteFile) }
    exit(failures == 0 ? 0 : 1)
}

final class SentLog: @unchecked Sendable {
    private let lock = NSLock()
    private var list: [String] = []
    func add(_ s: String) { lock.withLock { list.append(s) } }
    func clear() { lock.withLock { list.removeAll() } }
    var items: [String] { lock.withLock { list } }
}

if CommandLine.arguments.contains("--dump") {
    dump()
    exit(0)
}
MainActor.assumeIsolated { runApp() }
