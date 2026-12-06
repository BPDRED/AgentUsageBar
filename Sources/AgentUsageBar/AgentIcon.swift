import AppKit

/// Real icons only, copied out of each app at build time (see build.sh), with
/// the installed app as a fallback.
@MainActor
enum AgentIcon {
    private static var cache: [String: NSImage] = [:]

    // MARK: Menu bar glyphs (trimmed template images: uniform visual spacing)

    static func menuBarGlyph(_ provider: Provider) -> NSImage? {
        cached("bar.\(provider.rawValue)") {
            let raw: NSImage?
            switch provider {
            case .claude:
                raw = Bundle.main.image(forResource: "claude-menubarTemplate")
                    ?? NSImage(contentsOfFile: "/Applications/Claude.app/Contents/Resources/TrayIconTemplate.png")
            case .codex:
                raw = Bundle.main.image(forResource: "codex-menubarTemplate")
            case .antigravity:
                raw = Bundle.main.image(forResource: "antigravity-menubarTemplate")
            }
            guard let raw else { return nil }
            let trimmed = trimmedAlpha(raw)
            trimmed.isTemplate = true
            return trimmed
        }
    }

    // MARK: Panel icons

    /// True for a monochrome glyph that should take the text colour.
    static func isTemplate(_ provider: Provider) -> Bool { provider == .claude }

    static func panelColorImage(_ provider: Provider) -> NSImage? {
        cached("panelColor.\(provider.rawValue)") {
            switch provider {
            case .claude:
                return menuBarGlyph(.claude)
            case .codex:
                return Bundle.main.image(forResource: "codex-color")
                    ?? NSImage(contentsOfFile: Bundle.main.bundlePath + "/../Resources/icons/codex-color.png")
                    ?? menuBarGlyph(.codex)
            case .antigravity:
                return Bundle.main.image(forResource: "antigravity-color")
                    ?? NSImage(contentsOfFile: Bundle.main.bundlePath + "/../Resources/icons/antigravity-color.png")
                    ?? menuBarGlyph(.antigravity)
            }
        }
    }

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

    /// Crops transparent margins around a template glyph so Claude, Codex, and
    /// Antigravity have equal visual padding in the menu bar.
    private static func trimmedAlpha(_ image: NSImage) -> NSImage {
        let baseSize = image.size
        guard baseSize.width > 0, baseSize.height > 0 else { return image }
        let scale: CGFloat = 2
        let pw = max(1, Int(ceil(baseSize.width * scale)))
        let ph = max(1, Int(ceil(baseSize.height * scale)))

        guard let ctx = CGContext(
            data: nil,
            width: pw,
            height: ph,
            bitsPerComponent: 8,
            bytesPerRow: pw * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return image
        }

        let nsCtx = NSGraphicsContext(cgContext: ctx, flipped: false)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = nsCtx
        image.draw(in: NSRect(x: 0, y: 0, width: CGFloat(pw), height: CGFloat(ph)))
        NSGraphicsContext.restoreGraphicsState()

        guard let rawBytes = ctx.data else { return image }
        let bytes = rawBytes.bindMemory(to: UInt8.self, capacity: pw * ph * 4)

        var minX = pw, maxX = -1
        var minY = ph, maxY = -1
        for y in 0..<ph {
            let rowOffset = y * pw * 4
            for x in 0..<pw {
                if bytes[rowOffset + x * 4 + 3] > 8 {
                    if x < minX { minX = x }
                    if x > maxX { maxX = x }
                    if y < minY { minY = y }
                    if y > maxY { maxY = y }
                }
            }
        }

        guard maxX >= minX, maxY >= minY else { return image }
        let cropW = maxX - minX + 1
        let cropH = maxY - minY + 1
        guard cropW < pw || cropH < ph else { return image }

        guard let fullCG = ctx.makeImage(),
              let croppedCG = fullCG.cropping(to: CGRect(x: minX, y: minY, width: cropW, height: cropH)) else {
            return image
        }
        return NSImage(cgImage: croppedCG, size: NSSize(width: CGFloat(cropW) / scale, height: CGFloat(cropH) / scale))
    }

    private static func cached(_ key: String, _ make: () -> NSImage?) -> NSImage? {
        if let image = cache[key] { return image }
        let image = make()
        if let image { cache[key] = image }
        return image
    }
}

private extension NSColor {
    convenience init(hex: UInt32, alpha: CGFloat = 1) {
        let r = CGFloat((hex >> 16) & 0xff) / 255
        let g = CGFloat((hex >> 8) & 0xff) / 255
        let b = CGFloat(hex & 0xff) / 255
        self.init(srgbRed: r, green: g, blue: b, alpha: alpha)
    }
}

/// Renders the OpenUsage-inspired 2-line stacked menu bar status item:
/// banked reset alerts on the left, then each enabled provider's trimmed glyph
/// (with 5-hour remaining corner dot + light/dark halo cutout) beside the 5-hour
/// percentage (+ optional `· 3d`) over a progressive weekly-remaining bar.
@MainActor
enum MenuBarLabel {
    static let height: CGFloat = 22

    private struct Palette {
        let fg: NSColor
        let muted: NSColor
        let green: NSColor
        let blue: NSColor
        let yellow: NSColor
        let red: NSColor
        let hourDot: [NSColor?] // band 0..2: 5h–2h (nil), 2h (blue), 1h (green)
        let days: [Int: NSColor]
        let hours: [Int: NSColor]
        let resetDays: [Int: NSColor]
        let claudeColor: NSColor
        let codexColor: NSColor
        let agyColor: NSColor

        func providerName(_ provider: Provider) -> NSColor {
            switch provider {
            case .claude: return claudeColor
            case .codex: return codexColor
            case .antigravity: return agyColor
            }
        }

        static let light = Palette(
            fg: NSColor(hex: 0x000000),
            muted: NSColor(hex: 0x8e8e93),
            green: NSColor(hex: 0x248a3d),
            blue: NSColor(hex: 0x007aff),
            yellow: NSColor(hex: 0xc99300),
            red: NSColor(hex: 0xd70015),
            hourDot: [
                nil,
                NSColor(hex: 0x007aff),
                NSColor(hex: 0x248a3d)
            ],
            days: [3: NSColor(hex: 0xc9a200), 2: NSColor(hex: 0xd70015), 1: NSColor(hex: 0x8e0a1e)],
            hours: [2: NSColor(hex: 0xc9a200), 1: NSColor(hex: 0xd70015)],
            resetDays: [
                5: NSColor(hex: 0x000000),
                4: NSColor(hex: 0xe07a73),
                3: NSColor(hex: 0xd9382f),
                2: NSColor(hex: 0xb81219),
                1: NSColor(hex: 0x8e0a1e)
            ],
            claudeColor: NSColor(hex: 0xc45a38),
            codexColor: NSColor(hex: 0x0066cc),
            agyColor: NSColor(hex: 0x248a3d)
        )

        static let dark = Palette(
            fg: NSColor(hex: 0xffffff),
            muted: NSColor(hex: 0x8a8a90),
            green: NSColor(hex: 0x30d158),
            blue: NSColor(hex: 0x0a84ff),
            yellow: NSColor(hex: 0xffd60a),
            red: NSColor(hex: 0xff453a),
            hourDot: [
                nil,
                NSColor(hex: 0x0a84ff),
                NSColor(hex: 0x30d158)
            ],
            days: [3: NSColor(hex: 0xffe14d), 2: NSColor(hex: 0xff453a), 1: NSColor(hex: 0xff2d55)],
            hours: [2: NSColor(hex: 0xffe14d), 1: NSColor(hex: 0xff453a)],
            resetDays: [
                5: NSColor(hex: 0xffffff),
                4: NSColor(hex: 0xffa9a3),
                3: NSColor(hex: 0xff6961),
                2: NSColor(hex: 0xff453a),
                1: NSColor(hex: 0xff2d55)
            ],
            claudeColor: NSColor(hex: 0xd97757),
            codexColor: NSColor(hex: 0x60a5fa),
            agyColor: NSColor(hex: 0x30d158)
        )
    }

    private struct PreparedStack {
        let top: NSAttributedString
        let bot: NSAttributedString
        let width: CGFloat
    }

    private enum BarFill {
        case solid(NSColor)
        case redToYellowGradient
    }

    private enum SegmentContent {
        case textStack(PreparedStack)
        case barStack(top: NSAttributedString, fillFraction: CGFloat, barFill: BarFill, width: CGFloat)

        var width: CGFloat {
            switch self {
            case .textStack(let s): return s.width
            case .barStack(_, _, _, let w): return w
            }
        }
    }

    private static let topFont = NSFont.systemFont(ofSize: 8.5, weight: .semibold)
    private static let botFont = NSFont.monospacedDigitSystemFont(ofSize: 11.0, weight: .semibold)
    private static let labelFont = NSFont.systemFont(ofSize: 10, weight: .semibold)
    private static let minBarWidth = ceil(NSAttributedString(string: "100%", attributes: [.font: botFont]).size().width)
    private static let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!
    private static let lightBarGradient = CGGradient(
        colorsSpace: sRGB,
        colors: [Palette.light.red.cgColor, Palette.light.yellow.cgColor] as CFArray,
        locations: [0.0, 1.0]
    )
    private static let darkBarGradient = CGGradient(
        colorsSpace: sRGB,
        colors: [Palette.dark.red.cgColor, Palette.dark.yellow.cgColor] as CFArray,
        locations: [0.0, 1.0]
    )
    private static var maskCache: [String: CGImage] = [:]

    private static func cachedMask(key: String, size: NSSize, build: () -> NSImage?) -> CGImage? {
        if let existing = maskCache[key] { return existing }
        guard let image = build() else { return nil }
        let pw = max(1, Int(ceil(size.width * 2)))
        let ph = max(1, Int(ceil(size.height * 2)))
        guard let ctx = CGContext(
            data: nil,
            width: pw,
            height: ph,
            bitsPerComponent: 8,
            bytesPerRow: pw * 4,
            space: sRGB,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        ctx.clear(CGRect(x: 0, y: 0, width: pw, height: ph))
        ctx.scaleBy(x: 2, y: 2)
        NSGraphicsContext.saveGraphicsState()
        let g = NSGraphicsContext(cgContext: ctx, flipped: false)
        g.imageInterpolation = .high
        NSGraphicsContext.current = g
        image.draw(in: NSRect(origin: .zero, size: size))
        NSGraphicsContext.restoreGraphicsState()
        guard let cg = ctx.makeImage() else { return nil }
        maskCache[key] = cg
        return cg
    }

    private static func providerMask(_ provider: Provider, size: NSSize) -> CGImage? {
        cachedMask(key: "prov.\(provider.rawValue)", size: size) {
            AgentIcon.menuBarGlyph(provider)
        }
    }

    private static func resetSymbolMask(size: NSSize) -> CGImage? {
        cachedMask(key: "sym.reset", size: size) {
            NSImage(systemSymbolName: "arrow.counterclockwise", accessibilityDescription: "Banked reset")?
                .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 11.5, weight: .semibold))
        }
    }

    private static func emptyGaugeMask(size: NSSize) -> CGImage? {
        cachedMask(key: "sym.empty", size: size) {
            NSImage(systemSymbolName: "gauge.with.dots.needle.50percent", accessibilityDescription: "Usage")?
                .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 13.5, weight: .medium))
        }
    }

    /// Appearance-adaptive image that pre-renders light and dark bitmaps once per snapshot
    /// and selects the right one dynamically when AppKit draws on any menu bar or display.
    /// Eliminates the need for an `effectiveAppearance` KVO observer (zero redraw feedback loops).
    static func renderAdaptive(_ snapshot: MenuBarSnapshot) -> NSImage {
        let light = renderCGImage(snapshot, dark: false)
        let dark = renderCGImage(snapshot, dark: true)
        let size = light?.size ?? dark?.size ?? NSSize(width: height, height: height)
        let img = NSImage(size: size, flipped: false) { rect in
            let isDark = NSAppearance.currentDrawing().bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            guard let cg = isDark ? (dark?.image ?? light?.image) : (light?.image ?? dark?.image),
                  let ctx = NSGraphicsContext.current?.cgContext else { return false }
            ctx.draw(cg, in: rect)
            return true
        }
        img.isTemplate = false
        return img
    }

    static func render(_ snapshot: MenuBarSnapshot, dark: Bool) -> NSImage {
        guard let rendered = renderCGImage(snapshot, dark: dark) else {
            return NSImage(size: NSSize(width: height, height: height))
        }
        let img = NSImage(cgImage: rendered.image, size: rendered.size)
        img.isTemplate = false
        return img
    }

    private static func renderCGImage(_ snapshot: MenuBarSnapshot, dark: Bool) -> (image: CGImage, size: NSSize)? {
        let p = dark ? Palette.dark : Palette.light
        let barTrackColor = dark ? NSColor.white.withAlphaComponent(0.22) : NSColor.black.withAlphaComponent(0.16)
        let gap: CGFloat = 4
        let spacing: CGFloat = 10
        let alertGap: CGFloat = 3
        let padX: CGFloat = 2

        func makeStack(_ topText: String, _ topColor: NSColor, _ botText: String, _ botColor: NSColor) -> PreparedStack {
            let top = NSAttributedString(string: topText, attributes: [.font: topFont, .foregroundColor: topColor])
            let bot = NSAttributedString(string: botText, attributes: [.font: botFont, .foregroundColor: botColor])
            return PreparedStack(top: top, bot: bot, width: max(ceil(top.size().width), ceil(bot.size().width)))
        }

        // Measure all pieces up front so the 2x sRGB bitmap has exact bounds.
        let alertGlyphSize = NSSize(width: 12.5, height: 12.5)
        let resetMask = snapshot.alerts.isEmpty ? nil : resetSymbolMask(size: alertGlyphSize)
        var measuredAlerts: [(mask: CGImage?, size: NSSize, stack: PreparedStack)] = []
        for alert in snapshot.alerts {
            let d = min(5, max(1, alert.days))
            let stack = makeStack(
                alert.provider.shortName,
                p.providerName(alert.provider),
                "\(d)d",
                p.resetDays[d] ?? p.fg
            )
            measuredAlerts.append((resetMask, alertGlyphSize, stack))
        }

        var measuredSegments: [(mask: CGImage?, size: NSSize, glyphColor: NSColor, dotColor: NSColor?, content: SegmentContent)] = []
        for seg in snapshot.segments {
            let glyph = AgentIcon.menuBarGlyph(seg.provider)
            let size = glyphDrawSize(for: seg.provider, glyph: glyph)
            let mask = providerMask(seg.provider, size: size)
            let isDepleted = seg.hasData && seg.isDepleted

            let glyphColor = isDepleted ? p.muted.withAlphaComponent(0.68) : p.fg
            var dotColor: NSColor?
            if seg.hourDotBand > 0, seg.hourDotBand < p.hourDot.count, let c = p.hourDot[seg.hourDotBand] {
                dotColor = isDepleted ? c.withAlphaComponent(0.78) : c
            }

            let content: SegmentContent
            if !seg.hasData {
                let topText = seg.accountLabel.map { "\($0) · 5h" } ?? "5h"
                content = .textStack(makeStack(topText, p.fg.withAlphaComponent(0.50), "–", p.muted))
            } else if isDepleted {
                let bot = seg.depletedText ?? "0%"
                let topText = seg.accountLabel.map { "\($0) · Resets" } ?? "Resets"
                content = .textStack(makeStack(topText, p.muted, bot, p.muted))
            } else {
                let fiveColor = seg.isRedPercent ? p.red : p.fg

                let topAttr = NSMutableAttributedString()
                if let lbl = seg.accountLabel {
                    topAttr.append(NSAttributedString(string: "\(lbl) ", attributes: [.font: labelFont, .foregroundColor: p.muted]))
                }
                topAttr.append(NSAttributedString(string: "\(seg.shownPercent)%", attributes: [.font: botFont, .foregroundColor: fiveColor]))
                if let d = seg.weekDaysWarning {
                    topAttr.append(NSAttributedString(string: " · ", attributes: [.font: botFont, .foregroundColor: p.muted]))
                    topAttr.append(NSAttributedString(string: "\(d)d", attributes: [.font: botFont, .foregroundColor: p.days[d] ?? p.fg]))
                }

                // Progressive weekly bar underneath: 100–70% green, 70–40% blue, 40–0% red→yellow gradient.
                let weekLeft = Double(max(0, min(100, seg.weekLeftPct ?? 100)))
                let fillFraction = CGFloat(weekLeft / 100.0)
                let barFill: BarFill = weekLeft >= 70.0
                    ? .solid(p.green)
                    : (weekLeft >= 40.0 ? .solid(p.blue) : .redToYellowGradient)

                let w = max(minBarWidth, ceil(topAttr.size().width))
                content = .barStack(
                    top: topAttr,
                    fillFraction: fillFraction,
                    barFill: barFill,
                    width: w
                )
            }

            measuredSegments.append((mask, size, glyphColor, dotColor, content))
        }

        if measuredAlerts.isEmpty && measuredSegments.isEmpty {
            let iconW: CGFloat = 15
            let boxSize = NSSize(width: max(height, iconW + padX * 2), height: height)
            let emptyMask = emptyGaugeMask(size: NSSize(width: iconW, height: iconW))
            return renderSRGB(size: boxSize) { ctx in
                guard let emptyMask else { return }
                let rect = NSRect(x: (boxSize.width - iconW) / 2, y: (height - iconW) / 2, width: iconW, height: iconW)
                drawMasked(emptyMask, in: rect, color: p.fg, context: ctx)
            }
        }

        let alertsWidth = measuredAlerts.reduce(CGFloat(0)) { $0 + $1.size.width + alertGap + $1.stack.width }
            + spacing * CGFloat(max(0, measuredAlerts.count - 1))
        var segmentsWidth: CGFloat = 0
        for seg in measuredSegments {
            segmentsWidth += seg.size.width + gap + seg.content.width
        }
        segmentsWidth += spacing * CGFloat(max(0, measuredSegments.count - 1))
        let betweenWidth: CGFloat = (!measuredAlerts.isEmpty && !measuredSegments.isEmpty) ? spacing : 0
        let rawWidth = max(height, ceil(padX * 2 + alertsWidth + betweenWidth + segmentsWidth + 2))
        // Quantize total width to 2pt steps so minor text changes don't constantly relayout the menu bar.
        let totalWidth = ceil(rawWidth / 2.0) * 2.0

        // Vertical positioning for 2-line text stacks (Alerts / Resets).
        let lineGap: CGFloat = 2.0
        let botCap = botFont.capHeight
        let botDesc = abs(botFont.descender)
        let topCap = topFont.capHeight
        let topDesc = abs(topFont.descender)
        let stackCapHeight = topCap + lineGap + botCap
        let yCapBot = (height - stackCapHeight) / 2
        let botDrawY = yCapBot - botDesc
        let topDrawY = (yCapBot + botCap + lineGap) - topDesc

        // Vertical positioning for 5h bar stack (% on top + 3pt bar underneath).
        let barHeight: CGFloat = 3.0
        let barGap: CGFloat = 2.5
        let barVisualHeight = botCap + barGap + barHeight
        let yBar = (height - barVisualHeight) / 2
        let pctDrawY = (yBar + barHeight + barGap) - botDesc

        let grad = dark ? darkBarGradient : lightBarGradient

        return renderSRGB(size: NSSize(width: totalWidth, height: height)) { ctx in
            var x = padX

            for (idx, item) in measuredAlerts.enumerated() {
                if idx > 0 { x += spacing }
                if let m = item.mask {
                    let rect = NSRect(x: x, y: (height - item.size.height) / 2, width: item.size.width, height: item.size.height)
                    drawMasked(m, in: rect, color: p.fg, context: ctx)
                }
                x += item.size.width + alertGap
                item.stack.top.draw(at: NSPoint(x: x, y: topDrawY))
                item.stack.bot.draw(at: NSPoint(x: x, y: botDrawY))
                x += item.stack.width
            }

            if !measuredAlerts.isEmpty && !measuredSegments.isEmpty {
                x += spacing
            }

            for (idx, seg) in measuredSegments.enumerated() {
                if idx > 0 { x += spacing }
                let glyphRect = NSRect(x: x, y: (height - seg.size.height) / 2, width: seg.size.width, height: seg.size.height)
                if let m = seg.mask {
                    drawMasked(m, in: glyphRect, color: seg.glyphColor, context: ctx)
                }
                if let dotColor = seg.dotColor {
                    let dotDia: CGFloat = 6.5
                    let haloDia: CGFloat = 9.0
                    let dotCenterX = glyphRect.maxX - 1.5
                    let dotCenterY = min(height - dotDia / 2 - 0.5, glyphRect.maxY - 1.5)
                    let haloRect = NSRect(x: dotCenterX - haloDia / 2, y: dotCenterY - haloDia / 2, width: haloDia, height: haloDia)
                    ctx.saveGState()
                    ctx.setBlendMode(.clear)
                    ctx.fillEllipse(in: haloRect)
                    ctx.restoreGState()

                    let dotRect = NSRect(x: dotCenterX - dotDia / 2, y: dotCenterY - dotDia / 2, width: dotDia, height: dotDia)
                    dotColor.setFill()
                    NSBezierPath(ovalIn: dotRect).fill()
                }

                x += seg.size.width + gap
                switch seg.content {
                case .textStack(let stack):
                    stack.top.draw(at: NSPoint(x: x, y: topDrawY))
                    stack.bot.draw(at: NSPoint(x: x, y: botDrawY))
                case .barStack(let top, let fillFraction, let barFill, let w):
                    let topX = x + max(0, (w - top.size().width) / 2)
                    top.draw(at: NSPoint(x: topX, y: pctDrawY))
                    let trackRect = NSRect(x: x, y: yBar, width: w, height: barHeight)
                    barTrackColor.setFill()
                    NSBezierPath(roundedRect: trackRect, xRadius: barHeight / 2, yRadius: barHeight / 2).fill()
                    if fillFraction > 0 {
                        let fillW = max(barHeight, w * fillFraction)
                        let fillRect = NSRect(x: x, y: yBar, width: fillW, height: barHeight)
                        let fillPath = NSBezierPath(roundedRect: fillRect, xRadius: barHeight / 2, yRadius: barHeight / 2)
                        switch barFill {
                        case .solid(let barColor):
                            barColor.setFill()
                            fillPath.fill()
                        case .redToYellowGradient:
                            if let grad {
                                ctx.saveGState()
                                fillPath.addClip()
                                let endX = x + max(barHeight, w * 0.40)
                                ctx.drawLinearGradient(
                                    grad,
                                    start: CGPoint(x: x, y: yBar),
                                    end: CGPoint(x: endX, y: yBar),
                                    options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
                                )
                                ctx.restoreGState()
                            } else {
                                p.red.setFill()
                                fillPath.fill()
                            }
                        }
                    }
                }
                x += seg.content.width
            }
        }
    }

    private static func glyphDrawSize(for provider: Provider, glyph: NSImage?) -> NSSize {
        switch provider {
        case .claude:
            return NSSize(width: 16, height: 16)
        case .codex:
            return NSSize(width: 15, height: 15)
        case .antigravity:
            let aspect: CGFloat
            if let glyph, glyph.size.height > 0 {
                aspect = glyph.size.width / glyph.size.height
            } else {
                aspect = 26.0 / 24.0
            }
            let h: CGFloat = 15.5
            return NSSize(width: min(18, max(13, h * aspect)), height: h)
        }
    }

    /// Tints a pre-cached alpha mask directly without transparency layers or CoreUI re-rasterization.
    private static func drawMasked(_ mask: CGImage, in rect: NSRect, color: NSColor, context: CGContext) {
        context.saveGState()
        context.clip(to: rect, mask: mask)
        context.setFillColor(color.cgColor)
        context.fill(rect)
        context.restoreGState()
    }

    /// Renders directly into a 2x sRGB CGImage to avoid device-RGB color matching overhead.
    private static func renderSRGB(size: NSSize, _ draw: (CGContext) -> Void) -> (image: CGImage, size: NSSize)? {
        let pw = max(1, Int(ceil(size.width * 2)))
        let ph = max(1, Int(ceil(size.height * 2)))
        guard let ctx = CGContext(
            data: nil,
            width: pw,
            height: ph,
            bitsPerComponent: 8,
            bytesPerRow: pw * 4,
            space: sRGB,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        ctx.clear(CGRect(x: 0, y: 0, width: pw, height: ph))
        ctx.scaleBy(x: 2, y: 2)
        NSGraphicsContext.saveGraphicsState()
        let g = NSGraphicsContext(cgContext: ctx, flipped: false)
        g.imageInterpolation = .high
        NSGraphicsContext.current = g
        draw(ctx)
        NSGraphicsContext.restoreGraphicsState()
        guard let cg = ctx.makeImage() else { return nil }
        return (cg, size)
    }
}
