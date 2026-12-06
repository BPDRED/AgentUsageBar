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
    private var currentPanelHeight: CGFloat = 320
    private var panelShrinkWorkItem: DispatchWorkItem?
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
    }

    private var lastSnapshot: MenuBarSnapshot?
    private var lastTooltip: String?

    private func scheduleLabelUpdate() {
        guard !pendingLabelUpdate else { return }
        pendingLabelUpdate = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.pendingLabelUpdate = false
            self.updateLabel(force: false)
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
            let tip = store.menuBarTooltip
            if tip != lastTooltip {
                lastTooltip = tip
                item.button?.toolTip = tip
            }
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

        let root = VStack(spacing: 0) {
            UsagePanel(store: store, maxPanelHeight: maxAvailH, onHeightChange: { [weak self] height in
                DispatchQueue.main.async {
                    guard let self else { return }
                    let targetH = min(max(120, ceil(height)), maxAvailH)
                    self.currentCardHeight = targetH
                    self.resizePanel(to: targetH)
                }
            })
            Spacer(minLength: 0)
        }
        .frame(width: hostWidth, alignment: .top)

        let host = NSHostingView(rootView: root)
        host.sizingOptions = []
        host.autoresizingMask = [.width, .height]
        host.wantsLayer = true

        let fittedH = host.fittingSize.height
        let initialHeight = fittedH > 120 ? min(ceil(fittedH), maxAvailH) : min(320, maxAvailH)
        anchorX = cardX
        anchorTopY = cardTopY
        currentCardHeight = initialHeight
        currentPanelHeight = initialHeight

        let p = FloatingPanel(
            contentRect: NSRect(
                x: cardX,
                y: cardTopY - initialHeight,
                width: hostWidth,
                height: initialHeight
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

    private func resizePanel(to targetHeight: CGFloat) {
        panelShrinkWorkItem?.cancel()
        panelShrinkWorkItem = nil
        guard panel != nil, abs(targetHeight - currentPanelHeight) >= 1 else { return }
        if targetHeight > currentPanelHeight {
            setPanelHeight(targetHeight)
        } else {
            // Wait for the 0.26s SwiftUI transition to finish before trimming the window height.
            let work = DispatchWorkItem { [weak self] in
                guard let self else { return }
                self.panelShrinkWorkItem = nil
                self.setPanelHeight(targetHeight)
            }
            panelShrinkWorkItem = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.30, execute: work)
        }
    }

    private func setPanelHeight(_ height: CGFloat) {
        guard let panel else { return }
        currentPanelHeight = height
        let frame = NSRect(x: anchorX, y: anchorTopY - height, width: 380, height: height)
        panel.setFrame(frame, display: true)
    }

    /// Drop the panel's views when it closes, so nothing draws or ticks while hidden.
    private func closePanel() {
        store.isPanelOpen = false
        panelShrinkWorkItem?.cancel()
        panelShrinkWorkItem = nil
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
    MainActor.assumeIsolated {
        UserDefaults.standard.removeObject(forKey: "autoStart.lastStarts")
        let store = UsageStore(runsAutoStart: true)
        store.testMode = true
        let sent = SentLog()
        store.sender = { provider, id in sent.add("\(provider.rawValue):\(id)"); return id == "claude.fh" ? .failure("no sign-in") : .success(()) }
        func pump() { RunLoop.main.run(until: Date().addingTimeInterval(0.6)) }
        func report(_ p: Provider, _ id: String, used: Double, resets: Date?) -> ProviderReport {
            ProviderReport(provider: p, windows: [UsageWindow(id: id, title: id, usedPercent: used, resetsAt: resets, isSession: true)])
        }
        // Wait for the real startup refresh to finish so it can't interfere, then reset.
        let until = Date().addingTimeInterval(40)
        while (store.isRefreshing || store.lastRefresh == nil), Date() < until { pump() }
        sent.clear(); store.resetAutoStartHistoryForTest()
        let t0 = Date()
        var failures = 0
        func check(_ name: String, _ ok: Bool) { print(ok ? "PASS" : "FAIL", name); if !ok { failures += 1 } }

        store.evaluateForTest([report(.codex, "codex.primary", used: 0, resets: nil)], now: t0); pump()
        check("free window is started", sent.items == ["codex:codex.primary"])

        store.evaluateForTest([report(.codex, "codex.primary", used: 0, resets: nil)], now: t0.addingTimeInterval(60)); pump()
        check("not started twice in the same 5 hours", sent.items.count == 1)

        let running = t0.addingTimeInterval(3 * 3600)
        store.evaluateForTest([report(.codex, "codex.primary", used: 40, resets: running)], now: t0.addingTimeInterval(120)); pump()
        check("running window is left alone", sent.items.count == 1)
        check("next check is 15 s after the reset", store.nextCheckDate.map { abs($0.timeIntervalSince(running) - 15) < 1 } ?? false)

        store.evaluateForTest([report(.codex, "codex.primary", used: 40, resets: running)], now: t0.addingTimeInterval(5 * 3600 + 30)); pump()
        check("window whose reset has passed is started again", sent.items.count == 2)

        var ag = report(.antigravity, "ag.3p-5h", used: 0, resets: nil)
        ag.windows.append(UsageWindow(id: "ag.gemini-5h", title: "Gemini", usedPercent: 30,
                                      resetsAt: t0.addingTimeInterval(3600), isSession: true))
        store.evaluateForTest([ag], now: t0); pump()
        check("Antigravity: only the free group is started", sent.items.filter { $0.hasPrefix("antigravity") } == ["antigravity:ag.3p-5h"])

        store.evaluateForTest([report(.claude, "claude.fh", used: 0, resets: nil)], now: t0); pump()
        let afterFail = sent.items.count
        store.evaluateForTest([report(.claude, "claude.fh", used: 0, resets: nil)], now: t0.addingTimeInterval(60)); pump()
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

        print(failures == 0 ? "ALL PASSED" : "\(failures) FAILED")
        UserDefaults.standard.removeObject(forKey: "autoStart.lastStarts")
    }
    exit(0)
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
