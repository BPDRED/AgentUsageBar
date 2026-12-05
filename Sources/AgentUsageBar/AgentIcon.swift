import AppKit

/// Real icons only, copied out of each app at build time (see build.sh), with
/// the installed app as a fallback.
///
/// Menu bar: the glyph each app puts in the macOS menu bar itself.
/// - Claude: Claude.app `TrayIconTemplate.png`
/// - Codex: the Codex mark (mono cloud with `>_`). The Codex app ships no
///   glyph of its own (its tray uses ChatGPT's knot), so the mark comes from
///   LobeHub's icon set; see Resources/icons/SOURCES.txt
/// - Antigravity: `trayTemplate.png` inside Antigravity's app.asar
///
/// Panel: Claude's glyph, the Codex app icon and the Antigravity app icon.
@MainActor
enum AgentIcon {
    private static var cache: [String: NSImage] = [:]

    // MARK: Menu bar glyphs (template images: macOS tints them)

    static func menuBarGlyph(_ provider: Provider) -> NSImage? {
        cached("bar.\(provider.rawValue)") {
            switch provider {
            case .claude:
                return Bundle.main.image(forResource: "claude-menubarTemplate")
                    ?? NSImage(contentsOfFile: "/Applications/Claude.app/Contents/Resources/TrayIconTemplate.png")
            case .codex:
                return Bundle.main.image(forResource: "codex-menubarTemplate")
            case .antigravity:
                return Bundle.main.image(forResource: "antigravity-menubarTemplate")
            }
        }.map { image in
            image.isTemplate = true
            return image
        }
    }

    // MARK: Panel icons

    /// True for a monochrome glyph that should take the text colour.
    static func isTemplate(_ provider: Provider) -> Bool { provider == .claude }

    static func image(_ provider: Provider, dark: Bool) -> NSImage? {
        cached("panel.\(provider.rawValue).\(dark)") {
            switch provider {
            case .claude:
                let image = Bundle.main.image(forResource: "claude-menubarTemplate")
                    ?? NSImage(contentsOfFile: "/Applications/Claude.app/Contents/Resources/TrayIconTemplate@2x.png")
                image?.isTemplate = true
                return image
            case .codex:
                let name = dark ? "codex-dark" : "codex-light"
                let file = dark ? "icon-codex-dark-color.png" : "icon-codex-light.png"
                return Bundle.main.image(forResource: name)
                    ?? NSImage(contentsOfFile: "/Applications/ChatGPT.app/Contents/Resources/\(file)")
                    ?? NSImage(contentsOfFile: "/Applications/Codex.app/Contents/Resources/\(file)")
            case .antigravity:
                return Bundle.main.image(forResource: "antigravity")
                    ?? (FileManager.default.fileExists(atPath: "/Applications/Antigravity.app")
                        ? NSWorkspace.shared.icon(forFile: "/Applications/Antigravity.app") : nil)
            }
        }
    }

    private static func cached(_ key: String, _ make: () -> NSImage?) -> NSImage? {
        if let image = cache[key] { return image }
        let image = make()
        if let image { cache[key] = image }
        return image
    }
}

/// The status-bar label: glyph + percent pairs drawn in black into one
/// template image. macOS colours it for the menu bar it sits on (light,
/// dark, tinted wallpaper, highlighted), exactly as it does for the apps'
/// own icons; this code never decides the colour.
@MainActor
enum MenuBarLabel {
    static let height: CGFloat = 22

    static func render(_ items: [(provider: Provider, text: String)]) -> NSImage {
        let gap: CGFloat = 2, spacing: CGFloat = 7
        let font = NSFont.monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
        let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.black]
        let parts = items.map { item -> (NSImage?, NSSize, NSAttributedString) in
            let glyph = AgentIcon.menuBarGlyph(item.provider)
            // Each glyph keeps the point size its app ships, capped to the bar.
            let side = min(height, glyph.map { max($0.size.width, $0.size.height) } ?? height)
            return (glyph, NSSize(width: side, height: side), NSAttributedString(string: item.text, attributes: attributes))
        }
        let width = parts.reduce(CGFloat(0)) { total, part in
            total + part.1.width + (part.2.length > 0 ? gap + ceil(part.2.size().width) : 0)
        } + spacing * CGFloat(max(0, parts.count - 1))
        let image = NSImage(size: NSSize(width: max(width, height), height: height), flipped: false) { _ in
            var x: CGFloat = 0
            for (glyph, size, text) in parts {
                glyph?.draw(in: NSRect(x: x, y: (height - size.height) / 2, width: size.width, height: size.height))
                x += size.width
                if text.length > 0 {
                    x += gap
                    let textSize = text.size()
                    text.draw(at: NSPoint(x: x, y: (height - textSize.height) / 2))
                    x += ceil(textSize.width)
                }
                x += spacing
            }
            return true
        }
        return rasterized(image)
    }

    /// Drawn once into a 2x bitmap, so macOS's frequent redraws of status items
    /// (every menu bar change, on every display) are a cheap copy, not a redraw.
    private static func rasterized(_ image: NSImage) -> NSImage {
        let size = image.size
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(ceil(size.width * 2)),
                                         pixelsHigh: Int(ceil(size.height * 2)), bitsPerSample: 8, samplesPerPixel: 4,
                                         hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                         bytesPerRow: 0, bitsPerPixel: 0) else {
            image.isTemplate = true
            return image
        }
        rep.size = size
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        image.draw(in: NSRect(origin: .zero, size: size))
        NSGraphicsContext.restoreGraphicsState()
        let flat = NSImage(size: size)
        flat.addRepresentation(rep)
        flat.isTemplate = true
        return flat
    }
}
