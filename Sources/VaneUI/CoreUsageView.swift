import AppKit
import CoreGraphics
import CoreText
import QuartzCore

/// Pure AppKit / CoreGraphics visualization of Apple Silicon P-cores and E-cores
/// as crisp side-by-side vertical micro-bars grouped into labeled clusters.
/// Dynamically adapts to any Apple Silicon topology (e.g. 4P+4E, 12P+4E, 16P+8E).
@MainActor
public final class CoreUsageView: NSView {
    private struct CachedLine {
        let line: CTLine
        let width: CGFloat
        let ascent: CGFloat
    }

    private struct CachedColors {
        let isDark: Bool
        let trackCG: CGColor
        let pCoreCG: CGColor
        let eCoreCG: CGColor
        let warmCG: CGColor
        let alertCG: CGColor
        let leftCFAttrs: CFDictionary
        let pRightCFAttrs: CFDictionary
        let eRightCFAttrs: CFDictionary
    }

    private var pBuffer: [CGFloat] = []
    private var eBuffer: [CGFloat] = []
    private var pCount: Int = 0
    private var eCount: Int = 0
    private var cachedColors: CachedColors?
    private var headerLineCache: [String: CachedLine] = [:]
    private var pAvgLineCache: [Int: CachedLine] = [:]
    private var eAvgLineCache: [Int: CachedLine] = [:]

    public override var isOpaque: Bool { false }

    public override func makeBackingLayer() -> CALayer {
        let layer = super.makeBackingLayer()
        layer.contentsFormat = .RGBA8Uint
        return layer
    }

    public init() {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        pBuffer.reserveCapacity(32)
        eBuffer.reserveCapacity(16)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// Updates P-core and E-core utilization percentages (each 0...100) with zero view allocations.
    public func update(performanceCores: [Double], efficiencyCores: [Double]) {
        var dirty = (performanceCores.count != pCount) || (efficiencyCores.count != eCount)

        if pBuffer.count < performanceCores.count {
            pBuffer = [CGFloat](repeating: 0, count: performanceCores.count)
            dirty = true
        }
        if eBuffer.count < efficiencyCores.count {
            eBuffer = [CGFloat](repeating: 0, count: efficiencyCores.count)
            dirty = true
        }

        for i in 0..<performanceCores.count {
            let raw = max(0.0, min(100.0, performanceCores[i].isFinite ? performanceCores[i] : 0.0))
            // Quantize to 2% (~0.4pt on 22pt vertical bars) so sub-pixel jitter skips redraws
            let q = CGFloat((raw * 0.5).rounded() * 2.0)
            if !dirty && pBuffer[i] != q {
                dirty = true
            }
            pBuffer[i] = q
        }
        for i in 0..<efficiencyCores.count {
            let raw = max(0.0, min(100.0, efficiencyCores[i].isFinite ? efficiencyCores[i] : 0.0))
            let q = CGFloat((raw * 0.5).rounded() * 2.0)
            if !dirty && eBuffer[i] != q {
                dirty = true
            }
            eBuffer[i] = q
        }

        pCount = performanceCores.count
        eCount = efficiencyCores.count

        if dirty {
            needsDisplay = true
        }
    }

    public override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        cachedColors = nil
        headerLineCache.removeAll(keepingCapacity: true)
        pAvgLineCache.removeAll(keepingCapacity: true)
        eAvgLineCache.removeAll(keepingCapacity: true)
        needsDisplay = true
    }

    private func colors(for appearance: NSAppearance) -> CachedColors {
        let isDark = VaneTheme.isDark(appearance)
        if let cached = cachedColors, cached.isDark == isDark {
            return cached
        }
        headerLineCache.removeAll(keepingCapacity: true)
        pAvgLineCache.removeAll(keepingCapacity: true)
        eAvgLineCache.removeAll(keepingCapacity: true)

        var trackCG: CGColor!
        var pCoreCG: CGColor!
        var eCoreCG: CGColor!
        var warmCG: CGColor!
        var alertCG: CGColor!
        var tertiaryCG: CGColor!
        appearance.performAsCurrentDrawingAppearance {
            trackCG = VaneTheme.barTrack.cgColor
            pCoreCG = VaneTheme.pCore.cgColor
            eCoreCG = VaneTheme.eCore.cgColor
            warmCG = VaneTheme.warm.cgColor
            alertCG = VaneTheme.alert.cgColor
            tertiaryCG = VaneTheme.tertiaryText.cgColor
        }
        let font = VaneTheme.metricMicroFont as CTFont
        let leftCF = [kCTFontAttributeName: font, kCTForegroundColorAttributeName: tertiaryCG as Any] as CFDictionary
        let pRightCF = [kCTFontAttributeName: font, kCTForegroundColorAttributeName: pCoreCG as Any] as CFDictionary
        let eRightCF = [kCTFontAttributeName: font, kCTForegroundColorAttributeName: eCoreCG as Any] as CFDictionary

        let built = CachedColors(
            isDark: isDark,
            trackCG: trackCG,
            pCoreCG: pCoreCG,
            eCoreCG: eCoreCG,
            warmCG: warmCG,
            alertCG: alertCG,
            leftCFAttrs: leftCF,
            pRightCFAttrs: pRightCF,
            eRightCFAttrs: eRightCF
        )
        cachedColors = built
        return built
    }

    private func makeCTLine(_ text: String, attrs: CFDictionary) -> CachedLine? {
        guard let attrStr = CFAttributedStringCreate(kCFAllocatorDefault, text as CFString, attrs) else { return nil }
        let line = CTLineCreateWithAttributedString(attrStr)
        var ascent: CGFloat = 0
        var descent: CGFloat = 0
        var leading: CGFloat = 0
        let width = CGFloat(CTLineGetTypographicBounds(line, &ascent, &descent, &leading))
        return CachedLine(line: line, width: width, ascent: ascent)
    }

    private func cachedHeaderLine(_ key: String, attrs: CFDictionary) -> CachedLine? {
        if let existing = headerLineCache[key] { return existing }
        guard let built = makeCTLine(key, attrs: attrs) else { return nil }
        headerLineCache[key] = built
        return built
    }

    private func cachedAvgLine(_ avg: Int, isPerformance: Bool, attrs: CFDictionary) -> CachedLine? {
        if isPerformance {
            if let existing = pAvgLineCache[avg] { return existing }
            guard let built = makeCTLine("\(avg)%", attrs: attrs) else { return nil }
            pAvgLineCache[avg] = built
            return built
        } else {
            if let existing = eAvgLineCache[avg] { return existing }
            guard let built = makeCTLine("\(avg)%", attrs: attrs) else { return nil }
            eAvgLineCache[avg] = built
            return built
        }
    }

    public override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let rect = bounds
        guard rect.width > 12, rect.height > 16 else { return }

        let totalCores = pCount + eCount
        guard totalCores > 0 else { return }

        let palette = colors(for: effectiveAppearance)
        let headerHeight: CGFloat = 13.0
        let barTopGap: CGFloat = 3.0
        let barAreaHeight = max(8.0, rect.height - headerHeight - barTopGap)

        let hasBoth = pCount > 0 && eCount > 0
        let clusterGap: CGFloat = hasBoth ? 10.0 : 0.0
        let usableWidth = rect.width - clusterGap

        if hasBoth {
            let rawPRatio = CGFloat(pCount) / CGFloat(totalCores)
            let pRatio = min(0.76, max(0.32, rawPRatio))
            let pWidth = floor(usableWidth * pRatio)
            let eWidth = usableWidth - pWidth

            let pRect = CGRect(x: 0, y: 0, width: pWidth, height: rect.height)
            let eRect = CGRect(x: pWidth + clusterGap, y: 0, width: eWidth, height: rect.height)

            drawCluster(
                in: ctx,
                rect: pRect,
                barAreaHeight: barAreaHeight,
                title: "P-CORES",
                count: pCount,
                values: pBuffer,
                baseCG: palette.pCoreCG,
                isPerformance: true,
                rightCFAttrs: palette.pRightCFAttrs,
                palette: palette
            )
            drawCluster(
                in: ctx,
                rect: eRect,
                barAreaHeight: barAreaHeight,
                title: "E-CORES",
                count: eCount,
                values: eBuffer,
                baseCG: palette.eCoreCG,
                isPerformance: false,
                rightCFAttrs: palette.eRightCFAttrs,
                palette: palette
            )
        } else if pCount > 0 {
            drawCluster(
                in: ctx,
                rect: rect,
                barAreaHeight: barAreaHeight,
                title: "CORES",
                count: pCount,
                values: pBuffer,
                baseCG: palette.pCoreCG,
                isPerformance: true,
                rightCFAttrs: palette.pRightCFAttrs,
                palette: palette
            )
        } else {
            drawCluster(
                in: ctx,
                rect: rect,
                barAreaHeight: barAreaHeight,
                title: "E-CORES",
                count: eCount,
                values: eBuffer,
                baseCG: palette.eCoreCG,
                isPerformance: false,
                rightCFAttrs: palette.eRightCFAttrs,
                palette: palette
            )
        }
    }

    private func drawCluster(
        in ctx: CGContext,
        rect: CGRect,
        barAreaHeight: CGFloat,
        title: String,
        count: Int,
        values: [CGFloat],
        baseCG: CGColor,
        isPerformance: Bool,
        rightCFAttrs: CFDictionary,
        palette: CachedColors
    ) {
        guard count > 0, rect.width > 8 else { return }

        var sum: CGFloat = 0
        for i in 0..<count {
            sum += values[i]
        }
        let avg = max(0, min(100, Int((sum / CGFloat(count)).rounded())))

        let labelKey = rect.width >= 68 ? "\(title) · \(count)" : "\(title.prefix(1))·\(count)"
        ctx.textMatrix = .identity

        if let headerLine = cachedHeaderLine(labelKey, attrs: palette.leftCFAttrs) {
            let baselineY = rect.maxY - headerLine.ascent - 2.0
            ctx.textPosition = CGPoint(x: rect.minX, y: baselineY)
            CTLineDraw(headerLine.line, ctx)

            if let avgLine = cachedAvgLine(avg, isPerformance: isPerformance, attrs: rightCFAttrs),
               rect.width >= avgLine.width + 24 {
                ctx.textPosition = CGPoint(x: rect.maxX - avgLine.width, y: baselineY)
                CTLineDraw(avgLine.line, ctx)
            }
        }

        let barGap: CGFloat = count > 10 ? 2.5 : 3.5
        let totalGaps = barGap * CGFloat(max(0, count - 1))
        let barWidth = max(2.0, (rect.width - totalGaps) / CGFloat(count))
        let radius = min(barWidth * 0.45, 2.5)

        for i in 0..<count {
            let x = rect.minX + CGFloat(i) * (barWidth + barGap)
            let trackRect = CGRect(x: x, y: rect.minY, width: barWidth, height: barAreaHeight)
            let trackPath = CGPath(roundedRect: trackRect, cornerWidth: radius, cornerHeight: radius, transform: nil)

            ctx.setFillColor(palette.trackCG)
            ctx.addPath(trackPath)
            ctx.fillPath()

            let pct = values[i]
            if pct > 0.5 {
                let rawH = (pct / 100.0) * barAreaHeight
                let fillH = min(barAreaHeight, max(2.0, rawH))
                let fillRect = CGRect(x: x, y: rect.minY, width: barWidth, height: fillH)
                let fillCG: CGColor
                if pct >= 90.0 {
                    fillCG = palette.alertCG
                } else if pct >= 75.0 {
                    fillCG = palette.warmCG
                } else {
                    fillCG = baseCG
                }
                ctx.setFillColor(fillCG)

                let fillRadius = min(radius, fillH * 0.5)
                let fillPath = CGPath(roundedRect: fillRect, cornerWidth: fillRadius, cornerHeight: fillRadius, transform: nil)
                ctx.addPath(fillPath)
                ctx.fillPath()
            }
        }
    }
}
