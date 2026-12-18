import AppKit
import CoreGraphics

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

    /// Updates a single progress bar cleanly with dirty-checking.
    public func setProgress(_ fraction: Double, color: NSColor) {
        let clamped = CGFloat(max(0.0, min(1.0, fraction.isFinite ? fraction : 0.0)))
        if segments.count == 1,
           abs(segments[0].fraction - clamped) < 0.002,
           segments[0].color === color {
            return
        }
        segments.removeAll(keepingCapacity: true)
        segments.append(Segment(fraction: clamped, color: color))
        needsDisplay = true
    }

    /// Updates multi-segment bar values with dirty-checking and zero intermediate views.
    public func setSegments(_ newSegments: [Segment]) {
        var dirty = (newSegments.count != segments.count)
        if !dirty {
            for i in 0..<newSegments.count {
                if abs(segments[i].fraction - newSegments[i].fraction) > 0.002 ||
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
            segments.append(Segment(fraction: clamped, color: seg.color))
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

        ctx.saveGState()
        ctx.addPath(trackPath)
        ctx.clip()

        // Pill track background
        ctx.setFillColor(VaneTheme.resolvedCGColor(VaneTheme.barTrack, for: effectiveAppearance))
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

            ctx.setFillColor(VaneTheme.resolvedCGColor(seg.color, for: effectiveAppearance))
            if segments.count == 1 {
                let fillRadius = min(rect.height * 0.5, segWidth * 0.5)
                let fillPath = CGPath(roundedRect: segRect, cornerWidth: fillRadius, cornerHeight: fillRadius, transform: nil)
                ctx.addPath(fillPath)
                ctx.fillPath()
            } else {
                ctx.fill(segRect)
            }

            cursorX += segWidth
            activeDrawn += 1
        }

        ctx.restoreGState()
    }
}
