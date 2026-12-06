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

    static func shortClock(_ date: Date, now: Date = Date()) -> String {
        let formatter = DateFormatter()
        formatter.locale = .current
        formatter.dateFormat = Calendar.current.isDate(date, inSameDayAs: now) ? "HH:mm" : "EEE HH:mm"
        return formatter.string(from: date)
    }

    static func day(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.setLocalizedDateFormatFromTemplate("MMM d")
        return formatter.string(from: date)
    }

    static func resetDateShort(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "dd/MM · HH'h'mm"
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
    var shortLabel: String { self == .highest ? "Highest" : "Each agent" }
}

struct MenuBarBankedAlert: Equatable {
    let provider: Provider
    let days: Int
}

struct MenuBarAgentSegment: Equatable {
    let provider: Provider
    let accountLabel: String?
    let hasData: Bool
    let fiveUsed: Double
    let weekLeft: Double?
    let sessionHoursLeft: Double?
    let weekDaysLeft: Double?
    let depletedClockText: String?
    let depletedRemainingText: String?
    let showRemaining: Bool
    let depletedTimeMode: DepletedTimeMode
}

struct MenuBarSnapshot: Equatable {
    let alerts: [MenuBarBankedAlert]
    let segments: [MenuBarAgentSegment]
}

@MainActor
final class UsageStore: ObservableObject {
    @Published private(set) var accounts: [ConnectedAccount] = []
    @Published private(set) var pinnedAccountIds: [String] = []
    @Published private(set) var accountReports: [String: ProviderReport] = [:]
    @Published private(set) var reports: [Provider: ProviderReport] = [:]
    @Published private(set) var isRefreshing = false
    @Published private(set) var lastRefresh: Date?

    @AppStorage("enabled.claude") var claudeEnabled = true { willSet { objectWillChange.send() } }
    @AppStorage("enabled.codex") var codexEnabled = true { willSet { objectWillChange.send() } }
    @AppStorage("enabled.antigravity") var antigravityEnabled = true { willSet { objectWillChange.send() } }
    @AppStorage("showRemaining") var showRemaining = true { willSet { objectWillChange.send() } }
    @AppStorage("showAccountLabels") var showAccountLabels = true { willSet { objectWillChange.send() } }
    @AppStorage("showSubType") var showSubType = true { willSet { objectWillChange.send() } }
    @AppStorage("multiAccountEnabled") var multiAccountEnabled = true { willSet { objectWillChange.send() } }
    @AppStorage("agy.showThirdParty") var showAgyThirdParty = false { willSet { objectWillChange.send() } }
    @AppStorage("depletedTimeMode") var depletedTimeMode: DepletedTimeMode = .clock { willSet { objectWillChange.send() } }
    @AppStorage("panelResetClock") var panelResetClock = false { willSet { objectWillChange.send() } }
    @AppStorage("appearanceMode") var appearanceMode: AppearanceMode = .system { willSet { objectWillChange.send() } }
    @AppStorage("panelTab") var panelTab: PanelTab = .priority { willSet { objectWillChange.send() } }
    @AppStorage("menuBarStyle") var menuBarStyle: MenuBarStyle = .perAgent { willSet { objectWillChange.send() } }
    @AppStorage("refreshCustomMinutes") var refreshCustomMinutes = 15 { willSet { objectWillChange.send() } }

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
    @AppStorage("hider.rehideSeconds") var rehideSeconds = 15 {
        willSet { objectWillChange.send() }
        didSet {
            if hider.isEnabled && !hider.isHiding {
                hider.scheduleRehide(after: Double(rehideSeconds))
            }
        }
    }

    func applyHider() {
        hider.onChange = { [weak self] in self?.objectWillChange.send() }
        if hiderEnabled {
            hider.enable()
            if !hider.isHiding && rehideSeconds > 0 {
                hider.scheduleRehide(after: Double(rehideSeconds))
            }
        } else {
            hider.disable()
        }
    }

    func setHiderEnabled(_ value: Bool) {
        hiderEnabled = value
        applyHider()
        // Turning it on starts with the icons visible, and starts the rehide timer if configured.
        if value { hider.show(rehideAfter: Double(rehideSeconds)) }
    }

    var iconsHidden: Bool { hider.isEnabled && hider.isHiding }

    func toggleHiddenIcons() {
        guard hider.isEnabled else { return }
        if hider.isHiding { hider.show(rehideAfter: Double(rehideSeconds)) } else { hider.hide() }
    }

    /// Background checks start each agent's CLI for a few seconds; between
    /// them the app does nothing. `0` means Live (live ~30s polling).
    @AppStorage("refreshMinutes") var refreshMinutes = 15 {
        willSet { objectWillChange.send() }
        didSet { scheduleRefreshTimer() }
    }

    var refreshIntervalLabel: String {
        refreshMinutes == 0 ? "Live" : "\(refreshMinutes)m"
    }

    private func scheduleRefreshTimer() {
        timer?.invalidate()
        timer = nil
        guard !isSleeping else { return }
        let interval: TimeInterval = refreshMinutes == 0 ? 30 : TimeInterval(max(1, refreshMinutes)) * 60
        let tolerance: TimeInterval = refreshMinutes == 0 ? 5 : (refreshMinutes == 1 ? 10 : 60)
        timer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
        timer?.tolerance = tolerance
    }
    private var timer: Timer?
    private var wakeTask: Task<Void, Never>?
    private var isSleeping = false
    private let runsAutoStart: Bool

    init(runsAutoStart: Bool = true) {
        self.runsAutoStart = runsAutoStart
        pinnedAccountIds = UserDefaults.standard.stringArray(forKey: Self.pinnedStorageKey) ?? []
        syncConnectedAccounts()
        scheduleRefreshTimer()
        // Pause background refresh & auto-start timers across Mac sleep so an expired
        // token refresh does not fire before Wi-Fi reconnects on wake.
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.willSleepNotification, object: nil,
                                                          queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.isSleeping = true
                self.wakeTask?.cancel()
                self.wakeTask = nil
                self.timer?.invalidate()
                self.timer = nil
                self.nextCheck?.invalidate()
                self.nextCheck = nil
            }
        }
        // A window that renewed while the Mac slept is checked/started after network reconnect.
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil,
                                                          queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.wakeTask?.cancel()
                self.timer?.invalidate()
                self.timer = nil
                self.nextCheck?.invalidate()
                self.nextCheck = nil
                self.wakeTask = Task { @MainActor [weak self] in
                    try? await Task.sleep(for: .seconds(20)) // let the network come back
                    guard !Task.isCancelled, let self else { return }
                    self.isSleeping = false
                    self.refresh()
                    self.scheduleRefreshTimer()
                }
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
        if let next, !testMode, !isSleeping {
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

    /// Called when the panel opens: refresh if stale.
    func refreshIfStale() {
        guard let lastRefresh else { return refresh() }
        let threshold: TimeInterval = refreshMinutes == 0 ? 15 : 60
        if Date().timeIntervalSince(lastRefresh) > threshold { refresh() }
    }

    func refresh() {
        guard !isRefreshing else { return }
        syncConnectedAccounts()
        isRefreshing = true
        let targets = activeAccounts
        Task {
            let fresh = await Self.fetchAccounts(targets)
            var nextAccountReports = accountReports
            for (account, report) in fresh {
                nextAccountReports[account.id] = report
            }
            let validIds = Set(accounts.map(\.id))
            accountReports = nextAccountReports.filter { validIds.contains($0.key) }
            rebuildProviderReports()
            lastRefresh = Date()
            isRefreshing = false
            evaluateAutoStart()
        }
    }

    private func rebuildProviderReports() {
        var next: [Provider: ProviderReport] = [:]
        for provider in Provider.allCases {
            let list = accounts(for: provider).compactMap { accountReports[$0.id] }
            if let primary = list.first(where: { !$0.windows.isEmpty }) ?? list.first {
                next[provider] = primary
            }
        }
        reports = next
    }

    nonisolated static func fetchAccounts(_ accounts: [ConnectedAccount]) async -> [(ConnectedAccount, ProviderReport)] {
        await withTaskGroup(of: (ConnectedAccount, ProviderReport).self) { group in
            for account in accounts {
                group.addTask {
                    let report: ProviderReport
                    switch account.provider {
                    case .claude:
                        report = await runBlocking { ClaudeReader.read(configDir: account.sandboxDir) }
                    case .codex:
                        report = await runBlocking { CodexReader.read(codexHome: account.sandboxDir) }
                    case .antigravity:
                        report = await AntigravityReader.read(sandboxHome: account.sandboxDir)
                    }
                    return (account, report)
                }
            }
            var results: [(ConnectedAccount, ProviderReport)] = []
            for await item in group { results.append(item) }
            return results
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

    func report(for account: ConnectedAccount) -> ProviderReport? {
        if let direct = accountReports[account.id] { return direct }
        let primaryId = accounts(for: account.provider).first?.id
        if primaryId == account.id { return reports[account.provider] }
        return nil
    }

    /// The figure for a provider or account: its most-used visible window.
    func headline(_ provider: Provider) -> Double? {
        let list = reportsForProvider(provider)
        return list.flatMap { $0.visibleWindows(showAgyThirdParty: showAgyThirdParty) }.map(\.usedPercent).max()
    }

    func display(_ used: Double) -> String {
        "\(Int((showRemaining ? 100 - used : used).rounded()))%"
    }

    /// What the status item shows: pinned agents, or only the one with highest 5h remaining.
    var menuBarItems: [(provider: Provider, text: String)] {
        let pinned = pinnedAccounts
        switch menuBarStyle {
        case .highest:
            let ranked = pinned.compactMap { acc -> (ConnectedAccount, Double)? in
                let session = report(for: acc)?.sessionWindow(showAgyThirdParty: showAgyThirdParty)
                let used = session?.usedPercent
                return used.map { (acc, 100 - $0) }
            }.max { $0.1 < $1.1 }
            guard let (acc, rem) = ranked else {
                return pinned.first.map { [($0.provider, "")] } ?? []
            }
            return [(acc.provider, display(100 - rem))]
        case .perAgent:
            return pinned.map { acc in
                let used = report(for: acc)?.sessionWindow(showAgyThirdParty: showAgyThirdParty)?.usedPercent
                return (acc.provider, used.map(display) ?? "–")
            }
        }
    }

    var menuBarImage: NSImage { menuBarImage(dark: false) }

    func menuBarImage(dark: Bool, now: Date = Date()) -> NSImage {
        MenuBarLabel.render(menuBarSnapshot(now: now), dark: dark)
    }

    func menuBarSnapshot(now: Date = Date()) -> MenuBarSnapshot {
        // Exception: urgent banked resets (<6d) ALWAYS show on the menu bar across all active accounts,
        // even if their related provider/account is not pinned.
        var alerts: [MenuBarBankedAlert] = []
        var bestUrgentByProvider: [Provider: Int] = [:]
        for acc in activeAccounts {
            guard let rep = report(for: acc),
                  let soonestReset = rep.urgentBankedReset(now: now),
                  let expires = soonestReset.expiresAt else { continue }
            let days = min(5, max(1, Int(ceil(expires.timeIntervalSince(now) / 86_400))))
            if let existing = bestUrgentByProvider[acc.provider] {
                bestUrgentByProvider[acc.provider] = min(existing, days)
            } else {
                bestUrgentByProvider[acc.provider] = days
            }
        }
        for provider in Provider.allCases {
            if let days = bestUrgentByProvider[provider] {
                alerts.append(MenuBarBankedAlert(provider: provider, days: days))
            }
        }

        // Segments reflect ONLY pinned accounts (Highest picks highest 5h usage remaining).
        let pinned = pinnedAccounts
        let pinnedCounts = Dictionary(grouping: pinned, by: \.provider).mapValues(\.count)
        let displayed: [ConnectedAccount]
        switch menuBarStyle {
        case .highest:
            let ranked = pinned.compactMap { acc -> (ConnectedAccount, Double)? in
                guard let session = report(for: acc)?.sessionWindow(showAgyThirdParty: showAgyThirdParty) else { return nil }
                return (acc, max(0.0, min(100.0, 100.0 - session.usedPercent)))
            }.max { $0.1 < $1.1 }
            if let top = ranked?.0 {
                displayed = [top]
            } else {
                displayed = pinned.first.map { [$0] } ?? []
            }
        case .perAgent:
            displayed = pinned
        }

        var segments: [MenuBarAgentSegment] = []
        for acc in displayed {
            let rep = report(for: acc)
            let session = rep?.sessionWindow(showAgyThirdParty: showAgyThirdParty)
            let weekly = rep?.weeklyWindow(showAgyThirdParty: showAgyThirdParty)
            let fiveUsed = session?.usedPercent ?? 0
            let hasData = session != nil
            let weekLeft = weekly.map { max(0.0, min(100.0, 100.0 - $0.usedPercent)) }
            let sessionHoursLeft = session?.resetsAt.flatMap { resets -> Double? in
                let hours = resets.timeIntervalSince(now) / 3600
                return hours > 0 ? hours : nil
            }
            let weekDaysLeft = weekly?.resetsAt.flatMap { resets -> Double? in
                let days = resets.timeIntervalSince(now) / 86_400
                return days > 0 ? days : nil
            }
            let depletedClockText = session?.resetsAt.map { Format.shortClock($0, now: now) }
            let depletedRemainingText = session?.resetsAt.map { Format.countdown(to: $0, now: now) }

            let trimmedLbl = acc.label.trimmingCharacters(in: .whitespaces)
            let showMbLabel = showAccountLabels && (pinnedCounts[acc.provider] ?? 0) > 1 && !trimmedLbl.isEmpty

            segments.append(MenuBarAgentSegment(
                provider: acc.provider,
                accountLabel: showMbLabel ? trimmedLbl : nil,
                hasData: hasData,
                fiveUsed: fiveUsed,
                weekLeft: weekLeft,
                sessionHoursLeft: sessionHoursLeft,
                weekDaysLeft: weekDaysLeft,
                depletedClockText: depletedClockText,
                depletedRemainingText: depletedRemainingText,
                showRemaining: showRemaining,
                depletedTimeMode: depletedTimeMode
            ))
        }

        return MenuBarSnapshot(alerts: alerts, segments: segments)
    }

    private func reportsForProvider(_ provider: Provider) -> [ProviderReport] {
        let list = activeAccounts(for: provider).compactMap { report(for: $0) }
        return list.isEmpty ? [reports[provider]].compactMap { $0 } : list
    }

    var menuBarTooltip: String {
        let pinned = pinnedAccounts
        if pinned.isEmpty {
            return "Agent Usage Bar — Click to pin providers"
        }
        return pinned.map { acc in
            let suffix = accounts(for: acc.provider).count > 1 ? " (\(acc.label))" : ""
            let session = report(for: acc)?.sessionWindow(showAgyThirdParty: showAgyThirdParty)
            let pct = session.map { display($0.usedPercent) + (showRemaining ? " left" : " used") } ?? "no data"
            return "\(acc.provider.displayName)\(suffix): \(pct)"
        }.joined(separator: "\n")
    }

    // MARK: Multi-account connected CLIs & sandboxed login

    private static let sandboxRootPath = NSHomeDirectory() + "/.config/agent-usage-bar"
    private static let accountsStorageKey = "connectedAccounts.v1"
    private static let removedDefaultsStorageKey = "removedDefaultAccounts.v1"
    private static let hiddenStorageKey = "hiddenAccounts.v1"
    private static let pinnedStorageKey = "pinnedAccounts.v1"
    private static let disabledAutoStartAccountsKey = "autoStart.disabledAccounts.v1"

    private var removedDefaultAccounts: Set<String> {
        get { Set(UserDefaults.standard.stringArray(forKey: Self.removedDefaultsStorageKey) ?? []) }
        set { UserDefaults.standard.set(Array(newValue), forKey: Self.removedDefaultsStorageKey) }
    }

    private var disabledAutoStartAccountIds: Set<String> {
        get { Set(UserDefaults.standard.stringArray(forKey: Self.disabledAutoStartAccountsKey) ?? []) }
        set {
            objectWillChange.send()
            UserDefaults.standard.set(Array(newValue), forKey: Self.disabledAutoStartAccountsKey)
        }
    }

    func autoStarts(_ account: ConnectedAccount) -> Bool {
        if account.isDefault && !autoStarts(account.provider) {
            return false
        }
        return !disabledAutoStartAccountIds.contains(account.id)
    }

    func setAutoStart(_ account: ConnectedAccount, _ value: Bool) {
        var disabled = disabledAutoStartAccountIds
        if value {
            disabled.remove(account.id)
        } else {
            disabled.insert(account.id)
        }
        disabledAutoStartAccountIds = disabled
        evaluateAutoStart()
    }

    private var hiddenAccountIds: Set<String> {
        get { Set(UserDefaults.standard.stringArray(forKey: Self.hiddenStorageKey) ?? []) }
        set {
            objectWillChange.send()
            UserDefaults.standard.set(Array(newValue), forKey: Self.hiddenStorageKey)
        }
    }

    func isAccountHidden(_ account: ConnectedAccount) -> Bool {
        hiddenAccountIds.contains(account.id)
    }

    func toggleAccountHidden(_ account: ConnectedAccount) {
        var next = hiddenAccountIds
        if next.contains(account.id) {
            next.remove(account.id)
            hiddenAccountIds = next
            if accountReports[account.id] == nil { refresh() }
        } else {
            next.insert(account.id)
            hiddenAccountIds = next
        }
    }

    var activeAccounts: [ConnectedAccount] {
        let enabledSet = Set(enabledProviders)
        let hidden = hiddenAccountIds
        let filtered = accounts.filter { enabledSet.contains($0.provider) && !hidden.contains($0.id) }
        if multiAccountEnabled { return filtered }
        var seen: Set<Provider> = []
        return filtered.filter { seen.insert($0.provider).inserted }
    }

    func activeAccounts(for provider: Provider) -> [ConnectedAccount] {
        activeAccounts.filter { $0.provider == provider }
    }

    var pinnedAccounts: [ConnectedAccount] {
        let activeById = Dictionary(uniqueKeysWithValues: activeAccounts.map { ($0.id, $0) })
        return pinnedAccountIds.compactMap { activeById[$0] }
    }

    var unpinnedActiveAccounts: [ConnectedAccount] {
        let pinned = Set(pinnedAccountIds)
        return activeAccounts.filter { !pinned.contains($0.id) }
    }

    func isPinned(_ account: ConnectedAccount) -> Bool {
        pinnedAccountIds.contains(account.id)
    }

    func pinAccount(_ account: ConnectedAccount) {
        guard !pinnedAccountIds.contains(account.id) else { return }
        pinnedAccountIds.append(account.id)
        UserDefaults.standard.set(pinnedAccountIds, forKey: Self.pinnedStorageKey)
    }

    func unpinAccount(_ account: ConnectedAccount) {
        pinnedAccountIds.removeAll { $0 == account.id }
        UserDefaults.standard.set(pinnedAccountIds, forKey: Self.pinnedStorageKey)
    }

    func movePinnedAccount(from sourceIndex: Int, to targetIndex: Int) {
        let activeOrder = pinnedAccounts.map(\.id)
        guard activeOrder.indices.contains(sourceIndex),
              activeOrder.indices.contains(targetIndex),
              sourceIndex != targetIndex else { return }
        movePinnedAccount(id: activeOrder[sourceIndex], toPositionOf: activeOrder[targetIndex])
    }

    /// Moves a pinned account into the slot currently held by `anchorId` (persisted, menu bar follows).
    func movePinnedAccount(id movingId: String, toPositionOf anchorId: String) {
        guard movingId != anchorId,
              let rawFrom = pinnedAccountIds.firstIndex(of: movingId),
              let rawTo = pinnedAccountIds.firstIndex(of: anchorId) else { return }
        pinnedAccountIds.remove(at: rawFrom)
        pinnedAccountIds.insert(movingId, at: rawTo)
        UserDefaults.standard.set(pinnedAccountIds, forKey: Self.pinnedStorageKey)
    }

    /// An account is "out" when its 5-hour session or its weekly limit is used up.
    func isAccountOut(_ acc: ConnectedAccount) -> Bool {
        guard let rep = report(for: acc) else { return false }
        let sessionUsed = rep.sessionWindow(showAgyThirdParty: showAgyThirdParty)?.usedPercent ?? 0
        let weeklyUsed = rep.weeklyWindow(showAgyThirdParty: showAgyThirdParty)?.usedPercent ?? 0
        return sessionUsed >= 99.5 || weeklyUsed >= 99.5
    }

    /// Pinned accounts for the Priority list: available ones in the user's order, used-up ones last.
    var priorityOrderedPinned: [ConnectedAccount] {
        let pinned = pinnedAccounts
        return pinned.filter { !isAccountOut($0) } + pinned.filter { isAccountOut($0) }
    }

    /// Render-mode helper only: sets pinned IDs in memory without overwriting user defaults.
    func overridePinnedForRender(_ ids: [String]) {
        pinnedAccountIds = ids
    }

    @discardableResult
    func renameAccount(_ account: ConnectedAccount, to rawLabel: String) -> Bool {
        let trimmed = rawLabel.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        let conflict = accounts.contains {
            $0.id != account.id &&
            $0.provider == account.provider &&
            $0.label.trimmingCharacters(in: .whitespacesAndNewlines).caseInsensitiveCompare(trimmed) == .orderedSame
        }
        guard !conflict, let idx = accounts.firstIndex(where: { $0.id == account.id }) else { return false }
        objectWillChange.send()
        accounts[idx].label = trimmed
        saveAccounts(accounts)
        return true
    }

    func accounts(for provider: Provider) -> [ConnectedAccount] {
        accounts.filter { $0.provider == provider }
    }

    func isLabelUsed(_ label: String, for provider: Provider) -> Bool {
        let trimmed = label.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !trimmed.isEmpty else { return false }
        return accounts(for: provider).contains {
            $0.label.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == trimmed
        }
    }

    func isDefaultRemoved(for provider: Provider) -> Bool {
        removedDefaultAccounts.contains("default.\(provider.rawValue)")
    }

    func restoreDefaultAccount(for provider: Provider) {
        var removed = removedDefaultAccounts
        removed.remove("default.\(provider.rawValue)")
        removedDefaultAccounts = removed
        syncConnectedAccounts()
        refresh()
    }

    func syncConnectedAccounts() {
        var saved: [ConnectedAccount] = []
        if let data = UserDefaults.standard.data(forKey: Self.accountsStorageKey),
           let decoded = try? JSONDecoder().decode([ConnectedAccount].self, from: data) {
            saved = decoded
        }

        let fm = FileManager.default
        let removed = removedDefaultAccounts

        // Keep valid entries (prune sandboxed folders removed externally).
        var merged = saved.filter { acc in
            if acc.isDefault { return !removed.contains(acc.id) }
            guard let dir = acc.sandboxDir else { return false }
            return fm.fileExists(atPath: dir)
        }

        // Ensure default CLI entries exist unless explicitly removed.
        for provider in Provider.allCases {
            let defId = "default.\(provider.rawValue)"
            if !removed.contains(defId), !merged.contains(where: { $0.id == defId }) {
                merged.append(ConnectedAccount(id: defId, provider: provider, label: "Default", sandboxDir: nil))
            }
        }

        // Discover any sandboxed CLI directories under ~/.config/agent-usage-bar/.
        if let entries = try? fm.contentsOfDirectory(atPath: Self.sandboxRootPath) {
            for entry in entries where !entry.hasPrefix(".") {
                let fullPath = Self.sandboxRootPath + "/" + entry
                var isDir: ObjCBool = false
                guard fm.fileExists(atPath: fullPath, isDirectory: &isDir), isDir.boolValue else { continue }
                guard let (provider, slug) = Self.parseSandboxFolder(entry) else { continue }
                let id = "sandbox.\(provider.rawValue).\(slug)"
                if !merged.contains(where: { $0.sandboxDir == fullPath || $0.id == id }) {
                    let prettyLabel = slug.replacingOccurrences(of: "-", with: " ").capitalized
                    merged.append(ConnectedAccount(id: id, provider: provider, label: prettyLabel, sandboxDir: fullPath))
                }
            }
        }

        merged.sort { a, b in
            let ia = Provider.allCases.firstIndex(of: a.provider) ?? 0
            let ib = Provider.allCases.firstIndex(of: b.provider) ?? 0
            if ia != ib { return ia < ib }
            if a.isDefault != b.isDefault { return a.isDefault }
            return a.label.localizedCaseInsensitiveCompare(b.label) == .orderedAscending
        }

        accounts = merged
        saveAccounts(merged)
        let validIds = Set(merged.map(\.id))
        let prunedPinned = pinnedAccountIds.filter { validIds.contains($0) }
        if prunedPinned != pinnedAccountIds {
            pinnedAccountIds = prunedPinned
            UserDefaults.standard.set(prunedPinned, forKey: Self.pinnedStorageKey)
        }
    }

    private func saveAccounts(_ list: [ConnectedAccount]) {
        if let data = try? JSONEncoder().encode(list) {
            UserDefaults.standard.set(data, forKey: Self.accountsStorageKey)
        }
    }

    private static func parseSandboxFolder(_ name: String) -> (Provider, String)? {
        for provider in Provider.allCases {
            let prefix = provider.sandboxPrefix + "-"
            if name.hasPrefix(prefix) {
                let slug = String(name.dropFirst(prefix.count))
                if !slug.isEmpty { return (provider, slug) }
            }
        }
        return nil
    }

    static func sanitizedAccountSlug(_ raw: String) -> String {
        let lower = raw.lowercased()
        var out = ""
        var prevDash = false
        for scalar in lower.unicodeScalars {
            if CharacterSet.alphanumerics.contains(scalar) {
                out.unicodeScalars.append(scalar)
                prevDash = false
            } else if !prevDash && !out.isEmpty {
                out.append("-")
                prevDash = true
            }
        }
        while out.hasSuffix("-") { out.removeLast() }
        return out.isEmpty ? "work" : out
    }

    static func cliLoginCommand(provider: Provider, label: String) -> (dirPath: String, command: String) {
        let slug = sanitizedAccountSlug(label)
        let prefix = provider.sandboxPrefix
        let cliCall: String
        switch provider {
        case .claude:
            cliCall = "CLAUDE_CONFIG_DIR=\"$HOME/.config/agent-usage-bar/\(prefix)-\(slug)\" claude"
        case .codex:
            cliCall = "CODEX_HOME=\"$HOME/.config/agent-usage-bar/\(prefix)-\(slug)\" codex login"
        case .antigravity:
            cliCall = "HOME=\"$HOME/.config/agent-usage-bar/\(prefix)-\(slug)\" agy"
        }
        let dirPath = sandboxRootPath + "/\(prefix)-\(slug)"
        return (dirPath, cliCall)
    }

    func launchCLILogin(provider: Provider, label: String) {
        let trimmed = label.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !isLabelUsed(trimmed, for: provider) else { return }

        let (dirPath, command) = Self.cliLoginCommand(provider: provider, label: trimmed)
        try? FileManager.default.createDirectory(atPath: dirPath, withIntermediateDirectories: true)

        let slug = Self.sanitizedAccountSlug(trimmed)
        let account = ConnectedAccount(
            id: "sandbox.\(provider.rawValue).\(slug)",
            provider: provider,
            label: trimmed,
            sandboxDir: dirPath
        )
        if !accounts.contains(where: { $0.id == account.id || $0.sandboxDir == dirPath }) {
            var next = accounts
            next.append(account)
            next.sort { a, b in
                let ia = Provider.allCases.firstIndex(of: a.provider) ?? 0
                let ib = Provider.allCases.firstIndex(of: b.provider) ?? 0
                if ia != ib { return ia < ib }
                if a.isDefault != b.isDefault { return a.isDefault }
                return a.label.localizedCaseInsensitiveCompare(b.label) == .orderedAscending
            }
            accounts = next
            saveAccounts(next)
        }
        if !isEnabled(provider) { setEnabled(provider, true) }

        let escaped = command.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = [
            "-e", "tell application \"Terminal\" to activate",
            "-e", "tell application \"Terminal\" to do script \"\(escaped)\""
        ]
        try? process.run()
    }

    func removeAccount(_ account: ConnectedAccount) {
        if let dir = account.sandboxDir {
            let rootStd = URL(fileURLWithPath: Self.sandboxRootPath).standardizedFileURL.path
            let dirStd = URL(fileURLWithPath: dir).standardizedFileURL.path
            if dirStd.hasPrefix(rootStd + "/") {
                try? FileManager.default.removeItem(atPath: dirStd)
            }
        } else {
            var removed = removedDefaultAccounts
            removed.insert(account.id)
            removedDefaultAccounts = removed
        }

        accounts.removeAll { $0.id == account.id }
        saveAccounts(accounts)
        if pinnedAccountIds.contains(account.id) {
            unpinAccount(account)
        }
        var hidden = hiddenAccountIds
        if hidden.remove(account.id) != nil {
            hiddenAccountIds = hidden
        }
        var disabledAuto = disabledAutoStartAccountIds
        if disabledAuto.remove(account.id) != nil {
            disabledAutoStartAccountIds = disabledAuto
        }
        accountReports.removeValue(forKey: account.id)
        rebuildProviderReports()
        evaluateAutoStart()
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
