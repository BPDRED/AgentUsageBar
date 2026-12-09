import SwiftUI

enum RenderPanelScreen: Equatable {
    case dashboard, settings, addAccount
}

private enum AddAccountStep: Equatable {
    case choose, configure
}

/// How a subscription end is set by hand: a recurring day of the month, or one exact date.
private enum SubscriptionEditMode: Hashable {
    case monthly, exact
}

private let smoothCurve = Animation.timingCurve(0.22, 1.0, 0.36, 1.0, duration: 0.26)
private let tabCurve = Animation.timingCurve(0.22, 1.0, 0.36, 1.0, duration: 0.22)

private struct PanelHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        let next = nextValue()
        if next > 0 { value = next }
    }
}

private struct PanelTheme {
    let dark: Bool
    /// Monochrome variant used for used-up accounts: every accent/status color turns gray.
    var mono = false
    private var gray: Color { dark ? Color(hex: 0x636366) : Color(hex: 0xaeaeb2) }
    func monochrome(_ on: Bool = true) -> PanelTheme { var c = self; c.mono = on; return c }
    var bg: Color { dark ? Color(hex: 0x1c1c1e) : .white }
    var card: Color { dark ? Color(hex: 0x252527) : Color(hex: 0xf6f6f7) }
    var cardBorder: Color { dark ? .white.opacity(0.09) : .black.opacity(0.09) }
    var fg: Color { dark ? Color(hex: 0xf5f5f7) : Color(hex: 0x1d1d1f) }
    var muted: Color { dark ? Color(hex: 0x9a9aa0) : Color(hex: 0x6e6e73) }
    var faint: Color { dark ? Color(hex: 0x6e6e73) : Color(hex: 0x8e8e93) }
    var track: Color { dark ? .white.opacity(0.11) : .black.opacity(0.08) }
    var divider: Color { dark ? .white.opacity(0.08) : .black.opacity(0.08) }
    var chip: Color { dark ? .white.opacity(0.09) : .black.opacity(0.06) }
    var tabTrack: Color { dark ? .white.opacity(0.08) : .black.opacity(0.055) }
    var tabActive: Color { dark ? Color(hex: 0x48484a) : .white }
    var segBg: Color { dark ? .white.opacity(0.08) : .black.opacity(0.06) }
    var segActiveBg: Color { dark ? Color(hex: 0x3a3a3e) : .white }
    var segActiveFg: Color { dark ? .white : Color(hex: 0x1d1d1f) }
    var codeBg: Color { dark ? Color(hex: 0x141416) : Color(hex: 0xeaecef) }
    var accent: Color { mono ? gray : Color(hex: 0x0a84ff) }
    var warn: Color { mono ? gray : (dark ? Color(hex: 0xff9f0a) : Color(hex: 0xff9500)) }
    var red: Color { mono ? gray : (dark ? Color(hex: 0xff453a) : Color(hex: 0xff3b30)) }
    /// Orange for warning icons and text: at least 4.5:1 against the card in both modes.
    var warnStrong: Color { dark ? Color(hex: 0xff9f0a) : Color(hex: 0xc93400) }
    /// Fill behind white button text (about 5.8:1), the same in both modes.
    var actionFill: Color { Color(hex: 0x0062cc) }

    func barColor(used: Double) -> Color {
        used >= 90 ? red : (used >= 75 ? warn : accent)
    }

    func pctColor(used: Double) -> Color {
        used >= 90 ? red : (used >= 75 ? warn : muted)
    }

    func providerNameColor(_ provider: Provider) -> Color {
        if mono { return muted }
        switch provider {
        case .claude: return Color(hex: 0xd97757)
        case .codex: return dark ? Color(hex: 0x60a5fa) : Color(hex: 0x2563eb)
        case .antigravity: return dark ? Color(hex: 0x30d158) : Color(hex: 0x248a3d)
        }
    }
}

private extension Color {
    init(hex: UInt32) {
        let r = Double((hex >> 16) & 0xff) / 255
        let g = Double((hex >> 8) & 0xff) / 255
        let b = Double(hex & 0xff) / 255
        self.init(red: r, green: g, blue: b)
    }
}

struct UsagePanel: View {
    @ObservedObject var store: UsageStore
    var initialScreen: RenderPanelScreen = .dashboard
    var maxPanelHeight: CGFloat = 900
    var onHeightChange: ((CGFloat) -> Void)? = nil

    @Environment(\.colorScheme) private var systemScheme
    @Namespace private var tabNamespace
    @State private var currentView: RenderPanelScreen
    @State private var addStep: AddAccountStep = .choose
    @State private var addProvider: Provider = .claude
    @State private var addLabel = "Work"
    @State private var showPinPicker = false
    @State private var showMoreSettings = false
    @State private var editingAccountId: String?
    @State private var editingLabelText = ""
    @State private var renameError: String?
    @State private var pendingDeleteAccountId: String?
    @State private var editingExpiryAccountId: String?
    @State private var expiryDraft = Date()
    @State private var dueDayDraft = 1
    @State private var expiryEditMode: SubscriptionEditMode = .monthly
    @State private var installedProviders: [Provider] = Provider.allCases
    @State private var launchAtLoginState: Bool = false

    init(
        store: UsageStore,
        initialScreen: RenderPanelScreen = .dashboard,
        maxPanelHeight: CGFloat = 900,
        onHeightChange: ((CGFloat) -> Void)? = nil
    ) {
        self.store = store
        self.initialScreen = initialScreen
        self.maxPanelHeight = maxPanelHeight
        self.onHeightChange = onHeightChange
        _currentView = State(initialValue: initialScreen)
    }

    private var theme: PanelTheme {
        let isDark: Bool
        switch store.appearanceMode {
        case .system: isDark = systemScheme == .dark
        case .dark: isDark = true
        case .light: isDark = false
        }
        return PanelTheme(dark: isDark)
    }

    private var preferredScheme: ColorScheme? {
        switch store.appearanceMode {
        case .system: return nil
        case .dark: return .dark
        case .light: return .light
        }
    }

    private var bodyCapHeight: CGFloat {
        max(260, maxPanelHeight - 118)
    }

    var body: some View {
        let t = theme
        VStack(alignment: .leading, spacing: 11) {
            header(t)

            if currentView == .dashboard {
                tabSwitcher(t)

                ViewThatFits(in: .vertical) {
                    dashboardBody(t)
                        .fixedSize(horizontal: false, vertical: true)
                    ScrollView(.vertical, showsIndicators: true) {
                        dashboardBody(t)
                    }
                    .frame(maxHeight: bodyCapHeight)
                }
                .transition(.opacity)

                panelFooter(t)
            } else if currentView == .addAccount {
                addAccountView(t)
                    .fixedSize(horizontal: false, vertical: true)
                    .transition(.opacity)
            } else {
                ViewThatFits(in: .vertical) {
                    settingsView(t)
                        .fixedSize(horizontal: false, vertical: true)
                    ScrollView(.vertical, showsIndicators: true) {
                        settingsView(t)
                    }
                    .frame(maxHeight: bodyCapHeight + 24)
                }
                .transition(.opacity)

                panelFooter(t)
            }
        }
        .padding(.horizontal, 14)
        .padding(.top, 12)
        .padding(.bottom, 13)
        .frame(width: 380)
        .fixedSize(horizontal: false, vertical: true)
        .background(t.bg)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(t.cardBorder, lineWidth: 1)
        )
        .background(
            GeometryReader { geo in
                Color.clear.preference(key: PanelHeightKey.self, value: geo.size.height)
            }
        )
        .onPreferenceChange(PanelHeightKey.self) { height in
            onHeightChange?(height)
        }
        .preferredColorScheme(preferredScheme)
        .animation(smoothCurve, value: currentView)
        .animation(tabCurve, value: store.panelTab)
        .animation(smoothCurve, value: addStep)
        .animation(smoothCurve, value: showMoreSettings)
        .animation(smoothCurve, value: showPinPicker)
        .animation(smoothCurve, value: store.showAgyThirdParty)
        .animation(smoothCurve, value: pendingDeleteAccountId)
        .animation(smoothCurve, value: editingExpiryAccountId)
        .animation(smoothCurve, value: store.showSubscriptionDates)
        .animation(smoothCurve, value: store.hiddenSubscriptionAccountIds)
        .onAppear {
            launchAtLoginState = store.launchAtLogin
        }
    }

    private func dashboardBody(_ t: PanelTheme) -> some View {
        TimelineView(.periodic(from: .now, by: 30)) { context in
            // A finished refresh redraws at its own time, not the last 30-second tick.
            let now = max(context.date, store.lastRefresh ?? context.date)
            if store.panelTab == .priority {
                priorityView(t, now: now)
                    .transition(.opacity)
            } else {
                allUsageView(t, now: now)
                    .transition(.opacity)
            }
        }
    }

    // MARK: - Header

    private func header(_ t: PanelTheme) -> some View {
        HStack(spacing: 0) {
            Group {
                if currentView == .dashboard {
                    Color.clear.frame(width: 22, height: 22)
                } else {
                    Button {
                        withAnimation(smoothCurve) {
                            if currentView == .addAccount && addStep == .configure {
                                addStep = .choose
                            } else {
                                addStep = .choose
                                editingAccountId = nil
                                editingExpiryAccountId = nil
                                renameError = nil
                                pendingDeleteAccountId = nil
                                currentView = .dashboard
                            }
                        }
                    } label: {
                        Image(systemName: "chevron.compact.left")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(t.muted)
                            .frame(width: 22, height: 22)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("Back")
                }
            }

            Spacer()

            Group {
                if currentView == .dashboard {
                    HStack(spacing: 4) {
                        AppMarkIcon(size: 14)
                            .padding(.trailing, 1)
                        Text("Usage")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(t.fg)
                        Text("·")
                            .font(.system(size: 12))
                            .foregroundStyle(t.faint)
                        if store.refreshMinutes == 0 {
                            Text("Live")
                                .font(.system(size: 12))
                                .foregroundStyle(t.muted)
                        } else if let last = store.lastRefresh {
                            Text("Updated \(Format.shortClock(last))")
                                .font(.system(size: 12).monospacedDigit())
                                .foregroundStyle(t.muted)
                        } else {
                            Text("Checking…")
                                .font(.system(size: 12))
                                .foregroundStyle(t.muted)
                        }
                    }
                } else {
                    Text(currentView == .addAccount ? "Add Account" : "Settings")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(t.fg)
                }
            }

            Spacer()

            Group {
                if currentView == .dashboard {
                    Button {
                        store.refresh(force: true)
                    } label: {
                        Group {
                            if store.isRefreshing {
                                ProgressView().controlSize(.mini)
                            } else {
                                Image(systemName: "arrow.clockwise")
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(t.muted)
                            }
                        }
                        .frame(width: 22, height: 22)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    // A background check doesn't block a manual Refresh: it is queued right after.
                    .disabled(store.isManualRefreshActive)
                    .help("Refresh now")
                    .keyboardShortcut("r")
                } else {
                    Color.clear.frame(width: 22, height: 22)
                }
            }
        }
        .frame(height: 22)
    }

    // MARK: - Top Capsule Segmented Tabs (matchedGeometryEffect slide)

    private func tabSwitcher(_ t: PanelTheme) -> some View {
        HStack(spacing: 2) {
            ForEach(PanelTab.allCases) { tab in
                let active = store.panelTab == tab
                Button {
                    withAnimation(tabCurve) {
                        showPinPicker = false
                        store.panelTab = tab
                    }
                } label: {
                    Text(tab.label)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(active ? t.fg : t.muted)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 5)
                        .background {
                            if active {
                                Capsule()
                                    .fill(t.tabActive)
                                    .shadow(color: .black.opacity(0.16), radius: 2, y: 1)
                                    .matchedGeometryEffect(id: "panelActiveTab", in: tabNamespace)
                            }
                        }
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(3)
        .background(Capsule().fill(t.tabTrack))
    }

    // MARK: - All Usage View

    @ViewBuilder
    private func allUsageView(_ t: PanelTheme, now: Date) -> some View {
        let visibleAccounts = store.activeAccounts
        if visibleAccounts.isEmpty {
            Text("No active accounts. Open ⋮ Settings or + to connect a CLI.")
                .font(.system(size: 12))
                .foregroundStyle(t.muted)
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 24)
        } else {
            VStack(spacing: 10) {
                ForEach(Provider.allCases) { provider in
                    let provAccounts = store.activeAccounts(for: provider)
                    let hasMultiple = provAccounts.count > 1
                    ForEach(provAccounts) { account in
                        AccountSectionCard(
                            provider: provider,
                            account: account,
                            hasMultipleAccounts: hasMultiple,
                            report: store.report(for: account),
                            store: store,
                            theme: store.isAccountOut(account) ? t.monochrome() : t,
                            now: now
                        )
                    }
                }
            }
        }
    }

    // MARK: - Priority View

    private struct ResetItem: Identifiable {
        let id: String
        let provider: Provider
        let accountLabel: String?
        let window: UsageWindow
    }

    @ViewBuilder
    private func priorityView(_ t: PanelTheme, now: Date) -> some View {
        let active = store.activeAccounts
        let pinned = store.pinnedAccounts
        let availablePinned = pinned.filter { !store.isAccountOut($0) }
        let depletedPinned = pinned.filter { store.isAccountOut($0) }
        let depletedPinnedIds = Set(depletedPinned.map(\.id))

        let resets: [ResetItem] = Provider.allCases.flatMap { provider -> [ResetItem] in
            store.activeAccounts(for: provider).flatMap { acc -> [ResetItem] in
                guard !depletedPinnedIds.contains(acc.id),
                      let rep = store.report(for: acc) else { return [] }
                let trimmedLbl = acc.label.trimmingCharacters(in: .whitespaces)
                return rep.visibleWindows(showAgyThirdParty: store.showAgyThirdParty)
                    .filter { $0.usedPercent >= 99.5 }
                    .map { w in
                        ResetItem(
                            id: "\(acc.id).\(w.id)",
                            provider: provider,
                            accountLabel: trimmedLbl.isEmpty ? nil : trimmedLbl,
                            window: w
                        )
                    }
            }
        }

        VStack(alignment: .leading, spacing: 14) {
            // Section 1: Pinned (synced with Menu Bar)
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("Pinned")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(t.faint)
                    Spacer()
                    Button {
                        withAnimation(smoothCurve) {
                            showPinPicker.toggle()
                        }
                    } label: {
                        Image(systemName: showPinPicker ? "xmark" : "plus")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(t.muted)
                            .frame(width: 20, height: 20)
                            .background(Circle().fill(t.chip).overlay(Circle().stroke(t.cardBorder, lineWidth: 1)))
                    }
                    .buttonStyle(.plain)
                    .help(showPinPicker ? "Close pin picker" : "Pin/unpin providers for Priority & Menu Bar")
                }

                if showPinPicker {
                    Group {
                        if active.isEmpty {
                            Text("No active providers to pin.")
                                .font(.system(size: 11))
                                .foregroundStyle(t.muted)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 8)
                                .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(t.card).overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).stroke(t.cardBorder, lineWidth: 1)))
                        } else {
                            VStack(spacing: 4) {
                                ForEach(active) { acc in
                                    let isSel = store.isPinned(acc)
                                    let showLabel = store.showAccountLabels && !acc.label.trimmingCharacters(in: .whitespaces).isEmpty
                                    Button {
                                        withAnimation(smoothCurve) {
                                            if isSel {
                                                store.unpinAccount(acc)
                                            } else {
                                                store.pinAccount(acc)
                                            }
                                        }
                                    } label: {
                                        HStack(spacing: 8) {
                                            UnboxedProviderIcon(provider: acc.provider, size: 14, muted: !isSel)
                                            Text(acc.provider.displayName)
                                                .font(.system(size: 12, weight: .semibold))
                                                .foregroundStyle(isSel ? t.providerNameColor(acc.provider) : t.muted)
                                            if showLabel {
                                                Text("· \(acc.label)")
                                                    .font(.system(size: 11))
                                                    .foregroundStyle(isSel ? t.muted : t.faint)
                                            }
                                            Spacer()
                                            Image(systemName: isSel ? "checkmark.circle.fill" : "plus.circle")
                                                .font(.system(size: 13))
                                                .foregroundStyle(isSel ? t.accent : t.faint)
                                        }
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 6)
                                        .opacity(isSel ? 1.0 : 0.65)
                                        .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                            .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(t.card).overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).stroke(t.cardBorder, lineWidth: 1)))
                        }
                    }
                    .transition(.opacity)
                }

                if pinned.isEmpty {
                    Text("No pinned providers. Tap + to show providers here and in the menu bar.")
                        .font(.system(size: 11.5))
                        .foregroundStyle(t.muted)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.vertical, 8)
                } else if availablePinned.isEmpty {
                    Text("All pinned providers are waiting to reset.")
                        .font(.system(size: 11.5))
                        .foregroundStyle(t.muted)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.vertical, 6)
                } else {
                    PinnedReorderList(
                        accounts: availablePinned,
                        onMove: { movingId, targetId in
                            store.movePinnedAccount(id: movingId, toPositionOf: targetId)
                        }
                    ) { acc, isDragging, dragGesture in
                        pinnedRow(acc, theme: t, now: now, showDragGrip: true, isDragging: isDragging, dragGesture: dragGesture)
                    }
                }
            }

            // Section 2: Resets (used-up pinned accounts moved below + remaining depleted models)
            if !depletedPinned.isEmpty || !resets.isEmpty {
                VStack(alignment: .leading, spacing: 5) {
                    Text("Resets")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(t.faint)
                    ForEach(depletedPinned) { acc in
                        pinnedRow(acc, theme: t, now: now, showDragGrip: false)
                    }
                    ForEach(resets) { item in
                        priorityResetRow(item, theme: t, now: now)
                    }
                }
            }
        }
        .padding(.horizontal, 2)
        .padding(.vertical, 2)
    }

    private func pinnedRow(
        _ acc: ConnectedAccount,
        theme baseTheme: PanelTheme,
        now: Date,
        showDragGrip: Bool = true,
        isDragging: Bool = false,
        dragGesture: AnyGesture<Void>? = nil
    ) -> some View {
        let isOut = store.isAccountOut(acc)
        let disconnected = store.isDisconnected(acc)
        let t = isOut || disconnected ? baseTheme.monochrome() : baseTheme
        let rep = store.report(for: acc)
        let showAccLabel = store.showAccountLabels && !acc.label.trimmingCharacters(in: .whitespaces).isEmpty

        // Leads with the weekly limit; without one, the session, labelled as the session.
        let headline = rep?.priorityHeadline
        let weekly = headline?.window
        let session = rep?.sessionWindow(showAgyThirdParty: store.showAgyThirdParty)

        let weekRem = weekly.map { max(0.0, min(100.0, 100.0 - $0.usedPercent)) } ?? 100.0
        let sessionUsed = session?.usedPercent
        let sessionRem = sessionUsed.map { max(0.0, min(100.0, 100.0 - $0)) }
        let sessionIsUsedUp = store.effectiveSessionDepletion(for: acc.id, session: session, now: now).isDepleted

        let banked = rep?.displayedBankedResets(now: now).first
        let bankedDays = banked?.expiresAt.map { max(0, Int(ceil($0.timeIntervalSince(now) / 86_400))) }
        let bankedUrgent = banked?.expiresAt.map { $0.timeIntervalSince(now) < 5 * 86_400 || (banked?.expiresSoon(now: now) ?? false) } ?? false

        return HStack(spacing: 10) {
            Group {
                CircularGaugeView(
                    provider: acc.provider,
                    remainingPercent: weekRem,
                    strokeColor: t.accent,
                    trackColor: t.track,
                    iconColor: t.fg.opacity(0.88)
                )

                VStack(alignment: .leading, spacing: 1.5) {
                    HStack(spacing: 4) {
                        Text(headline?.title ?? "Weekly")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(t.fg)
                        if let wr = weekly?.resetsAt {
                            Text("·")
                                .font(.system(size: 11.5))
                                .foregroundStyle(t.faint)
                            Text(Format.resetDateShort(wr))
                                .font(.system(size: 11).monospacedDigit())
                                .foregroundStyle(t.muted)
                        }
                    }
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)

                    HStack(spacing: 4) {
                        if let weekly {
                            let weekUsed = max(0.0, min(100.0, weekly.usedPercent))
                            let weekPct = Int((store.showRemaining ? (100.0 - weekUsed) : weekUsed).rounded())
                            Text("\(weekPct)%")
                                .font(.system(size: 11, weight: .medium).monospacedDigit())
                                .foregroundStyle(t.providerNameColor(acc.provider))
                                .fixedSize(horizontal: true, vertical: false)
                            Text("·")
                                .font(.system(size: 11))
                                .foregroundStyle(t.faint)
                                .fixedSize(horizontal: true, vertical: false)
                        }
                        Text(acc.provider.displayName)
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(t.providerNameColor(acc.provider))
                            .fixedSize(horizontal: true, vertical: false)
                        if showAccLabel {
                            Text("·")
                                .font(.system(size: 11))
                                .foregroundStyle(t.faint)
                                .fixedSize(horizontal: true, vertical: false)
                            Text(acc.label)
                                .font(.system(size: 11))
                                .foregroundStyle(t.muted)
                                .lineLimit(1)
                                .truncationMode(.tail)
                        }
                        if let bankedDays {
                            let resetColor = bankedUrgent ? t.red : t.muted
                            Text("·")
                                .font(.system(size: 11))
                                .foregroundStyle(t.faint)
                                .fixedSize(horizontal: true, vertical: false)
                            HStack(spacing: 3) {
                                Image(systemName: "arrow.counterclockwise")
                                    .font(.system(size: 10, weight: .semibold))
                                    .foregroundStyle(resetColor)
                                Text("\(bankedDays)d")
                                    .font(.system(size: 11, weight: bankedUrgent ? .semibold : .regular).monospacedDigit())
                                    .foregroundStyle(resetColor)
                            }
                            .fixedSize(horizontal: true, vertical: false)
                        }
                    }
                    .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .layoutPriority(1)
            }
            .opacity(disconnected ? 0.5 : 1)

            if disconnected {
                ReconnectButton(theme: baseTheme, compact: true, help: reconnectHelp(acc, rep)) {
                    store.reconnectAccount(acc)
                }
            } else {
                VStack(alignment: .trailing, spacing: 1.5) {
                    if let session, let rem = sessionRem, let used = sessionUsed {
                        let pctShown = Int((store.showRemaining ? rem : used).rounded())
                        Text("\(pctShown)% \(store.showRemaining ? "left" : "used")")
                            .font(.system(size: 12.5, weight: .medium).monospacedDigit())
                            .foregroundStyle(sessionIsUsedUp ? t.red : t.fg)
                        Text(formattedReset(session, now: now, isUsedUp: sessionIsUsedUp))
                            .font(.system(size: 11).monospacedDigit())
                            .foregroundStyle(sessionIsUsedUp ? t.red : t.muted)
                    } else {
                        Text(rep == nil ? "…" : "—")
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(t.muted)
                        Text("No session")
                            .font(.system(size: 11))
                            .foregroundStyle(t.faint)
                    }
                }
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
            }

            if showDragGrip {
                let grip = DragGripIcon(color: isDragging ? t.accent : t.faint)
                    .frame(width: 18, height: 22)
                    .contentShape(Rectangle())
                    .help("Drag up or down to reorder")
                if let dragGesture {
                    grip.gesture(dragGesture)
                } else {
                    grip
                }
            }
        }
        .padding(.vertical, 4)
        .padding(.horizontal, 4)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(isDragging ? t.card : Color.clear)
        )
        .opacity(isOut && !disconnected ? 0.6 : 1)
        .help(disconnected ? "" : (isOut ? "\(acc.provider.displayName) is used up" : ""))
    }

    private func priorityResetRow(_ item: ResetItem, theme t: PanelTheme, now: Date) -> some View {
        let resetStr = formattedReset(item.window, now: now, isUsedUp: true)
        return HStack(spacing: 9) {
            MonochromeGlyphView(provider: item.provider, size: 14, color: t.muted)
                .frame(width: 28, height: 22)
            Text(compactWindowLabel(item.window.title))
                .font(.system(size: 12.5))
                .foregroundStyle(t.fg)
                .lineLimit(1)
            HStack(spacing: 4) {
                Text(item.provider.displayName)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(t.providerNameColor(item.provider))
                if let lbl = item.accountLabel, store.showAccountLabels {
                    Text("· \(lbl)")
                        .font(.system(size: 11.5))
                        .foregroundStyle(t.muted)
                }
            }
            Spacer()
            Text(resetStr)
                .font(.system(size: 11.5).monospacedDigit())
                .foregroundStyle(t.muted)
        }
        .padding(.vertical, 3)
        .opacity(0.76)
    }

    private func formattedReset(_ window: UsageWindow, now: Date, isUsedUp: Bool) -> String {
        guard let resets = window.resetsAt else {
            return window.usedPercent < 0.5 ? "Full" : "—"
        }
        if resets <= now { return "Now" }
        let approx = window.resetIsEstimate ? "~" : ""
        if isUsedUp {
            let core = store.depletedTimeMode == .remaining
                ? Format.countdown(to: resets, now: now)
                : Format.shortClock(resets, now: now)
            return approx + core
        }
        let core = store.panelResetClock
            ? Format.shortClock(resets, now: now)
            : Format.countdown(to: resets, now: now)
        return approx + core
    }

    // MARK: - Footer

    private func panelFooter(_ t: PanelTheme) -> some View {
        HStack {
            QuitCircleButton(theme: t)
            Spacer()
            HStack(spacing: 6) {
                Button {
                    withAnimation(smoothCurve) {
                        addStep = .choose
                        currentView = .addAccount
                    }
                } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(t.muted)
                        .frame(width: 28, height: 28)
                        .background(Circle().fill(t.card).overlay(Circle().stroke(t.cardBorder, lineWidth: 1)))
                }
                .buttonStyle(.plain)
                .help("Add Account via CLI")

                Button {
                    if store.hiderEnabled {
                        store.toggleHiddenIcons()
                    } else {
                        store.setHiderEnabled(true)
                    }
                } label: {
                    Image(systemName: store.iconsHidden ? "chevron.compact.left" : "chevron.compact.right")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(store.hiderEnabled ? t.muted : t.faint)
                        .frame(width: 28, height: 28)
                        .background(Circle().fill(t.card).overlay(Circle().stroke(t.cardBorder, lineWidth: 1)))
                }
                .buttonStyle(.plain)
                .help(store.hiderEnabled ? (store.iconsHidden ? "Show hidden menu bar icons" : "Hide menu bar icons") : "Enable menu bar icon hider")

                Button {
                    withAnimation(smoothCurve) {
                        editingAccountId = nil
                        renameError = nil
                        pendingDeleteAccountId = nil
                        currentView = (currentView == .settings ? .dashboard : .settings)
                    }
                } label: {
                    Image(systemName: "ellipsis")
                        .rotationEffect(.degrees(90))
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(currentView == .settings ? t.fg : t.muted)
                        .frame(width: 28, height: 28)
                        .background(Circle().fill(currentView == .settings ? t.tabActive : t.card).overlay(Circle().stroke(t.cardBorder, lineWidth: 1)))
                }
                .buttonStyle(.plain)
                .help(currentView == .settings ? "Back to Usage" : "Settings")
            }
        }
        .padding(.top, 2)
    }

    // MARK: - OpenUsage-Style 2-Step Add Account View

    @ViewBuilder
    private func addAccountView(_ t: PanelTheme) -> some View {
        if addStep == .choose {
            let installed = installedProviders
            VStack(spacing: 14) {
                VStack(spacing: 4) {
                    Text("Add Account")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(t.fg)
                    Text("Choose an installed CLI provider to sign in to.")
                        .font(.system(size: 12))
                        .foregroundStyle(t.muted)
                        .multilineTextAlignment(.center)
                }
                .padding(.top, 6)

                if installed.isEmpty {
                    Text("No supported CLIs detected on this Mac.")
                        .font(.system(size: 12))
                        .foregroundStyle(t.muted)
                        .frame(maxWidth: .infinity)
                        .padding(18)
                        .background(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(t.card)
                                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(t.cardBorder, lineWidth: 1))
                        )
                } else {
                    VStack(spacing: 0) {
                        ForEach(Array(installed.enumerated()), id: \.element.id) { idx, prov in
                            if idx > 0 {
                                Rectangle().fill(t.divider).frame(height: 1)
                            }
                            Button {
                                addProvider = prov
                                let presets = ["Personal", "Work", "Client", "Team"]
                                addLabel = presets.first(where: { !store.isLabelUsed($0, for: prov) }) ?? ""
                                withAnimation(smoothCurve) {
                                    addStep = .configure
                                }
                            } label: {
                                HStack(spacing: 10) {
                                    UnboxedProviderIcon(provider: prov, size: 18)
                                    Text(prov.displayName)
                                        .font(.system(size: 13, weight: .semibold))
                                        .foregroundStyle(t.providerNameColor(prov))
                                    Spacer()
                                    Text(prov.cliBinaryName)
                                        .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                                        .foregroundStyle(t.muted)
                                    Image(systemName: "chevron.right")
                                        .font(.system(size: 11, weight: .semibold))
                                        .foregroundStyle(t.faint)
                                }
                                .padding(.horizontal, 12)
                                .padding(.vertical, 10)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .background(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(t.card)
                            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(t.cardBorder, lineWidth: 1))
                    )
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                }

                HStack {
                    Spacer()
                    Button {
                        withAnimation(smoothCurve) {
                            currentView = .dashboard
                        }
                    } label: {
                        Text("Cancel")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(t.fg)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 6)
                            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(t.card).overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).stroke(t.cardBorder, lineWidth: 1)))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 2)
            .onAppear {
                installedProviders = Provider.allCases.filter { $0.isCLIInstalled() }
            }
        } else {
            let presets = ["Personal", "Work", "Client", "Team"]
            let trimmed = addLabel.trimmingCharacters(in: .whitespacesAndNewlines)
            let isDup = !trimmed.isEmpty && store.isLabelUsed(trimmed, for: addProvider)
            let isValid = !trimmed.isEmpty && !isDup
            let cmd = UsageStore.cliLoginCommand(provider: addProvider, label: trimmed.isEmpty ? "work" : trimmed).command

            VStack(spacing: 12) {
                VStack(spacing: 6) {
                    UnboxedProviderIcon(provider: addProvider, size: 26)
                    Text("Add \(addProvider.displayName)")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(t.providerNameColor(addProvider))
                    Text("Opens the `\(addProvider.cliBinaryName)` CLI in its own isolated config directory.")
                        .font(.system(size: 11.5))
                        .foregroundStyle(t.muted)
                        .multilineTextAlignment(.center)
                }
                .padding(.top, 4)

                groupedCard(t, spacing: 9) {
                    HStack {
                        Text("Preset")
                            .font(.system(size: 11))
                            .foregroundStyle(t.muted)
                        Spacer()
                        HStack(spacing: 2) {
                            ForEach(presets, id: \.self) { preset in
                                let taken = store.isLabelUsed(preset, for: addProvider)
                                let active = trimmed.caseInsensitiveCompare(preset) == .orderedSame
                                Button {
                                    if !taken { addLabel = preset }
                                } label: {
                                    Text(preset)
                                        .font(.system(size: 10.5, weight: .medium))
                                        .foregroundStyle(taken ? t.faint : (active ? t.segActiveFg : t.muted))
                                        .padding(.horizontal, 7)
                                        .padding(.vertical, 4)
                                        .background(
                                            RoundedRectangle(cornerRadius: 5, style: .continuous)
                                                .fill(active ? t.segActiveBg : Color.clear)
                                        )
                                }
                                .buttonStyle(.plain)
                                .disabled(taken)
                                .opacity(taken ? 0.4 : 1)
                            }
                        }
                        .padding(2)
                        .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(t.segBg))
                    }

                    HStack(spacing: 8) {
                        Text("Unique label")
                            .font(.system(size: 11))
                            .foregroundStyle(t.muted)
                        Spacer()
                        TextField("Enter unique label…", text: $addLabel)
                            .textFieldStyle(.plain)
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(t.fg)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 6)
                            .frame(maxWidth: 190)
                            .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(t.codeBg).overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).stroke(t.cardBorder, lineWidth: 1)))
                    }

                    if isDup {
                        Text("“\(trimmed)” is already used for \(addProvider.displayName). Labels must be unique.")
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(t.red)
                    }

                    Text("$ \(cmd)")
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(t.fg)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 8)
                        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(t.codeBg))
                        .textSelection(.enabled)
                }

                Button {
                    store.launchCLILogin(provider: addProvider, label: trimmed)
                    withAnimation(smoothCurve) {
                        addStep = .choose
                        currentView = .dashboard
                    }
                } label: {
                    Text("Open CLI to Sign In")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 9)
                        .background(Capsule().fill(t.accent))
                }
                .buttonStyle(.plain)
                .disabled(!isValid)
                .opacity(isValid ? 1 : 0.42)
            }
            .padding(.horizontal, 2)
        }
    }

    // MARK: - Settings View

    private func settingsView(_ t: PanelTheme) -> some View {
        // Refresh starts from 30m -> 15m -> 5m -> 3m -> 1m -> Live
        let refreshStops: [(Int, String)] = [(30, "30m"), (15, "15m"), (5, "5m"), (3, "3m"), (1, "1m"), (0, "Live")]
        let rehideStops: [(Int, String)] = [(10, "10s"), (15, "15s"), (30, "30s"), (0, "Never")]

        return VStack(alignment: .leading, spacing: 10) {
            // Block 1: Refresh — no box around, single aligned horizontal row
            HStack(spacing: 10) {
                Text("Refresh")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(t.fg)

                CompactAppleSlider(
                    labels: refreshStops.map(\.1),
                    selection: Binding(
                        get: { refreshStopIndex(store.refreshMinutes) },
                        set: { idx in store.refreshMinutes = refreshStops[idx].0 }
                    ),
                    theme: t,
                    valueWidth: 42
                )
            }
            .padding(.horizontal, 4)
            .padding(.vertical, 2)

            // Block 2: Connected CLIs + Multi-account on top row + Hide + 5h + Delete w/ confirmation
            groupedCard(t, spacing: 8) {
                HStack(spacing: 8) {
                    Text("CONNECTED CLIS")
                        .font(.system(size: 10.5, weight: .semibold))
                        .tracking(0.5)
                        .foregroundStyle(t.faint)
                    Spacer()
                    Text("Multi-account")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(t.faint)
                    Toggle("", isOn: $store.multiAccountEnabled)
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .controlSize(.mini)
                        .tint(t.accent)
                }

                Rectangle().fill(t.divider).frame(height: 1)

                if store.accounts.isEmpty {
                    Text("No connected CLI profiles.")
                        .font(.system(size: 11.5))
                        .foregroundStyle(t.muted)
                } else {
                    VStack(spacing: 7) {
                        ForEach(store.accounts) { account in
                            connectedCLIRow(account, theme: t)
                            if editingExpiryAccountId == account.id {
                                subscriptionExpiryEditor(account, theme: t)
                                    .transition(.opacity)
                            }
                        }
                    }
                }

                if let renameError {
                    Text(renameError)
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(t.red)
                }

                let removedDefaults = Provider.allCases.filter { store.isDefaultRemoved(for: $0) }
                if !removedDefaults.isEmpty {
                    HStack(spacing: 6) {
                        Text("Restore default:")
                            .font(.system(size: 10.5))
                            .foregroundStyle(t.muted)
                        ForEach(removedDefaults) { prov in
                            Button {
                                store.restoreDefaultAccount(for: prov)
                            } label: {
                                Text(prov.displayName)
                                    .font(.system(size: 10.5, weight: .medium))
                                    .foregroundStyle(t.accent)
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 2)
                                    .background(Capsule().fill(t.accent.opacity(0.14)))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.top, 2)
                }
            }

            // Block 3: Display & Menu bar (Expandable)
            groupedCard(t, spacing: 9) {
                HStack {
                    Text("Appearance")
                        .font(.system(size: 12))
                        .foregroundStyle(t.fg)
                    Spacer()
                    panelSegmented(
                        options: AppearanceMode.allCases.map { ($0, $0.label) },
                        selection: $store.appearanceMode,
                        theme: t
                    )
                }

                settingsToggleRow(store.showRemaining ? "Show % remaining" : "Show % used", isOn: $store.showRemaining, theme: t)

                settingsToggleRow(
                    store.hiderEnabled ? "Show hidden icons" : "Hide other icons",
                    isOn: Binding(get: { store.hiderEnabled }, set: { store.setHiderEnabled($0) }),
                    theme: t
                )

                if store.hiderEnabled {
                    HStack(spacing: 10) {
                        Text("Hide again after")
                            .font(.system(size: 12))
                            .foregroundStyle(t.muted)

                        CompactAppleSlider(
                            labels: rehideStops.map(\.1),
                            selection: Binding(
                                get: { rehideStops.firstIndex(where: { $0.0 == store.rehideSeconds }) ?? 1 },
                                set: { idx in store.rehideSeconds = rehideStops[idx].0 }
                            ),
                            theme: t,
                            valueWidth: 38
                        )
                    }
                    .transition(.opacity)
                }

                settingsToggleRow(
                    "Launch at login",
                    isOn: Binding(
                        get: { launchAtLoginState },
                        set: { newValue in
                            launchAtLoginState = newValue
                            store.launchAtLogin = newValue
                            launchAtLoginState = store.launchAtLogin
                        }
                    ),
                    theme: t
                )

                if showMoreSettings {
                    VStack(alignment: .leading, spacing: 9) {
                        Rectangle().fill(t.divider).frame(height: 1)

                        settingsToggleRow("Show account labels", isOn: $store.showAccountLabels, theme: t)

                        settingsToggleRow("Show subscription expiry", isOn: $store.showSubscriptionDates, theme: t)

                        HStack {
                            Text("0% reset shows")
                                .font(.system(size: 12))
                                .foregroundStyle(t.fg)
                            Spacer()
                            panelSegmented(
                                options: DepletedTimeMode.allCases.map { ($0, $0.label) },
                                selection: $store.depletedTimeMode,
                                theme: t
                            )
                        }

                        HStack {
                            Text("Menu bar style")
                                .font(.system(size: 12))
                                .foregroundStyle(t.fg)
                            Spacer()
                            panelSegmented(
                                options: [MenuBarStyle.perAgent, .highest].map { ($0, $0.shortLabel) },
                                selection: $store.menuBarStyle,
                                theme: t
                            )
                        }
                    }
                    .clipped()
                    .transition(.opacity)
                }

                Rectangle().fill(t.divider).frame(height: 1)

                Button {
                    withAnimation(smoothCurve) {
                        showMoreSettings.toggle()
                    }
                } label: {
                    HStack {
                        Spacer()
                        Image(systemName: "chevron.down")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(t.muted)
                            .rotationEffect(.degrees(showMoreSettings ? 180 : 0))
                            .animation(smoothCurve, value: showMoreSettings)
                        Spacer()
                    }
                    .padding(.vertical, 2)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(showMoreSettings ? "Show fewer settings" : "Show more settings")
            }
        }
    }

    private func connectedCLIRow(_ account: ConnectedAccount, theme t: PanelTheme) -> some View {
        let isHidden = store.isAccountHidden(account)
        let isAuto = !isHidden && store.autoStarts(account)
        let isEditing = editingAccountId == account.id
        let isConfirmingDelete = pendingDeleteAccountId == account.id

        return HStack(spacing: 8) {
            UnboxedProviderIcon(provider: account.provider, size: 15, muted: isHidden)
                .opacity(isHidden ? 0.5 : 1)

            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 4) {
                    Text(account.provider.displayName)
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(isHidden ? t.muted : t.providerNameColor(account.provider))

                    Text("·")
                        .font(.system(size: 11))
                        .foregroundStyle(t.faint)

                    let hasDistinctLabel = !account.isDefault || account.label.caseInsensitiveCompare("Default") != .orderedSame
                    if account.isDefault && !hasDistinctLabel && !isEditing {
                        Text("Default")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(isHidden ? t.muted : t.muted)
                            .contentShape(Rectangle())
                            .onTapGesture(count: 2) {
                                pendingDeleteAccountId = nil
                                editingLabelText = account.label
                                editingAccountId = account.id
                                renameError = nil
                            }
                    } else {
                        Text(account.isDefault ? "Default" : "Sandboxed")
                            .font(.system(size: 11))
                            .foregroundStyle(t.muted)

                        Text("·")
                            .font(.system(size: 11))
                            .foregroundStyle(t.faint)

                        if isEditing {
                            TextField("Label", text: $editingLabelText)
                                .textFieldStyle(.plain)
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundStyle(t.fg)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .frame(width: 82)
                                .background(
                                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                                        .fill(t.codeBg)
                                        .overlay(RoundedRectangle(cornerRadius: 4, style: .continuous).stroke(t.accent, lineWidth: 1))
                                )
                                .onSubmit {
                                    commitRename(account)
                                }
                                .onExitCommand {
                                    editingAccountId = nil
                                    renameError = nil
                                }
                        } else {
                            Text(account.label)
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundStyle(isHidden ? t.muted : t.fg)
                                .contentShape(Rectangle())
                                .onTapGesture(count: 2) {
                                    pendingDeleteAccountId = nil
                                    editingLabelText = account.label
                                    editingAccountId = account.id
                                    renameError = nil
                                }
                        }
                    }
                }
                .opacity(isHidden ? 0.48 : 1)

                if isConfirmingDelete {
                    Text(account.isDefault ? "Remove from usage bar?" : "Delete sandbox folder permanently?")
                        .font(.system(size: 9.5, weight: .medium))
                        .foregroundStyle(t.red)
                } else {
                    Text(account.sandboxDir ?? "~/.\(account.provider.cliBinaryName)")
                        .font(.system(size: 9.5, design: .monospaced))
                        .foregroundStyle(t.faint)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .opacity(isHidden ? 0.45 : 1)
                }
            }

            Spacer(minLength: 4)

            if isConfirmingDelete {
                HStack(spacing: 5) {
                    Button {
                        withAnimation(smoothCurve) {
                            pendingDeleteAccountId = nil
                        }
                    } label: {
                        Text("Cancel")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(t.fg)
                            .padding(.horizontal, 8)
                            .frame(height: 21)
                            .background(Capsule().fill(t.chip))
                    }
                    .buttonStyle(.plain)

                    Button {
                        withAnimation(smoothCurve) {
                            if editingAccountId == account.id {
                                editingAccountId = nil
                                renameError = nil
                            }
                            pendingDeleteAccountId = nil
                            store.removeAccount(account)
                        }
                    } label: {
                        Text("Delete")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 8)
                            .frame(height: 21)
                            .background(Capsule().fill(t.red))
                    }
                    .buttonStyle(.plain)
                }
                .transition(.opacity)
            } else {
                HStack(spacing: 4) {
                    Button {
                        store.toggleAccountHidden(account)
                    } label: {
                        Image(systemName: isHidden ? "eye.slash" : "eye")
                            .font(.system(size: 11))
                            .foregroundStyle(isHidden ? t.faint : t.muted)
                            .frame(width: 22, height: 22)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(isHidden ? "Show in bar" : "Hide from bar")

                    let manualDay = store.manualSubscriptionMonthlyDay(for: account)
                    let manualExpiry = store.manualSubscriptionExpiry(for: account)
                    Button {
                        withAnimation(smoothCurve) {
                            if editingExpiryAccountId == account.id {
                                editingExpiryAccountId = nil
                            } else {
                                pendingDeleteAccountId = nil
                                openSubscriptionEditor(account)
                                editingExpiryAccountId = account.id
                            }
                        }
                    } label: {
                        Image(systemName: "calendar")
                            .font(.system(size: 10.5))
                            .foregroundStyle(manualDay != nil || manualExpiry != nil ? t.accent : t.muted)
                            .frame(width: 22, height: 22)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(manualDay.map { "Billed on day \($0) every month (set by you)" }
                          ?? manualExpiry.map { "Subscription ends \(Format.day($0)) (set by you)" }
                          ?? "Set subscription due day or date")

                    Button {
                        if !isHidden {
                            store.setAutoStart(account, !store.autoStarts(account))
                        }
                    } label: {
                        HStack(spacing: 2.5) {
                            Image(systemName: "timer")
                                .font(.system(size: 9.5, weight: .semibold))
                            Text("5h")
                                .font(.system(size: 9.5, weight: .semibold))
                        }
                        .foregroundStyle(isAuto ? t.accent : t.faint)
                        .padding(.horizontal, 6)
                        .frame(height: 20)
                        .background(
                            Capsule()
                                .fill(isAuto ? t.accent.opacity(0.18) : t.chip)
                                .overlay(Capsule().strokeBorder(isAuto ? t.accent.opacity(0.45) : .clear, lineWidth: 1))
                        )
                        .opacity(isHidden ? 0.35 : 1)
                    }
                    .buttonStyle(.plain)
                    .disabled(isHidden)
                    .help("Auto-start 5h window for \(account.provider.displayName) · \(account.label)")

                    Button {
                        withAnimation(smoothCurve) {
                            editingAccountId = nil
                            editingExpiryAccountId = nil
                            renameError = nil
                            pendingDeleteAccountId = account.id
                        }
                    } label: {
                        Image(systemName: "trash")
                            .font(.system(size: 11))
                            .foregroundStyle(t.muted)
                            .frame(width: 22, height: 22)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(account.isDefault ? "Remove default \(account.provider.displayName)" : "Remove sandboxed CLI")
                }
                .transition(.opacity)
            }
        }
    }

    /// Prepares the Settings editor from what is saved: monthly unless an exact date is set
    /// (Codex, which reads its own end date, starts on Exact when no monthly day is set).
    private func openSubscriptionEditor(_ account: ConnectedAccount) {
        let calendar = Calendar.current
        let monthly = store.manualSubscriptionMonthlyDay(for: account)
        let exact = store.manualSubscriptionExpiry(for: account)
        let effective = store.effectiveSubscriptionExpiry(for: account)?.date
        expiryDraft = exact ?? effective ?? calendar.date(byAdding: .month, value: 1, to: Date()) ?? Date()
        dueDayDraft = monthly ?? effective.map { calendar.component(.day, from: $0) } ?? calendar.component(.day, from: Date())
        if exact != nil {
            expiryEditMode = .exact
        } else if monthly != nil {
            expiryEditMode = .monthly
        } else {
            expiryEditMode = account.provider == .codex ? .exact : .monthly
        }
    }

    /// Inline row under a connected CLI: a monthly due day or an exact date; save, go back to the read date, or cancel.
    private func subscriptionExpiryEditor(_ account: ConnectedAccount, theme t: PanelTheme) -> some View {
        let hasManual = store.hasManualSubscription(for: account)
        let hasAuto = store.report(for: account)?.subscriptionExpiresAt != nil
        let close = { withAnimation(smoothCurve) { editingExpiryAccountId = nil } }

        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                panelSegmented(
                    options: [(SubscriptionEditMode.monthly, "Monthly"), (.exact, "Exact")],
                    selection: $expiryEditMode,
                    theme: t
                )
                Spacer(minLength: 4)
                EditorChip(title: "Save", filled: true, theme: t) {
                    if expiryEditMode == .monthly {
                        store.setManualSubscriptionMonthlyDay(dueDayDraft, for: account)
                    } else {
                        store.setManualSubscriptionExpiry(expiryDraft, for: account)
                    }
                    close()
                }
                .help(expiryEditMode == .monthly
                      ? "Bill on day \(dueDayDraft) every month"
                      : "Use this date for \(account.provider.displayName) · \(account.label)")
                EditorChip(title: hasAuto ? "Auto" : "Clear", enabled: hasManual, theme: t) {
                    store.clearManualSubscription(for: account)
                    close()
                }
                .help(hasAuto ? "Remove your setting and use the date read automatically" : "Remove your setting")
                EditorChip(title: "Cancel", theme: t) { close() }
            }

            HStack(spacing: 6) {
                if expiryEditMode == .monthly {
                    Text("Due day")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(t.muted)
                    DueDayStepper(day: $dueDayDraft, theme: t, now: Date())
                } else {
                    Image(systemName: "calendar")
                        .font(.system(size: 10))
                        .foregroundStyle(t.faint)
                    DatePicker("", selection: $expiryDraft, displayedComponents: .date)
                        .datePickerStyle(.compact)
                        .labelsHidden()
                        .controlSize(.small)
                        .fixedSize()
                }
            }
            .frame(height: 22)
        }
        .padding(.leading, 23)
    }

    private func commitRename(_ account: ConnectedAccount) {
        let trimmed = editingLabelText.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            editingAccountId = nil
            renameError = nil
            return
        }
        if store.renameAccount(account, to: trimmed) {
            editingAccountId = nil
            renameError = nil
        } else {
            renameError = "“\(trimmed)” is already used for \(account.provider.displayName)."
        }
    }

    private func refreshStopIndex(_ minutes: Int) -> Int {
        if minutes == 0 { return 5 }
        if minutes <= 1 { return 4 }
        if minutes <= 3 { return 3 }
        if minutes <= 9 { return 2 }
        if minutes <= 22 { return 1 }
        return 0
    }

    // MARK: - Small UI Building Blocks

    private func groupedCard<Content: View>(_ t: PanelTheme, spacing: CGFloat = 8, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: spacing) {
            content()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(t.card)
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(t.cardBorder, lineWidth: 1))
        )
    }

    private func settingsToggleRow(_ title: String, isOn: Binding<Bool>, theme t: PanelTheme) -> some View {
        HStack {
            Text(title)
                .font(.system(size: 12))
                .foregroundStyle(t.fg)
            Spacer()
            Toggle("", isOn: isOn)
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.mini)
                .tint(t.accent)
        }
    }

    private func panelSegmented<T: Hashable>(
        options: [(T, String)],
        selection: Binding<T>,
        theme t: PanelTheme
    ) -> some View {
        HStack(spacing: 2) {
            ForEach(Array(options.enumerated()), id: \.offset) { _, option in
                let active = selection.wrappedValue == option.0
                Button {
                    selection.wrappedValue = option.0
                } label: {
                    Text(option.1)
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(active ? t.segActiveFg : t.muted)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 4)
                        .background(
                            RoundedRectangle(cornerRadius: 5, style: .continuous)
                                .fill(active ? t.segActiveBg : Color.clear)
                                .shadow(color: active ? .black.opacity(0.1) : .clear, radius: 1.5, y: 1)
                        )
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(2)
        .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(t.segBg))
    }
}

// MARK: - Hover-Red Quit Circle Button

private struct QuitCircleButton: View {
    let theme: PanelTheme
    @State private var isHovered = false

    var body: some View {
        Button {
            NSApp.terminate(nil)
        } label: {
            Image(systemName: "power")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(isHovered ? theme.red : theme.muted)
                .frame(width: 28, height: 28)
                .background(
                    Circle()
                        .fill(isHovered ? theme.red.opacity(0.14) : theme.card)
                        .overlay(
                            Circle().stroke(isHovered ? theme.red.opacity(0.36) : theme.cardBorder, lineWidth: 1)
                        )
                )
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            withAnimation(.easeOut(duration: 0.16)) {
                isHovered = hovering
            }
        }
        .keyboardShortcut("q")
        .help("Quit Agent Usage Bar")
    }
}

private struct DragGripIcon: View {
    let color: Color

    var body: some View {
        VStack(spacing: 2.5) {
            ForEach(0..<3, id: \.self) { _ in
                HStack(spacing: 2.5) {
                    Circle().fill(color).frame(width: 2.5, height: 2.5)
                    Circle().fill(color).frame(width: 2.5, height: 2.5)
                }
            }
        }
    }
}

// MARK: - Smooth Drag-to-Reorder Pinned List

private struct PinnedReorderList<RowContent: View>: View {
    let accounts: [ConnectedAccount]
    let onMove: (_ movingId: String, _ targetId: String) -> Void
    @ViewBuilder let rowBuilder: (_ account: ConnectedAccount, _ isDragging: Bool, _ dragGesture: AnyGesture<Void>) -> RowContent

    @State private var draggingId: String? = nil
    @State private var dragStartIdx = 0
    @State private var dragTargetIdx = 0
    @State private var dragTranslationY: CGFloat = 0
    @State private var measuredRowStep: CGFloat = 50

    private let rowSpacing: CGFloat = 6
    private let shiftCurve = Animation.timingCurve(0.22, 1.0, 0.36, 1.0, duration: 0.20)
    private let settleCurve = Animation.timingCurve(0.22, 1.0, 0.36, 1.0, duration: 0.18)

    var body: some View {
        VStack(alignment: .leading, spacing: rowSpacing) {
            ForEach(Array(accounts.enumerated()), id: \.element.id) { idx, acc in
                let isDragging = draggingId == acc.id
                let gesture = AnyGesture(
                    DragGesture(minimumDistance: 2, coordinateSpace: .named("pinnedList"))
                        .onChanged { value in
                            if draggingId == nil {
                                draggingId = acc.id
                                dragStartIdx = idx
                                dragTargetIdx = idx
                            }
                            withTransaction(Transaction(animation: nil)) {
                                dragTranslationY = value.translation.height
                            }
                            let step = max(36, measuredRowStep)
                            let delta = Int((dragTranslationY / step).rounded())
                            let nextTarget = min(max(0, dragStartIdx + delta), accounts.count - 1)
                            if nextTarget != dragTargetIdx {
                                withAnimation(shiftCurve) {
                                    dragTargetIdx = nextTarget
                                }
                            }
                        }
                        .onEnded { _ in
                            let from = dragStartIdx
                            let to = dragTargetIdx
                            let movingId = acc.id
                            let step = max(36, measuredRowStep)
                            if from != to, accounts.indices.contains(to) {
                                let targetId = accounts[to].id
                                withTransaction(Transaction(animation: nil)) {
                                    onMove(movingId, targetId)
                                    dragStartIdx = to
                                    dragTranslationY -= CGFloat(to - from) * step
                                }
                                DispatchQueue.main.async {
                                    withAnimation(settleCurve) {
                                        dragTranslationY = 0
                                        draggingId = nil
                                    }
                                }
                            } else {
                                withAnimation(settleCurve) {
                                    dragTranslationY = 0
                                    draggingId = nil
                                }
                            }
                        }
                        .map { _ in () }
                )

                rowBuilder(acc, isDragging, gesture)
                    .background(
                        GeometryReader { geo in
                            Color.clear
                                .onAppear {
                                    if idx == 0 {
                                        measuredRowStep = geo.size.height + rowSpacing
                                    }
                                }
                                .onChange(of: geo.size.height) { _, h in
                                    if idx == 0 {
                                        measuredRowStep = h + rowSpacing
                                    }
                                }
                        }
                    )
                    .offset(y: offsetForRow(index: idx, isDragging: isDragging))
                    .zIndex(isDragging ? 10 : 0)
                    .animation(isDragging ? nil : shiftCurve, value: dragTargetIdx)
            }
        }
        .coordinateSpace(name: "pinnedList")
    }

    private func offsetForRow(index idx: Int, isDragging: Bool) -> CGFloat {
        if isDragging { return dragTranslationY }
        guard draggingId != nil else { return 0 }
        let step = max(36, measuredRowStep)
        if dragStartIdx < dragTargetIdx && idx > dragStartIdx && idx <= dragTargetIdx {
            return -step
        }
        if dragStartIdx > dragTargetIdx && idx >= dragTargetIdx && idx < dragStartIdx {
            return step
        }
        return 0
    }
}

// MARK: - Compact Apple-Style Discrete Slider (continuous smooth drag + snap, ticks below track)

private struct CompactAppleSlider: View {
    let labels: [String]
    @Binding var selection: Int
    let theme: PanelTheme
    var valueWidth: CGFloat = 42

    @State private var dragFrac: CGFloat? = nil
    @State private var dragStartIdx = 0
    @State private var lastDragX: CGFloat? = nil
    @State private var lastDragDir = 0
    @State private var didDragMove = false

    private let thumbSize: CGFloat = 14
    private let edgeInset: CGFloat = 7
    private let snapCurve = Animation.timingCurve(0.22, 1.0, 0.36, 1.0, duration: 0.22)

    var body: some View {
        let safeCount = max(2, labels.count)
        let clampedIdx = min(max(0, selection), safeCount - 1)
        let liveIdx: Int = {
            guard let dragFrac else { return clampedIdx }
            return min(max(0, Int((dragFrac * CGFloat(safeCount - 1)).rounded())), safeCount - 1)
        }()

        HStack(spacing: 10) {
            GeometryReader { geo in
                let w = geo.size.width
                let usableW = max(1, w - edgeInset * 2)
                let stepW = usableW / CGFloat(safeCount - 1)
                let displayFrac = dragFrac ?? (CGFloat(clampedIdx) / CGFloat(safeCount - 1))
                let activeX = edgeInset + displayFrac * usableW
                let fillW = max(5, displayFrac * usableW)

                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(theme.track)
                        .frame(width: usableW, height: 5)
                        .position(x: edgeInset + usableW / 2, y: thumbSize / 2)

                    // Graduation ticks under the track (one per stop, no labels).
                    ForEach(0..<safeCount, id: \.self) { i in
                        RoundedRectangle(cornerRadius: 0.75)
                            .fill(theme.faint.opacity(0.75))
                            .frame(width: 1.5, height: 4)
                            .position(x: edgeInset + CGFloat(i) * stepW, y: thumbSize / 2 + 7)
                    }

                    Capsule()
                        .fill(theme.accent)
                        .frame(width: fillW, height: 5)
                        .position(x: edgeInset + fillW / 2, y: thumbSize / 2)

                    Circle()
                        .fill(Color.white)
                        .frame(width: thumbSize, height: thumbSize)
                        .shadow(color: .black.opacity(0.28), radius: 2, y: 1)
                        .position(x: activeX, y: thumbSize / 2)
                }
                .frame(width: w, height: thumbSize)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0, coordinateSpace: .local)
                        .onChanged { value in
                            if lastDragX == nil {
                                dragStartIdx = clampedIdx
                                lastDragX = value.location.x
                            }
                            if abs(value.translation.width) > 3 {
                                didDragMove = true
                            }
                            let x = value.location.x
                            if let prev = lastDragX, abs(x - prev) > 1.5 {
                                lastDragDir = x > prev ? 1 : -1
                                lastDragX = x
                            }
                            let f = max(0, min(1, (x - edgeInset) / usableW))
                            withTransaction(Transaction(animation: nil)) {
                                dragFrac = f
                            }
                        }
                        .onEnded { value in
                            let finalFrac = didDragMove
                                ? (dragFrac ?? max(0, min(1, (value.location.x - edgeInset) / usableW)))
                                : max(0, min(1, (value.location.x - edgeInset) / usableW))
                            let exactPos = finalFrac * CGFloat(safeCount - 1)
                            var idx = Int(exactPos.rounded())
                            if didDragMove {
                                let localFrac = exactPos - floor(exactPos)
                                if lastDragDir != 0, localFrac >= 0.35, localFrac <= 0.65 {
                                    idx = lastDragDir > 0 ? Int(ceil(exactPos)) : Int(floor(exactPos))
                                } else if idx == dragStartIdx, abs(exactPos - CGFloat(dragStartIdx)) >= 0.2 {
                                    let stepDir = exactPos > CGFloat(dragStartIdx) ? 1 : -1
                                    if lastDragDir == 0 || lastDragDir == stepDir {
                                        idx = dragStartIdx + stepDir
                                    }
                                }
                            }
                            idx = min(max(0, idx), safeCount - 1)
                            didDragMove = false
                            lastDragX = nil
                            lastDragDir = 0
                            withAnimation(snapCurve) {
                                dragFrac = nil
                                selection = idx
                            }
                        }
                )
            }
            .frame(height: thumbSize)

            Text(labels.indices.contains(liveIdx) ? labels[liveIdx] : "")
                .font(.system(size: 11.5, weight: .medium).monospacedDigit())
                .foregroundStyle(theme.muted)
                .frame(width: valueWidth, alignment: .trailing)
        }
    }
}

// MARK: - Continuous Header + Body Account Card (All Usage)

private struct AccountSectionCard: View {
    let provider: Provider
    let account: ConnectedAccount
    let hasMultipleAccounts: Bool
    let report: ProviderReport?
    @ObservedObject var store: UsageStore
    let theme: PanelTheme
    let now: Date

    @State private var dueEditorOpen = false
    @State private var dueDraft = 1
    @State private var codexAutoHintActive = false
    @State private var codexHintTask: Task<Void, Never>?

    /// Claude and Antigravity bill monthly with no date this app can always read, so a hold edits the day.
    private var supportsDueDayEditor: Bool { provider == .claude || provider == .antigravity }

    var body: some View {
        // The header has no buttons, so it takes the gestures directly. The metrics body has
        // buttons (% / time toggles, the Antigravity ⌄), so its gestures sit on a layer behind
        // the content: only clicks on empty space reach them, and buttons never also toggle.
        VStack(spacing: 0) {
            headerStrip
                .contentShape(Rectangle())
                .modifier(subscriptionGestures)
            Rectangle().fill(theme.cardBorder).frame(height: 1)
            metricsBody
        }
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(theme.cardBorder, lineWidth: 1)
        )
        .onDisappear {
            codexHintTask?.cancel()
            codexHintTask = nil
            codexAutoHintActive = false
        }
        // Signed out dims its parts instead, so the Reconnect button keeps full contrast.
        .opacity(theme.mono && !disconnected ? 0.6 : 1)
    }

    private var disconnected: Bool { store.isDisconnected(account) }
    /// Colors for the usage parts: gray while signed out.
    private var usageTheme: PanelTheme { disconnected ? theme.monochrome() : theme }

    private var headerStrip: some View {
        let showAccLabel = store.showAccountLabels && !account.label.trimmingCharacters(in: .whitespaces).isEmpty
        let planText = report?.plan?.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasPlan = planText?.isEmpty == false
        let bankedList = report?.displayedBankedResets(now: now) ?? []
        let indicator = account.isDefault && store.autoStarts(account)
            ? AutoStartIndicator(store.autoStartStatus[provider])
            : nil

        // Three columns: spacers center the indicators in leftover space without starving the account/plan pill.
        return HStack(spacing: 8) {
            HStack(spacing: 7) {
                UnboxedProviderIcon(provider: provider, size: 16, muted: theme.mono || disconnected)
                    .opacity(disconnected ? 0.55 : 1)
                Text(provider.displayName)
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(disconnected ? theme.muted : theme.providerNameColor(provider))
            }
            .fixedSize()
            .layoutPriority(3)

            Spacer(minLength: 0)

            HStack(spacing: 8) {
                if let indicator, let status = store.autoStartStatus[provider] {
                    HStack(spacing: 3) {
                        switch indicator {
                        case .error:
                            Image(systemName: "exclamationmark.triangle.fill")
                                .foregroundStyle(theme.mono ? theme.muted : theme.warnStrong)
                        case .starting, .time:
                            Image(systemName: "timer")
                            if case .time(let clock) = indicator {
                                Text(clock).monospacedDigit().foregroundStyle(theme.muted)
                            } else {
                                Text("…")
                            }
                        }
                    }
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(theme.muted)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(status)
                    .help(status)
                }
                ForEach(Array(bankedList.enumerated()), id: \.offset) { _, reset in
                    if let expires = reset.expiresAt {
                        let days = max(0, Int(ceil(expires.timeIntervalSince(now) / 86_400)))
                        let urgent = expires.timeIntervalSince(now) < 5 * 86_400 || reset.expiresSoon(now: now)
                        let color = urgent ? theme.red : theme.muted
                        HStack(spacing: 3) {
                            Image(systemName: "arrow.counterclockwise")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(color)
                            Text("\(days)d")
                                .font(.system(size: 10.5, weight: urgent ? .semibold : .medium).monospacedDigit())
                                .foregroundStyle(color)
                        }
                        .help("\(reset.title) · expires \(Format.countdown(to: expires, now: now))")
                    }
                }
            }
            .fixedSize()
            .layoutPriority(2)

            Spacer(minLength: 0)

            rightPill(showAccLabel: showAccLabel, hasPlan: hasPlan, plan: planText ?? "")
                .lineLimit(1)
                .truncationMode(.tail)
                .layoutPriority(1)
        }
        .padding(.horizontal, 12)
        .padding(.top, 7)
        .padding(.bottom, 6)
        .frame(minHeight: 34)
    }

    @ViewBuilder
    private func rightPill(showAccLabel: Bool, hasPlan: Bool, plan: String) -> some View {
        if showAccLabel && hasPlan {
            HStack(spacing: 5) {
                Text(account.label)
                    .font(.system(size: 10, weight: .heavy))
                    .foregroundStyle(.white)
                RoundedRectangle(cornerRadius: 0.5)
                    .fill(Color.white.opacity(0.68))
                    .frame(width: 1, height: 9)
                Text(plan)
                    .font(.system(size: 10, weight: .heavy))
                    .foregroundStyle(.white)
                    .fixedSize()
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 2.5)
            .background(Capsule().fill(theme.accent))
        } else if hasPlan {
            Text(plan)
                .font(.system(size: 10, weight: .heavy))
                .foregroundStyle(.white)
                .padding(.horizontal, 8)
                .padding(.vertical, 2.5)
                .background(Capsule().fill(theme.accent))
        } else if showAccLabel {
            Text(account.label)
                .font(.system(size: 10, weight: .heavy))
                .foregroundStyle(.white)
                .padding(.horizontal, 8)
                .padding(.vertical, 2.5)
                .background(Capsule().fill(theme.accent))
        }
    }

    private var metricsBody: some View {
        let displayedWindows = report?.visibleWindows(showAgyThirdParty: store.showAgyThirdParty) ?? []
        let hasHiddenAgyModels = provider == .antigravity
            && (report?.windows.count ?? 0) > (report?.visibleWindows(showAgyThirdParty: false).count ?? 0)

        return VStack(alignment: .leading, spacing: 3) {
            if let report {
                if disconnected {
                    reconnectRow(report)
                }
                ForEach(displayedWindows) { window in
                    UsageMetricRow(window: window, store: store, theme: usageTheme, now: now)
                        .opacity(disconnected ? 0.5 : 1)
                        .transition(.opacity)
                }
                if dueEditorOpen {
                    dueDayEditor
                        .transition(.opacity)
                } else if store.isSubscriptionDateVisible(for: account), let subInfo = store.effectiveSubscriptionExpiry(for: account, now: now) {
                    subscriptionFooter(subInfo)
                        .opacity(disconnected ? 0.5 : 1)
                        .transition(.opacity)
                }
                ForEach(report.notes, id: \.self) { note in
                    Text(note)
                        .font(.system(size: 10.5))
                        .foregroundStyle(theme.muted)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, 2)
                }
                if let problem = report.problem, !disconnected {
                    Label(problem, systemImage: "exclamationmark.triangle")
                        .font(.system(size: 11))
                        .foregroundStyle(theme.mono ? theme.muted : theme.warnStrong)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, 2)
                }

                if hasHiddenAgyModels {
                    Rectangle().fill(theme.divider).frame(height: 1).padding(.top, 4)
                    Button {
                        withAnimation(smoothCurve) {
                            store.showAgyThirdParty.toggle()
                        }
                    } label: {
                        HStack {
                            Spacer()
                            Image(systemName: "chevron.down")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(theme.muted)
                                .rotationEffect(.degrees(store.showAgyThirdParty ? 180 : 0))
                                .animation(smoothCurve, value: store.showAgyThirdParty)
                            Spacer()
                        }
                        .padding(.top, 5)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(store.showAgyThirdParty ? "Hide Claude & GPT limits" : "Show Claude & GPT limits")
                }
            } else {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.mini)
                    Text("Checking…")
                        .font(.system(size: 11.5))
                        .foregroundStyle(theme.muted)
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.top, 8)
        .padding(.bottom, hasHiddenAgyModels ? 7 : 9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            Color.clear
                .contentShape(Rectangle())
                .modifier(subscriptionGestures)
        )
        .background(theme.card)
    }

    /// "Signed out" with a Reconnect button, at full contrast above the grayed usage.
    private func reconnectRow(_ report: ProviderReport) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "person.crop.circle.badge.exclamationmark")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(theme.warnStrong)
            Text("Signed out")
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(theme.fg)
                .lineLimit(1)
            Spacer(minLength: 6)
            ReconnectButton(theme: theme, help: reconnectHelp(account, report)) {
                store.reconnectAccount(account)
            }
        }
        .padding(.bottom, 3)
    }

    private var subscriptionGestures: SubscriptionGestures {
        SubscriptionGestures(enabled: !dueEditorOpen, onDoubleClick: toggleDates, onHold: handleHold)
    }

    /// A quiet centered line: "3 days · Dec 11". Muted red under a week, otherwise faint gray.
    private func subscriptionFooter(_ subInfo: (date: Date, isManual: Bool, isEstimate: Bool)) -> some View {
        let label = Format.subscriptionExpiryLabel(until: subInfo.date, now: now)
        let color: Color = label.isUrgent && !theme.mono
            ? Color(hex: theme.dark ? 0xc06864 : 0xb85c58).opacity(theme.dark ? 0.56 : 0.52)
            : theme.faint.opacity(theme.dark ? 0.55 : 0.58)
        let source = subInfo.isManual ? "Set by you" : (subInfo.isEstimate ? "Estimated monthly renewal · edit in Settings" : nil)
        let gestureHint = supportsDueDayEditor ? "Double-click to hide · Hold 2s to edit" : "Double-click to hide · Hold 2s for info"
        let help = ["Subscription \(label.days < 0 ? "ended" : "renews or ends") \(Format.day(subInfo.date))", source, gestureHint]
            .compactMap { $0 }
            .joined(separator: " · ")

        // This line sits in front of the body's gesture layer, so it carries its own gestures.
        let showHint = codexAutoHintActive && !supportsDueDayEditor
        return ShimmerSwapText(
            text: showHint ? "Synced automatically from Codex" : label.text,
            color: showHint ? theme.faint.opacity(theme.dark ? 0.68 : 0.65) : color
        )
            .font(.system(size: 10, weight: .medium).monospacedDigit())
            .lineLimit(1)
            .frame(maxWidth: .infinity, alignment: .center)
            .padding(.top, 3)
            .contentShape(Rectangle())
            .modifier(subscriptionGestures)
            .help(help)
    }

    /// Inline "Due day  − 4 +  → Jan 4   Save  Auto  Cancel", opened by a 2s hold.
    private var dueDayEditor: some View {
        let hasAuto = report?.subscriptionExpiresAt != nil
        let hasManual = store.hasManualSubscription(for: account)
        return HStack(spacing: 5) {
            Text("Due day")
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(theme.muted)
                .fixedSize()
            DueDayStepper(day: $dueDraft, theme: theme, now: now)
            Spacer(minLength: 2)
            EditorChip(title: "Save", filled: true, theme: theme) {
                store.setManualSubscriptionMonthlyDay(dueDraft, for: account)
                closeDueEditor()
            }
            .help("Bill on day \(dueDraft) every month")
            EditorChip(title: hasAuto ? "Auto" : "Clear", enabled: hasManual, theme: theme) {
                store.clearManualSubscription(for: account)
                closeDueEditor()
            }
            .help(hasAuto ? "Remove your day and use the one read automatically" : "Remove your day")
            EditorChip(title: "Cancel", theme: theme) {
                closeDueEditor()
            }
        }
        .padding(.top, 4)
    }

    private func toggleDates() {
        codexHintTask?.cancel()
        codexHintTask = nil
        codexAutoHintActive = false
        withAnimation(smoothCurve) { store.toggleSubscriptionDate(for: account) }
    }

    /// Hold 2s: reveal a hidden date; edit the due day on Claude / Antigravity; on Codex, briefly explain the date is automatic.
    private func handleHold() {
        guard store.isSubscriptionDateVisible(for: account) else { return toggleDates() }
        guard supportsDueDayEditor else { return showCodexAutoHint() }
        // While the card still says "Checking…" the editor has nowhere to show.
        guard report != nil else { return }
        let calendar = Calendar.current
        dueDraft = store.manualSubscriptionMonthlyDay(for: account)
            ?? store.effectiveSubscriptionExpiry(for: account, now: now).map { calendar.component(.day, from: $0.date) }
            ?? calendar.component(.day, from: now)
        withAnimation(smoothCurve) { dueEditorOpen = true }
    }

    /// Swaps the footer to "Synced automatically from Codex" for a moment, then back.
    private func showCodexAutoHint() {
        codexHintTask?.cancel()
        codexAutoHintActive = true
        codexHintTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(2.4))
            guard !Task.isCancelled else { return }
            codexAutoHintActive = false
        }
    }

    private func closeDueEditor() {
        withAnimation(smoothCurve) { dueEditorOpen = false }
    }
}

/// Text that swaps with a left-to-right white wipe. At rest it is a single plain `Text`:
/// no overlays, no timers, no animation. Only the ~0.55s swap itself draws extra layers.
private struct ShimmerSwapText: View {
    let text: String
    let color: Color

    @State private var displayedText: String
    @State private var displayedColor: Color
    @State private var nextText: String
    @State private var nextColor: Color
    @State private var wipeProgress: CGFloat = 1
    @State private var isWiping = false
    @State private var wipeGeneration = 0
    @State private var settleTask: Task<Void, Never>?

    init(text: String, color: Color) {
        self.text = text
        self.color = color
        _displayedText = State(initialValue: text)
        _displayedColor = State(initialValue: color)
        _nextText = State(initialValue: text)
        _nextColor = State(initialValue: color)
    }

    var body: some View {
        Group {
            if isWiping {
                ShimmerWipeLayer(
                    progress: wipeProgress,
                    outgoingText: displayedText, outgoingColor: displayedColor,
                    incomingText: nextText, incomingColor: nextColor
                )
            } else {
                Text(text).foregroundStyle(color)
            }
        }
        .onChange(of: text) { _, newText in startWipe(to: newText) }
        .onChange(of: color) { _, newColor in
            if !isWiping { displayedColor = newColor }
        }
        .onDisappear {
            wipeGeneration += 1
            settleTask?.cancel()
            isWiping = false
            displayedText = text
            displayedColor = color
        }
    }

    private func startWipe(to newText: String) {
        settleTask?.cancel()
        wipeGeneration += 1
        let generation = wipeGeneration
        if isWiping {
            // Interrupted mid-swap: the incoming text becomes the outgoing one.
            displayedText = nextText
            displayedColor = nextColor
        }
        nextText = newText
        nextColor = color
        // Mount the layer at 0 first; the 0 → 1 animation starts on the next run-loop turn,
        // otherwise SwiftUI coalesces both writes and mounts it already finished.
        var reset = Transaction()
        reset.disablesAnimations = true
        withTransaction(reset) {
            wipeProgress = 0
            isWiping = true
        }
        DispatchQueue.main.async {
            guard wipeGeneration == generation, isWiping else { return }
            withAnimation(.timingCurve(0.25, 0.1, 0.25, 1.0, duration: 0.55)) { wipeProgress = 1 }
        }
        settleTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(0.6))
            guard !Task.isCancelled, wipeGeneration == generation else { return }
            displayedText = nextText
            displayedColor = nextColor
            isWiping = false
        }
    }
}

/// One frame of the wipe: the old text dissolves ahead of a bright band, the new one
/// emerges behind it. SwiftUI interpolates `progress` (0 → 1) per frame.
private struct ShimmerWipeLayer: View, Animatable {
    var progress: CGFloat
    let outgoingText: String
    let outgoingColor: Color
    let incomingText: String
    let incomingColor: Color

    @Environment(\.colorScheme) private var colorScheme

    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    private static let bandWidth: CGFloat = 0.26
    private static let seam: CGFloat = 0.06
    private static let glintHalfWidth: CGFloat = 0.012

    var body: some View {
        let p = min(max(progress, 0), 1)
        // Beam center runs from just off the left edge to just off the right edge,
        // so the soft seam is fully clear of the text at both ends.
        let center = -Self.seam / 2 + p * (1 + Self.seam)
        let half = Self.bandWidth / 2
        let dark = colorScheme == .dark
        ZStack {
            // Sizes the layer to the wider of the two strings.
            Text(outgoingText).hidden()
            Text(incomingText).hidden()
        }
        .overlay {
            ZStack {
                layer(outgoingText, outgoingColor)
                    .mask(edgeMask(at: center, keepLeading: false))
                layer(incomingText, incomingColor)
                    .mask(edgeMask(at: center, keepLeading: true))
                // White flash, lit only on the glyphs that are actually visible right now.
                LinearGradient(
                    stops: gradientStops([
                        (center - half, .white.opacity(0)),
                        (center, .white.opacity(dark ? 0.95 : 1)),
                        (center + half, .white.opacity(0))
                    ]),
                    startPoint: .leading, endPoint: .trailing
                )
                .mask(
                    ZStack {
                        layer(outgoingText, .black).mask(edgeMask(at: center, keepLeading: false))
                        layer(incomingText, .black).mask(edgeMask(at: center, keepLeading: true))
                    }
                )
                .opacity(sin(Double(p) * .pi))
                // Thin glint bar riding the seam.
                LinearGradient(
                    stops: gradientStops([
                        (center - Self.glintHalfWidth * 2, .white.opacity(0)),
                        (center, .white.opacity(dark ? 0.28 : 0.7)),
                        (center + Self.glintHalfWidth * 2, .white.opacity(0))
                    ]),
                    startPoint: .leading, endPoint: .trailing
                )
                .allowsHitTesting(false)
            }
        }
    }

    private func layer(_ string: String, _ color: Color) -> some View {
        Text(string)
            .foregroundStyle(color)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// Clamps to 0...1 and keeps the locations non-decreasing.
    private func gradientStops(_ raw: [(CGFloat, Color)]) -> [Gradient.Stop] {
        var last: CGFloat = 0
        var stops = [Gradient.Stop(color: raw[0].1, location: 0)]
        for (location, color) in raw {
            let clamped = max(last, min(1, max(0, location)))
            stops.append(.init(color: color, location: clamped))
            last = clamped
        }
        stops.append(.init(color: raw[raw.count - 1].1, location: 1))
        return stops
    }

    /// Soft-edged half mask around `center`: leading half for the new text, trailing for the old.
    private func edgeMask(at center: CGFloat, keepLeading: Bool) -> some View {
        let h = Self.seam / 2
        let on = Color.black, off = Color.clear
        return LinearGradient(
            stops: gradientStops([
                (center - h, keepLeading ? on : off),
                (center + h, keepLeading ? off : on)
            ]),
            startPoint: .leading, endPoint: .trailing
        )
    }
}

/// Double-click and 2-second hold on a card. Simultaneous, so buttons inside still get
/// their normal single clicks; turned off (children only) while an inline editor is open.
private struct SubscriptionGestures: ViewModifier {
    let enabled: Bool
    let onDoubleClick: () -> Void
    let onHold: () -> Void

    func body(content: Content) -> some View {
        let mask: GestureMask = enabled ? .all : .subviews
        content
            .simultaneousGesture(TapGesture(count: 2).onEnded { onDoubleClick() }, including: mask)
            .simultaneousGesture(LongPressGesture(minimumDuration: 2.0).onEnded { _ in onHold() }, including: mask)
    }
}

/// "− 4 +  → Jan 4": a monthly billing day, wrapping 31 ↔ 1, with the next date it lands on.
private struct DueDayStepper: View {
    @Binding var day: Int
    let theme: PanelTheme
    let now: Date

    var body: some View {
        HStack(spacing: 3) {
            step("minus") { day = day <= 1 ? 31 : day - 1 }
            Text("\(day)")
                .font(.system(size: 11, weight: .semibold).monospacedDigit())
                .foregroundStyle(theme.fg)
                .frame(minWidth: 16)
            step("plus") { day = day >= 31 ? 1 : day + 1 }
            Text("→ \(Format.day(Format.nextMonthlyDueDate(dayOfMonth: day, now: now)))")
                .font(.system(size: 10, weight: .medium).monospacedDigit())
                .foregroundStyle(theme.faint)
                .lineLimit(1)
                .fixedSize()
                .padding(.leading, 2)
        }
    }

    private func step(_ symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 8.5, weight: .bold))
                .foregroundStyle(theme.muted)
                .frame(width: 18, height: 18)
                .background(Circle().fill(theme.chip))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
    }
}

/// Small capsule button used by the subscription editors.
private struct EditorChip: View {
    let title: String
    var filled = false
    var enabled = true
    let theme: PanelTheme
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 10, weight: filled ? .semibold : .medium))
                .foregroundStyle(filled ? Color.white : theme.fg)
                .padding(.horizontal, 7)
                .frame(height: 20)
                .background(Capsule().fill(filled ? theme.accent : theme.chip))
                .opacity(enabled ? 1 : 0.4)
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
    }
}

private struct UsageMetricRow: View {
    let window: UsageWindow
    @ObservedObject var store: UsageStore
    let theme: PanelTheme
    let now: Date

    var body: some View {
        let used = min(100, max(0, window.usedPercent))
        let isUsedUp = used >= 99.5
        let remaining = max(0, 100 - used)
        let fillPct = store.showRemaining ? remaining : used
        let pctShown = Int((store.showRemaining ? remaining : used).rounded())

        HStack(spacing: 8) {
            Text(compactWindowLabel(window.title))
                .font(.system(size: 12))
                .foregroundStyle(theme.fg)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(width: 96, alignment: .leading)

            GeometryReader { geo in
                let w = geo.size.width
                ZStack(alignment: .leading) {
                    Capsule().fill(theme.track)
                    if fillPct > 0 {
                        Capsule()
                            .fill(theme.barColor(used: used))
                            .frame(width: max(6, w * CGFloat(fillPct / 100)))
                    }
                }
                .animation(.timingCurve(0.22, 1.0, 0.36, 1.0, duration: 0.3), value: fillPct)
            }
            .frame(height: 7)

            Button {
                store.showRemaining.toggle()
            } label: {
                Text("\(pctShown)%")
                    .font(.system(size: 12).monospacedDigit())
                    .foregroundStyle(theme.pctColor(used: used))
                    .frame(width: 34, alignment: .trailing)
            }
            .buttonStyle(.plain)
            .help("Toggle % left / used")

            Button {
                store.panelResetClock.toggle()
            } label: {
                Text(resetText(isUsedUp: isUsedUp))
                    .font(.system(size: 11).monospacedDigit())
                    .foregroundStyle(isUsedUp ? theme.red : theme.muted)
                    .lineLimit(1)
                    .frame(width: 48, alignment: .trailing)
            }
            .buttonStyle(.plain)
            .help("Toggle countdown / clock time")
        }
        .frame(height: 22)
        .opacity(isUsedUp ? 0.68 : 1.0)
    }

    private func resetText(isUsedUp: Bool) -> String {
        if window.isDisabled { return "—" }
        guard let resets = window.resetsAt else {
            return window.usedPercent < 0.5 ? "Full" : "—"
        }
        if resets <= now { return "Now" }
        let approx = window.resetIsEstimate ? "~" : ""
        if isUsedUp {
            return approx + (store.depletedTimeMode == .remaining
                ? Format.countdown(to: resets, now: now)
                : Format.shortClock(resets, now: now))
        }
        return approx + (store.panelResetClock
            ? Format.shortClock(resets, now: now)
            : Format.countdown(to: resets, now: now))
    }
}

private struct CircularGaugeView: View {
    let provider: Provider
    let remainingPercent: Double
    let strokeColor: Color
    let trackColor: Color
    let iconColor: Color

    var body: some View {
        let fraction = max(0, min(1, remainingPercent / 100))
        ZStack {
            Circle()
                .stroke(trackColor, lineWidth: 2.5)
            if fraction > 0 {
                Circle()
                    .trim(from: 0, to: fraction)
                    .stroke(strokeColor, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .animation(.timingCurve(0.22, 1.0, 0.36, 1.0, duration: 0.3), value: fraction)
            }
            MonochromeGlyphView(provider: provider, size: 13, color: iconColor)
        }
        .frame(width: 32, height: 32)
    }
}

private struct UnboxedProviderIcon: View {
    let provider: Provider
    let size: CGFloat
    var muted: Bool = false

    @ViewBuilder
    var body: some View {
        if provider == .claude {
            if let image = AgentIcon.menuBarGlyph(.claude) {
                (muted ? Color(hex: 0x8e8e93).opacity(0.45) : Color(hex: 0xd97757))
                    .frame(width: size, height: size)
                    .mask(
                        Image(nsImage: image)
                            .renderingMode(.template)
                            .resizable()
                            .aspectRatio(contentMode: .fit)
                    )
            } else {
                Color.clear.frame(width: size, height: size)
            }
        } else {
            if let image = AgentIcon.panelColorImage(provider) {
                Image(nsImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(width: size, height: size)
                    .saturation(muted ? 0 : 1)
                    .opacity(muted ? 0.45 : 1)
            } else {
                Color.clear.frame(width: size, height: size)
            }
        }
    }
}

private struct MonochromeGlyphView: View {
    let provider: Provider
    let size: CGFloat
    let color: Color

    var body: some View {
        if let image = AgentIcon.menuBarGlyph(provider) {
            Image(nsImage: image)
                .renderingMode(.template)
                .resizable()
                .aspectRatio(contentMode: .fit)
                .foregroundStyle(color)
                .frame(width: size, height: size)
        } else {
            Color.clear.frame(width: size, height: size)
        }
    }
}

private struct AppMarkIcon: View {
    var size: CGFloat = 14

    var body: some View {
        Canvas { ctx, canvasSize in
            let s = min(canvasSize.width, canvasSize.height) / 512.0
            ctx.scaleBy(x: s, y: s)

            let ringGradient = GraphicsContext.Shading.linearGradient(
                Gradient(colors: [Color(hex: 0x34d399), Color(hex: 0x059669)]),
                startPoint: CGPoint(x: 256, y: 0),
                endPoint: CGPoint(x: 256, y: 512)
            )
            let strokeStyle = StrokeStyle(lineWidth: 62, lineCap: .round, lineJoin: .round)

            var arc1 = Path()
            arc1.addArc(
                center: CGPoint(x: 256, y: 256),
                radius: 225,
                startAngle: .radians(atan2(38.09 - 256.0, 312.03 - 256.0)),
                endAngle: .radians(atan2(199.97 - 256.0, 473.91 - 256.0)),
                clockwise: false
            )
            ctx.stroke(arc1, with: ringGradient, style: strokeStyle)

            var arc2 = Path()
            arc2.addArc(
                center: CGPoint(x: 256, y: 256),
                radius: 225,
                startAngle: .radians(atan2(312.03 - 256.0, 473.91 - 256.0)),
                endAngle: .radians(atan2(38.09 - 256.0, 199.97 - 256.0)),
                clockwise: false
            )
            ctx.stroke(arc2, with: ringGradient, style: strokeStyle)

            ctx.translateBy(x: 256, y: 256)
            ctx.rotate(by: .degrees(18))
            ctx.scaleBy(x: 13.635, y: 13.635)
            ctx.translateBy(x: -16.0, y: -18.5)

            var pupil = Path()
            pupil.move(to: CGPoint(x: 23.59, y: 14.66))
            pupil.addCurve(to: CGPoint(x: 24.50, y: 18.50), control1: CGPoint(x: 24.19, y: 15.86), control2: CGPoint(x: 24.50, y: 17.15))
            pupil.addCurve(to: CGPoint(x: 16.00, y: 27.00), control1: CGPoint(x: 24.50, y: 23.19), control2: CGPoint(x: 20.69, y: 27.00))
            pupil.addCurve(to: CGPoint(x: 7.50, y: 18.50), control1: CGPoint(x: 11.31, y: 27.00), control2: CGPoint(x: 7.50, y: 23.19))
            pupil.addCurve(to: CGPoint(x: 16.00, y: 10.00), control1: CGPoint(x: 7.50, y: 13.81), control2: CGPoint(x: 11.31, y: 10.00))
            pupil.addCurve(to: CGPoint(x: 16.42, y: 10.06), control1: CGPoint(x: 16.07, y: 10.00), control2: CGPoint(x: 16.24, y: 10.00))
            pupil.addCurve(to: CGPoint(x: 17.08, y: 10.81), control1: CGPoint(x: 16.76, y: 10.17), control2: CGPoint(x: 17.01, y: 10.46))
            pupil.addCurve(to: CGPoint(x: 21.35, y: 14.29), control1: CGPoint(x: 17.50, y: 12.82), control2: CGPoint(x: 19.29, y: 14.29))
            pupil.addCurve(to: CGPoint(x: 22.42, y: 14.15), control1: CGPoint(x: 21.73, y: 14.29), control2: CGPoint(x: 22.10, y: 14.24))
            pupil.addCurve(to: CGPoint(x: 23.59, y: 14.66), control1: CGPoint(x: 22.89, y: 14.02), control2: CGPoint(x: 23.37, y: 14.24))
            pupil.closeSubpath()

            ctx.fill(pupil, with: .color(Color(hex: 0x064e3b)))
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

private func compactWindowLabel(_ title: String) -> String {
    if title == "5-hour" || title == "5-hour session" || title == "Gemini · 5-hour" || title == "Gemini 5h" {
        return "Session"
    }
    if title == "7-day" || title == "Gemini · Weekly" || title == "Gemini Wk" {
        return "Weekly"
    }
    if title.hasPrefix("Weekly · ") {
        return String(title.dropFirst("Weekly · ".count))
    }
    var short = title
    short = short.replacingOccurrences(of: "Claude & GPT", with: "Claude/GPT")
    short = short.replacingOccurrences(of: " · 5-hour", with: " 5h")
    short = short.replacingOccurrences(of: " · Weekly", with: " Wk")
    return short
}

enum AutoStartIndicator: Equatable {
    case starting
    case time(String)
    case error

    init?(_ status: String?) {
        guard let status, !status.isEmpty else { return nil }
        if status.hasPrefix("Auto-start: starting ") || status == "Auto-start: starting…" {
            self = .starting
        } else if (status.hasPrefix("Auto-start: next window at ") || status.hasPrefix("Auto-start: started ")),
                  let at = status.range(of: " at ", options: .backwards),
                  let clock = status[at.upperBound...].range(of: #"\b\d{1,2}:\d{2}$"#, options: .regularExpression) {
            self = .time(String(status[clock]))
        } else {
            self = .error
        }
    }
}

/// Tooltip for a signed-out account's Reconnect button.
private func reconnectHelp(_ account: ConnectedAccount, _ report: ProviderReport?) -> String {
    let reason = report?.problem ?? report?.autoStartProblem ?? "\(account.provider.displayName) is signed out."
    return "\(reason) Opens Terminal and runs the sign-in for this account."
}

/// Full-contrast "Reconnect" action shown on a signed-out account. It is a real button,
/// so clicks on it never reach the card's double-click and hold gestures.
private struct ReconnectButton: View {
    let theme: PanelTheme
    var compact = false
    let help: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: "arrow.triangle.2.circlepath")
                    .font(.system(size: compact ? 9.5 : 10, weight: .bold))
                Text("Reconnect")
                    .font(.system(size: compact ? 11 : 11.5, weight: .semibold))
            }
            .foregroundStyle(.white)
            .padding(.horizontal, compact ? 8 : 10)
            .padding(.vertical, compact ? 3.5 : 4.5)
            .background(Capsule().fill(theme.actionFill))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .fixedSize()
        .help(help)
        .accessibilityLabel("Reconnect")
        .accessibilityHint(help)
    }
}
