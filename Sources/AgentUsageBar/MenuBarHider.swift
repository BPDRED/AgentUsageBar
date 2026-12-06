// SPDX-License-Identifier: GPL-3.0-or-later
// The hiding technique is taken from Ice (https://github.com/jordanbaird/Ice,
// GPL-3.0): a divider status item that, to hide, grows to 10,000 points and
// pushes every item to its left off the screen; positions are kept in the
// "NSStatusItem Preferred Position <autosaveName>" defaults. Only that part is
// used: no polling, no screen capture, no Accessibility, no event taps.

import AppKit

/// Status-item positions macOS remembers, as Ice's StatusItemDefaults reads them.
enum StatusItemPosition {
    static func key(_ autosaveName: String) -> String { "NSStatusItem Preferred Position \(autosaveName)" }
    static func get(_ name: String) -> Double? { UserDefaults.standard.object(forKey: key(name)) as? Double }
    static func set(_ name: String, _ value: Double?) { UserDefaults.standard.set(value, forKey: key(name)) }
}

@MainActor
final class MenuBarHider {
    static let usageName = "AgentUsageBar.usage"
    static let dividerName = "AgentUsageBar.divider"
    /// Ice's expanded length: wide enough to push everything left of it off-screen.
    static let hidingLength: CGFloat = 10_000

    private var divider: NSStatusItem?
    private var rehideTimer: Timer?
    private var cachedIsHiding: Bool = UserDefaults.standard.bool(forKey: "hider.isHiding")
    var onChange: (() -> Void)?

    /// Whether items left of the divider are pushed off-screen. Kept across launches.
    private(set) var isHiding: Bool {
        get { cachedIsHiding }
        set {
            guard newValue != cachedIsHiding else { return }
            cachedIsHiding = newValue
            UserDefaults.standard.set(newValue, forKey: "hider.isHiding")
        }
    }

    var isEnabled: Bool { divider != nil }

    /// First launch only: our usage item rightmost and the divider at the far
    /// left (positions count from the right, as in Ice), so nothing is hidden
    /// until the person ⌘-drags icons to the left of the divider.
    static func seedPositions() {
        if StatusItemPosition.get(usageName) == nil { StatusItemPosition.set(usageName, 0) }
        if StatusItemPosition.get(dividerName) == nil { StatusItemPosition.set(dividerName, 3000) }
    }

    func enable() {
        guard divider == nil else { return }
        Self.seedPositions()
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.autosaveName = Self.dividerName
        item.button?.target = self
        item.button?.action = #selector(clicked)
        item.button?.toolTip = "Click to hide the icons on its left. ⌘-drag icons left of this to hide them."
        divider = item
        apply()
    }

    /// Removes the divider without forgetting where it was (Ice caches and restores it too).
    func disable() {
        guard let item = divider else { return }
        rehideTimer?.invalidate()
        let position = StatusItemPosition.get(Self.dividerName)
        NSStatusBar.system.removeStatusItem(item)
        StatusItemPosition.set(Self.dividerName, position)
        divider = nil
        onChange?()
    }

    func toggle() { isHiding ? show() : hide() }

    func hide() {
        rehideTimer?.invalidate()
        isHiding = true
        apply()
    }

    /// Shows the hidden icons; with `rehideAfter`, hides them again after that many seconds.
    func show(rehideAfter seconds: TimeInterval? = nil) {
        isHiding = false
        apply()
        scheduleRehide(after: seconds ?? 0)
    }

    func scheduleRehide(after seconds: TimeInterval) {
        rehideTimer?.invalidate()
        rehideTimer = nil
        guard !isHiding, seconds > 0 else { return }
        let timer = Timer(timeInterval: seconds, repeats: false) { [weak self] _ in
            Task { @MainActor in self?.hide() }
        }
        timer.tolerance = min(1.0, seconds * 0.1)
        RunLoop.main.add(timer, forMode: .common)
        rehideTimer = timer
    }

    @objc private func clicked() { hide() }

    private func apply() {
        guard let item = divider else { return }
        if isHiding {
            item.length = Self.hidingLength
            item.button?.image = nil
        } else {
            item.length = NSStatusItem.variableLength
            let chevron = NSImage(systemSymbolName: "chevron.compact.left", accessibilityDescription: "Hide icons")
            chevron?.isTemplate = true
            item.button?.image = chevron
        }
        onChange?()
    }
}
