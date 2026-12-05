import Foundation
import SwiftUI

import AppKit
import Combine

/// A plain NSStatusItem: its button shows one template image, so macOS
/// draws it in the right colour for the menu bar, as it does for the
/// agents' own icons.
/// - Click: opens the panel. The panel's views exist only while it's open.
/// - Right-click or Option-click: shows or hides the icons left of the divider.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSPopoverDelegate {
    private let store = UsageStore()
    private var item: NSStatusItem!
    private let popover = NSPopover()
    private var changes: AnyCancellable?

    func applicationDidFinishLaunching(_ notification: Notification) {
        MenuBarHider.seedPositions()
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.autosaveName = MenuBarHider.usageName
        item.button?.imagePosition = .imageOnly
        item.button?.target = self
        item.button?.action = #selector(clicked)
        item.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])
        popover.behavior = .transient
        popover.animates = false
        popover.delegate = self
        store.applyHider()
        updateLabel()
        // objectWillChange fires before the change lands; draw on the next turn.
        changes = store.objectWillChange.sink { [weak self] _ in
            DispatchQueue.main.async { self?.updateLabel() }
        }
    }

    private var lastLabel = ""

    /// Rebuilds the label image only when its text actually changes.
    private func updateLabel() {
        let key = store.menuBarItems.map { "\($0.provider.rawValue)=\($0.text)" }.joined(separator: "|")
        if key != lastLabel || item.button?.image == nil {
            lastLabel = key
            item.button?.image = store.menuBarImage
        }
        item.button?.toolTip = store.menuBarTooltip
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
        guard let button = item.button else { return }
        if popover.isShown {
            popover.performClose(nil)
            return
        }
        let host = NSHostingController(rootView: UsagePanel(store: store))
        host.sizingOptions = [.preferredContentSize]
        popover.contentViewController = host
        store.refreshIfStale()
        NSApp.activate(ignoringOtherApps: true)
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        popover.contentViewController?.view.window?.makeKey()
    }

    /// Drop the panel's views when it closes, so nothing draws or ticks while hidden.
    func popoverDidClose(_ notification: Notification) {
        popover.contentViewController = nil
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
    MainActor.assumeIsolated {
        _ = NSApplication.shared
        let store = UsageStore(runsAutoStart: false)
        let deadline = Date().addingTimeInterval(40)
        while (store.isRefreshing || store.lastRefresh == nil), Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        }
        let view = NSHostingView(rootView: UsagePanel(store: store).background(Color(nsColor: .windowBackgroundColor)))
        view.frame.size = view.fittingSize
        view.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.5))
        if let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
            view.cacheDisplay(in: view.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
        }
        // The status-bar label as macOS would tint it on a light and a dark bar, at 2x.
        let label = MenuBarLabel.render(store.menuBarItems)
        for (suffix, background, ink) in [("light", NSColor(white: 0.93, alpha: 1), NSColor.black),
                                          ("dark", NSColor(white: 0.12, alpha: 1), NSColor.white)] {
            let size = NSSize(width: label.size.width * 2 + 24, height: label.size.height * 2 + 8)
            let canvas = NSImage(size: size, flipped: false) { rect in
                background.setFill(); rect.fill()
                let target = NSRect(x: 12, y: 4, width: label.size.width * 2, height: label.size.height * 2)
                let tinted = NSImage(size: target.size, flipped: false) { r in
                    label.draw(in: r); ink.set(); r.fill(using: .sourceAtop); return true
                }
                tinted.draw(in: target)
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
        sent.clear(); UserDefaults.standard.removeObject(forKey: "autoStart.lastStarts")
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
