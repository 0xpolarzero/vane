import AppKit
import CoreGraphics

/// Pure AppKit / CoreGraphics visualization of Apple Silicon P-cores and E-cores
/// as crisp side-by-side vertical micro-bars grouped into labeled clusters.
/// Dynamically adapts to any Apple Silicon topology (e.g. 4P+4E, 12P+4E, 16P+8E).
@MainActor
public final class CoreUsageView: NSView {
    private var pBuffer: [CGFloat] = []
    private var eBuffer: [CGFloat] = []
    private var pCount: Int = 0
    private var eCount: Int = 0

    public override var isOpaque: Bool { false }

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
            let v = CGFloat(max(0.0, min(100.0, performanceCores[i].isFinite ? performanceCores[i] : 0.0)))
            if !dirty && abs(pBuffer[i] - v) > 0.4 {
                dirty = true
            }
            pBuffer[i] = v
        }
        for i in 0..<efficiencyCores.count {
            let v = CGFloat(max(0.0, min(100.0, efficiencyCores[i].isFinite ? efficiencyCores[i] : 0.0)))
            if !dirty && abs(eBuffer[i] - v) > 0.4 {
                dirty = true
            }
            eBuffer[i] = v
        }

        pCount = performanceCores.count
        eCount = efficiencyCores.count

        if dirty {
            needsDisplay = true
        }
    }

    public override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    public override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let rect = bounds
        guard rect.width > 12, rect.height > 16 else { return }

        let totalCores = pCount + eCount
        guard totalCores > 0 else { return }

        let headerHeight: CGFloat = 13.0
        let barTopGap: CGFloat = 3.0
        let barAreaHeight = max(8.0, rect.height - headerHeight - barTopGap)

        let hasBoth = pCount > 0 && eCount > 0
        let clusterGap: CGFloat = hasBoth ? 10.0 : 0.0
        let usableWidth = rect.width - clusterGap

        if hasBoth {
            // Allocate proportional horizontal space with sensible minimum for the smaller cluster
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
                baseColor: VaneTheme.pCore
            )
            drawCluster(
                in: ctx,
                rect: eRect,
                barAreaHeight: barAreaHeight,
                title: "E-CORES",
                count: eCount,
                values: eBuffer,
                baseColor: VaneTheme.eCore
            )
        } else if pCount > 0 {
            drawCluster(
                in: ctx,
                rect: rect,
                barAreaHeight: barAreaHeight,
                title: "CORES",
                count: pCount,
                values: pBuffer,
                baseColor: VaneTheme.pCore
            )
        } else {
            drawCluster(
                in: ctx,
                rect: rect,
                barAreaHeight: barAreaHeight,
                title: "E-CORES",
                count: eCount,
                values: eBuffer,
                baseColor: VaneTheme.eCore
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
        baseColor: NSColor
    ) {
        guard count > 0, rect.width > 8 else { return }

        // Compute average cluster utilization
        var sum: CGFloat = 0
        for i in 0..<count {
            sum += values[i]
        }
        let avg = Int((sum / CGFloat(count)).rounded())

        // Draw compact cluster header (left: label, right: avg %)
        let headerY = rect.maxY - 12.0
        let leftAttrs: [NSAttributedString.Key: Any] = [
            .font: VaneTheme.metricMicroFont,
            .foregroundColor: VaneTheme.tertiaryText
        ]
        let rightAttrs: [NSAttributedString.Key: Any] = [
            .font: VaneTheme.metricMicroFont,
            .foregroundColor: baseColor
        ]

        let labelText = (rect.width >= 68 ? "\(title) · \(count)" : "\(title.prefix(1))·\(count)") as NSString
        let avgText = "\(avg)%" as NSString
        let avgSize = avgText.size(withAttributes: rightAttrs)

        labelText.draw(at: CGPoint(x: rect.minX, y: headerY), withAttributes: leftAttrs)
        if rect.width >= avgSize.width + 24 {
            avgText.draw(at: CGPoint(x: rect.maxX - avgSize.width, y: headerY), withAttributes: rightAttrs)
        }

        // Draw vertical micro-bars
        let barGap: CGFloat = count > 10 ? 2.5 : 3.5
        let totalGaps = barGap * CGFloat(max(0, count - 1))
        let barWidth = max(2.0, (rect.width - totalGaps) / CGFloat(count))
        let radius = min(barWidth * 0.45, 2.5)
        let trackCG = VaneTheme.resolvedCGColor(VaneTheme.barTrack, for: effectiveAppearance)

        for i in 0..<count {
            let x = rect.minX + CGFloat(i) * (barWidth + barGap)
            let trackRect = CGRect(x: x, y: rect.minY, width: barWidth, height: barAreaHeight)
            let trackPath = CGPath(roundedRect: trackRect, cornerWidth: radius, cornerHeight: radius, transform: nil)

            ctx.saveGState()
            ctx.addPath(trackPath)
            ctx.clip()

            ctx.setFillColor(trackCG)
            ctx.fill(trackRect)

            let pct = values[i]
            if pct > 0.5 {
                let rawH = (pct / 100.0) * barAreaHeight
                let fillH = min(barAreaHeight, max(2.0, rawH))
                let fillRect = CGRect(x: x, y: rect.minY, width: barWidth, height: fillH)
                let fillColor = VaneTheme.utilizationColor(percent: Double(pct), base: baseColor)
                ctx.setFillColor(VaneTheme.resolvedCGColor(fillColor, for: effectiveAppearance))

                let fillRadius = min(radius, fillH * 0.5)
                let fillPath = CGPath(roundedRect: fillRect, cornerWidth: fillRadius, cornerHeight: fillRadius, transform: nil)
                ctx.addPath(fillPath)
                ctx.fillPath()
            }
            ctx.restoreGState()
        }
    }
}
