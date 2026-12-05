import SwiftUI

struct UsagePanel: View {
    @ObservedObject var store: UsageStore
    @State private var showSettings = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            header
            TimelineView(.periodic(from: .now, by: 30)) { context in
                VStack(spacing: 8) {
                    ForEach(store.enabledProviders) { provider in
                        ProviderCard(provider: provider, report: store.reports[provider], store: store, now: context.date)
                    }
                    if store.enabledProviders.isEmpty {
                        Text("No agents enabled. Turn one on in Settings below.")
                            .font(.callout).foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
            Divider()
            DisclosureGroup("Settings", isExpanded: $showSettings) { settings.padding(.top, 6) }
                .font(.callout)
            HStack {
                Text("Asks your installed agents. Never reads passwords or tokens.")
                    .font(.caption2).foregroundStyle(.tertiary)
                Spacer()
                Button("Quit") { NSApp.terminate(nil) }
                    .keyboardShortcut("q")
                    .controlSize(.small)
            }
        }
        .padding(14)
        .frame(width: 360)
        .onAppear { store.refreshIfStale() }
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline) {
            Text("Agent Usage").font(.headline)
            Spacer()
            if let last = store.lastRefresh {
                Text("Updated \(Format.clock(last))").font(.caption).foregroundStyle(.secondary)
            }
            if store.hiderEnabled {
                Button {
                    store.toggleHiddenIcons()
                } label: {
                    Image(systemName: store.iconsHidden ? "chevron.compact.left" : "chevron.compact.right")
                }
                .buttonStyle(.borderless)
                .help(store.iconsHidden ? "Show hidden menu bar icons" : "Hide menu bar icons")
            }
            Button {
                store.refresh()
            } label: {
                if store.isRefreshing {
                    ProgressView().controlSize(.small)
                } else {
                    Image(systemName: "arrow.clockwise")
                }
            }
            .buttonStyle(.borderless)
            .disabled(store.isRefreshing)
            .help("Refresh now")
            .keyboardShortcut("r")
        }
    }

    private var settings: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(Provider.allCases) { provider in
                Toggle(provider.displayName, isOn: Binding(get: { store.isEnabled(provider) },
                                                           set: { store.setEnabled(provider, $0) }))
            }
            Divider()
            Text("Start the 5-hour window as soon as it's free")
                .font(.caption).foregroundStyle(.secondary)
            ForEach(Provider.allCases) { provider in
                Toggle("Auto-start \(provider.displayName)", isOn: Binding(get: { store.autoStarts(provider) },
                                                                          set: { store.setAutoStart(provider, $0) }))
            }
            Divider()
            Toggle("Hide other menu bar icons", isOn: Binding(get: { store.hiderEnabled },
                                                              set: { store.setHiderEnabled($0) }))
            if store.hiderEnabled {
                Text("⌘-drag icons to the left of the ‹ divider. Click ‹ to hide them; right-click or ⌥-click the usage icons to show them again.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Picker("Hide again after", selection: $store.rehideSeconds) {
                    Text("10 s").tag(10); Text("15 s").tag(15); Text("30 s").tag(30); Text("Never").tag(0)
                }
            }
            Divider()
            Picker("Check in the background every", selection: $store.refreshMinutes) {
                Text("5 min").tag(5); Text("15 min").tag(15); Text("30 min").tag(30); Text("60 min").tag(60)
            }
                        Toggle("Show % remaining instead of % used", isOn: $store.showRemaining)
            Picker("Menu bar shows", selection: $store.menuBarStyle) {
                ForEach(MenuBarStyle.allCases) { Text($0.label).tag($0) }
            }
            .pickerStyle(.segmented)
            Toggle("Launch at login", isOn: Binding(get: { store.launchAtLogin }, set: { store.launchAtLogin = $0 }))
        }
        .toggleStyle(.checkbox)
        .font(.callout)
    }
}

struct ProviderCard: View {
    let provider: Provider
    let report: ProviderReport?
    @ObservedObject var store: UsageStore
    let now: Date

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                AgentIconView(provider: provider, size: 18)
                Text(provider.displayName).font(.subheadline.weight(.semibold))
                if let plan = report?.plan, !plan.isEmpty {
                    Text(plan)
                        .font(.caption2.weight(.medium))
                        .padding(.horizontal, 6).padding(.vertical, 1)
                        .background(Capsule().fill(.quaternary))
                }
                Spacer()
                if let source = report?.source {
                    Text(source).font(.caption2).foregroundStyle(.tertiary).lineLimit(1)
                }
            }
            if let report {
                ForEach(report.windows) { window in
                    WindowRow(window: window, showRemaining: store.showRemaining, now: now)
                }
                ForEach(Array(report.bankedResets.enumerated()), id: \.offset) { _, reset in
                    BankedResetRow(reset: reset, now: now)
                }
                ForEach(report.notes, id: \.self) { note in
                    Label(note, systemImage: "info.circle")
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if store.autoStarts(provider), let status = store.autoStartStatus[provider] {
                    Label(status, systemImage: "timer")
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let problem = report.problem {
                    Label(problem, systemImage: "exclamationmark.triangle")
                        .font(.caption).foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } else {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.mini)
                    Text("Checking…").font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(.background.secondary))
    }
}

struct WindowRow: View {
    let window: UsageWindow
    let showRemaining: Bool
    let now: Date

    private var shown: Double { showRemaining ? 100 - window.usedPercent : window.usedPercent }

    private var tint: Color {
        switch window.usedPercent {
        case ..<60: return .green
        case ..<85: return .orange
        default: return .red
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline) {
                Text(window.title).font(.callout)
                Spacer()
                Text("\(Int(shown.rounded()))% \(showRemaining ? "left" : "used")")
                    .font(.callout.monospacedDigit().weight(.medium))
            }
            ProgressView(value: min(100, max(0, window.usedPercent)), total: 100)
                .progressViewStyle(.linear)
                .tint(tint)
            Text(resetText)
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
        }
    }

    private var resetText: String {
        guard let resets = window.resetsAt else {
            return window.usedPercent < 0.5 ? "Full · timer starts on first use" : "Reset time unknown"
        }
        let approx = window.resetIsEstimate ? "~" : ""
        if resets <= now { return "Resetting now…" }
        return "Resets in \(approx)\(Format.countdown(to: resets, now: now)) · \(approx)\(Format.clock(resets, now: now))"
    }
}

/// The agent's real icon; Claude's monochrome menu bar glyph follows the text colour.
struct AgentIconView: View {
    let provider: Provider
    let size: CGFloat
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        if let image = AgentIcon.image(provider, dark: scheme == .dark) {
            if AgentIcon.isTemplate(provider) {
                Image(nsImage: image).renderingMode(.template).resizable().interpolation(.high)
                    .foregroundStyle(.primary).frame(width: size, height: size)
            } else {
                Image(nsImage: image).resizable().interpolation(.high).frame(width: size, height: size)
            }
        } else {
            Color.clear.frame(width: size, height: size)
        }
    }
}

/// One banked reset; its icon and expiry turn red with less than a week left.
struct BankedResetRow: View {
    let reset: BankedReset
    let now: Date

    var body: some View {
        let soon = reset.expiresSoon(now: now)
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: "arrow.counterclockwise.circle.fill")
                .foregroundStyle(soon ? Color.red : Color.secondary)
            Text("Banked reset: \(reset.title)")
                .font(.caption)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 6)
            if let expires = reset.expiresAt {
                Text("expires \(Format.day(expires)) · \(Format.countdown(to: expires, now: now))")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(soon ? Color.red : Color.secondary)
                    .lineLimit(1)
            }
        }
        .help(soon ? "Expires in less than a week — use it or lose it." : "Kept on your account until used or it expires.")
    }
}
