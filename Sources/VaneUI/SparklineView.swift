import AppKit
import CoreGraphics
import CoreText
import QuartzCore
import VaneCore

/// Pure AppKit / CoreGraphics anti-aliased vector sparkline view.
/// Supports single-series (CPU, GPU) and dual-series (Network Down/Up) modes
/// with smooth gradient area fills, subtle gridlines, and zero per-tick allocations.
@MainActor
public final class SparklineView: NSView {
    public static let maxCapacity = 64
    private static let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()

    private struct CachedDrawingResources {
        let isDark: Bool
        let subtleBgCG: CGColor
        let gridCG: CGColor
        let primaryStrokeCG: CGColor
        let primaryHaloCG: CGColor
        let primaryBaselineCG: CGColor
        let primaryGradient: CGGradient?
        let secondaryStrokeCG: CGColor?
        let secondaryGradient: CGGradient?
        let scaleCFAttrs: CFDictionary
    }

    // Pre-allocated sample buffers (reused in place, zero per-tick allocations)
    private var primaryBuffer: [CGFloat]
    private var primaryCount: Int = 0
    private var secondaryBuffer: [CGFloat]
    private var secondaryCount: Int = 0
    private var cachedResources: CachedDrawingResources?
    private var lastScaleMax: CGFloat = -1
    private var lastScaleLine: CTLine?
    private var lastScaleWidth: CGFloat = 0
    private var lastScaleAscent: CGFloat = 0
    private var lastDrawnPrimaryConstant: CGFloat?
    private var lastDrawnSecondaryConstant: CGFloat?

    public var primaryColor: NSColor {
        didSet {
            cachedResources = nil
            needsDisplay = true
        }
    }

    public var secondaryColor: NSColor? {
        didSet {
            cachedResources = nil
            needsDisplay = true
        }
    }

    /// When non-nil, y-axis is fixed to `0...fixedMax` (e.g. `100` for CPU/GPU %).
    /// When nil, y-axis auto-scales dynamically with floor `minAutoMax`.
    public var fixedMax: CGFloat? {
        didSet { needsDisplay = true }
    }

    public var minAutoMax: CGFloat = 1024.0
    public var showsGridlines: Bool = true
    public var showsEndpointDot: Bool = true
    public var autoScaleFormatter: ((CGFloat) -> String)?

    public override var isOpaque: Bool { false }
    public override var isFlipped: Bool { false }

    public override func makeBackingLayer() -> CALayer {
        let layer = super.makeBackingLayer()
        layer.contentsFormat = .RGBA8Uint
        return layer
    }

    public init(
        primaryColor: NSColor = VaneTheme.cpuAccent,
        secondaryColor: NSColor? = nil,
        fixedMax: CGFloat? = 100.0
    ) {
        self.primaryBuffer = [CGFloat](repeating: 0, count: Self.maxCapacity)
        self.secondaryBuffer = [CGFloat](repeating: 0, count: Self.maxCapacity)
        self.primaryColor = primaryColor
        self.secondaryColor = secondaryColor
        self.fixedMax = fixedMax
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        layerContentsRedrawPolicy = .onSetNeedsDisplay
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// Updates single-series data from a sequence/collection of Floats without heap allocation.
    public func update(primary values: [Float]) {
        let count = min(values.count, Self.maxCapacity)
        let startOffset = values.count - count
        var dirty = (count != primaryCount) || (secondaryCount != 0)
        secondaryCount = 0

        let eps: CGFloat = fixedMax == nil ? 0.5 : 0.05
        for i in 0..<count {
            let v = CGFloat(values[startOffset + i])
            let clean = v.isFinite ? max(0, v) : 0
            if !dirty && abs(primaryBuffer[i] - clean) > eps {
                dirty = true
            }
            primaryBuffer[i] = clean
        }
        primaryCount = count

        if dirty {
            needsDisplay = true
        }
    }

    /// Updates single-series data from a pre-filled Float buffer slice.
    public func update(primaryPointer: UnsafeBufferPointer<Float>, count rawCount: Int) {
        let count = min(rawCount, Self.maxCapacity)
        let startOffset = rawCount - count
        var dirty = (count != primaryCount) || (secondaryCount != 0)
        secondaryCount = 0

        let eps: CGFloat = fixedMax == nil ? 0.5 : 0.05
        for i in 0..<count {
            let v = CGFloat(primaryPointer[startOffset + i])
            let clean = v.isFinite ? max(0, v) : 0
            if !dirty && abs(primaryBuffer[i] - clean) > eps {
                dirty = true
            }
            primaryBuffer[i] = clean
        }
        primaryCount = count

        if dirty {
            needsDisplay = true
        }
    }

    /// Updates dual-series data (e.g. Network Download + Upload) without heap allocation.
    public func update(primary: [Float], secondary: [Float]) {
        let pCount = min(primary.count, Self.maxCapacity)
        let pStart = primary.count - pCount
        let sCount = min(secondary.count, Self.maxCapacity)
        let sStart = secondary.count - sCount

        var dirty = (pCount != primaryCount) || (sCount != secondaryCount)
        let eps: CGFloat = fixedMax == nil ? 0.5 : 0.05

        for i in 0..<pCount {
            let v = CGFloat(primary[pStart + i])
            let clean = v.isFinite ? max(0, v) : 0
            if !dirty && abs(primaryBuffer[i] - clean) > eps {
                dirty = true
            }
            primaryBuffer[i] = clean
        }
        for i in 0..<sCount {
            let v = CGFloat(secondary[sStart + i])
            let clean = v.isFinite ? max(0, v) : 0
            if !dirty && abs(secondaryBuffer[i] - clean) > eps {
                dirty = true
            }
            secondaryBuffer[i] = clean
        }

        primaryCount = pCount
        secondaryCount = sCount

        if dirty {
            needsDisplay = true
        }
    }

    /// Zero-allocation update directly from a `RingBuffer<Float>`.
    public func update(primary ring: RingBuffer<Float>) {
        update(count: ring.count) { ring[$0] }
    }

    /// Zero-allocation dual-series update directly from two `RingBuffer<Float>` instances.
    public func update(primary: RingBuffer<Float>, secondary: RingBuffer<Float>) {
        updateDual(
            primaryCount: primary.count,
            primaryAt: { primary[$0] },
            secondaryCount: secondary.count,
            secondaryAt: { secondary[$0] }
        )
    }

    /// Zero-alloc update helper using closure-based element access (ideal for RingBuffer).
    public func update(count rawCount: Int, valueAt: (Int) -> Float) {
        let count = min(rawCount, Self.maxCapacity)
        let startOffset = rawCount - count
        let hadSecondary = (secondaryCount != 0)
        let prevCount = primaryCount
        secondaryCount = 0

        let eps: CGFloat = fixedMax == nil ? 64.0 : 0.4
        var dirty = (count != prevCount) || hadSecondary
        var isFlat = (count >= 2)
        var firstVal: CGFloat = 0

        for i in 0..<count {
            let v = CGFloat(valueAt(startOffset + i))
            let clean = v.isFinite ? max(0, v) : 0
            if i == 0 {
                firstVal = clean
            } else if isFlat && abs(clean - firstVal) > eps {
                isFlat = false
            }
            if !dirty && abs(primaryBuffer[i] - clean) > eps {
                dirty = true
            }
            primaryBuffer[i] = clean
        }
        primaryCount = count

        // Skip redraw when a flat/constant line merely grows from N to N+1 samples
        if dirty && !hadSecondary && prevCount >= 2 && isFlat,
           let prevFlat = lastDrawnPrimaryConstant,
           abs(firstVal - prevFlat) <= eps {
            return
        }

        if dirty {
            lastDrawnPrimaryConstant = isFlat ? firstVal : nil
            lastDrawnSecondaryConstant = nil
            needsDisplay = true
        }
    }

    /// Zero-alloc dual-series update helper using closure-based element access.
    public func updateDual(
        primaryCount rawPCount: Int,
        primaryAt: (Int) -> Float,
        secondaryCount rawSCount: Int,
        secondaryAt: (Int) -> Float
    ) {
        let pCount = min(rawPCount, Self.maxCapacity)
        let pStart = rawPCount - pCount
        let sCount = min(rawSCount, Self.maxCapacity)
        let sStart = rawSCount - sCount

        let prevPCount = primaryCount
        let prevSCount = secondaryCount
        var dirty = (pCount != prevPCount) || (sCount != prevSCount)
        let eps: CGFloat = fixedMax == nil ? 64.0 : 0.4

        var pFlat = (pCount >= 2)
        var pFirst: CGFloat = 0
        for i in 0..<pCount {
            let v = CGFloat(primaryAt(pStart + i))
            let clean = v.isFinite ? max(0, v) : 0
            if i == 0 {
                pFirst = clean
            } else if pFlat && abs(clean - pFirst) > eps {
                pFlat = false
            }
            if !dirty && abs(primaryBuffer[i] - clean) > eps {
                dirty = true
            }
            primaryBuffer[i] = clean
        }

        var sFlat = (sCount >= 2)
        var sFirst: CGFloat = 0
        for i in 0..<sCount {
            let v = CGFloat(secondaryAt(sStart + i))
            let clean = v.isFinite ? max(0, v) : 0
            if i == 0 {
                sFirst = clean
            } else if sFlat && abs(clean - sFirst) > eps {
                sFlat = false
            }
            if !dirty && abs(secondaryBuffer[i] - clean) > eps {
                dirty = true
            }
            secondaryBuffer[i] = clean
        }

        primaryCount = pCount
        secondaryCount = sCount

        if dirty && prevPCount >= 2 && prevSCount >= 2 && pFlat && sFlat,
           let prevPFlat = lastDrawnPrimaryConstant,
           let prevSFlat = lastDrawnSecondaryConstant,
           abs(pFirst - prevPFlat) <= eps && abs(sFirst - prevSFlat) <= eps {
            return
        }

        if dirty {
            lastDrawnPrimaryConstant = pFlat ? pFirst : nil
            lastDrawnSecondaryConstant = sFlat ? sFirst : nil
            needsDisplay = true
        }
    }

    public override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        cachedResources = nil
        lastScaleMax = -1
        lastScaleLine = nil
        needsDisplay = true
    }

    private func resources(for appearance: NSAppearance) -> CachedDrawingResources {
        let isDark = VaneTheme.isDark(appearance)
        if let cached = cachedResources, cached.isDark == isDark {
            return cached
        }

        var subtleBgCG: CGColor!
        var gridCG: CGColor!
        var primaryStrokeCG: CGColor!
        var primaryHaloCG: CGColor!
        var primaryBaselineCG: CGColor!
        var primaryGradient: CGGradient?
        var secondaryStrokeCG: CGColor?
        var secondaryGradient: CGGradient?
        var tertiaryCG: CGColor!

        appearance.performAsCurrentDrawingAppearance {
            subtleBgCG = (isDark
                ? NSColor(srgbRed: 1.0, green: 1.0, blue: 1.0, alpha: 0.025)
                : NSColor(srgbRed: 0.0, green: 0.0, blue: 0.0, alpha: 0.022)).cgColor
            gridCG = VaneTheme.sparklineGrid.cgColor
            tertiaryCG = VaneTheme.tertiaryText.cgColor

            let pBase = primaryColor.cgColor
            primaryStrokeCG = pBase
            primaryHaloCG = pBase.copy(alpha: 0.28) ?? pBase
            primaryBaselineCG = pBase.copy(alpha: 0.25) ?? pBase

            let pTop = pBase.copy(alpha: isDark ? 0.28 : 0.20) ?? pBase
            let pBot = pBase.copy(alpha: 0.0) ?? pBase
            primaryGradient = CGGradient(
                colorsSpace: Self.colorSpace,
                colors: [pTop, pBot] as CFArray,
                locations: [0.0, 1.0]
            )

            if let sec = secondaryColor {
                let sBase = sec.cgColor
                secondaryStrokeCG = sBase
                let sTop = sBase.copy(alpha: isDark ? 0.14 : 0.11) ?? sBase
                let sBot = sBase.copy(alpha: 0.0) ?? sBase
                secondaryGradient = CGGradient(
                    colorsSpace: Self.colorSpace,
                    colors: [sTop, sBot] as CFArray,
                    locations: [0.0, 1.0]
                )
            }
        }

        let cfAttrs = [
            kCTFontAttributeName: VaneTheme.metricMicroFont as CTFont,
            kCTForegroundColorAttributeName: tertiaryCG as Any
        ] as CFDictionary

        let built = CachedDrawingResources(
            isDark: isDark,
            subtleBgCG: subtleBgCG,
            gridCG: gridCG,
            primaryStrokeCG: primaryStrokeCG,
            primaryHaloCG: primaryHaloCG,
            primaryBaselineCG: primaryBaselineCG,
            primaryGradient: primaryGradient,
            secondaryStrokeCG: secondaryStrokeCG,
            secondaryGradient: secondaryGradient,
            scaleCFAttrs: cfAttrs
        )
        cachedResources = built
        return built
    }

    public override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let rect = bounds
        guard rect.width > 4, rect.height > 4 else { return }

        let res = resources(for: effectiveAppearance)
        let insetTop: CGFloat = 3.5
        let insetBottom: CGFloat = 2.0
        let insetRight: CGFloat = showsEndpointDot ? 4.0 : 1.0
        let plotRect = CGRect(
            x: 1.0,
            y: insetBottom,
            width: max(1.0, rect.width - insetRight - 1.0),
            height: max(1.0, rect.height - insetTop - insetBottom)
        )

        // Subtle chart backdrop & rounded clip
        ctx.saveGState()
        let bgPath = CGPath(roundedRect: rect, cornerWidth: 5, cornerHeight: 5, transform: nil)
        ctx.addPath(bgPath)
        ctx.clip()

        ctx.setFillColor(res.subtleBgCG)
        ctx.fill(rect)

        // Subtle horizontal gridlines
        if showsGridlines {
            ctx.setStrokeColor(res.gridCG)
            ctx.setLineWidth(0.5)
            for frac in [CGFloat(0.33), CGFloat(0.67)] {
                let y = floor(plotRect.minY + plotRect.height * frac) + 0.5
                ctx.move(to: CGPoint(x: rect.minX, y: y))
                ctx.addLine(to: CGPoint(x: rect.maxX, y: y))
            }
            ctx.strokePath()
        }

        // Compute y-axis ceiling
        let yMax = computeMaxValue()

        // Draw secondary series first (behind primary)
        if let secStroke = res.secondaryStrokeCG, secondaryCount > 0 {
            drawSeries(
                in: ctx,
                buffer: secondaryBuffer,
                count: secondaryCount,
                plotRect: plotRect,
                yMax: yMax,
                strokeCG: secStroke,
                haloCG: secStroke,
                gradient: res.secondaryGradient,
                lineWidth: 1.25,
                drawDot: false
            )
        }

        // Draw primary series on top
        if primaryCount > 0 {
            drawSeries(
                in: ctx,
                buffer: primaryBuffer,
                count: primaryCount,
                plotRect: plotRect,
                yMax: yMax,
                strokeCG: res.primaryStrokeCG,
                haloCG: res.primaryHaloCG,
                gradient: res.primaryGradient,
                lineWidth: 1.5,
                drawDot: showsEndpointDot
            )
        } else {
            // Subtle baseline when empty
            ctx.setStrokeColor(res.primaryBaselineCG)
            ctx.setLineWidth(1.0)
            let y = plotRect.minY + 1.0
            ctx.move(to: CGPoint(x: plotRect.minX, y: y))
            ctx.addLine(to: CGPoint(x: plotRect.maxX, y: y))
            ctx.strokePath()
        }

        // Optional subtle top-right auto-scale indicator via cached CoreText CTLine
        if fixedMax == nil, let formatter = autoScaleFormatter {
            if abs(yMax - lastScaleMax) > 1.0 || lastScaleLine == nil {
                lastScaleMax = yMax
                let str = formatter(yMax) as CFString
                if let attrStr = CFAttributedStringCreate(kCFAllocatorDefault, str, res.scaleCFAttrs) {
                    let line = CTLineCreateWithAttributedString(attrStr)
                    var ascent: CGFloat = 0
                    var descent: CGFloat = 0
                    var leading: CGFloat = 0
                    let width = CGFloat(CTLineGetTypographicBounds(line, &ascent, &descent, &leading))
                    lastScaleLine = line
                    lastScaleWidth = width
                    lastScaleAscent = ascent
                }
            }
            if let line = lastScaleLine {
                ctx.textMatrix = .identity
                ctx.textPosition = CGPoint(
                    x: rect.maxX - lastScaleWidth - 4.0,
                    y: rect.maxY - lastScaleAscent - 2.0
                )
                CTLineDraw(line, ctx)
            }
        }

        ctx.restoreGState()
    }

    private func computeMaxValue() -> CGFloat {
        if let fixed = fixedMax, fixed > 0 {
            return fixed
        }
        var peak: CGFloat = 0
        for i in 0..<primaryCount {
            if primaryBuffer[i] > peak { peak = primaryBuffer[i] }
        }
        for i in 0..<secondaryCount {
            if secondaryBuffer[i] > peak { peak = secondaryBuffer[i] }
        }
        return max(minAutoMax, peak * 1.15)
    }

    private func drawSeries(
        in ctx: CGContext,
        buffer: [CGFloat],
        count: Int,
        plotRect: CGRect,
        yMax: CGFloat,
        strokeCG: CGColor,
        haloCG: CGColor,
        gradient: CGGradient?,
        lineWidth: CGFloat,
        drawDot: Bool
    ) {
        guard count > 0, yMax > 0 else { return }

        let slotCount = max(count - 1, 1)
        let stepX = plotRect.width / CGFloat(slotCount)

        @inline(__always)
        func point(at index: Int) -> CGPoint {
            let x: CGFloat
            if count == 1 {
                x = plotRect.maxX
            } else {
                x = plotRect.minX + CGFloat(index) * stepX
            }
            let norm = min(1.0, max(0.0, buffer[index] / yMax))
            let y = plotRect.minY + norm * plotRect.height
            return CGPoint(x: x, y: y)
        }

        let strokePath = CGMutablePath()
        let firstPt = point(at: 0)

        if count == 1 {
            strokePath.move(to: CGPoint(x: plotRect.minX, y: firstPt.y))
            strokePath.addLine(to: firstPt)
        } else {
            strokePath.move(to: firstPt)
            if count == 2 {
                strokePath.addLine(to: point(at: 1))
            } else {
                var prev = firstPt
                for i in 1..<count {
                    let curr = point(at: i)
                    let mid = CGPoint(x: (prev.x + curr.x) * 0.5, y: (prev.y + curr.y) * 0.5)
                    if i == 1 {
                        strokePath.addLine(to: mid)
                    } else {
                        strokePath.addQuadCurve(to: mid, control: prev)
                    }
                    prev = curr
                }
                strokePath.addLine(to: prev)
            }
        }

        let lastPt = point(at: count - 1)
        let startX = (count == 1) ? plotRect.minX : firstPt.x

        // Gradient area fill under curve (using cached CGGradient — zero per-tick allocation)
        if let gradient, let fillPath = strokePath.mutableCopy() {
            fillPath.addLine(to: CGPoint(x: lastPt.x, y: plotRect.minY - 2))
            fillPath.addLine(to: CGPoint(x: startX, y: plotRect.minY - 2))
            fillPath.closeSubpath()

            ctx.saveGState()
            ctx.addPath(fillPath)
            ctx.clip()
            ctx.drawLinearGradient(
                gradient,
                start: CGPoint(x: 0, y: plotRect.maxY),
                end: CGPoint(x: 0, y: plotRect.minY - 2),
                options: []
            )
            ctx.restoreGState()
        }

        // Crisp stroke
        ctx.saveGState()
        ctx.setStrokeColor(strokeCG)
        ctx.setLineWidth(lineWidth)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        ctx.addPath(strokePath)
        ctx.strokePath()

        // Luminous rightmost point indicator
        if drawDot {
            ctx.setFillColor(haloCG)
            ctx.fillEllipse(in: CGRect(x: lastPt.x - 4.0, y: lastPt.y - 4.0, width: 8.0, height: 8.0))

            ctx.setFillColor(strokeCG)
            ctx.fillEllipse(in: CGRect(x: lastPt.x - 2.0, y: lastPt.y - 2.0, width: 4.0, height: 4.0))
        }
        ctx.restoreGState()
    }
}
