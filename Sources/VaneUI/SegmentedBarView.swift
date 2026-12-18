import AppKit
import CoreGraphics
import QuartzCore

/// Pure AppKit / CoreGraphics multi-segment rounded horizontal bar.
/// Used for Memory breakdown (App / Wired / Compressed / Cached),
/// Disk breakdown (Used / Purgeable), and single-value thermal, fan, and battery bars.
@MainActor
public final class SegmentedBarView: NSView {
    public struct Segment {
        public var fraction: CGFloat
        public var color: NSColor

        public init(fraction: CGFloat, color: NSColor) {
            self.fraction = fraction
            self.color = color
        }
    }

    private var segments: [Segment] = []
    public var segmentGap: CGFloat = 1.5

    public override var isOpaque: Bool { false }

    public override func makeBackingLayer() -> CALayer {
        let layer = super.makeBackingLayer()
        layer.contentsFormat = .RGBA8Uint
        return layer
    }

    public init(height: CGFloat = 7.0) {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        segments.reserveCapacity(6)
        heightAnchor.constraint(equalToConstant: height).isActive = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// Updates a single progress bar cleanly with quantized dirty-checking.
    public func setProgress(_ fraction: Double, color: NSColor) {
        let clamped = CGFloat(max(0.0, min(1.0, fraction.isFinite ? fraction : 0.0)))
        let quantized = (clamped * 200.0).rounded() / 200.0
        if segments.count == 1,
           abs(segments[0].fraction - quantized) < 0.005,
           segments[0].color === color {
            return
        }
        segments.removeAll(keepingCapacity: true)
        segments.append(Segment(fraction: quantized, color: color))
        needsDisplay = true
    }

    /// Updates multi-segment bar values with quantized dirty-checking and zero intermediate views.
    public func setSegments(_ newSegments: [Segment]) {
        var dirty = (newSegments.count != segments.count)
        if !dirty {
            for i in 0..<newSegments.count {
                let q = (max(0, min(1, newSegments[i].fraction.isFinite ? newSegments[i].fraction : 0)) * 200.0).rounded() / 200.0
                if abs(segments[i].fraction - q) >= 0.005 ||
                    segments[i].color !== newSegments[i].color {
                    dirty = true
                    break
                }
            }
        }
        guard dirty else { return }

        segments.removeAll(keepingCapacity: true)
        for seg in newSegments {
            let clamped = max(0, min(1, seg.fraction.isFinite ? seg.fraction : 0))
            let q = (clamped * 200.0).rounded() / 200.0
            segments.append(Segment(fraction: q, color: seg.color))
        }
        needsDisplay = true
    }

    public override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    public override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let rect = bounds
        guard rect.width > 2, rect.height > 1 else { return }

        let radius = min(rect.height * 0.5, VaneTheme.barCornerRadius)
        let trackPath = CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)

        // Fast path for single progress bars: skip CGContext clip mask completely
        if segments.count <= 1 {
            ctx.setFillColor(VaneTheme.barTrack.cgColor)
            ctx.addPath(trackPath)
            ctx.fillPath()

            if let seg = segments.first, seg.fraction > 0.002 {
                let segWidth = min(max(seg.fraction * rect.width, 2.0), rect.width)
                let segRect = CGRect(x: 0, y: 0, width: segWidth, height: rect.height)
                let fillRadius = min(rect.height * 0.5, segWidth * 0.5)
                let fillPath = CGPath(roundedRect: segRect, cornerWidth: fillRadius, cornerHeight: fillRadius, transform: nil)
                ctx.setFillColor(seg.color.cgColor)
                ctx.addPath(fillPath)
                ctx.fillPath()
            }
            return
        }

        ctx.saveGState()
        ctx.addPath(trackPath)
        ctx.clip()

        // Pill track background (`draw(_:)` already executes in `effectiveAppearance`)
        ctx.setFillColor(VaneTheme.barTrack.cgColor)
        ctx.fill(rect)

        // Draw active segments left-to-right
        var cursorX: CGFloat = 0
        var activeDrawn = 0

        for seg in segments {
            guard seg.fraction > 0.002 else { continue }
            if activeDrawn > 0 {
                cursorX += segmentGap
            }
            if cursorX >= rect.width { break }

            let rawWidth = seg.fraction * rect.width
            let segWidth = min(max(rawWidth, 2.0), rect.width - cursorX)
            let segRect = CGRect(x: cursorX, y: 0, width: segWidth, height: rect.height)

            ctx.setFillColor(seg.color.cgColor)
            ctx.fill(segRect)

            cursorX += segWidth
            activeDrawn += 1
        }

        ctx.restoreGState()
    }
}
