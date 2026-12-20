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

/// Pre-cached Retina `sRGB` CoreText + CoreGraphics menu bar renderer supporting:
/// - **Stacked** (`.compactText`, default): crisp 2-line uppercase micro-label over tabular value (Network stacks `↓` over `↑`).
/// - **Micro-Bars** (`.microBars`): paired slender vertical rounded gauge directly beside each metric's stacked column.
/// - **Minimal** (`.minimal`): single-line crisp `11×11pt` vector micro-glyph + cap-height-aligned tabular value.
///
/// Renders into a single reusable `sRGB` bitmap `CGContext` -> `CALayer.contents` so
/// `NSStatusBarButtonCell`, `CoreAutoLayout`, and `-[NSStatusItem _adjustLength]` never run on ticks.
public final class MenuBarBitmapRenderer {
    private static let sRGBSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()

    // Layout constants
    private static let columnGap: CGFloat = 9.0
    private static let microBarsUnitGap: CGFloat = 10.5
    private static let barWidth: CGFloat = 3.0
    private static let barHeight: CGFloat = 14.5
    private static let barToColumnGap: CGFloat = 3.5
    private static let iconSize: CGFloat = 11.0
    private static let iconToValueGap: CGFloat = 3.5
    private static let stackedLabelGap: CGFloat = 1.9
    private static let networkLineGap: CGFloat = 2.0

    // Pre-cached CoreText fonts & exact cap heights
    private let labelFont: CTFont
    private let stackedValueFont: CTFont
    private let networkValueFont: CTFont
    private let minimalValueFont: CTFont

    private let labelCapHeight: CGFloat
    private let stackedValueCapHeight: CGFloat
    private let networkValueCapHeight: CGFloat
    private let minimalValueCapHeight: CGFloat

    // Stable minimum slot widths so 1-digit <-> 2-digit flips never cause horizontal jitter
    private let stackedPercentSlotWidth: CGFloat
    private let stackedTempSlotWidth: CGFloat

    // Pre-cached CFDictionary attributes (zero Swift->NSDictionary bridging on ticks!)
    private struct ThemeAttributeCache {
        let labelAttrs: CFDictionary
        let stackedValueAttrs: [MenuBarMetricSeverity: CFDictionary]
        let networkValueAttrs: CFDictionary
        let networkArrowAttrs: CFDictionary
        let minimalValueAttrs: [MenuBarMetricSeverity: CFDictionary]
        let minimalArrowAttrs: CFDictionary
        let cachedLabels: [String: (line: CTLine, width: CGFloat)]
    }

    private let darkAttrs: ThemeAttributeCache
    private let lightAttrs: ThemeAttributeCache

    // Single reusable bitmap CGContext
    private var context: CGContext?
    private var contextPixelWidth: Int = 0
    private var contextPixelHeight: Int = 0

    public init() {
        let lblFont = NSFont.systemFont(ofSize: 7.5, weight: .bold) as CTFont
        let valFont = NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .semibold) as CTFont
        let netFont = NSFont.monospacedDigitSystemFont(ofSize: 9.0, weight: .semibold) as CTFont
        let minFont = NSFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .medium) as CTFont

        self.labelFont = lblFont
        self.stackedValueFont = valFont
        self.networkValueFont = netFont
        self.minimalValueFont = minFont

        self.labelCapHeight = CTFontGetCapHeight(lblFont)
        self.stackedValueCapHeight = CTFontGetCapHeight(valFont)
        self.networkValueCapHeight = CTFontGetCapHeight(netFont)
        self.minimalValueCapHeight = CTFontGetCapHeight(minFont)

        self.darkAttrs = Self.buildThemeCache(
            isDark: true,
            labelFont: lblFont,
            stackedValueFont: valFont,
            networkValueFont: netFont,
            minimalValueFont: minFont
        )
        self.lightAttrs = Self.buildThemeCache(
            isDark: false,
            labelFont: lblFont,
            stackedValueFont: valFont,
            networkValueFont: netFont,
            minimalValueFont: minFont
        )

        let normalStacked = self.darkAttrs.stackedValueAttrs[.normal]!
        self.stackedPercentSlotWidth = ceil(Self.measureLine("99%", attrs: normalStacked).width)
        self.stackedTempSlotWidth = ceil(Self.measureLine("88°", attrs: normalStacked).width)
    }

    /// Measures exact visual content width in points (excluding outer status-item padding).
    public func measureContentWidth(for state: MenuBarRenderState) -> CGFloat {
        if state.showsFallbackGlyph || state.items.isEmpty {
            return 16.0
        }

        let cache = state.isDarkAppearance ? darkAttrs : lightAttrs
        var totalWidth: CGFloat = 0

        let unitGap = (state.style == .microBars) ? Self.microBarsUnitGap : Self.columnGap
        for (index, item) in state.items.enumerated() {
            if index > 0 {
                totalWidth += unitGap
            }
            switch state.style {
            case .compactText:
                totalWidth += measureStackedColumnWidth(item: item, cache: cache)
            case .microBars:
                totalWidth += Self.barWidth + Self.barToColumnGap + measureStackedColumnWidth(item: item, cache: cache)
            case .minimal:
                let iconAdvance: CGFloat = (item.kind == .network) ? 0 : (Self.iconSize + Self.iconToValueGap)
                totalWidth += iconAdvance + measureMinimalValueWidth(item: item, cache: cache)
            }
        }

        return ceil(totalWidth)
    }

    /// Renders `state` into a crisp Retina `sRGB` `CGImage` sized to `(widthPt, heightPt)`.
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

        let cache = state.isDarkAppearance ? darkAttrs : lightAttrs
        let contentWidth = measureContentWidth(for: state)
        var cursorX = originX + Self.snap((widthPt - contentWidth) * 0.5, scale: scale)

        let unitGap = (state.style == .microBars) ? Self.microBarsUnitGap : Self.columnGap
        for (index, item) in state.items.enumerated() {
            if index > 0 {
                cursorX += unitGap
            }

            switch state.style {
            case .compactText:
                let colW = measureStackedColumnWidth(item: item, cache: cache)
                drawStackedColumn(
                    item: item,
                    atX: cursorX,
                    originY: originY,
                    columnWidth: colW,
                    heightPt: heightPt,
                    scale: scale,
                    cache: cache,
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
                let colW = measureStackedColumnWidth(item: item, cache: cache)
                drawStackedColumn(
                    item: item,
                    atX: cursorX,
                    originY: originY,
                    columnWidth: colW,
                    heightPt: heightPt,
                    scale: scale,
                    cache: cache,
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

                let valW = drawMinimalValue(
                    item: item,
                    atX: cursorX,
                    originY: originY,
                    heightPt: heightPt,
                    scale: scale,
                    cache: cache,
                    in: ctx
                )
                cursorX += valW
            }
        }
    }

    // MARK: - Stacked Column Rendering (`.compactText` & `.microBars`)

    private func measureStackedColumnWidth(item: MenuBarMetricItem, cache: ThemeAttributeCache) -> CGFloat {
        if item.kind == .network, let up = item.secondaryValue {
            let downW = Self.makeArrowPrefixedLine(
                item.value,
                arrowAttrs: cache.networkArrowAttrs,
                valueAttrs: cache.networkValueAttrs
            ).width
            let upW = Self.makeArrowPrefixedLine(
                up,
                arrowAttrs: cache.networkArrowAttrs,
                valueAttrs: cache.networkValueAttrs
            ).width
            return ceil(max(downW, upW))
        }

        let labelW = cache.cachedLabels[item.label]?.width
            ?? Self.measureLine(item.label, attrs: cache.labelAttrs).width
        let valueAttrs = cache.stackedValueAttrs[item.severity] ?? cache.stackedValueAttrs[.normal]!
        let valueW = Self.measureLine(item.value, attrs: valueAttrs).width

        let minSlot: CGFloat
        switch item.kind {
        case .cpu, .gpu, .memory, .battery:
            minSlot = item.value.hasSuffix("%") ? stackedPercentSlotWidth : 0
        case .thermal:
            minSlot = stackedTempSlotWidth
        case .fan, .network:
            minSlot = 0
        }

        return ceil(max(minSlot, max(labelW, valueW)))
    }

    private func drawStackedColumn(
        item: MenuBarMetricItem,
        atX columnX: CGFloat,
        originY: CGFloat,
        columnWidth: CGFloat,
        heightPt: CGFloat,
        scale: CGFloat,
        cache: ThemeAttributeCache,
        in ctx: CGContext
    ) {
        if item.kind == .network, let up = item.secondaryValue {
            let downLine = Self.makeArrowPrefixedLine(
                item.value,
                arrowAttrs: cache.networkArrowAttrs,
                valueAttrs: cache.networkValueAttrs
            )
            let upLine = Self.makeArrowPrefixedLine(
                up,
                arrowAttrs: cache.networkArrowAttrs,
                valueAttrs: cache.networkValueAttrs
            )

            let totalH = networkValueCapHeight * 2.0 + Self.networkLineGap
            let bottomBaseline = originY + Self.snap((heightPt - totalH) * 0.5, scale: scale)
            let topBaseline = originY + Self.snap(((heightPt - totalH) * 0.5) + networkValueCapHeight + Self.networkLineGap, scale: scale)

            // Right-align both network rates so unit suffixes (K/M/G) align crisply.
            let downX = columnX + Self.snap(columnWidth - downLine.width, scale: scale)
            let upX = columnX + Self.snap(columnWidth - upLine.width, scale: scale)

            ctx.textPosition = CGPoint(x: downX, y: topBaseline)
            CTLineDraw(downLine.line, ctx)
            ctx.textPosition = CGPoint(x: upX, y: bottomBaseline)
            CTLineDraw(upLine.line, ctx)
            return
        }

        let labelPair: (line: CTLine, width: CGFloat)
        if let cached = cache.cachedLabels[item.label] {
            labelPair = cached
        } else {
            labelPair = Self.measureLine(item.label, attrs: cache.labelAttrs)
        }

        let valueAttrs = cache.stackedValueAttrs[item.severity] ?? cache.stackedValueAttrs[.normal]!
        let valuePair = Self.measureLine(item.value, attrs: valueAttrs)

        let totalH = labelCapHeight + Self.stackedLabelGap + stackedValueCapHeight
        let valueBaseline = originY + Self.snap((heightPt - totalH) * 0.5, scale: scale)
        let labelBaseline = originY + Self.snap(((heightPt - totalH) * 0.5) + stackedValueCapHeight + Self.stackedLabelGap, scale: scale)

        // Center both micro-label and value horizontally inside the stable column slot.
        let labelX = columnX + Self.snap((columnWidth - labelPair.width) * 0.5, scale: scale)
        let valueX = columnX + Self.snap((columnWidth - valuePair.width) * 0.5, scale: scale)

        ctx.textPosition = CGPoint(x: labelX, y: labelBaseline)
        CTLineDraw(labelPair.line, ctx)

        ctx.textPosition = CGPoint(x: valueX, y: valueBaseline)
        CTLineDraw(valuePair.line, ctx)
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

        // Subtle pill track
        let trackRGBA: (CGFloat, CGFloat, CGFloat, CGFloat) = isDark
            ? (1.0, 1.0, 1.0, 0.16)
            : (0.0, 0.0, 0.0, 0.14)
        ctx.setFillColor(red: trackRGBA.0, green: trackRGBA.1, blue: trackRGBA.2, alpha: trackRGBA.3)
        ctx.addPath(trackPath)
        ctx.fillPath()

        guard item.barLevel > 0 else { return }

        // Clip fill strictly inside the rounded pill track for crisp corners at every level.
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

    private func measureMinimalValueWidth(item: MenuBarMetricItem, cache: ThemeAttributeCache) -> CGFloat {
        if item.kind == .network, let up = item.secondaryValue {
            let downW = Self.makeArrowPrefixedLine(
                item.value,
                arrowAttrs: cache.minimalArrowAttrs,
                valueAttrs: cache.minimalValueAttrs[.normal]!
            ).width
            let upW = Self.makeArrowPrefixedLine(
                up,
                arrowAttrs: cache.minimalArrowAttrs,
                valueAttrs: cache.minimalValueAttrs[.normal]!
            ).width
            return ceil(downW + 4.5 + upW)
        }

        let attrs = cache.minimalValueAttrs[item.severity] ?? cache.minimalValueAttrs[.normal]!
        return ceil(Self.measureLine(item.value, attrs: attrs).width)
    }

    private func drawMinimalValue(
        item: MenuBarMetricItem,
        atX startX: CGFloat,
        originY: CGFloat,
        heightPt: CGFloat,
        scale: CGFloat,
        cache: ThemeAttributeCache,
        in ctx: CGContext
    ) -> CGFloat {
        // Strictly align by CTFontGetCapHeight so single-line digits match macOS's native menu bar clock optically!
        let baselineY = originY + Self.snap((heightPt - minimalValueCapHeight) * 0.5, scale: scale)

        if item.kind == .network, let up = item.secondaryValue {
            let downPair = Self.makeArrowPrefixedLine(
                item.value,
                arrowAttrs: cache.minimalArrowAttrs,
                valueAttrs: cache.minimalValueAttrs[.normal]!
            )
            let upPair = Self.makeArrowPrefixedLine(
                up,
                arrowAttrs: cache.minimalArrowAttrs,
                valueAttrs: cache.minimalValueAttrs[.normal]!
            )

            ctx.textPosition = CGPoint(x: startX, y: baselineY)
            CTLineDraw(downPair.line, ctx)

            let upX = startX + Self.snap(downPair.width + 4.5, scale: scale)
            ctx.textPosition = CGPoint(x: upX, y: baselineY)
            CTLineDraw(upPair.line, ctx)

            return ceil(downPair.width + 4.5 + upPair.width)
        }

        let attrs = cache.minimalValueAttrs[item.severity] ?? cache.minimalValueAttrs[.normal]!
        let pair = Self.measureLine(item.value, attrs: attrs)
        ctx.textPosition = CGPoint(x: startX, y: baselineY)
        CTLineDraw(pair.line, ctx)
        return ceil(pair.width)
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
            // Sleek microchip: 6×6 rounded body + 2×2 core + 8 perimeter pins
            let body = CGRect(x: ox + 2.5, y: oy + 2.5, width: 6.0, height: 6.0)
            ctx.addPath(CGPath(roundedRect: body, cornerWidth: 1.3, cornerHeight: 1.3, transform: nil))
            ctx.strokePath()
            ctx.fill(CGRect(x: ox + 4.5, y: oy + 4.5, width: 2.0, height: 2.0))
            // Pins (top, bottom, left, right)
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
            // Stacked parallel compute layers (top diamond + lower chevron)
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
            // Horizontal RAM DIMM stick + 2 memory dies + 3 gold pins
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
            // Crisp thermometer stem + bulb
            ctx.setLineWidth(1.15)
            let stem = CGRect(x: ox + 4.2, y: oy + 4.3, width: 2.6, height: 5.7)
            ctx.addPath(CGPath(roundedRect: stem, cornerWidth: 1.3, cornerHeight: 1.3, transform: nil))
            ctx.strokePath()
            ctx.fillEllipse(in: CGRect(x: ox + 3.4, y: oy + 1.2, width: 4.2, height: 4.2))
            ctx.move(to: CGPoint(x: ox + 5.5, y: oy + 3.5))
            ctx.addLine(to: CGPoint(x: ox + 5.5, y: oy + 7.2))
            ctx.strokePath()

        case .fan:
            // Crisp 3-blade filled fan impeller + center hub (reads cleanly at 11×11pt like SF Symbols fan)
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
            // Paired vertical down & up arrows
            ctx.setLineWidth(1.15)
            // Down arrow (left)
            ctx.move(to: CGPoint(x: ox + 3.4, y: oy + 9.2))
            ctx.addLine(to: CGPoint(x: ox + 3.4, y: oy + 2.0))
            ctx.move(to: CGPoint(x: ox + 1.5, y: oy + 4.0))
            ctx.addLine(to: CGPoint(x: ox + 3.4, y: oy + 1.9))
            ctx.addLine(to: CGPoint(x: ox + 5.3, y: oy + 4.0))
            // Up arrow (right)
            ctx.move(to: CGPoint(x: ox + 7.6, y: oy + 1.8))
            ctx.addLine(to: CGPoint(x: ox + 7.6, y: oy + 9.0))
            ctx.move(to: CGPoint(x: ox + 5.7, y: oy + 7.0))
            ctx.addLine(to: CGPoint(x: ox + 7.6, y: oy + 9.1))
            ctx.addLine(to: CGPoint(x: ox + 9.5, y: oy + 7.0))
            ctx.strokePath()

        case .battery:
            // Horizontal battery capsule + terminal nub + proportional inner bar
            let body = CGRect(x: ox + 0.8, y: oy + 2.7, width: 8.2, height: 5.6)
            ctx.addPath(CGPath(roundedRect: body, cornerWidth: 1.5, cornerHeight: 1.5, transform: nil))
            ctx.strokePath()
            // Terminal nub
            ctx.fill(CGRect(x: ox + 9.3, y: oy + 4.3, width: 1.1, height: 2.4))
            // Inner level fill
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

    // MARK: - CoreGraphics / CoreText Helpers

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
            space: Self.sRGBSpace,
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

    private static func measureLine(_ text: String, attrs: CFDictionary) -> (line: CTLine, width: CGFloat) {
        let attr = CFAttributedStringCreate(kCFAllocatorDefault, text as CFString, attrs)!
        let line = CTLineCreateWithAttributedString(attr)
        let width = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
        return (line, width)
    }

    private static func makeArrowPrefixedLine(
        _ text: String,
        arrowAttrs: CFDictionary,
        valueAttrs: CFDictionary
    ) -> (line: CTLine, width: CGFloat) {
        let cfStr = text as CFString
        let len = CFStringGetLength(cfStr)
        let mutable = CFAttributedStringCreateMutable(kCFAllocatorDefault, len)!
        CFAttributedStringReplaceString(mutable, CFRange(location: 0, length: 0), cfStr)
        CFAttributedStringSetAttributes(mutable, CFRange(location: 0, length: len), valueAttrs, true)
        if len > 1 {
            CFAttributedStringSetAttributes(mutable, CFRange(location: 0, length: 1), arrowAttrs, true)
        }
        let line = CTLineCreateWithAttributedString(mutable)
        let width = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
        return (line, width)
    }

    private static func makeSRGBColor(_ c: (CGFloat, CGFloat, CGFloat, CGFloat)) -> CGColor {
        CGColor(colorSpace: sRGBSpace, components: [c.0, c.1, c.2, c.3])!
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

    private static func buildThemeCache(
        isDark: Bool,
        labelFont: CTFont,
        stackedValueFont: CTFont,
        networkValueFont: CTFont,
        minimalValueFont: CTFont
    ) -> ThemeAttributeCache {
        let labelColor = makeSRGBColor(isDark ? (1.0, 1.0, 1.0, 0.58) : (0.0, 0.0, 0.0, 0.55))
        let labelDict: [CFString: Any] = [
            kCTFontAttributeName: labelFont,
            kCTForegroundColorAttributeName: labelColor,
            kCTKernAttributeName: NSNumber(value: 0.35)
        ]
        let labelAttrs = labelDict as CFDictionary

        var stackedMap: [MenuBarMetricSeverity: CFDictionary] = [:]
        var minimalMap: [MenuBarMetricSeverity: CFDictionary] = [:]
        for sev in [MenuBarMetricSeverity.normal, .elevated, .critical] {
            let color = makeSRGBColor(primaryColorComponents(isDark: isDark, severity: sev))
            stackedMap[sev] = ([
                kCTFontAttributeName: stackedValueFont,
                kCTForegroundColorAttributeName: color
            ] as [CFString: Any]) as CFDictionary
            minimalMap[sev] = ([
                kCTFontAttributeName: minimalValueFont,
                kCTForegroundColorAttributeName: color
            ] as [CFString: Any]) as CFDictionary
        }

        let netPrimaryColor = makeSRGBColor(primaryColorComponents(isDark: isDark, severity: .normal))
        let arrowMutedColor = makeSRGBColor(isDark ? (1.0, 1.0, 1.0, 0.62) : (0.0, 0.0, 0.0, 0.58))

        let netValueAttrs = ([
            kCTFontAttributeName: networkValueFont,
            kCTForegroundColorAttributeName: netPrimaryColor
        ] as [CFString: Any]) as CFDictionary

        let netArrowAttrs = ([
            kCTFontAttributeName: networkValueFont,
            kCTForegroundColorAttributeName: arrowMutedColor
        ] as [CFString: Any]) as CFDictionary

        let minimalArrowAttrs = ([
            kCTFontAttributeName: minimalValueFont,
            kCTForegroundColorAttributeName: arrowMutedColor
        ] as [CFString: Any]) as CFDictionary

        var cachedLabels: [String: (line: CTLine, width: CGFloat)] = [:]
        for text in ["CPU", "GPU", "RAM", "TMP", "FAN", "BAT"] {
            cachedLabels[text] = measureLine(text, attrs: labelAttrs)
        }

        return ThemeAttributeCache(
            labelAttrs: labelAttrs,
            stackedValueAttrs: stackedMap,
            networkValueAttrs: netValueAttrs,
            networkArrowAttrs: netArrowAttrs,
            minimalValueAttrs: minimalMap,
            minimalArrowAttrs: minimalArrowAttrs,
            cachedLabels: cachedLabels
        )
    }
}

/// Click-through layer-backed subview inside `NSStatusBarButton` that displays the pre-rendered
/// Retina `sRGB` `CGImage` directly via `CALayer.contents` without ever touching `NSStatusBarButtonCell`
/// or triggering `CoreAutoLayout` / `-[NSStatusItem _adjustLength]`.
@MainActor
private final class MenuBarDisplayView: NSView {
    var onAppearanceChanged: (() -> Void)?
    var onGeometryChanged: (() -> Void)?

    private var lastHeight: CGFloat = 0
    private var lastScale: CGFloat = 0

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        translatesAutoresizingMaskIntoConstraints = true
        autoresizingMask = [.width, .height]
        wantsLayer = true
        layerContentsRedrawPolicy = .never
        layer?.contentsGravity = .center
        layer?.contentsFormat = .RGBA8Uint
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        nil // Forward all mouse events directly to the parent NSStatusBarButton.
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        onAppearanceChanged?()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        notifyGeometryIfNeeded()
        onAppearanceChanged?()
    }

    override func layout() {
        super.layout()
        notifyGeometryIfNeeded()
    }

    private func notifyGeometryIfNeeded() {
        let h = bounds.height
        let s = window?.backingScaleFactor ?? 0
        guard h > 0 else { return }
        if h != lastHeight || (s > 0 && s != lastScale) {
            lastHeight = h
            if s > 0 { lastScale = s }
            onGeometryChanged?()
        }
    }

    func setRenderedImage(_ image: CGImage?, scale: CGFloat) {
        guard let layer else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.contentsScale = scale
        layer.contents = image
        CATransaction.commit()
    }
}

/// Owns Vane's single native `NSStatusItem` with:
/// - Fixed/hysteresis-bucketed numeric `statusItem.length` (NEVER `NSStatusItem.variableLength`),
/// - Zero-AutoLayout direct `CALayer.contents` rendering via `MenuBarBitmapRenderer`,
/// - Live display-height, backing-scale, and wallpaper appearance tracking,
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
    private var displayView: MenuBarDisplayView?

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

    private nonisolated(unsafe) var themeObserver: NSObjectProtocol?
    private nonisolated(unsafe) var appearanceObservation: NSKeyValueObservation?

    public init(
        callbacks: Callbacks = Callbacks(),
        appearanceOverride: LaunchAppearanceOverride? = nil
    ) {
        self.callbacks = callbacks
        self.appearanceOverride = appearanceOverride

        // Fixed numeric length from creation — NEVER `NSStatusItem.variableLength`!
        let initialLength = StatusItemLengthCalculator.minimumLength
        self.statusItem = NSStatusBar.system.statusItem(withLength: initialLength)
        self.appliedLength = initialLength
        self.bitmapRenderer = MenuBarBitmapRenderer()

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

            let overlay = MenuBarDisplayView(frame: button.bounds)
            overlay.onAppearanceChanged = { [weak self] in
                self?.checkAppearanceDidChange()
            }
            overlay.onGeometryChanged = { [weak self] in
                self?.handleGeometryChanged()
            }
            button.addSubview(overlay)
            self.displayView = overlay
        }

        startAppearanceObservers()
    }

    deinit {
        if let observer = themeObserver {
            DistributedNotificationCenter.default().removeObserver(observer)
        }
        appearanceObservation?.invalidate()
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

    /// Applies a dirty-checked `MenuBarRenderState` directly to `MenuBarDisplayView`'s `CALayer`
    /// without mutating `NSStatusBarButtonCell` (eliminating `CoreAutoLayout`, `_adjustLength`,
    /// `UIFoundation`, and delayed replicant timers on idle ticks).
    public func apply(_ state: MenuBarRenderState) {
        guard let button = statusItem.button, let displayView else { return }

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

        // 1. Measure structured content width and update quantized length ONLY on bucket crossing.
        let contentWidth = bitmapRenderer.measureContentWidth(for: resolvedState)
        let neededWidth = contentWidth + StatusItemLengthCalculator.horizontalPadding
        let nextLength = StatusItemLengthCalculator.nextLength(
            neededWidth: neededWidth,
            currentLength: appliedLength
        )
        if nextLength != appliedLength {
            appliedLength = nextLength
            statusItem.length = nextLength
            displayView.frame = NSRect(x: 0, y: 0, width: nextLength, height: heightPt)
        } else if displayView.frame.height != heightPt || displayView.frame.width != appliedLength {
            displayView.frame = NSRect(x: 0, y: 0, width: appliedLength, height: heightPt)
        }

        // 2. Render crisp Retina sRGB CGImage into reusable CGContext and assign directly to CALayer.contents.
        let cgImage = bitmapRenderer.renderImage(
            state: resolvedState,
            widthPt: appliedLength,
            heightPt: heightPt,
            scale: scale
        )
        displayView.setRenderedImage(cgImage, scale: scale)
    }

    /// Removes the status item when shutting down cleanly.
    public func invalidate() {
        if let observer = themeObserver {
            DistributedNotificationCenter.default().removeObserver(observer)
            themeObserver = nil
        }
        appearanceObservation?.invalidate()
        appearanceObservation = nil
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

    private func startAppearanceObservers() {
        themeObserver = DistributedNotificationCenter.default().addObserver(
            forName: NSNotification.Name("AppleInterfaceThemeChangedNotification"),
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.checkAppearanceDidChange()
            }
        }

        appearanceObservation = NSApplication.shared.observe(\.effectiveAppearance, options: [.new]) { [weak self] _, _ in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self?.checkAppearanceDidChange()
                }
            }
        }
    }

    private func handleGeometryChanged() {
        guard let previous = lastAppliedState else { return }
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
