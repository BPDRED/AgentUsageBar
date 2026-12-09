import CoreGraphics
import Foundation
import ServiceManagement
import SwiftUI

enum Format {
    private static let lock = NSLock()
    private static var observersInstalled = false
    private static var clockSameDayFormatter: DateFormatter?
    private static var clockWeekFormatter: DateFormatter?
    private static var clockDateFormatter: DateFormatter?
    private static var shortClockSameDayFormatter: DateFormatter?
    private static var shortClockOtherDayFormatter: DateFormatter?
    private static var dayFormatter: DateFormatter?
    private static var resetDateShortFormatter: DateFormatter?
    private static var relativeDateFormatter: RelativeDateTimeFormatter?

    private static func installObserversIfNeededLocked() {
        guard !observersInstalled else { return }
        observersInstalled = true
        let clear: (Notification) -> Void = { _ in
            lock.withLock {
                clockSameDayFormatter = nil
                clockWeekFormatter = nil
                clockDateFormatter = nil
                shortClockSameDayFormatter = nil
                shortClockOtherDayFormatter = nil
                dayFormatter = nil
                relativeDateFormatter = nil
            }
        }
        NotificationCenter.default.addObserver(forName: NSLocale.currentLocaleDidChangeNotification, object: nil, queue: nil, using: clear)
        NotificationCenter.default.addObserver(forName: .NSSystemTimeZoneDidChange, object: nil, queue: nil, using: clear)
    }

    static func countdown(to date: Date, now: Date = Date()) -> String {
        let seconds = max(0, Int(date.timeIntervalSince(now)))
        let days = seconds / 86_400, hours = seconds % 86_400 / 3600, minutes = seconds % 3600 / 60
        if days > 0 { return "\(days)d \(hours)h" }
        if hours > 0 { return "\(hours)h \(minutes)m" }
        return minutes > 0 ? "\(minutes)m" : "<1m"
    }

    static func clock(_ date: Date, now: Date = Date()) -> String {
        lock.withLock {
            installObserversIfNeededLocked()
            if Calendar.autoupdatingCurrent.isDate(date, inSameDayAs: now) {
                let f = clockSameDayFormatter ?? {
                    let df = DateFormatter()
                    df.locale = .autoupdatingCurrent
                    df.timeZone = .autoupdatingCurrent
                    df.setLocalizedDateFormatFromTemplate("jmm")
                    clockSameDayFormatter = df
                    return df
                }()
                return f.string(from: date)
            }
            if date.timeIntervalSince(now) < 6 * 86_400 {
                let f = clockWeekFormatter ?? {
                    let df = DateFormatter()
                    df.locale = .autoupdatingCurrent
                    df.timeZone = .autoupdatingCurrent
                    df.setLocalizedDateFormatFromTemplate("EEE jmm")
                    clockWeekFormatter = df
                    return df
                }()
                return f.string(from: date)
            }
            let f = clockDateFormatter ?? {
                let df = DateFormatter()
                df.locale = .autoupdatingCurrent
                df.timeZone = .autoupdatingCurrent
                df.setLocalizedDateFormatFromTemplate("MMM d jmm")
                clockDateFormatter = df
                return df
            }()
            return f.string(from: date)
        }
    }

    static func shortClock(_ date: Date, now: Date = Date()) -> String {
        lock.withLock {
            installObserversIfNeededLocked()
            if Calendar.autoupdatingCurrent.isDate(date, inSameDayAs: now) {
                let f = shortClockSameDayFormatter ?? {
                    let df = DateFormatter()
                    df.locale = .autoupdatingCurrent
                    df.timeZone = .autoupdatingCurrent
                    df.dateFormat = "HH:mm"
                    shortClockSameDayFormatter = df
                    return df
                }()
                return f.string(from: date)
            }
            let f = shortClockOtherDayFormatter ?? {
                let df = DateFormatter()
                df.locale = .autoupdatingCurrent
                df.timeZone = .autoupdatingCurrent
                df.dateFormat = "EEE HH:mm"
                shortClockOtherDayFormatter = df
                return df
            }()
            return f.string(from: date)
        }
    }

    static func day(_ date: Date) -> String {
        lock.withLock {
            installObserversIfNeededLocked()
            let f = dayFormatter ?? {
                let df = DateFormatter()
                df.locale = .autoupdatingCurrent
                df.timeZone = .autoupdatingCurrent
                df.setLocalizedDateFormatFromTemplate("MMM d")
                dayFormatter = df
                return df
            }()
            return f.string(from: date)
        }
    }

    static func resetDateShort(_ date: Date) -> String {
        lock.withLock {
            let f = resetDateShortFormatter ?? {
                let df = DateFormatter()
                df.locale = Locale(identifier: "en_US_POSIX")
                df.timeZone = .autoupdatingCurrent
                df.dateFormat = "dd/MM · HH'h'mm"
                resetDateShortFormatter = df
                return df
            }()
            return f.string(from: date)
        }
    }

    static func relative(_ date: Date, now: Date = Date()) -> String {
        lock.withLock {
            installObserversIfNeededLocked()
            if now.timeIntervalSince(date) > 20 * 3600 {
                let f = clockDateFormatter ?? {
                    let df = DateFormatter()
                    df.locale = .autoupdatingCurrent
                    df.timeZone = .autoupdatingCurrent
                    df.setLocalizedDateFormatFromTemplate("MMM d jmm")
                    clockDateFormatter = df
                    return df
                }()
                return "on " + f.string(from: date)
            }
            let f = relativeDateFormatter ?? {
                let rf = RelativeDateTimeFormatter()
                rf.unitsStyle = .full
                relativeDateFormatter = rf
                return rf
            }()
            return f.localizedString(for: date, relativeTo: now)
        }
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

/// Quantized, pixel-exact menu bar representation so equal visual states compare equal.
struct MenuBarAgentSegment: Equatable {
    let provider: Provider
    let accountLabel: String?
    let hasData: Bool
    let isDepleted: Bool
    let shownPercent: Int       // 0...100
    let isRedPercent: Bool      // fiveLeft < 30
    let weekLeftPct: Int?       // quantized 0...100 (or nil)
    let hourDotBand: Int        // 0 = none, 1 = blue (2h), 2 = green (1h)
    let weekDaysWarning: Int?   // 1...3 when weekLeft >= 60 and daysLeft <= 3, else nil
    let depletedText: String?   // computed only when isDepleted, for active depletedTimeMode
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
    /// True while a manual (forced) refresh runs or waits for the current one to finish.
    @Published private(set) var isManualRefreshActive = false
    /// Bumped each time a manual (forced) refresh finishes, so the menu bar redraws at once.
    @Published private(set) var manualRefreshRevision = 0
    /// A manual refresh asked for while another refresh was running; it runs right after.
    private var pendingForcedRefresh = false
    private var currentRefreshIsForced = false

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

    // MARK: Subscription expiry

    private static let showSubscriptionDatesKey = "showSubscriptionDates"
    private static let manualSubscriptionExpiryKey = "subscriptionExpiry.v1"

    /// Whether the All Usage cards show the plan's expiry line (on unless turned off).
    @Published var showSubscriptionDates: Bool = UserDefaults.standard.object(forKey: "showSubscriptionDates") as? Bool ?? true {
        didSet {
            guard showSubscriptionDates != oldValue else { return }
            defaults.set(showSubscriptionDates, forKey: Self.showSubscriptionDatesKey)
            if showSubscriptionDates, !preserveHiddenSubscriptionsOnMasterEnable, !hiddenSubscriptionAccountIds.isEmpty {
                hiddenSubscriptionAccountIds = []
                saveHiddenSubscriptionAccountIds()
            }
        }
    }

    /// Accounts whose expiry line the user hid with a card gesture. The master switch above wins over this.
    @Published private(set) var hiddenSubscriptionAccountIds: Set<String> =
        Set(UserDefaults.standard.stringArray(forKey: "hiddenSubscriptionAccountIds.v1") ?? [])

    private static let hiddenSubscriptionAccountIdsKey = "hiddenSubscriptionAccountIds.v1"
    private var preserveHiddenSubscriptionsOnMasterEnable = false

    private func saveHiddenSubscriptionAccountIds() {
        defaults.set(Array(hiddenSubscriptionAccountIds), forKey: Self.hiddenSubscriptionAccountIdsKey)
    }

    /// Dates the user set by hand in Settings, keyed by account id. They win over read dates.
    @Published private(set) var manualSubscriptionExpiries: [String: Date] =
        (UserDefaults.standard.dictionary(forKey: "subscriptionExpiry.v1") as? [String: Double] ?? [:])
            .mapValues { Date(timeIntervalSince1970: $0) }

    private nonisolated static let manualSubscriptionMonthlyDayKey = "subscriptionMonthlyDay.v1"

    /// Recurring billing day (1...31) the user set, keyed by account id. Wins over a one-off date.
    @Published private(set) var manualSubscriptionMonthlyDays: [String: Int] =
        UsageStore.loadMonthlyDays()

    private nonisolated static func loadMonthlyDays() -> [String: Int] {
        let raw = UserDefaults.standard.dictionary(forKey: manualSubscriptionMonthlyDayKey) ?? [:]
        return raw.compactMapValues { value in
            JSONValue.int(value).flatMap { (1...31).contains($0) ? $0 : nil }
        }
    }

    /// Whether the user set a billing day or date for this account, read straight from
    /// saved settings so background readers can skip a network lookup it would override.
    nonisolated static func hasManualSubscriptionSetting(accountId: String) -> Bool {
        if loadMonthlyDays()[accountId] != nil { return true }
        let exact = UserDefaults.standard.dictionary(forKey: "subscriptionExpiry.v1") ?? [:]
        return exact[accountId] != nil
    }

    private var lastSubscriptionToggleByAccount: [String: Date] = [:]

    func manualSubscriptionExpiry(for account: ConnectedAccount) -> Date? {
        manualSubscriptionExpiries[account.id]
    }

    /// Sets a one-off date. Setting one replaces any monthly day, so only one rule applies.
    func setManualSubscriptionExpiry(_ date: Date?, for account: ConnectedAccount) {
        if date != nil { storeMonthlyDay(nil, for: account.id) }
        var next = manualSubscriptionExpiries
        next[account.id] = date
        guard next != manualSubscriptionExpiries else { return }
        manualSubscriptionExpiries = next
        defaults.set(next.mapValues(\.timeIntervalSince1970), forKey: Self.manualSubscriptionExpiryKey)
    }

    func manualSubscriptionMonthlyDay(for account: ConnectedAccount) -> Int? {
        manualSubscriptionMonthlyDays[account.id]
    }

    /// Sets a recurring monthly day (clamped to 1...31). Setting one replaces any one-off date.
    func setManualSubscriptionMonthlyDay(_ day: Int?, for account: ConnectedAccount) {
        let clamped = day.map { min(31, max(1, $0)) }
        if clamped != nil { setManualSubscriptionExpiry(nil, for: account) }
        storeMonthlyDay(clamped, for: account.id)
    }

    /// Removes both the monthly day and the one-off date, going back to the read date.
    /// The default Claude account skips its profile request while a manual setting exists,
    /// so if no read date is on hand, refresh to fetch it now (`refetch: false` when removing).
    func clearManualSubscription(for account: ConnectedAccount, refetch: Bool = true) {
        let hadManual = hasManualSubscription(for: account)
        storeMonthlyDay(nil, for: account.id)
        setManualSubscriptionExpiry(nil, for: account)
        if refetch, hadManual, account.provider == .claude, account.isDefault,
           report(for: account)?.subscriptionExpiresAt == nil {
            refresh(force: true)
        }
    }

    func hasManualSubscription(for account: ConnectedAccount) -> Bool {
        manualSubscriptionMonthlyDays[account.id] != nil || manualSubscriptionExpiries[account.id] != nil
    }

    private func storeMonthlyDay(_ day: Int?, for accountId: String) {
        var next = manualSubscriptionMonthlyDays
        next[accountId] = day
        guard next != manualSubscriptionMonthlyDays else { return }
        manualSubscriptionMonthlyDays = next
        defaults.set(next, forKey: Self.manualSubscriptionMonthlyDayKey)
    }

    /// Monthly day first, then a one-off date, then whatever the provider reported.
    func effectiveSubscriptionExpiry(for account: ConnectedAccount, now: Date = Date()) -> (date: Date, isManual: Bool, isEstimate: Bool)? {
        if let day = manualSubscriptionMonthlyDays[account.id] {
            return (Format.nextMonthlyDueDate(dayOfMonth: day, now: now), true, false)
        }
        if let manual = manualSubscriptionExpiries[account.id] {
            return (manual, true, false)
        }
        guard let rep = report(for: account), let auto = rep.subscriptionExpiresAt else { return nil }
        return (auto, false, rep.subscriptionDateIsEstimate)
    }

    func isSubscriptionDateVisible(for account: ConnectedAccount) -> Bool {
        showSubscriptionDates && !hiddenSubscriptionAccountIds.contains(account.id)
    }

    /// Shows or hides one card's expiry line. A second call for the same account within half
    /// a second is ignored, so one double-click caught by nested views toggles only once.
    /// With the master switch off, this reveals only this card and keeps the others hidden.
    func toggleSubscriptionDate(for account: ConnectedAccount) {
        let now = Date()
        if let last = lastSubscriptionToggleByAccount[account.id], now.timeIntervalSince(last) <= 0.5 { return }
        lastSubscriptionToggleByAccount[account.id] = now
        if !showSubscriptionDates {
            hiddenSubscriptionAccountIds = Set(accounts.map(\.id)).subtracting([account.id])
            saveHiddenSubscriptionAccountIds()
            preserveHiddenSubscriptionsOnMasterEnable = true
            showSubscriptionDates = true
            preserveHiddenSubscriptionsOnMasterEnable = false
        } else {
            if hiddenSubscriptionAccountIds.contains(account.id) {
                hiddenSubscriptionAccountIds.remove(account.id)
            } else {
                hiddenSubscriptionAccountIds.insert(account.id)
            }
            saveHiddenSubscriptionAccountIds()
        }
    }

    @AppStorage("autoStart.claude") var autoStartClaude = true { willSet { objectWillChange.send() } }
    @AppStorage("autoStart.codex") var autoStartCodex = true { willSet { objectWillChange.send() } }
    @AppStorage("autoStart.antigravity") var autoStartAntigravity = true { willSet { objectWillChange.send() } }

    /// What auto-start last did per agent, shown on its card.
    @Published private(set) var autoStartStatus: [Provider: String] = [:]
    /// Cached in memory to avoid repeated UserDefaults dictionary allocations on hot paths.
    private var cachedLastStarts: [String: Date] = [:]
    private var lastStarts: [String: Date] {
        get { cachedLastStarts }
        set {
            guard newValue != cachedLastStarts else { return }
            cachedLastStarts = newValue
            defaults.set(newValue.mapValues(\.timeIntervalSince1970), forKey: "autoStart.lastStarts")
        }
    }
    /// Per-account 5-hour depleted lockout timestamp: once an account hits 0% left,
    /// it stays grayed out until `resetsAt` ends or a reset restores substantial quota (>= 50% left),
    /// preventing 1% API fluctuations (e.g. Antigravity ticking 0% -> 1%) from breaking the grayed timeout state.
    private static let depletedLockoutStorageKey = "depletedLockoutUntil.v1"
    private var depletedLockoutUntil: [String: Date] = [:]
    /// Failed attempts back off, so a missing sign-in isn't retried every refresh.
    private var lastFailures: [String: Date] = [:]
    /// Starting messages being sent right now: window id → agent.
    private var starting: [String: Provider] = [:]
    private var nextCheck: Timer?
    private var lastAccountCheckedAt: [String: Date] = [:]
    private var accountFailureCounts: [String: Int] = [:]
    private var accountBackoffUntil: [String: Date] = [:]
    private static let closedProviderPollInterval: TimeInterval = 15 * 60
    private nonisolated static let maxConcurrentFetches = 2
    var isPanelOpen = false {
        didSet {
            guard isPanelOpen != oldValue else { return }
            if isPanelOpen {
                isSleeping = false
                isScreenLocked = false
                if timer == nil {
                    scheduleRefreshTimer()
                } else {
                    updateFastPollActivity()
                }
            }
        }
    }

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
    /// them the app does nothing. `0` means Live (15s polling).
    @AppStorage("refreshMinutes") var refreshMinutes = 15 {
        willSet { objectWillChange.send() }
        didSet {
            scheduleRefreshTimer()
            if !isSleeping, !isScreenLocked,
               lastRefresh == nil || Date().timeIntervalSince(lastRefresh!) >= refreshIntervalSeconds {
                refresh(force: false)
            }
        }
    }

    var refreshIntervalLabel: String {
        refreshMinutes == 0 ? "Live" : "\(refreshMinutes)m"
    }

    var refreshIntervalSeconds: TimeInterval {
        refreshMinutes == 0 ? 15 : TimeInterval(max(1, refreshMinutes)) * 60
    }

    private func updateFastPollActivity() {
        if !isSleeping && !isScreenLocked && refreshMinutes <= 1 {
            if fastPollActivity == nil {
                fastPollActivity = ProcessInfo.processInfo.beginActivity(
                    options: .userInitiatedAllowingIdleSystemSleep,
                    reason: "Fast usage refresh cadence"
                )
            }
        } else if let act = fastPollActivity {
            ProcessInfo.processInfo.endActivity(act)
            fastPollActivity = nil
        }
    }

    private func scheduleRefreshTimer() {
        timer?.invalidate()
        timer = nil
        updateFastPollActivity()
        guard !isSleeping, !isScreenLocked else { return }
        let interval = refreshIntervalSeconds
        let tolerance: TimeInterval = refreshMinutes == 0 ? 1.5 : (refreshMinutes == 1 ? 2.0 : (refreshMinutes <= 3 ? 5.0 : min(60.0, interval * 0.1)))
        let t = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refresh(force: false) }
        }
        t.tolerance = tolerance
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }
    private var timer: Timer?
    private nonisolated(unsafe) var fastPollActivity: NSObjectProtocol?
    private var wakeTask: Task<Void, Never>?
    private var workspaceObservers: [NSObjectProtocol] = []
    private var isSleeping = false
    private var isScreenLocked = false
    private let runsAutoStart: Bool

    var scheduledTimerForTest: Timer? { timer }
    var isSleepingForTest: Bool { isSleeping }
    var isScreenLockedForTest: Bool { isScreenLocked }
    func setAccountLastCheckedForTest(_ accountId: String, at date: Date) {
        lastAccountCheckedAt[accountId] = date
    }

    private static func isSessionScreenLocked() -> Bool {
        guard let dict = CGSessionCopyCurrentDictionary() as? [String: Any] else { return false }
        return (dict["CGSSessionScreenIsLocked"] as? Bool) ?? false
    }

    func handleWillSleep() {
        isSleeping = true
        wakeTask?.cancel()
        wakeTask = nil
        timer?.invalidate()
        timer = nil
        nextCheck?.invalidate()
        nextCheck = nil
        updateFastPollActivity()
    }

    func handleDidWake() {
        wakeTask?.cancel()
        timer?.invalidate()
        timer = nil
        nextCheck?.invalidate()
        nextCheck = nil
        wakeTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(20)) // let the network come back
            guard !Task.isCancelled, let self else { return }
            self.finishWake(refreshNow: true)
        }
    }

    func finishWake(refreshNow: Bool = true, checkSystemLock: Bool = true) {
        wakeTask?.cancel()
        wakeTask = nil
        isSleeping = false
        if checkSystemLock {
            isScreenLocked = Self.isSessionScreenLocked()
        }
        updateFastPollActivity()
        if !isScreenLocked {
            scheduleRefreshTimer()
            if refreshNow { refresh(force: false) }
        }
    }

    func handleScreenSleepOrLock() {
        isScreenLocked = true
        timer?.invalidate()
        timer = nil
        updateFastPollActivity()
    }

    func handleScreenWakeOrUnlock(refreshNow: Bool = true) {
        isScreenLocked = false
        updateFastPollActivity()
        guard !isSleeping else { return }
        if timer == nil {
            scheduleRefreshTimer()
        }
        if refreshNow { refreshIfStale() }
    }

    let defaults: UserDefaults

    init(runsAutoStart: Bool = true, testDefaults: UserDefaults? = nil) {
        let testMode = testDefaults != nil
        let defaults = testDefaults ?? .standard
        self.defaults = defaults
        self.testMode = testMode
        self.runsAutoStart = runsAutoStart
        pinnedAccountIds = defaults.stringArray(forKey: Self.pinnedStorageKey) ?? []
        cachedRemovedDefaults = Set(defaults.stringArray(forKey: Self.removedDefaultsStorageKey) ?? [])
        cachedDisabledAutoStart = Set(defaults.stringArray(forKey: Self.disabledAutoStartAccountsKey) ?? [])
        cachedHiddenAccounts = Set(defaults.stringArray(forKey: Self.hiddenStorageKey) ?? [])
        var rawStarts = defaults.dictionary(forKey: "autoStart.lastStarts") as? [String: Double] ?? [:]
        if let legacy = rawStarts.removeValue(forKey: "claude.fh") {
            rawStarts["claude.five_hour"] = max(legacy, rawStarts["claude.five_hour"] ?? legacy)
        }
        cachedLastStarts = rawStarts.mapValues { Date(timeIntervalSince1970: $0) }
        let rawLockouts = defaults.dictionary(forKey: Self.depletedLockoutStorageKey) as? [String: Double] ?? [:]
        let now = Date()
        depletedLockoutUntil = rawLockouts.compactMapValues { ts in
            let d = Date(timeIntervalSince1970: ts)
            return d > now ? d : nil
        }
        if testMode {
            _autoStartClaude = AppStorage(wrappedValue: true, "autoStart.claude", store: defaults)
            _autoStartCodex = AppStorage(wrappedValue: true, "autoStart.codex", store: defaults)
            _autoStartAntigravity = AppStorage(wrappedValue: true, "autoStart.antigravity", store: defaults)
            _claudeEnabled = AppStorage(wrappedValue: true, "enabled.claude", store: defaults)
            _codexEnabled = AppStorage(wrappedValue: true, "enabled.codex", store: defaults)
            _antigravityEnabled = AppStorage(wrappedValue: true, "enabled.antigravity", store: defaults)
            _refreshMinutes = AppStorage(wrappedValue: 15, "refreshMinutes", store: defaults)
            _showRemaining = AppStorage(wrappedValue: true, "showRemaining", store: defaults)
            _showAccountLabels = AppStorage(wrappedValue: true, "showAccountLabels", store: defaults)
            _showSubType = AppStorage(wrappedValue: true, "showSubType", store: defaults)
            _multiAccountEnabled = AppStorage(wrappedValue: true, "multiAccountEnabled", store: defaults)
            _showAgyThirdParty = AppStorage(wrappedValue: false, "agy.showThirdParty", store: defaults)
            _depletedTimeMode = AppStorage(wrappedValue: .clock, "depletedTimeMode", store: defaults)
            _panelResetClock = AppStorage(wrappedValue: false, "panelResetClock", store: defaults)
            _appearanceMode = AppStorage(wrappedValue: .system, "appearanceMode", store: defaults)
            _panelTab = AppStorage(wrappedValue: .priority, "panelTab", store: defaults)
            _menuBarStyle = AppStorage(wrappedValue: .perAgent, "menuBarStyle", store: defaults)
            _refreshCustomMinutes = AppStorage(wrappedValue: 15, "refreshCustomMinutes", store: defaults)
            _hiderEnabled = AppStorage(wrappedValue: true, "hider.enabled", store: defaults)
            _rehideSeconds = AppStorage(wrappedValue: 15, "hider.rehideSeconds", store: defaults)
            showSubscriptionDates = true
            hiddenSubscriptionAccountIds = []
            manualSubscriptionExpiries = [:]
            manualSubscriptionMonthlyDays = [:]
            terminalLauncher = { _ in }
            executableResolver = { _, _ in nil }
            accounts = Provider.allCases.map {
                ConnectedAccount(id: "default.\($0.rawValue)", provider: $0, label: "Default", sandboxDir: nil)
            }
        } else {
            syncConnectedAccounts()
        }
        scheduleRefreshTimer()
        let wsnc = NSWorkspace.shared.notificationCenter
        // Pause background refresh & auto-start timers across Mac sleep so an expired
        // token refresh does not fire before Wi-Fi reconnects on wake.
        workspaceObservers.append(wsnc.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in self?.handleWillSleep() }
        })
        // A window that renewed while the Mac slept is checked/started after network reconnect.
        workspaceObservers.append(wsnc.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in self?.handleDidWake() }
        })
        // Pause background polling when display sleeps or session locks; resume cleanly on wake/unlock.
        let pauseForScreen: @Sendable (Notification) -> Void = { [weak self] _ in
            Task { @MainActor [weak self] in self?.handleScreenSleepOrLock() }
        }
        let resumeFromScreen: @Sendable (Notification) -> Void = { [weak self] _ in
            Task { @MainActor [weak self] in self?.handleScreenWakeOrUnlock() }
        }
        workspaceObservers.append(wsnc.addObserver(forName: NSWorkspace.screensDidSleepNotification, object: nil, queue: .main, using: pauseForScreen))
        workspaceObservers.append(wsnc.addObserver(forName: NSWorkspace.sessionDidResignActiveNotification, object: nil, queue: .main, using: pauseForScreen))
        workspaceObservers.append(wsnc.addObserver(forName: NSWorkspace.screensDidWakeNotification, object: nil, queue: .main, using: resumeFromScreen))
        workspaceObservers.append(wsnc.addObserver(forName: NSWorkspace.sessionDidBecomeActiveNotification, object: nil, queue: .main, using: resumeFromScreen))
        refresh(force: false)
    }

    deinit {
        if let act = fastPollActivity {
            ProcessInfo.processInfo.endActivity(act)
        }
        for obs in workspaceObservers {
            NSWorkspace.shared.notificationCenter.removeObserver(obs)
        }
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
    private let testMode: Bool
    /// When the next scheduled check fires (for the self-test).
    private(set) var nextCheckDate: Date?

    /// Self-test only: clears in-memory and persisted auto-start history.
    func restoreHiddenSubscriptionsForTest(_ ids: Set<String>) {
        hiddenSubscriptionAccountIds = ids
        saveHiddenSubscriptionAccountIds()
    }
    func resetAutoStartHistoryForTest() {
        lastStarts = [:]
        lastFailures.removeAll()
        starting.removeAll()
        autoStartStatus.removeAll()
    }

    /// Self-test only: use these readings (as the default accounts' readings) and evaluate once, as of `now`.
    func evaluateForTest(_ fake: [ProviderReport], now: Date, force: Bool = false) {
        reports = Dictionary(fake.map { ($0.provider, $0) }, uniquingKeysWith: { $1 })
        autoStartReportsOverrideForTest = reports
        evaluateAutoStart(now: now, force: force)
    }

    /// Self-test only: pretend a start was confirmed at `date`.
    func setLastStartForTest(_ windowID: String, at date: Date) {
        var starts = lastStarts
        starts[windowID] = date
        lastStarts = starts
    }

    /// Self-test only: pretend a start failed at `date`.
    func setLastFailureForTest(_ windowID: String, at date: Date) {
        lastFailures[windowID] = date
    }

    func hasLastFailureForTest(_ windowID: String) -> Bool { lastFailures[windowID] != nil }

    func setAutoStartStatusForTest(_ provider: Provider, _ text: String?) {
        autoStartStatus[provider] = text
    }

    /// Self-test only: give the default account this reading and evaluate through the real lookup.
    func useDefaultReadingForTest(_ report: ProviderReport) -> ConnectedAccount? {
        autoStartReportsOverrideForTest = nil
        guard let account = accounts(for: report.provider).first(where: \.isDefault) else { return nil }
        accountReports[account.id] = report
        return account
    }

    func setReadFailedForTest(_ accountId: String, _ failed: Bool) {
        if failed { failedReadAccountIds.insert(accountId) } else { failedReadAccountIds.remove(accountId) }
    }

    var disabledAutoStartAccountIdsForTest: Set<String> {
        get { disabledAutoStartAccountIds }
        set { disabledAutoStartAccountIds = newValue }
    }

    /// Self-test only: readings used by `evaluateAutoStart` instead of the default accounts'.
    private var autoStartReportsOverrideForTest: [Provider: ProviderReport]?

    /// A manual Refresh resends a free window's message unless one was sent this recently
    /// (the account may not have counted it yet).
    static let forcedRestartGrace: TimeInterval = 120

    /// The reading auto-start acts on: the default account's, because the starting message is
    /// always sent through the default CLI sign-in. Nil when that account is gone, hidden, or opted out.
    private func autoStartReport(for provider: Provider) -> ProviderReport? {
        if let override = autoStartReportsOverrideForTest { return override[provider] }
        guard let account = accounts(for: provider).first(where: \.isDefault),
              autoStarts(account), !isAccountHidden(account) else { return nil }
        return accountReports[account.id]
    }

    private var failedReadAccountIds: Set<String> = []

    /// Starts every free 5-hour window and refreshes each agent's auto-start line.
    /// `force` (manual Refresh) drops failure backoffs and stale "already started" marks for
    /// windows that are confirmed free, so the starting message is sent again right away.
    func evaluateAutoStart(now: Date = Date(), force: Bool = false, freshAccountIDs: Set<String> = []) {
        guard runsAutoStart else { return }
        var next: Date?
        for provider in Provider.allCases {
            guard isEnabled(provider), autoStarts(provider), let report = autoStartReport(for: provider) else {
                setAutoStartStatus(provider, nil)
                continue
            }
            if let blocker = autoStartBlocker(report) {
                setAutoStartStatus(provider, blocker)
                continue
            }
            // A session whose weekly limit is used up waits for that limit's reset: a start
            // then would only bill paid extra usage. Check again right after that reset.
            var weeklyBlock: Date?
            let windows = AutoStart.startable(report).filter { window in
                guard let reset = report.exhaustedWeeklyReset(for: window, now: now) else { return true }
                weeklyBlock = min(weeklyBlock ?? reset, reset)
                return false
            }
            if let weeklyBlock { next = min(next ?? weeklyBlock, weeklyBlock) }
            if windows.isEmpty, let weeklyBlock {
                if !starting.values.contains(provider) {
                    setAutoStartStatus(provider, "Auto-start: weekly limit used up until \(Format.clock(weeklyBlock))")
                }
                continue
            }
            if windows.isEmpty {
                // Nothing this app can start; drop any old line unless a send is still running.
                if !starting.values.contains(provider) { setAutoStartStatus(provider, nil) }
                continue
            }
            // Only a reading from this check proves the window is free; a kept older one doesn't.
            let readingIsFresh = autoStartReportsOverrideForTest != nil || accounts(for: provider).contains {
                $0.isDefault && freshAccountIDs.contains($0.id) && !failedReadAccountIds.contains($0.id)
            }
            var nextReset: Date?
            for window in windows {
                let key = window.id
                let isFree = AutoStart.isFree(window, now: now)
                let confirmed = readingIsFresh && (window.resetsAt.map { $0 > now || $0 <= report.observedAt } ?? true)
                // Manual Refresh retries a window this check read as free: drop its failure backoff,
                // and forget an earlier start that didn't hold. A window with a future reset time may be
                // running at under 0.5%, so its start record stays and keeps it from being sent twice.
                if force, isFree, confirmed, starting[key] == nil {
                    lastFailures[key] = nil
                    let noRunningWindow = window.resetsAt.map { $0 <= now } ?? true
                    if noRunningWindow, let previous = lastStarts[key],
                       now.timeIntervalSince(previous) >= Self.forcedRestartGrace {
                        var starts = lastStarts
                        starts[key] = nil
                        lastStarts = starts
                    }
                }
                let started = lastStarts[key]
                let due = started.map { now.timeIntervalSince($0) >= AutoStart.window - 120 } ?? true
                let backedOff = lastFailures[key].map { now.timeIntervalSince($0) < 30 * 60 } ?? false
                if confirmed, isFree, due, !backedOff, starting[key] == nil {
                    start(provider, windowID: key, title: window.title)
                }
                // Check again right after this window's reset (or the one we started ends).
                let candidates = [window.resetsAt, started?.addingTimeInterval(AutoStart.window)].compactMap { $0 }
                if let soonest = candidates.filter({ $0 > now }).min() { next = min(next ?? soonest, soonest) }
                if let resets = window.resetsAt, resets > now { nextReset = min(nextReset ?? resets, resets) }
            }
            // One line per agent, by priority: starting > recent failure > next window > fresh start > none.
            if starting.values.contains(provider) { continue }
            // A failure only matters for a window that is still free (and so still waiting to be started).
            let failing = windows.contains { window in
                AutoStart.isFree(window, now: now)
                    && (lastFailures[window.id].map { now.timeIntervalSince($0) < 30 * 60 } ?? false)
            }
            if failing, autoStartStatus[provider] != nil { continue }
            if let nextReset {
                setAutoStartStatus(provider, "Auto-start: next window at \(Format.shortClock(nextReset))")
                continue
            }
            // No reset time to show: keep "started …" only briefly, while the account counts the message.
            let justStarted = windows.contains { window in
                lastStarts[window.id].map { now.timeIntervalSince($0) < Self.forcedRestartGrace } ?? false
            }
            if !justStarted || autoStartStatus[provider]?.hasPrefix("Auto-start: started ") != true {
                setAutoStartStatus(provider, nil)
            }
        }
        nextCheck?.invalidate()
        nextCheckDate = next.map { $0.addingTimeInterval(15) }
        if let next, !testMode, !isSleeping {
            let t = Timer.scheduledTimer(withTimeInterval: max(15, next.timeIntervalSinceNow + 15), repeats: false) { [weak self] _ in
                Task { @MainActor in self?.refreshForAutoStart() }
            }
            t.tolerance = 10
            nextCheck = t
        }
    }

    /// A scheduled auto-start check: the default accounts are read even when a slow cadence
    /// would otherwise skip a closed agent, so a renewed window is seen (and started) on time.
    private func refreshForAutoStart() {
        for account in accounts where account.isDefault && autoStarts(account.provider) {
            lastAccountCheckedAt[account.id] = nil
        }
        refresh(force: false)
    }

    private func start(_ provider: Provider, windowID: String, title: String) {
        starting[windowID] = provider
        autoStartStatus[provider] = "Auto-start: starting \(title)…"
        Task {
            let send = sender
            let result = await runBlocking { send(provider, windowID) }
            starting[windowID] = nil
            // Turned off while sending: keep the record, but show no line.
            let current = isEnabled(provider) && autoStarts(provider) ? autoStartReport(for: provider) : nil
            // A blocker read while this send ran (e.g. a sign-out) is newer than this result.
            let blocker = current.flatMap { autoStartBlocker($0) }
            switch result {
            case .success:
                var starts = lastStarts
                starts[windowID] = Date()
                lastStarts = starts
                lastFailures[windowID] = nil
                setAutoStartStatus(provider, blocker ?? current.map { _ in "Auto-start: started \(title) at \(Format.shortClock(Date()))" })
                guard current != nil, blocker == nil else { return }
                // Read the new reset time once the account has counted the message.
                guard runsAutoStart, !testMode else { return }
                try? await Task.sleep(for: .seconds(45))
                guard !isSleeping, !isScreenLocked else { return }
                refreshForAutoStart()
            case .failure(let problem):
                lastFailures[windowID] = Date()
                setAutoStartStatus(provider, blocker ?? current.map { _ in "Auto-start: \(problem)" })
            }
        }
    }

    /// Why auto-start can't send for this reading at all (no usable CLI sign-in), if so.
    private func autoStartBlocker(_ report: ProviderReport) -> String? {
        if let problem = report.autoStartProblem { return "Auto-start: \(problem)" }
        if report.cliConnection == .signedOut || report.cliConnection == .missing {
            return "Auto-start: \(report.problem ?? "Reconnect the CLI.")"
        }
        return nil
    }

    /// Publishes only real changes, so routine checks don't redraw the panel and menu bar.
    private func setAutoStartStatus(_ provider: Provider, _ text: String?) {
        if autoStartStatus[provider] != text { autoStartStatus[provider] = text }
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
        guard let lastRefresh else { return refresh(force: false) }
        let threshold: TimeInterval = refreshMinutes == 0 ? 10 : (refreshMinutes == 1 ? 45 : 60)
        if Date().timeIntervalSince(lastRefresh) > threshold { refresh(force: false) }
    }

    func accountsDueForRefresh(force: Bool, running: Set<Provider>, now: Date = Date()) -> [ConnectedAccount] {
        let allActive = activeAccounts
        if force { return allActive }
        return allActive.filter { acc in
            if let until = accountBackoffUntil[acc.id], until > now {
                return false
            }
            guard let lastChecked = lastAccountCheckedAt[acc.id] else {
                return true
            }
            if refreshMinutes <= 1 || isPanelOpen {
                return true
            }
            if running.contains(acc.provider) {
                return true
            }
            return now.timeIntervalSince(lastChecked) >= Self.closedProviderPollInterval
        }
    }

    /// Automatic refresh (`force: false`) checks all active accounts when on `Live` / `1m` (or while the panel is open),
    /// checks open/running providers on slower cadences, and throttles closed providers to 15 minutes on `5m+`.
    /// Manual refresh (`force: true`, triggered by the Refresh button / ⌘R) overrides all throttles and caches.
    func refresh(force: Bool = false) {
        guard !isRefreshing else {
            // A manual Refresh during a background check runs as soon as that check ends,
            // instead of being dropped. One already-running manual refresh is enough.
            if force, !currentRefreshIsForced {
                pendingForcedRefresh = true
                isManualRefreshActive = true
            }
            return
        }
        guard !testMode else { return }
        if force {
            isSleeping = false
            isScreenLocked = false
            if timer == nil { scheduleRefreshTimer() }
        } else if isSleeping || isScreenLocked {
            return
        }

        let now = Date()
        if force {
            Executables.invalidateCache()
            syncConnectedAccounts()
            accountFailureCounts.removeAll()
            accountBackoffUntil.removeAll()
            // Drop lockouts whose 5-hour window already ended, even for accounts that fail to read.
            persistDepletedLockouts()
        }

        let running = force ? Set<Provider>() : RunningApps.activeProviders()
        let targets = accountsDueForRefresh(force: force, running: running, now: now)

        guard !targets.isEmpty else {
            // Nothing to read now, but a window may still have renewed since the last reading.
            evaluateAutoStart(force: force)
            if force {
                isManualRefreshActive = false
                lastRefresh = now
                manualRefreshRevision &+= 1
            }
            return
        }

        isRefreshing = true
        currentRefreshIsForced = force
        if force { isManualRefreshActive = true }
        let forceResets = force
        let forceMetadata = force
        Task {
            let fresh = await Self.fetchAccounts(targets, forceResets: forceResets, forceMetadata: forceMetadata)
            let finishedAt = Date()
            var nextAccountReports = accountReports
            var lockoutsChanged = false
            for (account, report) in fresh {
                lastAccountCheckedAt[account.id] = finishedAt
                if report.windows.isEmpty && report.problem != nil {
                    failedReadAccountIds.insert(account.id)
                    let count = (accountFailureCounts[account.id] ?? 0) + 1
                    accountFailureCounts[account.id] = count
                    let backoffSeconds: TimeInterval = min(30 * 60, count == 1 ? 120 : (count == 2 ? 300 : 900))
                    accountBackoffUntil[account.id] = finishedAt.addingTimeInterval(backoffSeconds)
                    // Keep prior good windows on transient failure when we already have data.
                    if var retained = nextAccountReports[account.id] {
                        if report.cliConnection != .unknown { retained.cliConnection = report.cliConnection }
                        retained.autoStartProblem = report.autoStartProblem
                        retained.problem = report.problem
                        nextAccountReports[account.id] = retained
                    }
                    if nextAccountReports[account.id] == nil {
                        nextAccountReports[account.id] = report
                    }
                } else {
                    failedReadAccountIds.remove(account.id)
                    accountFailureCounts[account.id] = 0
                    accountBackoffUntil.removeValue(forKey: account.id)
                    var reading = report
                    if reading.cliConnection == .unknown, let previous = nextAccountReports[account.id] {
                        reading.cliConnection = previous.cliConnection
                        if previous.cliConnection == .signedOut {
                            reading.autoStartProblem = previous.autoStartProblem ?? previous.problem
                        }
                    }
                    nextAccountReports[account.id] = reading
                    if updateDepletedLockout(accountId: account.id, report: report, now: finishedAt) {
                        lockoutsChanged = true
                    }
                }
            }
            if lockoutsChanged {
                persistDepletedLockouts()
            }
            let validIds = Set(accounts.map(\.id))
            accountReports = nextAccountReports.filter { validIds.contains($0.key) }
            rebuildProviderReports()
            lastRefresh = finishedAt
            evaluateAutoStart(now: finishedAt, force: force, freshAccountIDs: Set(fresh.map { $0.0.id }))
            endRefresh(wasForced: force)
        }
    }

    /// Marks the current refresh done and runs a manual Refresh that was queued behind it.
    private func endRefresh(wasForced: Bool) {
        isRefreshing = false
        currentRefreshIsForced = false
        if wasForced { manualRefreshRevision &+= 1 }
        guard pendingForcedRefresh else {
            isManualRefreshActive = false
            return
        }
        pendingForcedRefresh = false
        if testMode {
            queuedForcedRefreshRunsForTest += 1
            isManualRefreshActive = false
        } else {
            refresh(force: true)
        }
    }

    /// Self-test seams for the queued manual refresh (no real fetch is started in test mode).
    private(set) var queuedForcedRefreshRunsForTest = 0
    var hasPendingForcedRefreshForTest: Bool { pendingForcedRefresh }
    func beginRefreshForTest(forced: Bool) {
        isRefreshing = true
        currentRefreshIsForced = forced
        if forced { isManualRefreshActive = true }
    }
    func endRefreshForTest(wasForced: Bool) { endRefresh(wasForced: wasForced) }

    private func persistDepletedLockouts() {
        let now = Date()
        let active = depletedLockoutUntil.filter { $0.value > now }
        depletedLockoutUntil = active
        defaults.set(active.mapValues(\.timeIntervalSince1970), forKey: Self.depletedLockoutStorageKey)
    }

    /// Maintains 5-hour depleted lockout hysteresis so small API fluctuations (e.g. Antigravity
    /// ticking up by 1% from 0% left -> 1% left during a 5-hour waiting window) stay grayed out
    /// until `resetsAt` passes or a reset is used (remaining jumps >= 50%).
    @discardableResult
    func updateDepletedLockout(accountId: String, report: ProviderReport, now: Date = Date()) -> Bool {
        let session = report.sessionWindow(showAgyThirdParty: showAgyThirdParty)
        let prev = depletedLockoutUntil[accountId]
        var next = prev

        if let s = session, s.usedPercent >= 99.5, let resets = s.resetsAt, resets > now {
            next = resets
        } else if let lockedUntil = prev {
            if now >= lockedUntil {
                next = nil
            } else if let s = session {
                let remaining = max(0.0, min(100.0, 100.0 - s.usedPercent))
                let advancedWindow = s.resetsAt.map { $0.timeIntervalSince(lockedUntil) > 300 } ?? false
                // No reset time and not used up: no window is running, so the quota is free again.
                let notRunning = s.resetsAt == nil && s.usedPercent < 99.5
                if remaining >= 50.0 || advancedWindow || notRunning {
                    // A reset was used, a new 5-hour window started, or the window is free.
                    next = nil
                }
            }
        }

        if next != prev {
            if let next {
                depletedLockoutUntil[accountId] = next
            } else {
                depletedLockoutUntil.removeValue(forKey: accountId)
            }
            return true
        }
        return false
    }

    /// Returns whether an account's 5-hour session should be treated as depleted (grayed out),
    /// honoring active 5-hour lockout hysteresis.
    func effectiveSessionDepletion(for accountId: String, session: UsageWindow?, now: Date = Date()) -> (isDepleted: Bool, resetsAt: Date?) {
        if let lockedUntil = depletedLockoutUntil[accountId] {
            if now < lockedUntil {
                if let s = session, (100.0 - s.usedPercent) >= 50.0 {
                    // Quota jumped up via reset; not depleted.
                    return (false, s.resetsAt)
                }
                return (true, session?.resetsAt ?? lockedUntil)
            }
        }
        if let s = session, s.usedPercent >= 99.5 {
            return (true, s.resetsAt)
        }
        return (false, session?.resetsAt)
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

    nonisolated static func fetchAccounts(_ accounts: [ConnectedAccount],
                                          forceResets: Bool = false,
                                          forceMetadata: Bool = false) async -> [(ConnectedAccount, ProviderReport)] {
        guard !accounts.isEmpty else { return [] }
        return await withTaskGroup(of: (ConnectedAccount, ProviderReport).self) { group in
            var results: [(ConnectedAccount, ProviderReport)] = []
            results.reserveCapacity(accounts.count)
            var index = 0

            func enqueue(_ account: ConnectedAccount) {
                group.addTask {
                    let report: ProviderReport
                    switch account.provider {
                    case .claude:
                        let skipProfile = account.isDefault && hasManualSubscriptionSetting(accountId: account.id)
                        report = await runBlocking {
                            ClaudeReader.read(configDir: account.sandboxDir, forceResets: forceResets,
                                              forceRescan: forceMetadata, skipProfileFetch: skipProfile)
                        }
                    case .codex:
                        report = await runBlocking {
                            CodexReader.read(codexHome: account.sandboxDir, forceRescan: forceMetadata)
                        }
                    case .antigravity:
                        report = await AntigravityReader.read(sandboxHome: account.sandboxDir, forceMetadata: forceMetadata)
                    }
                    return (account, report)
                }
            }

            let initial = min(maxConcurrentFetches, accounts.count)
            while index < initial {
                enqueue(accounts[index])
                index += 1
            }

            for await item in group {
                results.append(item)
                if index < accounts.count {
                    enqueue(accounts[index])
                    index += 1
                }
            }
            return results
        }
    }

    nonisolated static func fetch(_ providers: [Provider]) async -> [ProviderReport] {
        await withTaskGroup(of: ProviderReport.self) { group in
            for provider in providers {
                group.addTask {
                    switch provider {
                    case .claude:
                        let skipProfile = hasManualSubscriptionSetting(accountId: "default.claude")
                        return await runBlocking { ClaudeReader.read(skipProfileFetch: skipProfile) }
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
            let hasData = session != nil
            let fiveUsed = session?.usedPercent ?? 0
            let depletion = effectiveSessionDepletion(for: acc.id, session: session, now: now)
            let isDepleted = hasData && depletion.isDepleted

            let rawPct = max(0.0, min(100.0, showRemaining ? 100.0 - fiveUsed : fiveUsed))
            let shownPercent = Int(rawPct.rounded())
            let fiveLeft = Int(max(0.0, min(100.0, 100.0 - fiveUsed)).rounded())
            let isRedPercent = fiveLeft < 30

            let weekLeftVal = weekly.map { max(0.0, min(100.0, 100.0 - $0.usedPercent)) }
            let weekLeftPct = weekLeftVal.map { Int($0.rounded()) }

            let hourDotBand: Int
            if let resets = depletion.resetsAt {
                let hours = resets.timeIntervalSince(now) / 3600
                if hours > 0 {
                    let h = Int(ceil(hours))
                    hourDotBand = h >= 3 ? 0 : (h == 2 ? 1 : 2)
                } else {
                    hourDotBand = 0
                }
            } else {
                hourDotBand = 0
            }

            let weekDaysWarning: Int?
            if !isDepleted, let wLeft = weekLeftVal, wLeft >= 60, let wResets = weekly?.resetsAt {
                let days = wResets.timeIntervalSince(now) / 86_400
                if days > 0 && days <= 3 {
                    weekDaysWarning = min(3, max(1, Int(ceil(days))))
                } else {
                    weekDaysWarning = nil
                }
            } else {
                weekDaysWarning = nil
            }

            let depletedText: String?
            if isDepleted {
                if let resets = depletion.resetsAt {
                    depletedText = depletedTimeMode == .remaining
                        ? Format.countdown(to: resets, now: now)
                        : Format.shortClock(resets, now: now)
                } else {
                    depletedText = "0%"
                }
            } else {
                depletedText = nil
            }

            let trimmedLbl = acc.label.trimmingCharacters(in: .whitespaces)
            let showMbLabel = showAccountLabels && (pinnedCounts[acc.provider] ?? 0) > 1 && !trimmedLbl.isEmpty

            segments.append(MenuBarAgentSegment(
                provider: acc.provider,
                accountLabel: showMbLabel ? trimmedLbl : nil,
                hasData: hasData,
                isDepleted: isDepleted,
                shownPercent: shownPercent,
                isRedPercent: isRedPercent,
                weekLeftPct: weekLeftPct,
                hourDotBand: hourDotBand,
                weekDaysWarning: weekDaysWarning,
                depletedText: depletedText
            ))
        }

        return MenuBarSnapshot(alerts: alerts, segments: segments)
    }

    /// Computes the exact earliest future timestamp when any visible menu bar element
    /// (countdown minute tick, hour-dot boundary, weekly day badge, banked-reset day, or midnight)
    /// could change, so the app sleeps instead of waking every 60 seconds unconditionally.
    func nextMenuBarTransitionDate(now: Date = Date()) -> Date? {
        var soonest: Date?
        func consider(_ date: Date?) {
            guard let date, date > now else { return }
            if let current = soonest {
                if date < current { soonest = date }
            } else {
                soonest = date
            }
        }

        // Urgent banked-reset day boundaries across active accounts.
        for acc in activeAccounts {
            guard let rep = report(for: acc) else { continue }
            for reset in rep.bankedResets {
                guard let exp = reset.expiresAt, exp > now else { continue }
                let remainingDays = exp.timeIntervalSince(now) / 86_400
                if remainingDays < 7 {
                    let nextWholeDay = max(0, Int(floor(remainingDays)))
                    consider(exp.addingTimeInterval(-Double(nextWholeDay) * 86_400))
                } else {
                    consider(exp.addingTimeInterval(-6 * 86_400))
                }
            }
        }

        let pinned = pinnedAccounts
        let cal = Calendar.autoupdatingCurrent
        let nextMidnight = cal.nextDate(after: now, matching: DateComponents(hour: 0, minute: 0, second: 1), matchingPolicy: .nextTime)

        for acc in pinned {
            let rep = report(for: acc)
            let session = rep?.sessionWindow(showAgyThirdParty: showAgyThirdParty)
            let weekly = rep?.weeklyWindow(showAgyThirdParty: showAgyThirdParty)
            let depletion = effectiveSessionDepletion(for: acc.id, session: session, now: now)

            if let resets = depletion.resetsAt, resets > now {
                consider(resets)
                // Hour-dot thresholds: 2h left (band 0->1), 1h left (band 1->2).
                consider(resets.addingTimeInterval(-2 * 3600))
                consider(resets.addingTimeInterval(-1 * 3600))

                if depletion.isDepleted {
                    if depletedTimeMode == .remaining {
                        // Align to next 60s countdown boundary.
                        consider(now.addingTimeInterval(60))
                    } else if !cal.isDate(resets, inSameDayAs: now) {
                        // `EEE HH:mm` becomes `HH:mm` at midnight.
                        consider(nextMidnight)
                    }
                }
            }

            if let wResets = weekly?.resetsAt, wResets > now {
                consider(wResets)
                for d in 1...3 {
                    consider(wResets.addingTimeInterval(-Double(d) * 86_400))
                }
            }
        }

        return soonest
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

    private var cachedRemovedDefaults: Set<String> = []
    private var removedDefaultAccounts: Set<String> {
        get { cachedRemovedDefaults }
        set {
            guard newValue != cachedRemovedDefaults else { return }
            cachedRemovedDefaults = newValue
            defaults.set(Array(newValue), forKey: Self.removedDefaultsStorageKey)
        }
    }

    private var cachedDisabledAutoStart: Set<String> = []
    private var disabledAutoStartAccountIds: Set<String> {
        get { cachedDisabledAutoStart }
        set {
            guard newValue != cachedDisabledAutoStart else { return }
            objectWillChange.send()
            cachedDisabledAutoStart = newValue
            defaults.set(Array(newValue), forKey: Self.disabledAutoStartAccountsKey)
        }
    }

    func autoStarts(_ account: ConnectedAccount) -> Bool {
        if !account.isDefault || !autoStarts(account.provider) {
            return false
        }
        return !disabledAutoStartAccountIds.contains(account.id)
    }

    func setAutoStart(_ account: ConnectedAccount, _ value: Bool) {
        guard account.isDefault else { return }
        // The default card's switch can turn auto-start back on even when the agent-wide switch is off.
        if value, account.isDefault, !autoStarts(account.provider) {
            switch account.provider {
            case .claude: autoStartClaude = true
            case .codex: autoStartCodex = true
            case .antigravity: autoStartAntigravity = true
            }
        }
        var disabled = disabledAutoStartAccountIds
        if value {
            disabled.remove(account.id)
        } else {
            disabled.insert(account.id)
        }
        disabledAutoStartAccountIds = disabled
        evaluateAutoStart()
    }

    private var cachedHiddenAccounts: Set<String> = []
    private var hiddenAccountIds: Set<String> {
        get { cachedHiddenAccounts }
        set {
            guard newValue != cachedHiddenAccounts else { return }
            objectWillChange.send()
            cachedHiddenAccounts = newValue
            defaults.set(Array(newValue), forKey: Self.hiddenStorageKey)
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
        defaults.set(pinnedAccountIds, forKey: Self.pinnedStorageKey)
    }

    func unpinAccount(_ account: ConnectedAccount) {
        pinnedAccountIds.removeAll { $0 == account.id }
        defaults.set(pinnedAccountIds, forKey: Self.pinnedStorageKey)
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
        defaults.set(pinnedAccountIds, forKey: Self.pinnedStorageKey)
    }

    /// An account is "out" when its 5-hour session (honoring lockout hysteresis) or weekly limit is used up.
    func isAccountOut(_ acc: ConnectedAccount, now: Date = Date()) -> Bool {
        guard let rep = report(for: acc) else { return false }
        let session = rep.sessionWindow(showAgyThirdParty: showAgyThirdParty)
        if effectiveSessionDepletion(for: acc.id, session: session, now: now).isDepleted {
            return true
        }
        let weeklyUsed = rep.weeklyWindow(showAgyThirdParty: showAgyThirdParty)?.usedPercent ?? 0
        return weeklyUsed >= 99.5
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
        if let data = defaults.data(forKey: Self.accountsStorageKey),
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

        if merged != accounts {
            accounts = merged
            saveAccounts(merged)
        } else if defaults.data(forKey: Self.accountsStorageKey) == nil {
            saveAccounts(merged)
        }
        let validIds = Set(merged.map(\.id))
        let prunedPinned = pinnedAccountIds.filter { validIds.contains($0) }
        if prunedPinned != pinnedAccountIds {
            pinnedAccountIds = prunedPinned
            defaults.set(prunedPinned, forKey: Self.pinnedStorageKey)
        }
    }

    private func saveAccounts(_ list: [ConnectedAccount]) {
        if let data = try? JSONEncoder().encode(list) {
            defaults.set(data, forKey: Self.accountsStorageKey)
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

        terminalLauncher(command)
    }

    /// Opens Terminal with a command; replaced by a recorder in `--test-autostart`.
    var terminalLauncher: (String) -> Void = { CLIReconnect.openTerminal($0) }
    /// Finds a provider's CLI; the self-test uses none, so it never touches the live path cache.
    var executableResolver: (Provider, String) -> URL? = { CLIReconnect.executable(for: $0, home: $1) }

    /// The CLI behind this account reported that it is signed out.
    func isDisconnected(_ account: ConnectedAccount) -> Bool {
        report(for: account)?.cliConnection == .signedOut
    }

    /// Runs the provider's sign-in for this account in Terminal, then reads the account
    /// again on the next check instead of waiting out a failure backoff.
    func reconnectAccount(_ account: ConnectedAccount) {
        let home = NSHomeDirectory()
        let command = CLIReconnect.command(provider: account.provider, sandboxDir: account.sandboxDir,
                                           executable: executableResolver(account.provider, home),
                                           home: home)
        terminalLauncher(command)
        accountBackoffUntil[account.id] = nil
        accountFailureCounts[account.id] = 0
        lastAccountCheckedAt[account.id] = nil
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
        if hiddenSubscriptionAccountIds.remove(account.id) != nil {
            saveHiddenSubscriptionAccountIds()
        }
        clearManualSubscription(for: account, refetch: false)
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
