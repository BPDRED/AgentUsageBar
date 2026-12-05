import Foundation
import ServiceManagement
import SwiftUI

enum Format {
    static func countdown(to date: Date, now: Date = Date()) -> String {
        let seconds = max(0, Int(date.timeIntervalSince(now)))
        let days = seconds / 86_400, hours = seconds % 86_400 / 3600, minutes = seconds % 3600 / 60
        if days > 0 { return "\(days)d \(hours)h" }
        if hours > 0 { return "\(hours)h \(minutes)m" }
        return minutes > 0 ? "\(minutes)m" : "<1m"
    }

    static func clock(_ date: Date, now: Date = Date()) -> String {
        let formatter = DateFormatter()
        formatter.locale = .current
        if Calendar.current.isDate(date, inSameDayAs: now) {
            formatter.setLocalizedDateFormatFromTemplate("jmm")
            return formatter.string(from: date)
        }
        formatter.setLocalizedDateFormatFromTemplate(date.timeIntervalSince(now) < 6 * 86_400 ? "EEE jmm" : "MMM d jmm")
        return formatter.string(from: date)
    }

    static func day(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.setLocalizedDateFormatFromTemplate("MMM d")
        return formatter.string(from: date)
    }

    static func relative(_ date: Date, now: Date = Date()) -> String {
        if now.timeIntervalSince(date) > 20 * 3600 {
            let formatter = DateFormatter()
            formatter.setLocalizedDateFormatFromTemplate("MMM d jmm")
            return "on " + formatter.string(from: date)
        }
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .full
        return formatter.localizedString(for: date, relativeTo: now)
    }
}

enum MenuBarStyle: String, CaseIterable, Identifiable {
    case highest, perAgent
    var id: String { rawValue }
    var label: String { self == .highest ? "Highest usage" : "Each agent" }
}

@MainActor
final class UsageStore: ObservableObject {
    @Published private(set) var reports: [Provider: ProviderReport] = [:]
    @Published private(set) var isRefreshing = false
    @Published private(set) var lastRefresh: Date?

    @AppStorage("enabled.claude") var claudeEnabled = true { willSet { objectWillChange.send() } }
    @AppStorage("enabled.codex") var codexEnabled = true { willSet { objectWillChange.send() } }
    @AppStorage("enabled.antigravity") var antigravityEnabled = true { willSet { objectWillChange.send() } }
    @AppStorage("showRemaining") var showRemaining = false { willSet { objectWillChange.send() } }
    @AppStorage("menuBarStyle") var menuBarStyle: MenuBarStyle = .perAgent { willSet { objectWillChange.send() } }

    @AppStorage("autoStart.claude") var autoStartClaude = true { willSet { objectWillChange.send() } }
    @AppStorage("autoStart.codex") var autoStartCodex = true { willSet { objectWillChange.send() } }
    @AppStorage("autoStart.antigravity") var autoStartAntigravity = true { willSet { objectWillChange.send() } }

    /// What auto-start last did per agent, shown on its card.
    @Published private(set) var autoStartStatus: [Provider: String] = [:]
    /// When each window (by window id) was last started by this app; kept across launches.
    private var lastStarts: [String: Date] {
        get {
            let raw = UserDefaults.standard.dictionary(forKey: "autoStart.lastStarts") as? [String: Double] ?? [:]
            return raw.mapValues { Date(timeIntervalSince1970: $0) }
        }
        set { UserDefaults.standard.set(newValue.mapValues(\.timeIntervalSince1970), forKey: "autoStart.lastStarts") }
    }
    /// Failed attempts back off, so a missing sign-in isn't retried every refresh.
    private var lastFailures: [String: Date] = [:]
    private var starting: Set<String> = []
    private var nextCheck: Timer?

    // MARK: Hiding other menu bar icons

    let hider = MenuBarHider()
    @AppStorage("hider.enabled") var hiderEnabled = true { willSet { objectWillChange.send() } }
    /// Seconds after which shown icons hide again; 0 keeps them shown.
    @AppStorage("hider.rehideSeconds") var rehideSeconds = 15 { willSet { objectWillChange.send() } }

    func applyHider() {
        hider.onChange = { [weak self] in self?.objectWillChange.send() }
        if hiderEnabled { hider.enable() } else { hider.disable() }
    }

    func setHiderEnabled(_ value: Bool) {
        hiderEnabled = value
        applyHider()
        // Turning it on starts with the icons visible, so the divider can be found and arranged.
        if value { hider.show() }
    }

    var iconsHidden: Bool { hider.isEnabled && hider.isHiding }

    func toggleHiddenIcons() {
        guard hider.isEnabled else { return }
        if hider.isHiding { hider.show(rehideAfter: Double(rehideSeconds)) } else { hider.hide() }
    }

    /// Background checks start each agent's CLI for a few seconds; between
    /// them the app does nothing. Opening the panel refreshes if over a minute old,
    /// and auto-start has its own timer at each reset, so this can be long.
    @AppStorage("refreshMinutes") var refreshMinutes = 15 {
        willSet { objectWillChange.send() }
        didSet { scheduleRefreshTimer() }
    }

    private func scheduleRefreshTimer() {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: TimeInterval(max(1, refreshMinutes)) * 60, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
        timer?.tolerance = 60 // let macOS batch the wake-up with others
    }
    private var timer: Timer?
    private let runsAutoStart: Bool

    init(runsAutoStart: Bool = true) {
        self.runsAutoStart = runsAutoStart
        scheduleRefreshTimer()
        // A window that renewed while the Mac slept is started on wake.
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil,
                                                          queue: .main) { [weak self] _ in
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(20)) // let the network come back
                self?.refresh()
            }
        }
        refresh()
    }

    // MARK: Auto-start of the 5-hour window

    func autoStarts(_ provider: Provider) -> Bool {
        switch provider {
        case .claude: return autoStartClaude
        case .codex: return autoStartCodex
        case .antigravity: return autoStartAntigravity
        }
    }

    func setAutoStart(_ provider: Provider, _ value: Bool) {
        switch provider {
        case .claude: autoStartClaude = value
        case .codex: autoStartCodex = value
        case .antigravity: autoStartAntigravity = value
        }
        if !value { autoStartStatus[provider] = nil }
        evaluateAutoStart()
    }

    /// Sends the starting message; replaced by a recorder in `--test-autostart`.
    var sender: @Sendable (Provider, String) -> Result<Void, String> = { AutoStart.start($0, windowID: $1) }
    var testMode = false
    /// When the next scheduled check fires (for the self-test).
    private(set) var nextCheckDate: Date?

    /// Self-test only: use these readings and evaluate once, as of `now`.
    func evaluateForTest(_ fake: [ProviderReport], now: Date) {
        reports = Dictionary(fake.map { ($0.provider, $0) }, uniquingKeysWith: { $1 })
        evaluateAutoStart(now: now)
    }

    func evaluateAutoStart(now: Date = Date()) {
        guard runsAutoStart else { return }
        var next: Date?
        for provider in enabledProviders where autoStarts(provider) {
            guard let report = reports[provider] else { continue }
            let windows = AutoStart.startable(report)
            if windows.isEmpty, report.problem != nil { continue }
            for window in windows {
                let key = window.id
                let started = lastStarts[key]
                let due = started.map { now.timeIntervalSince($0) >= AutoStart.window - 120 } ?? true
                let backedOff = lastFailures[key].map { now.timeIntervalSince($0) < 30 * 60 } ?? false
                if AutoStart.isFree(window, now: now), due, !backedOff, !starting.contains(key) {
                    start(provider, windowID: key, title: window.title)
                }
                // Check again right after this window's reset (or the one we started ends).
                let candidates = [window.resetsAt, started?.addingTimeInterval(AutoStart.window)].compactMap { $0 }
                if let soonest = candidates.filter({ $0 > now }).min() { next = min(next ?? soonest, soonest) }
                if let resets = window.resetsAt, resets > now, autoStartStatus[provider] == nil {
                    autoStartStatus[provider] = "Auto-start: next window at \(Format.clock(resets))"
                }
            }
        }
        nextCheck?.invalidate()
        nextCheckDate = next.map { $0.addingTimeInterval(15) }
        if let next, !testMode {
            nextCheck = Timer.scheduledTimer(withTimeInterval: max(15, next.timeIntervalSinceNow + 15), repeats: false) { [weak self] _ in
                Task { @MainActor in self?.refresh() }
            }
        }
    }

    private func start(_ provider: Provider, windowID: String, title: String) {
        starting.insert(windowID)
        autoStartStatus[provider] = "Auto-start: starting \(title)…"
        Task {
            let send = sender
            let result = await runBlocking { send(provider, windowID) }
            starting.remove(windowID)
            switch result {
            case .success:
                var starts = lastStarts
                starts[windowID] = Date()
                lastStarts = starts
                lastFailures[windowID] = nil
                autoStartStatus[provider] = "Auto-start: started \(title) at \(Format.clock(Date()))"
                // Read the new reset time once the account has counted the message.
                guard runsAutoStart, !testMode else { return }
                try? await Task.sleep(for: .seconds(45))
                refresh()
            case .failure(let problem):
                lastFailures[windowID] = Date()
                autoStartStatus[provider] = "Auto-start: \(problem)"
            }
        }
    }

    func isEnabled(_ provider: Provider) -> Bool {
        switch provider {
        case .claude: return claudeEnabled
        case .codex: return codexEnabled
        case .antigravity: return antigravityEnabled
        }
    }

    func setEnabled(_ provider: Provider, _ value: Bool) {
        switch provider {
        case .claude: claudeEnabled = value
        case .codex: codexEnabled = value
        case .antigravity: antigravityEnabled = value
        }
        if value { refresh() }
    }

    var enabledProviders: [Provider] { Provider.allCases.filter(isEnabled) }

    /// Called when the panel opens: refresh if the reading is over a minute old.
    func refreshIfStale() {
        guard let lastRefresh else { return refresh() }
        if Date().timeIntervalSince(lastRefresh) > 60 { refresh() }
    }

    func refresh() {
        guard !isRefreshing else { return }
        isRefreshing = true
        let providers = enabledProviders
        Task {
            let fresh = await Self.fetch(providers)
            for report in fresh { reports[report.provider] = report }
            lastRefresh = Date()
            isRefreshing = false
            evaluateAutoStart()
        }
    }

    nonisolated static func fetch(_ providers: [Provider]) async -> [ProviderReport] {
        await withTaskGroup(of: ProviderReport.self) { group in
            for provider in providers {
                group.addTask {
                    switch provider {
                    case .claude: return await runBlocking { ClaudeReader.read() }
                    case .codex: return await runBlocking { CodexReader.read() }
                    case .antigravity: return await AntigravityReader.read()
                    }
                }
            }
            var results: [ProviderReport] = []
            for await report in group { results.append(report) }
            return results.sorted { Provider.allCases.firstIndex(of: $0.provider)! < Provider.allCases.firstIndex(of: $1.provider)! }
        }
    }

    // MARK: Menu bar text

    /// The figure for a provider: its most-used window.
    func headline(_ provider: Provider) -> Double? {
        reports[provider]?.windows.map(\.usedPercent).max()
    }

    func display(_ used: Double) -> String {
        "\(Int((showRemaining ? 100 - used : used).rounded()))%"
    }

    /// What the status item shows: each agent's real icon with its figure,
    /// or only the busiest agent's.
    var menuBarItems: [(provider: Provider, text: String)] {
        let providers = enabledProviders
        switch menuBarStyle {
        case .highest:
            let ranked = providers.compactMap { p in headline(p).map { (p, $0) } }.max { $0.1 < $1.1 }
            guard let (provider, used) = ranked else { return providers.first.map { [($0, "")] } ?? [] }
            return [(provider, display(used))]
        case .perAgent:
            return providers.map { ($0, headline($0).map(display) ?? "–") }
        }
    }

    var menuBarImage: NSImage { MenuBarLabel.render(menuBarItems) }

    var menuBarTooltip: String {
        enabledProviders.map { provider in
            "\(provider.displayName): \(headline(provider).map { display($0) + (showRemaining ? " left" : " used") } ?? "no data")"
        }.joined(separator: "\n")
    }

    // MARK: Launch at login

    var launchAtLogin: Bool {
        get { SMAppService.mainApp.status == .enabled }
        set {
            objectWillChange.send()
            do {
                if newValue { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            } catch {
                NSLog("Launch at login change failed: \(error.localizedDescription)")
            }
        }
    }
}
