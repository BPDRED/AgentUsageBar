// SPDX-License-Identifier: MIT

import AppKit

enum StatusItemPosition {
    static func key(_ autosaveName: String) -> String {
        "NSStatusItem Preferred Position \(autosaveName)"
    }

    static func get(_ name: String) -> Double? {
        (UserDefaults.standard.object(forKey: key(name)) as? NSNumber)?.doubleValue
    }

    static func set(_ name: String, _ value: Double?) {
        if let value {
            UserDefaults.standard.set(value, forKey: key(name))
        } else {
            UserDefaults.standard.removeObject(forKey: key(name))
        }
    }
}

@MainActor
final class MenuBarHider {
    static let usageName = "AgentUsageBar.usage"
    static let dividerName = "AgentUsageBar.divider"
    /// Wide enough to push every icon left of the divider off the widest connected display
    /// without allocating an oversized 10,000 pt Retina backing surface.
    static var hidingLength: CGFloat {
        let widest = NSScreen.screens.map(\.frame.width).max() ?? 1920
        return ceil(widest) + 64
    }

    var onChange: (() -> Void)?

    private static let hidingKey = "hider.isHiding"
    private(set) var isHiding = UserDefaults.standard.bool(forKey: MenuBarHider.hidingKey) {
        didSet {
            if oldValue != isHiding {
                UserDefaults.standard.set(isHiding, forKey: Self.hidingKey)
            }
        }
    }

    private var divider: NSStatusItem?
    private nonisolated(unsafe) var rehideTimer: Timer?
    private nonisolated(unsafe) var screenObserver: NSObjectProtocol?

    deinit {
        rehideTimer?.invalidate()
        if let observer = screenObserver {
            NotificationCenter.default.removeObserver(observer)
            screenObserver = nil
        }
    }

    var isEnabled: Bool { divider != nil }

    static func seedPositions() {
        if StatusItemPosition.get(usageName) == nil {
            StatusItemPosition.set(usageName, 0)
        }
        if StatusItemPosition.get(dividerName) == nil {
            StatusItemPosition.set(dividerName, 3000)
        }
    }

    func enable() {
        guard divider == nil else { return }
        Self.seedPositions()

        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.autosaveName = Self.dividerName
        item.button?.target = self
        item.button?.action = #selector(dividerClicked)
        item.button?.toolTip = "Click to hide the icons on its left. ⌘-drag icons left of this to hide them."
        divider = item
        if screenObserver == nil {
            screenObserver = NotificationCenter.default.addObserver(
                forName: NSApplication.didChangeScreenParametersNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self, self.isHiding else { return }
                    self.applyAppearance()
                }
            }
        }
        applyAppearance()
        onChange?()
    }

    func disable() {
        rehideTimer?.invalidate()
        rehideTimer = nil
        if let observer = screenObserver {
            NotificationCenter.default.removeObserver(observer)
            screenObserver = nil
        }
        guard let item = divider else { return }
        let position = StatusItemPosition.get(Self.dividerName)
        NSStatusBar.system.removeStatusItem(item)
        StatusItemPosition.set(Self.dividerName, position)
        divider = nil
        onChange?()
    }

    func toggle() {
        isHiding ? show() : hide()
    }

    func hide() {
        rehideTimer?.invalidate()
        rehideTimer = nil
        isHiding = true
        applyAppearance()
        onChange?()
    }

    func show(rehideAfter seconds: TimeInterval? = nil) {
        isHiding = false
        applyAppearance()
        scheduleRehide(after: seconds ?? 0)
        onChange?()
    }

    func scheduleRehide(after seconds: TimeInterval) {
        rehideTimer?.invalidate()
        rehideTimer = nil
        guard !isHiding, seconds.isFinite, seconds > 0 else { return }

        let timer = Timer(timeInterval: seconds, repeats: false) { [weak self] _ in
            Task { @MainActor in self?.hide() }
        }
        timer.tolerance = min(seconds * 0.1, 1.0)
        rehideTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    @objc private func dividerClicked() {
        hide()
    }

    private func applyAppearance() {
        guard let item = divider else { return }
        if isHiding {
            item.length = Self.hidingLength
            item.button?.image = nil
        } else {
            item.length = NSStatusItem.variableLength
            let chevron = NSImage(
                systemSymbolName: "chevron.compact.left",
                accessibilityDescription: "Hide icons"
            )
            chevron?.isTemplate = true
            item.button?.image = chevron
        }
    }
}
