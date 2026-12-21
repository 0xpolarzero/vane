import AppKit
import CoreGraphics
import CoreText
import Foundation
import QuartzCore
import VaneCore

/// Pure hysteresis-bucketed status item width calculator.
/// Eliminates `NSStatusItem.variableLength` so normal digit updates NEVER trigger
/// `CoreAutoLayout`, `-[NSStatusItem _adjustLength]`, or `FBSScene` resize XPCs,
/// while keeping horizontal padding tight so macOS's hover/click pill hugs the content naturally.
public enum StatusItemLengthCalculator {
    public static let minimumLength: CGFloat = 24.0
    public static let bucketStep: CGFloat = 4.0
    public static let horizontalPadding: CGFloat = 10.0 // 5pt left + 5pt right
    public static let growthHeadroom: CGFloat = 2.0
    public static let shrinkHysteresis: CGFloat = 8.0

    /// Computes a quantized positive `NSStatusItem.length` with shrink hysteresis.
    /// Returns `currentLength` unchanged whenever `neededWidth` fits comfortably inside it.
    public static func nextLength(neededWidth: CGFloat, currentLength: CGFloat) -> CGFloat {
        let clampedNeeded = max(minimumLength, neededWidth)
        let target = max(minimumLength, ceil((clampedNeeded + growthHeadroom) / bucketStep) * bucketStep)

        if currentLength <= 0 {
            return target
        }
        // Grow immediately if content would clip.
        if clampedNeeded > currentLength {
            return target
        }
        // Shrink only when content becomes noticeably narrower than current bucket.
        if clampedNeeded < currentLength - shrinkHysteresis {
            return target
        }
        return currentLength
    }
}

/// Zero-shaping, zero-`CTLine` cached glyph & advance table for a single `CTFont`.
/// Avoids initializing CoreText's full `CTTypesetter` / ICU shaping tables (~2 MB idle heap)
/// while drawing crisp Retina glyphs via `CTFontDrawGlyphs` in ~5–10 µs.
private final class CachedGlyphFont {
    let ctFont: CTFont
    let capHeight: CGFloat
    let tracking: CGFloat
    private let asciiGlyphs: [CGGlyph]      // 0..<96 for ASCII 0x20...0x7F
    private let asciiAdvances: [CGFloat]
    private let asciiXOffsets: [CGFloat]
    private var extraGlyphs: [UInt16: (glyph: CGGlyph, advance: CGFloat)] = [:]

    init(font: NSFont, tracking: CGFloat = 0) {
        let ct = font as CTFont
        self.ctFont = ct
        self.capHeight = CTFontGetCapHeight(ct)
        self.tracking = tracking

        var chars = [UniChar](repeating: 0, count: 96)
        for i in 0..<96 {
            chars[i] = UniChar(0x20 + i)
        }
        var glyphs = [CGGlyph](repeating: 0, count: 96)
        var advances = [CGSize](repeating: .zero, count: 96)
        CTFontGetGlyphsForCharacters(ct, &chars, &glyphs, 96)
        CTFontGetAdvancesForGlyphs(ct, .horizontal, &glyphs, &advances, 96)

        self.asciiGlyphs = glyphs
        var advs = advances.map(\.width)
        var xOffsets = [CGFloat](repeating: 0, count: 96)
        // Enforce exact tabular (monospaced) digit widths directly in the advance table
        // without instantiating an extra OpenType `tnum` font-feature descriptor!
        var maxDigitWidth: CGFloat = 0
        for digit in 0x30...0x39 {
            maxDigitWidth = max(maxDigitWidth, advs[digit - 0x20])
        }
        if maxDigitWidth > 0 {
            for digit in 0x30...0x39 {
                let idx = digit - 0x20
                xOffsets[idx] = (maxDigitWidth - advs[idx]) * 0.5
                advs[idx] = maxDigitWidth
            }
        }
        self.asciiAdvances = advs
        self.asciiXOffsets = xOffsets

        // Pre-cache non-ASCII telemetry glyphs: '°' (00B0), '·' (00B7), '↓' (2193), '↑' (2191)
        let extras: [UniChar] = [0x00B0, 0x00B7, 0x2193, 0x2191]
        for scalar in extras {
            var c = scalar
            var g: CGGlyph = 0
            var adv = CGSize.zero
            if CTFontGetGlyphsForCharacters(ct, &c, &g, 1), g != 0 {
                CTFontGetAdvancesForGlyphs(ct, .horizontal, &g, &adv, 1)
                extraGlyphs[scalar] = (g, adv.width)
            }
        }
    }

    @inline(__always)
    func lookup(_ codeUnit: UInt16) -> (glyph: CGGlyph, advance: CGFloat, xOffset: CGFloat)? {
        if codeUnit >= 0x20 && codeUnit <= 0x7F {
            let idx = Int(codeUnit - 0x20)
            let g = asciiGlyphs[idx]
            if g != 0 || codeUnit == 0x20 {
                return (g, asciiAdvances[idx], asciiXOffsets[idx])
            }
        } else if let cached = extraGlyphs[codeUnit] {
            return (cached.glyph, cached.advance, 0)
        }
        return nil
    }

    func measureWidth(_ text: String, scale: CGFloat = 1.0, tracking: CGFloat = 0) -> CGFloat {
        guard !text.isEmpty else { return 0 }
        var total: CGFloat = 0
        var count = 0
        for codeUnit in text.utf16 {
            guard let entry = lookup(codeUnit) else {
                total += asciiAdvances[Int(0x30 - 0x20)]
                count += 1
                continue
            }
            total += entry.advance
            count += 1
        }
        var width = total * scale
        let effectiveTracking = tracking != 0 ? tracking : self.tracking
        if count > 1 && effectiveTracking != 0 {
            width += CGFloat(count - 1) * effectiveTracking
        }
        return width
    }

    func draw(
        _ text: String,
        atX startX: CGFloat,
        baselineY: CGFloat,
        scale: CGFloat = 1.0,
        tracking: CGFloat = 0,
        color: (CGFloat, CGFloat, CGFloat, CGFloat),
        glyphScratch: inout [CGGlyph],
        posScratch: inout [CGPoint],
        in ctx: CGContext
    ) {
        guard !text.isEmpty else { return }
        glyphScratch.removeAll(keepingCapacity: true)
        posScratch.removeAll(keepingCapacity: true)

        let effectiveTracking = tracking != 0 ? tracking : self.tracking
        let textSpaceTracking = (scale > 0) ? (effectiveTracking / scale) : 0
        var textX: CGFloat = 0
        for codeUnit in text.utf16 {
            guard let entry = lookup(codeUnit) else { continue }
            glyphScratch.append(entry.glyph)
            posScratch.append(CGPoint(x: textX + entry.xOffset, y: 0))
            textX += entry.advance + textSpaceTracking
        }
        guard !glyphScratch.isEmpty else { return }

        ctx.textMatrix = CGAffineTransform(a: scale, b: 0, c: 0, d: scale, tx: startX, ty: baselineY)
        ctx.setFillColor(red: color.0, green: color.1, blue: color.2, alpha: color.3)
        glyphScratch.withUnsafeBufferPointer { gBuf in
            posScratch.withUnsafeBufferPointer { pBuf in
                CTFontDrawGlyphs(ctFont, gBuf.baseAddress!, pBuf.baseAddress!, gBuf.count, ctx)
            }
        }
    }

    /// Draws an arrow-prefixed rate string (e.g. `↓14.2M` / `↑620K`) with muted leading arrow
    /// and full-contrast tabular digits using two fast `CTFontDrawGlyphs` calls (zero `CTLine`).
    func drawArrowPrefixed(
        _ text: String,
        atX startX: CGFloat,
        baselineY: CGFloat,
        scale: CGFloat = 1.0,
        arrowColor: (CGFloat, CGFloat, CGFloat, CGFloat),
        valueColor: (CGFloat, CGFloat, CGFloat, CGFloat),
        glyphScratch: inout [CGGlyph],
        posScratch: inout [CGPoint],
        in ctx: CGContext
    ) {
        guard !text.isEmpty else { return }
        glyphScratch.removeAll(keepingCapacity: true)
        posScratch.removeAll(keepingCapacity: true)

        var textX: CGFloat = 0
        for codeUnit in text.utf16 {
            guard let entry = lookup(codeUnit) else { continue }
            glyphScratch.append(entry.glyph)
            posScratch.append(CGPoint(x: textX + entry.xOffset, y: 0))
            textX += entry.advance
        }
        guard !glyphScratch.isEmpty else { return }

        ctx.textMatrix = CGAffineTransform(a: scale, b: 0, c: 0, d: scale, tx: startX, ty: baselineY)
        glyphScratch.withUnsafeBufferPointer { gBuf in
            posScratch.withUnsafeBufferPointer { pBuf in
                guard let gBase = gBuf.baseAddress, let pBase = pBuf.baseAddress else { return }
                // Leading directional arrow (`↓` or `↑`)
                ctx.setFillColor(red: arrowColor.0, green: arrowColor.1, blue: arrowColor.2, alpha: arrowColor.3)
                CTFontDrawGlyphs(ctFont, gBase, pBase, 1, ctx)
                // Remaining numeric value + unit
                if gBuf.count > 1 {
                    ctx.setFillColor(red: valueColor.0, green: valueColor.1, blue: valueColor.2, alpha: valueColor.3)
                    CTFontDrawGlyphs(ctFont, gBase + 1, pBase + 1, gBuf.count - 1, ctx)
                }
            }
        }
    }
}

/// Ultra-lean, zero-jitter Retina CoreText + CoreGraphics menu bar renderer supporting:
/// - **Stacked** (`.compactText`, default): crisp 2-line uppercase micro-label over tabular value (Network stacks `↓` over `↑`).
/// - **Micro-Bars** (`.microBars`): paired slender vertical rounded gauge directly beside each metric's stacked column.
/// - **Minimal** (`.minimal`): single-line crisp `11×11pt` vector micro-glyph + cap-height-aligned tabular value.
///
/// Enforces a strict **zero-jitter fixed-slot width invariant**: every metric column is sized
/// from its canonical maximum readout (`"100%"`, `"99.9G"`, `"100°"`, `"9.9k"`, `"↓99.9M"`),
/// never from live digit counts, so columns and `statusItem.length` never slide by even 0.5pt
/// when CPU jumps between `4%` and `100%`.
public final class MenuBarBitmapRenderer {
    private static let deviceRGBSpace = CGColorSpaceCreateDeviceRGB()

    // Layout constants
    private static let columnGap: CGFloat = 8.0
    private static let minimalUnitGap: CGFloat = 7.0
    private static let microBarsUnitGap: CGFloat = 9.5
    private static let barWidth: CGFloat = 3.0
    private static let barHeight: CGFloat = 14.5
    private static let barToColumnGap: CGFloat = 3.5
    private static let iconSize: CGFloat = 11.0
    private static let iconToValueGap: CGFloat = 3.5
    private static let stackedLabelGap: CGFloat = 1.9
    private static let networkLineGap: CGFloat = 2.0
    private static let minimalNetworkRateGap: CGFloat = 4.5

    // Relative text scales sharing ONE SFNS variable-font instance (~800 KB saved per eliminated weight)
    private static let baseFontSize: CGFloat = 10.5
    private static let labelScale: CGFloat = 7.5 / 10.5
    private static let labelTracking: CGFloat = 0.40
    private static let networkScale: CGFloat = 9.0 / 10.5
    private static let minimalScale: CGFloat = 11.5 / 10.5

    // Single lazily instantiated SF Pro font (tabular digit advances enforced in CachedGlyphFont).
    private lazy var sharedFont = CachedGlyphFont(
        font: NSFont.systemFont(ofSize: Self.baseFontSize, weight: .semibold)
    )

    // Canonical maximum fixed slot widths (zero horizontal jitter from 0%..100% across all styles!)
    private lazy var stackedPercentSlotWidth: CGFloat = ceil(
        max(sharedFont.measureWidth("RAM", scale: Self.labelScale, tracking: Self.labelTracking),
            sharedFont.measureWidth("100%"))
    )
    private lazy var stackedMemoryGBSlotWidth: CGFloat = ceil(
        max(sharedFont.measureWidth("RAM", scale: Self.labelScale, tracking: Self.labelTracking),
            sharedFont.measureWidth("99.9G"))
    )
    private lazy var stackedTempSlotWidth: CGFloat = ceil(
        max(sharedFont.measureWidth("TMP", scale: Self.labelScale, tracking: Self.labelTracking),
            sharedFont.measureWidth("100°"))
    )
    private lazy var stackedFanSlotWidth: CGFloat = ceil(
        max(sharedFont.measureWidth("FAN", scale: Self.labelScale, tracking: Self.labelTracking),
            sharedFont.measureWidth("9.9k"))
    )
    private lazy var stackedNetworkSlotWidth: CGFloat = ceil(
        sharedFont.measureWidth("↓99.9M", scale: Self.networkScale)
    )

    private lazy var minimalPercentSlotWidth: CGFloat = ceil(
        sharedFont.measureWidth("100%", scale: Self.minimalScale)
    )
    private lazy var minimalMemoryGBSlotWidth: CGFloat = ceil(
        sharedFont.measureWidth("100G", scale: Self.minimalScale)
    )
    private lazy var minimalTempSlotWidth: CGFloat = ceil(
        sharedFont.measureWidth("100°", scale: Self.minimalScale)
    )
    private lazy var minimalFanSlotWidth: CGFloat = ceil(
        sharedFont.measureWidth("9.9k", scale: Self.minimalScale)
    )
    private lazy var minimalNetworkRateSlotWidth: CGFloat = ceil(
        sharedFont.measureWidth("↓99.9M", scale: Self.minimalScale)
    )

    // Reusable scratch buffers & single bitmap CGContext (zero per-tick heap allocations)
    private var glyphScratch: [CGGlyph] = []
    private var posScratch: [CGPoint] = []
    private var context: CGContext?
    private var contextPixelWidth: Int = 0
    private var contextPixelHeight: Int = 0

    public init() {
        glyphScratch.reserveCapacity(16)
        posScratch.reserveCapacity(16)
    }

    /// Measures deterministic visual content width in points (depends strictly on enabled modules + style,
    /// NEVER on live numeric values, guaranteeing 0.0pt slide across 0%..100%).
    public func measureContentWidth(for state: MenuBarRenderState) -> CGFloat {
        if state.showsFallbackGlyph || state.items.isEmpty {
            return 16.0
        }

        let unitGap: CGFloat
        switch state.style {
        case .compactText: unitGap = Self.columnGap
        case .microBars: unitGap = Self.microBarsUnitGap
        case .minimal: unitGap = Self.minimalUnitGap
        }
        var totalWidth: CGFloat = 0

        for (index, item) in state.items.enumerated() {
            if index > 0 {
                totalWidth += unitGap
            }
            switch state.style {
            case .compactText:
                totalWidth += canonicalStackedColumnWidth(for: item)
            case .microBars:
                totalWidth += Self.barWidth + Self.barToColumnGap + canonicalStackedColumnWidth(for: item)
            case .minimal:
                let iconAdvance: CGFloat = (item.kind == .network) ? 0 : (Self.iconSize + Self.iconToValueGap)
                totalWidth += iconAdvance + canonicalMinimalValueWidth(for: item)
            }
        }

        return ceil(totalWidth)
    }

    /// Renders `state` into a crisp Retina `CGImage` sized to `(widthPt, heightPt)`.
    public func renderImage(
        state: MenuBarRenderState,
        widthPt: CGFloat,
        heightPt: CGFloat,
        scale: CGFloat
    ) -> CGImage? {
        let pxW = max(1, Int((widthPt * scale).rounded(.up)))
        let pxH = max(1, Int((heightPt * scale).rounded(.up)))

        guard let ctx = ensureContext(pixelWidth: pxW, pixelHeight: pxH) else {
            return nil
        }

        ctx.saveGState()
        ctx.clear(CGRect(x: 0, y: 0, width: pxW, height: pxH))
        ctx.scaleBy(x: scale, y: scale)
        ctx.setAllowsAntialiasing(true)
        ctx.setShouldAntialias(true)
        ctx.setAllowsFontSmoothing(false)
        ctx.setShouldSmoothFonts(false)
        ctx.setAllowsFontSubpixelPositioning(true)
        ctx.setShouldSubpixelPositionFonts(true)

        drawContent(state: state, in: ctx, originX: 0, originY: 0, widthPt: widthPt, heightPt: heightPt, scale: scale)

        ctx.restoreGState()
        return ctx.makeImage()
    }

    /// Draws `state` directly into an arbitrary `CGContext` rect (shared with `MenuBarPreviewRunner`).
    public func drawContent(
        state: MenuBarRenderState,
        in ctx: CGContext,
        originX: CGFloat,
        originY: CGFloat,
        widthPt: CGFloat,
        heightPt: CGFloat,
        scale: CGFloat
    ) {
        if state.showsFallbackGlyph || state.items.isEmpty {
            let fg = Self.primaryColorComponents(isDark: state.isDarkAppearance, severity: .normal)
            drawVaneGlyph(
                in: ctx,
                centerX: originX + widthPt * 0.5,
                centerY: originY + heightPt * 0.5,
                color: fg
            )
            return
        }

        let contentWidth = measureContentWidth(for: state)
        var cursorX = originX + Self.snap((widthPt - contentWidth) * 0.5, scale: scale)
        let unitGap: CGFloat
        switch state.style {
        case .compactText: unitGap = Self.columnGap
        case .microBars: unitGap = Self.microBarsUnitGap
        case .minimal: unitGap = Self.minimalUnitGap
        }

        for (index, item) in state.items.enumerated() {
            if index > 0 {
                cursorX += unitGap
            }

            switch state.style {
            case .compactText:
                let colW = canonicalStackedColumnWidth(for: item)
                drawStackedColumn(
                    item: item,
                    atX: cursorX,
                    originY: originY,
                    columnWidth: colW,
                    heightPt: heightPt,
                    isDark: state.isDarkAppearance,
                    scale: scale,
                    in: ctx
                )
                cursorX += colW

            case .microBars:
                drawPairedVerticalGauge(
                    item: item,
                    atX: cursorX,
                    originY: originY,
                    heightPt: heightPt,
                    isDark: state.isDarkAppearance,
                    scale: scale,
                    in: ctx
                )
                cursorX += Self.barWidth + Self.barToColumnGap
                let colW = canonicalStackedColumnWidth(for: item)
                drawStackedColumn(
                    item: item,
                    atX: cursorX,
                    originY: originY,
                    columnWidth: colW,
                    heightPt: heightPt,
                    isDark: state.isDarkAppearance,
                    scale: scale,
                    in: ctx
                )
                cursorX += colW

            case .minimal:
                // Network already renders crisp directional `↓`/`↑` prefixes, so skip a redundant arrow glyph.
                if item.kind != .network {
                    let iconColor = Self.iconColorComponents(isDark: state.isDarkAppearance, severity: item.severity)
                    let iconY = originY + Self.snap((heightPt - Self.iconSize) * 0.5, scale: scale)
                    drawMicroGlyph(
                        for: item,
                        rect: CGRect(x: cursorX, y: iconY, width: Self.iconSize, height: Self.iconSize),
                        color: iconColor,
                        in: ctx
                    )
                    cursorX += Self.iconSize + Self.iconToValueGap
                }

                let slotW = canonicalMinimalValueWidth(for: item)
                drawMinimalValue(
                    item: item,
                    atX: cursorX,
                    originY: originY,
                    heightPt: heightPt,
                    isDark: state.isDarkAppearance,
                    scale: scale,
                    in: ctx
                )
                cursorX += slotW
            }
        }
    }

    // MARK: - Canonical Fixed-Slot Widths (Zero Horizontal Jitter)

    private func canonicalStackedColumnWidth(for item: MenuBarMetricItem) -> CGFloat {
        switch item.kind {
        case .cpu, .gpu, .battery:
            return stackedPercentSlotWidth
        case .memory:
            return item.value.hasSuffix("%") ? stackedPercentSlotWidth : stackedMemoryGBSlotWidth
        case .thermal:
            return stackedTempSlotWidth
        case .fan:
            return stackedFanSlotWidth
        case .network:
            return stackedNetworkSlotWidth
        }
    }

    private func canonicalMinimalValueWidth(for item: MenuBarMetricItem) -> CGFloat {
        switch item.kind {
        case .cpu, .gpu, .battery:
            return minimalPercentSlotWidth
        case .memory:
            return item.value.hasSuffix("%") ? minimalPercentSlotWidth : minimalMemoryGBSlotWidth
        case .thermal:
            return minimalTempSlotWidth
        case .fan:
            return minimalFanSlotWidth
        case .network:
            return minimalNetworkRateSlotWidth * 2.0 + Self.minimalNetworkRateGap
        }
    }

    // MARK: - Stacked Column Rendering (`.compactText` & `.microBars`)

    private func drawStackedColumn(
        item: MenuBarMetricItem,
        atX columnX: CGFloat,
        originY: CGFloat,
        columnWidth: CGFloat,
        heightPt: CGFloat,
        isDark: Bool,
        scale: CGFloat,
        in ctx: CGContext
    ) {
        let font = sharedFont
        if item.kind == .network, let up = item.secondaryValue {
            let downW = font.measureWidth(item.value, scale: Self.networkScale)
            let upW = font.measureWidth(up, scale: Self.networkScale)
            let netCap = font.capHeight * Self.networkScale

            let totalH = netCap * 2.0 + Self.networkLineGap
            let bottomBaseline = originY + Self.snap((heightPt - totalH) * 0.5, scale: scale)
            let topBaseline = originY + Self.snap(((heightPt - totalH) * 0.5) + netCap + Self.networkLineGap, scale: scale)

            let arrowColor = Self.arrowColorComponents(isDark: isDark)
            let valueColor = Self.primaryColorComponents(isDark: isDark, severity: .normal)

            // Right-align both rates inside the fixed canonical network slot so units stay anchored.
            let downX = columnX + Self.snap(columnWidth - downW, scale: scale)
            let upX = columnX + Self.snap(columnWidth - upW, scale: scale)

            font.drawArrowPrefixed(
                item.value,
                atX: downX,
                baselineY: topBaseline,
                scale: Self.networkScale,
                arrowColor: arrowColor,
                valueColor: valueColor,
                glyphScratch: &glyphScratch,
                posScratch: &posScratch,
                in: ctx
            )
            font.drawArrowPrefixed(
                up,
                atX: upX,
                baselineY: bottomBaseline,
                scale: Self.networkScale,
                arrowColor: arrowColor,
                valueColor: valueColor,
                glyphScratch: &glyphScratch,
                posScratch: &posScratch,
                in: ctx
            )
            return
        }

        let labelW = font.measureWidth(item.label, scale: Self.labelScale, tracking: Self.labelTracking)
        let valueW = font.measureWidth(item.value)
        let labelCap = font.capHeight * Self.labelScale
        let valCap = font.capHeight

        let totalH = labelCap + Self.stackedLabelGap + valCap
        let valueBaseline = originY + Self.snap((heightPt - totalH) * 0.5, scale: scale)
        let labelBaseline = originY + Self.snap(((heightPt - totalH) * 0.5) + valCap + Self.stackedLabelGap, scale: scale)

        // Center label and value inside the fixed canonical column so adjacent columns never move.
        let labelX = columnX + Self.snap((columnWidth - labelW) * 0.5, scale: scale)
        let valueX = columnX + Self.snap((columnWidth - valueW) * 0.5, scale: scale)

        font.draw(
            item.label,
            atX: labelX,
            baselineY: labelBaseline,
            scale: Self.labelScale,
            tracking: Self.labelTracking,
            color: Self.labelColorComponents(isDark: isDark),
            glyphScratch: &glyphScratch,
            posScratch: &posScratch,
            in: ctx
        )
        font.draw(
            item.value,
            atX: valueX,
            baselineY: valueBaseline,
            color: Self.primaryColorComponents(isDark: isDark, severity: item.severity),
            glyphScratch: &glyphScratch,
            posScratch: &posScratch,
            in: ctx
        )
    }

    // MARK: - Paired Vertical Micro-Bar Gauge (`.microBars`)

    private func drawPairedVerticalGauge(
        item: MenuBarMetricItem,
        atX x: CGFloat,
        originY: CGFloat,
        heightPt: CGFloat,
        isDark: Bool,
        scale: CGFloat,
        in ctx: CGContext
    ) {
        let baseY = originY + Self.snap((heightPt - Self.barHeight) * 0.5, scale: scale)
        let trackRect = CGRect(x: x, y: baseY, width: Self.barWidth, height: Self.barHeight)
        let radius = Self.barWidth * 0.5
        let trackPath = CGPath(roundedRect: trackRect, cornerWidth: radius, cornerHeight: radius, transform: nil)

        let trackRGBA: (CGFloat, CGFloat, CGFloat, CGFloat) = isDark
            ? (1.0, 1.0, 1.0, 0.16)
            : (0.0, 0.0, 0.0, 0.14)
        ctx.setFillColor(red: trackRGBA.0, green: trackRGBA.1, blue: trackRGBA.2, alpha: trackRGBA.3)
        ctx.addPath(trackPath)
        ctx.fillPath()

        guard item.barLevel > 0 else { return }

        ctx.saveGState()
        ctx.addPath(trackPath)
        ctx.clip()

        let fraction = CGFloat(item.barLevel) / 10.0
        let fillHeight = max(3.0, Self.snap(Self.barHeight * fraction, scale: scale))
        let fillRect = CGRect(x: x, y: baseY, width: Self.barWidth, height: min(Self.barHeight, fillHeight))
        let fillColor = Self.gaugeFillColor(for: item, isDark: isDark)

        ctx.setFillColor(red: fillColor.0, green: fillColor.1, blue: fillColor.2, alpha: fillColor.3)
        let fillRadius = min(radius, fillRect.height * 0.5)
        ctx.addPath(CGPath(roundedRect: fillRect, cornerWidth: fillRadius, cornerHeight: fillRadius, transform: nil))
        ctx.fillPath()
        ctx.restoreGState()
    }

    // MARK: - Single-Line Minimal Value & Vector Micro-Glyphs (`.minimal`)

    private func drawMinimalValue(
        item: MenuBarMetricItem,
        atX startX: CGFloat,
        originY: CGFloat,
        heightPt: CGFloat,
        isDark: Bool,
        scale: CGFloat,
        in ctx: CGContext
    ) {
        let font = sharedFont
        let minCap = font.capHeight * Self.minimalScale
        // Strictly align by CTFontGetCapHeight so single-line digits match macOS's native menu bar clock optically!
        let baselineY = originY + Self.snap((heightPt - minCap) * 0.5, scale: scale)

        if item.kind == .network, let up = item.secondaryValue {
            let rateSlot = minimalNetworkRateSlotWidth
            let arrowColor = Self.arrowColorComponents(isDark: isDark)
            let valueColor = Self.primaryColorComponents(isDark: isDark, severity: .normal)

            // Left-align each rate inside its fixed arrow slot so `↓` and `↑` stay anchored with zero slide.
            let downX = startX
            let upX = startX + rateSlot + Self.minimalNetworkRateGap

            font.drawArrowPrefixed(
                item.value,
                atX: downX,
                baselineY: baselineY,
                scale: Self.minimalScale,
                arrowColor: arrowColor,
                valueColor: valueColor,
                glyphScratch: &glyphScratch,
                posScratch: &posScratch,
                in: ctx
            )
            font.drawArrowPrefixed(
                up,
                atX: upX,
                baselineY: baselineY,
                scale: Self.minimalScale,
                arrowColor: arrowColor,
                valueColor: valueColor,
                glyphScratch: &glyphScratch,
                posScratch: &posScratch,
                in: ctx
            )
            return
        }

        // Left-align value directly beside its icon inside the fixed canonical slot:
        // keeps strong icon↔value proximity while pinning every following icon at exact X (0pt jitter).
        font.draw(
            item.value,
            atX: startX,
            baselineY: baselineY,
            scale: Self.minimalScale,
            color: Self.primaryColorComponents(isDark: isDark, severity: item.severity),
            glyphScratch: &glyphScratch,
            posScratch: &posScratch,
            in: ctx
        )
    }

    private func drawMicroGlyph(
        for item: MenuBarMetricItem,
        rect: CGRect,
        color: (CGFloat, CGFloat, CGFloat, CGFloat),
        in ctx: CGContext
    ) {
        ctx.saveGState()
        ctx.setStrokeColor(red: color.0, green: color.1, blue: color.2, alpha: color.3)
        ctx.setFillColor(red: color.0, green: color.1, blue: color.2, alpha: color.3)
        ctx.setLineWidth(1.1)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)

        let ox = rect.origin.x
        let oy = rect.origin.y

        switch item.kind {
        case .cpu:
            let body = CGRect(x: ox + 2.5, y: oy + 2.5, width: 6.0, height: 6.0)
            ctx.addPath(CGPath(roundedRect: body, cornerWidth: 1.3, cornerHeight: 1.3, transform: nil))
            ctx.strokePath()
            ctx.fill(CGRect(x: ox + 4.5, y: oy + 4.5, width: 2.0, height: 2.0))
            for p: CGFloat in [4.2, 6.8] {
                ctx.move(to: CGPoint(x: ox + p, y: oy + 8.6))
                ctx.addLine(to: CGPoint(x: ox + p, y: oy + 10.2))
                ctx.move(to: CGPoint(x: ox + p, y: oy + 2.4))
                ctx.addLine(to: CGPoint(x: ox + p, y: oy + 0.8))
                ctx.move(to: CGPoint(x: ox + 2.4, y: oy + p))
                ctx.addLine(to: CGPoint(x: ox + 0.8, y: oy + p))
                ctx.move(to: CGPoint(x: ox + 8.6, y: oy + p))
                ctx.addLine(to: CGPoint(x: ox + 10.2, y: oy + p))
            }
            ctx.strokePath()

        case .gpu:
            ctx.move(to: CGPoint(x: ox + 5.5, y: oy + 9.8))
            ctx.addLine(to: CGPoint(x: ox + 9.8, y: oy + 7.2))
            ctx.addLine(to: CGPoint(x: ox + 5.5, y: oy + 4.6))
            ctx.addLine(to: CGPoint(x: ox + 1.2, y: oy + 7.2))
            ctx.closePath()
            ctx.strokePath()

            ctx.move(to: CGPoint(x: ox + 1.4, y: oy + 4.5))
            ctx.addLine(to: CGPoint(x: ox + 5.5, y: oy + 2.0))
            ctx.addLine(to: CGPoint(x: ox + 9.6, y: oy + 4.5))
            ctx.strokePath()

        case .memory:
            let stick = CGRect(x: ox + 1.0, y: oy + 3.4, width: 9.0, height: 5.2)
            ctx.addPath(CGPath(roundedRect: stick, cornerWidth: 1.2, cornerHeight: 1.2, transform: nil))
            ctx.strokePath()
            ctx.fill(CGRect(x: ox + 2.7, y: oy + 4.9, width: 2.0, height: 2.2))
            ctx.fill(CGRect(x: ox + 6.3, y: oy + 4.9, width: 2.0, height: 2.2))
            for px: CGFloat in [3.0, 5.5, 8.0] {
                ctx.move(to: CGPoint(x: ox + px, y: oy + 3.2))
                ctx.addLine(to: CGPoint(x: ox + px, y: oy + 1.4))
            }
            ctx.strokePath()

        case .thermal:
            ctx.setLineWidth(1.15)
            let stem = CGRect(x: ox + 4.2, y: oy + 4.3, width: 2.6, height: 5.7)
            ctx.addPath(CGPath(roundedRect: stem, cornerWidth: 1.3, cornerHeight: 1.3, transform: nil))
            ctx.strokePath()
            ctx.fillEllipse(in: CGRect(x: ox + 3.4, y: oy + 1.2, width: 4.2, height: 4.2))
            ctx.move(to: CGPoint(x: ox + 5.5, y: oy + 3.5))
            ctx.addLine(to: CGPoint(x: ox + 5.5, y: oy + 7.2))
            ctx.strokePath()

        case .fan:
            let cx = ox + 5.5
            let cy = oy + 5.5
            for k in 0..<3 {
                let a = CGFloat(k) * (2.0 * .pi / 3.0) + (.pi * 0.5)
                ctx.saveGState()
                ctx.translateBy(x: cx, y: cy)
                ctx.rotate(by: a)
                let blade = CGMutablePath()
                blade.move(to: CGPoint(x: 0.0, y: 1.0))
                blade.addCurve(
                    to: CGPoint(x: 1.6, y: 4.5),
                    control1: CGPoint(x: -1.4, y: 2.4),
                    control2: CGPoint(x: -0.4, y: 4.9)
                )
                blade.addCurve(
                    to: CGPoint(x: 0.7, y: 0.7),
                    control1: CGPoint(x: 2.5, y: 4.2),
                    control2: CGPoint(x: 2.0, y: 1.7)
                )
                blade.closeSubpath()
                ctx.addPath(blade)
                ctx.fillPath()
                ctx.restoreGState()
            }
            ctx.fillEllipse(in: CGRect(x: cx - 1.35, y: cy - 1.35, width: 2.7, height: 2.7))

        case .network:
            ctx.setLineWidth(1.15)
            ctx.move(to: CGPoint(x: ox + 3.4, y: oy + 9.2))
            ctx.addLine(to: CGPoint(x: ox + 3.4, y: oy + 2.0))
            ctx.move(to: CGPoint(x: ox + 1.5, y: oy + 4.0))
            ctx.addLine(to: CGPoint(x: ox + 3.4, y: oy + 1.9))
            ctx.addLine(to: CGPoint(x: ox + 5.3, y: oy + 4.0))
            ctx.move(to: CGPoint(x: ox + 7.6, y: oy + 1.8))
            ctx.addLine(to: CGPoint(x: ox + 7.6, y: oy + 9.0))
            ctx.move(to: CGPoint(x: ox + 5.7, y: oy + 7.0))
            ctx.addLine(to: CGPoint(x: ox + 7.6, y: oy + 9.1))
            ctx.addLine(to: CGPoint(x: ox + 9.5, y: oy + 7.0))
            ctx.strokePath()

        case .battery:
            let body = CGRect(x: ox + 0.8, y: oy + 2.7, width: 8.2, height: 5.6)
            ctx.addPath(CGPath(roundedRect: body, cornerWidth: 1.5, cornerHeight: 1.5, transform: nil))
            ctx.strokePath()
            ctx.fill(CGRect(x: ox + 9.3, y: oy + 4.3, width: 1.1, height: 2.4))
            let maxInnerW: CGFloat = 5.4
            let innerW = max(1.2, maxInnerW * CGFloat(item.barLevel) / 10.0)
            let innerRect = CGRect(x: ox + 2.2, y: oy + 4.1, width: innerW, height: 2.8)
            ctx.addPath(CGPath(roundedRect: innerRect, cornerWidth: 0.7, cornerHeight: 0.7, transform: nil))
            ctx.fillPath()
        }

        ctx.restoreGState()
    }

    private func drawVaneGlyph(
        in ctx: CGContext,
        centerX cx: CGFloat,
        centerY cy: CGFloat,
        color: (CGFloat, CGFloat, CGFloat, CGFloat)
    ) {
        ctx.saveGState()
        let y = cy - 0.5
        ctx.setStrokeColor(red: color.0, green: color.1, blue: color.2, alpha: color.3)
        ctx.setFillColor(red: color.0, green: color.1, blue: color.2, alpha: color.3)
        ctx.setLineWidth(1.5)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)

        ctx.addArc(center: CGPoint(x: cx, y: y), radius: 5.5, startAngle: .pi * 0.15, endAngle: .pi * 0.85, clockwise: false)
        ctx.strokePath()
        ctx.move(to: CGPoint(x: cx, y: y))
        ctx.addLine(to: CGPoint(x: cx + 3.4, y: y + 3.7))
        ctx.strokePath()
        ctx.fillEllipse(in: CGRect(x: cx - 1.3, y: y - 1.3, width: 2.6, height: 2.6))
        ctx.restoreGState()
    }

    // MARK: - CoreGraphics & Palette Helpers

    private func ensureContext(pixelWidth: Int, pixelHeight: Int) -> CGContext? {
        if let existing = context, contextPixelWidth == pixelWidth, contextPixelHeight == pixelHeight {
            return existing
        }
        guard let created = CGContext(
            data: nil,
            width: pixelWidth,
            height: pixelHeight,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: Self.deviceRGBSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return nil
        }
        context = created
        contextPixelWidth = pixelWidth
        contextPixelHeight = pixelHeight
        return created
    }

    @inline(__always)
    private static func snap(_ value: CGFloat, scale: CGFloat) -> CGFloat {
        (value * scale).rounded() / scale
    }

    private static func labelColorComponents(isDark: Bool) -> (CGFloat, CGFloat, CGFloat, CGFloat) {
        isDark ? (1.0, 1.0, 1.0, 0.58) : (0.0, 0.0, 0.0, 0.55)
    }

    private static func arrowColorComponents(isDark: Bool) -> (CGFloat, CGFloat, CGFloat, CGFloat) {
        isDark ? (1.0, 1.0, 1.0, 0.62) : (0.0, 0.0, 0.0, 0.58)
    }

    private static func primaryColorComponents(
        isDark: Bool,
        severity: MenuBarMetricSeverity
    ) -> (CGFloat, CGFloat, CGFloat, CGFloat) {
        switch severity {
        case .normal:
            return isDark ? (1.0, 1.0, 1.0, 0.96) : (0.0, 0.0, 0.0, 0.90)
        case .elevated:
            return isDark ? (1.0, 0.72, 0.24, 1.0) : (0.82, 0.44, 0.02, 1.0)
        case .critical:
            return isDark ? (1.0, 0.38, 0.34, 1.0) : (0.84, 0.14, 0.14, 1.0)
        }
    }

    private static func iconColorComponents(
        isDark: Bool,
        severity: MenuBarMetricSeverity
    ) -> (CGFloat, CGFloat, CGFloat, CGFloat) {
        switch severity {
        case .normal:
            return isDark ? (1.0, 1.0, 1.0, 0.68) : (0.0, 0.0, 0.0, 0.62)
        case .elevated:
            return isDark ? (1.0, 0.72, 0.24, 0.95) : (0.82, 0.44, 0.02, 0.95)
        case .critical:
            return isDark ? (1.0, 0.38, 0.34, 0.98) : (0.84, 0.14, 0.14, 0.98)
        }
    }

    private static func gaugeFillColor(
        for item: MenuBarMetricItem,
        isDark: Bool
    ) -> (CGFloat, CGFloat, CGFloat, CGFloat) {
        switch item.severity {
        case .critical:
            return isDark ? (1.0, 0.38, 0.34, 1.0) : (0.85, 0.15, 0.15, 1.0)
        case .elevated:
            return isDark ? (1.0, 0.70, 0.24, 1.0) : (0.84, 0.46, 0.02, 1.0)
        case .normal:
            switch item.kind {
            case .cpu:     return isDark ? (0.34, 0.74, 1.0, 1.0)  : (0.04, 0.48, 0.92, 1.0)
            case .gpu:     return isDark ? (0.74, 0.54, 1.0, 1.0)  : (0.48, 0.26, 0.86, 1.0)
            case .memory:  return isDark ? (0.28, 0.85, 0.74, 1.0) : (0.04, 0.60, 0.52, 1.0)
            case .thermal: return isDark ? (1.0, 0.58, 0.30, 1.0)  : (0.86, 0.36, 0.08, 1.0)
            case .fan:     return isDark ? (0.44, 0.82, 0.96, 1.0) : (0.10, 0.56, 0.76, 1.0)
            case .network: return isDark ? (0.34, 0.86, 0.54, 1.0) : (0.12, 0.62, 0.32, 1.0)
            case .battery: return isDark ? (0.30, 0.86, 0.50, 1.0) : (0.12, 0.64, 0.30, 1.0)
            }
        }
    }
}

/// Owns Vane's single native `NSStatusItem` with:
/// - Fixed/hysteresis-bucketed numeric `statusItem.length` (NEVER `NSStatusItem.variableLength`),
/// - Zero-`NSView`-subview direct `CALayer` sublayer rendering on `statusItem.button.layer`
///   (avoids `NSStatusBarButtonCell`, `CoreAutoLayout`, `_adjustLength`, AND `NSStatusItemReplicantShadowView` bloat),
/// - Zero-jitter fixed-slot metrics (`0%`..`100%` never shifts by even 0.5pt),
/// - Live display-height, backing-scale, and wallpaper appearance tracking via KVO,
/// - Lazy right-click native `NSMenu`.
@MainActor
public final class StatusItemController: NSObject {
    public struct Callbacks {
        public var onTogglePanel: () -> Void
        public var onOpenPanel: () -> Void
        public var onTogglePin: () -> Void
        public var onOpenSettings: () -> Void
        public var onQuit: () -> Void
        public var onAppearanceChanged: (Bool) -> Void

        public init(
            onTogglePanel: @escaping () -> Void = {},
            onOpenPanel: @escaping () -> Void = {},
            onTogglePin: @escaping () -> Void = {},
            onOpenSettings: @escaping () -> Void = {},
            onQuit: @escaping () -> Void = {},
            onAppearanceChanged: @escaping (Bool) -> Void = { _ in }
        ) {
            self.onTogglePanel = onTogglePanel
            self.onOpenPanel = onOpenPanel
            self.onTogglePin = onTogglePin
            self.onOpenSettings = onOpenSettings
            self.onQuit = onQuit
            self.onAppearanceChanged = onAppearanceChanged
        }
    }

    public var callbacks: Callbacks
    private let statusItem: NSStatusItem
    private let bitmapRenderer: MenuBarBitmapRenderer
    private let contentLayer: CALayer

    private var lastAppliedState: MenuBarRenderState?
    private var appliedLength: CGFloat = 0
    private var appliedHeight: CGFloat = 0
    private var appliedScale: CGFloat = 0
    private var lastObservedDarkAppearance: Bool
    private var isPanelOpenForMenu: Bool = false
    private var isPinnedForMenu: Bool = false
    private var appearanceOverride: LaunchAppearanceOverride?

    // Lazy context menu allocated only on first right-click to keep idle footprint minimal.
    private var contextMenu: NSMenu?
    private var openMenuItem: NSMenuItem?
    private var pinMenuItem: NSMenuItem?

    private nonisolated(unsafe) var appAppearanceObservation: NSKeyValueObservation?
    private nonisolated(unsafe) var buttonAppearanceObservation: NSKeyValueObservation?
    private nonisolated(unsafe) var buttonBoundsObservation: NSKeyValueObservation?

    public init(
        callbacks: Callbacks = Callbacks(),
        appearanceOverride: LaunchAppearanceOverride? = nil,
        initialSettings: VaneSettings? = nil
    ) {
        self.callbacks = callbacks
        self.appearanceOverride = appearanceOverride
        self.bitmapRenderer = MenuBarBitmapRenderer()

        let initialLength = Self.estimatedInitialLength(for: initialSettings)
        self.statusItem = NSStatusBar.system.statusItem(withLength: initialLength)
        self.appliedLength = initialLength

        let layer = CALayer()
        layer.contentsGravity = .center
        layer.contentsFormat = .RGBA8Uint
        self.contentLayer = layer

        let initialDark = Self.resolveIsDark(for: statusItem.button, override: appearanceOverride)
        self.lastObservedDarkAppearance = initialDark

        super.init()

        if let button = statusItem.button {
            button.target = self
            button.action = #selector(handleStatusButtonAction(_:))
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
            button.title = ""
            button.image = nil
            button.toolTip = "Vane System Monitor"
            button.wantsLayer = true

            layer.frame = CGRect(x: 0, y: 0, width: initialLength, height: max(22.0, button.bounds.height))
            button.layer?.addSublayer(layer)
        }

        startObservers()
    }

    deinit {
        appAppearanceObservation?.invalidate()
        buttonAppearanceObservation?.invalidate()
        buttonBoundsObservation?.invalidate()
    }

    /// Underlying status bar button used to anchor `NSPopover`.
    public var statusBarButton: NSStatusBarButton? {
        statusItem.button
    }

    /// Current menu bar dark/light state resolved live from the status button's effective appearance.
    public var isDarkAppearance: Bool {
        Self.resolveIsDark(for: statusItem.button, override: appearanceOverride)
    }

    /// Updates menu item labels reflected on right-click without allocating menus eagerly.
    public func updatePanelMenuState(isOpen: Bool, isPinned: Bool) {
        isPanelOpenForMenu = isOpen
        isPinnedForMenu = isPinned
        refreshContextMenuTitles()
    }

    /// Applies a dirty-checked `MenuBarRenderState` directly to `contentLayer` on `statusItem.button.layer`
    /// without touching `NSStatusBarButtonCell` or adding custom `NSView` subviews.
    public func apply(_ state: MenuBarRenderState) {
        guard let button = statusItem.button else { return }

        // Always resolve appearance live from `button.effectiveAppearance` so wallpaper/space
        // transitions never leave stale Dark/Light tinting in the menu bar.
        let liveDark = Self.resolveIsDark(for: button, override: appearanceOverride)
        let resolvedState: MenuBarRenderState
        if liveDark != state.isDarkAppearance {
            resolvedState = MenuBarRenderState(
                items: state.items,
                text: state.text,
                bars: state.bars,
                style: state.style,
                isDarkAppearance: liveDark,
                showsFallbackGlyph: state.showsFallbackGlyph
            )
            lastObservedDarkAppearance = liveDark
        } else {
            resolvedState = state
        }

        let heightPt = max(22.0, button.bounds.height)
        let scale = button.window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2.0

        if resolvedState == lastAppliedState && heightPt == appliedHeight && scale == appliedScale {
            return
        }
        lastAppliedState = resolvedState
        appliedHeight = heightPt
        appliedScale = scale

        // 1. Measure canonical fixed-slot content width; length changes ONLY when modules/style change.
        let contentWidth = bitmapRenderer.measureContentWidth(for: resolvedState)
        let neededWidth = contentWidth + StatusItemLengthCalculator.horizontalPadding
        let nextLength = StatusItemLengthCalculator.nextLength(
            neededWidth: neededWidth,
            currentLength: appliedLength
        )
        if nextLength != appliedLength {
            appliedLength = nextLength
            statusItem.length = nextLength
        }

        // 2. Render crisp Retina CGImage into reusable CGContext and assign directly to contentLayer.
        let cgImage = bitmapRenderer.renderImage(
            state: resolvedState,
            widthPt: appliedLength,
            heightPt: heightPt,
            scale: scale
        )

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let targetFrame = CGRect(x: 0, y: 0, width: appliedLength, height: heightPt)
        if contentLayer.frame != targetFrame {
            contentLayer.frame = targetFrame
        }
        if contentLayer.superlayer !== button.layer {
            button.wantsLayer = true
            button.layer?.addSublayer(contentLayer)
        }
        contentLayer.contentsScale = scale
        contentLayer.contents = cgImage
        CATransaction.commit()
    }

    /// Removes the status item when shutting down cleanly.
    public func invalidate() {
        appAppearanceObservation?.invalidate()
        appAppearanceObservation = nil
        buttonAppearanceObservation?.invalidate()
        buttonAppearanceObservation = nil
        buttonBoundsObservation?.invalidate()
        buttonBoundsObservation = nil
        contentLayer.removeFromSuperlayer()
        NSStatusBar.system.removeStatusItem(statusItem)
    }

    // MARK: - Actions & Context Menu

    @objc private func handleStatusButtonAction(_ sender: NSStatusBarButton) {
        guard let event = NSApp.currentEvent else {
            callbacks.onTogglePanel()
            return
        }

        let isSecondaryClick = event.type == .rightMouseUp
            || (event.type == .leftMouseUp && event.modifierFlags.contains(.control))

        if isSecondaryClick {
            showContextMenu(from: sender)
        } else {
            callbacks.onTogglePanel()
        }
    }

    private func showContextMenu(from button: NSStatusBarButton) {
        let menu = ensureContextMenu()
        refreshContextMenuTitles()
        menu.popUp(
            positioning: nil,
            at: NSPoint(x: 0, y: button.bounds.height + 4),
            in: button
        )
    }

    private func ensureContextMenu() -> NSMenu {
        if let existing = contextMenu {
            return existing
        }

        let menu = NSMenu(title: "Vane")
        menu.autoenablesItems = false

        let openItem = NSMenuItem(title: "Open Vane", action: #selector(menuOpenAction), keyEquivalent: "")
        openItem.target = self
        menu.addItem(openItem)

        let pinItem = NSMenuItem(title: "Pin Window", action: #selector(menuPinAction), keyEquivalent: "")
        pinItem.target = self
        menu.addItem(pinItem)

        menu.addItem(.separator())

        let settingsItem = NSMenuItem(title: "Settings…", action: #selector(menuSettingsAction), keyEquivalent: ",")
        settingsItem.keyEquivalentModifierMask = [.command]
        settingsItem.target = self
        menu.addItem(settingsItem)

        menu.addItem(.separator())

        let quitItem = NSMenuItem(title: "Quit Vane", action: #selector(menuQuitAction), keyEquivalent: "q")
        quitItem.keyEquivalentModifierMask = [.command]
        quitItem.target = self
        menu.addItem(quitItem)

        self.contextMenu = menu
        self.openMenuItem = openItem
        self.pinMenuItem = pinItem
        return menu
    }

    private func refreshContextMenuTitles() {
        openMenuItem?.title = isPanelOpenForMenu ? "Hide Vane" : "Open Vane"
        pinMenuItem?.title = isPinnedForMenu ? "Unpin Window" : "Pin Window"
    }

    @objc private func menuOpenAction() {
        if isPanelOpenForMenu {
            callbacks.onTogglePanel()
        } else {
            callbacks.onOpenPanel()
        }
    }

    @objc private func menuPinAction() {
        callbacks.onTogglePin()
    }

    @objc private func menuSettingsAction() {
        callbacks.onOpenSettings()
    }

    @objc private func menuQuitAction() {
        callbacks.onQuit()
    }

    // MARK: - Appearance & Display Geometry Observation

    private func startObservers() {
        appAppearanceObservation = NSApplication.shared.observe(\.effectiveAppearance, options: [.new]) { [weak self] _, _ in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self?.checkAppearanceDidChange()
                }
            }
        }

        if let button = statusItem.button {
            buttonAppearanceObservation = button.observe(\.effectiveAppearance, options: [.new]) { [weak self] _, _ in
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        self?.checkAppearanceDidChange()
                    }
                }
            }
            buttonBoundsObservation = button.observe(\.bounds, options: [.new]) { [weak self] _, _ in
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        self?.handleGeometryChanged()
                    }
                }
            }
        }
    }

    private func handleGeometryChanged() {
        guard let previous = lastAppliedState, let button = statusItem.button else { return }
        let h = max(22.0, button.bounds.height)
        let s = button.window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2.0
        guard h != appliedHeight || s != appliedScale else { return }
        appliedHeight = 0
        appliedScale = 0
        apply(previous)
    }

    private func checkAppearanceDidChange() {
        let isDark = Self.resolveIsDark(for: statusItem.button, override: appearanceOverride)
        guard isDark != lastObservedDarkAppearance else { return }
        lastObservedDarkAppearance = isDark
        if let previous = lastAppliedState {
            lastAppliedState = nil
            apply(previous)
        }
        callbacks.onAppearanceChanged(isDark)
    }

    private static func estimatedInitialLength(for settings: VaneSettings?) -> CGFloat {
        guard let s = settings, s.hasAnyMenuBarMetricEnabled else {
            return StatusItemLengthCalculator.nextLength(
                neededWidth: 16.0 + StatusItemLengthCalculator.horizontalPadding,
                currentLength: 0
            )
        }
        // Matches canonical fixed-slot widths (zero font loading at init) so startup avoids resizing.
        var count = 0
        var estimatedContent: CGFloat = 0
        let unitGap: CGFloat
        let perUnit: CGFloat
        switch s.menuBarStyle {
        case .compactText:
            unitGap = 8.0
            perUnit = 33.0
        case .microBars:
            unitGap = 9.5
            perUnit = 39.5
        case .minimal:
            unitGap = 7.0
            perUnit = 50.5
        }

        let toggles = [s.showCPU, s.showGPU, s.showMemory, s.showTemperature, s.showFanRPM, s.showBattery]
        for enabled in toggles where enabled {
            if count > 0 { estimatedContent += unitGap }
            estimatedContent += perUnit
            count += 1
        }
        if s.showNetwork {
            if count > 0 { estimatedContent += unitGap }
            estimatedContent += (s.menuBarStyle == .minimal) ? 97.0 : (s.menuBarStyle == .microBars ? 47.5 : 41.0)
            count += 1
        }
        return StatusItemLengthCalculator.nextLength(
            neededWidth: estimatedContent + StatusItemLengthCalculator.horizontalPadding,
            currentLength: 0
        )
    }

    private static func resolveIsDark(
        for button: NSStatusBarButton?,
        override: LaunchAppearanceOverride?
    ) -> Bool {
        if let override {
            return override == .dark
        }
        let appearance = button?.effectiveAppearance ?? NSApp?.effectiveAppearance
        if let name = appearance?.name {
            if name == .darkAqua || name == .vibrantDark { return true }
            if name == .aqua || name == .vibrantLight { return false }
        }
        return appearance?.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
    }
}
