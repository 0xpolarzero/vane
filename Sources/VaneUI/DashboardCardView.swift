import AppKit
import CoreGraphics
import QuartzCore

// MARK: - Label Helpers

@MainActor
public enum VaneLabels {
    public static func make(
        _ text: String = "",
        font: NSFont = VaneTheme.labelFont,
        color: NSColor = VaneTheme.primaryText,
        alignment: NSTextAlignment = .left,
        lineBreakMode: NSLineBreakMode = .byTruncatingTail
    ) -> NSTextField {
        let field = Standard8BitLabel(labelWithString: text)
        field.cachedText = text
        field.cachedColor = color
        field.font = font
        field.textColor = color
        field.alignment = alignment
        field.lineBreakMode = lineBreakMode
        field.maximumNumberOfLines = 1
        field.drawsBackground = false
        field.isBezeled = false
        field.isEditable = false
        field.isSelectable = false
        field.translatesAutoresizingMaskIntoConstraints = false
        return field
    }

    /// Creates a live-updating numeric label whose `stringValue` changes NEVER invalidate
    /// window AutoLayout constraints (eliminates 1 Hz `_updateConstraintsForSubtreeIfNeeded`).
    public static func makeMetric(
        _ text: String = "",
        font: NSFont = VaneTheme.metricSmallFont,
        color: NSColor = VaneTheme.primaryText,
        alignment: NSTextAlignment = .left,
        fixedWidth: CGFloat? = nil
    ) -> FixedMetricLabel {
        let field = FixedMetricLabel(
            text: text,
            font: font,
            color: color,
            alignment: alignment,
            fixedWidth: fixedWidth
        )
        return field
    }

    /// Pure-Swift dirty-checked text setter preventing ObjC `stringValue` bridging and
    /// redundant AppKit text layout invalidations across ~45 live labels every second.
    @inline(__always)
    public static func set(_ field: NSTextField, _ text: String) {
        if let fixed = field as? FixedMetricLabel {
            if fixed.cachedText != text {
                fixed.cachedText = text
                fixed.stringValue = text
            }
            return
        }
        if let std = field as? Standard8BitLabel {
            if std.cachedText != text {
                std.cachedText = text
                std.stringValue = text
            }
            return
        }
        if field.stringValue != text {
            field.stringValue = text
        }
    }

    /// Pure-Swift dirty-checked color setter avoiding ObjC `textColor` getter overhead.
    @inline(__always)
    public static func setColor(_ field: NSTextField, _ color: NSColor) {
        if let fixed = field as? FixedMetricLabel {
            if fixed.cachedColor !== color {
                fixed.cachedColor = color
                fixed.textColor = color
            }
            return
        }
        if let std = field as? Standard8BitLabel {
            if std.cachedColor !== color {
                std.cachedColor = color
                std.textColor = color
            }
            return
        }
        if field.textColor !== color {
            field.textColor = color
        }
    }

    /// Creates a crisp tinted SF Symbol icon view.
    public static func makeSymbol(
        _ name: String,
        pointSize: CGFloat = 11.5,
        weight: NSFont.Weight = .semibold,
        tint: NSColor = VaneTheme.secondaryText
    ) -> NSImageView {
        let iv = Standard8BitImageView()
        iv.translatesAutoresizingMaskIntoConstraints = false
        iv.imageScaling = .scaleProportionallyDown
        let config = NSImage.SymbolConfiguration(pointSize: pointSize, weight: weight)
        iv.image = NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(config)
        iv.contentTintColor = tint
        return iv
    }
}

// MARK: - PillBadgeView

/// Compact capsule status badge with tinted translucent background and subtle hairline border.
/// Used for Thermal State, Memory Pressure, 80% Hold, VPN status, SSD Temp, and hardware summary.
@MainActor
public final class PillBadgeView: NSView {
    private let label: NSTextField
    private var badgeTint: NSColor
    private var currentText: String = ""

    public override var wantsUpdateLayer: Bool { true }

    public override func makeBackingLayer() -> CALayer {
        let layer = super.makeBackingLayer()
        layer.contentsFormat = .RGBA8Uint
        return layer
    }

    public init(text: String = "", tint: NSColor = VaneTheme.nominal) {
        self.badgeTint = tint
        let lbl = FixedMetricLabel(
            text: text,
            font: VaneTheme.badgeFont,
            color: tint,
            alignment: .center,
            fixedWidth: nil,
            alwaysSuppressInvalidation: false
        )
        self.label = lbl
        self.currentText = text
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        layer?.cornerRadius = VaneTheme.badgeCornerRadius
        layer?.borderWidth = 0.5

        addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            label.topAnchor.constraint(equalTo: topAnchor, constant: 2),
            label.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -2)
        ])

        setContentHuggingPriority(.required, for: .horizontal)
        setContentCompressionResistancePriority(.required, for: .horizontal)
        updateLayer()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    public func update(text: String, tint: NSColor) {
        let textChanged = (text != currentText)
        let tintChanged = (tint !== badgeTint)
        guard textChanged || tintChanged else { return }

        if textChanged {
            // `badgeFont` uses monospaced digits, so strings with identical non-digit
            // characters and digit positions have exact identical pixel width.
            let sameWidthSkeleton = !currentText.isEmpty && Self.sameDigitSkeleton(currentText, text)
            currentText = text
            if let fixed = label as? FixedMetricLabel {
                fixed.suppressLayoutInvalidation = sameWidthSkeleton
                fixed.stringValue = text
                fixed.suppressLayoutInvalidation = false
            } else {
                label.stringValue = text
            }
        }
        if tintChanged {
            badgeTint = tint
            label.textColor = tint
            needsDisplay = true
        }
    }

    private static func sameDigitSkeleton(_ a: String, _ b: String) -> Bool {
        let au = a.utf8
        let bu = b.utf8
        guard au.count == bu.count else { return false }
        var ai = au.startIndex
        var bi = bu.startIndex
        while ai < au.endIndex {
            let ac = au[ai]
            let bc = bu[bi]
            let aDigit = (ac >= 48 && ac <= 57)
            let bDigit = (bc >= 48 && bc <= 57)
            if aDigit != bDigit { return false }
            if !aDigit && ac != bc { return false }
            au.formIndex(after: &ai)
            bu.formIndex(after: &bi)
        }
        return true
    }

    public override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    public override func updateLayer() {
        let isDark = VaneTheme.isDark(effectiveAppearance)
        let bgAlpha: CGFloat = isDark ? 0.16 : 0.12
        let borderAlpha: CGFloat = isDark ? 0.28 : 0.22
        layer?.backgroundColor = VaneTheme.resolvedCGColor(
            badgeTint.withAlphaComponent(bgAlpha),
            for: effectiveAppearance
        )
        layer?.borderColor = VaneTheme.resolvedCGColor(
            badgeTint.withAlphaComponent(borderAlpha),
            for: effectiveAppearance
        )
    }
}

// MARK: - VaneGlyphView

/// Custom CoreGraphics precision vector emblem for the Vane window header.
@MainActor
public final class VaneGlyphView: NSView {
    public override var isOpaque: Bool { false }

    public override func makeBackingLayer() -> CALayer {
        let layer = super.makeBackingLayer()
        layer.contentsFormat = .RGBA8Uint
        return layer
    }

    public init(size: CGFloat = 20) {
        super.init(frame: NSRect(x: 0, y: 0, width: size, height: size))
        translatesAutoresizingMaskIntoConstraints = false
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: size),
            heightAnchor.constraint(equalToConstant: size)
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    public override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    public override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let rect = bounds.insetBy(dx: 0.5, dy: 0.5)
        let isDark = VaneTheme.isDark(effectiveAppearance)

        // Rounded squircle tile
        let corner = rect.width * 0.26
        let tilePath = CGPath(roundedRect: rect, cornerWidth: corner, cornerHeight: corner, transform: nil)
        ctx.saveGState()
        ctx.addPath(tilePath)
        ctx.clip()

        let topColor = isDark
            ? NSColor(srgbRed: 0.14, green: 0.20, blue: 0.29, alpha: 1.0).cgColor
            : NSColor(srgbRed: 0.12, green: 0.18, blue: 0.28, alpha: 1.0).cgColor
        let botColor = isDark
            ? NSColor(srgbRed: 0.08, green: 0.11, blue: 0.16, alpha: 1.0).cgColor
            : NSColor(srgbRed: 0.07, green: 0.11, blue: 0.18, alpha: 1.0).cgColor
        let cs = CGColorSpaceCreateDeviceRGB()
        if let grad = CGGradient(colorsSpace: cs, colors: [topColor, botColor] as CFArray, locations: [0, 1]) {
            ctx.drawLinearGradient(
                grad,
                start: CGPoint(x: rect.midX, y: rect.maxY),
                end: CGPoint(x: rect.midX, y: rect.minY),
                options: []
            )
        }

        // Precision cyan V-vane / gauge needle stroke
        let w = rect.width
        let h = rect.height
        let stroke = CGMutablePath()
        stroke.move(to: CGPoint(x: rect.minX + w * 0.20, y: rect.minY + h * 0.66))
        stroke.addLine(to: CGPoint(x: rect.minX + w * 0.44, y: rect.minY + h * 0.28))
        stroke.addLine(to: CGPoint(x: rect.minX + w * 0.80, y: rect.minY + h * 0.74))

        ctx.setStrokeColor(NSColor(srgbRed: 0.22, green: 0.74, blue: 0.97, alpha: 1.0).cgColor)
        ctx.setLineWidth(1.85)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        ctx.addPath(stroke)
        ctx.strokePath()

        // Luminous apex dot
        ctx.setFillColor(NSColor(srgbRed: 0.30, green: 0.92, blue: 0.78, alpha: 1.0).cgColor)
        let dotR: CGFloat = 1.6
        ctx.fillEllipse(in: CGRect(
            x: rect.minX + w * 0.80 - dotR,
            y: rect.minY + h * 0.74 - dotR,
            width: dotR * 2,
            height: dotR * 2
        ))

        ctx.restoreGState()

        // Crisp hairline rim
        ctx.setStrokeColor(NSColor(white: 1.0, alpha: isDark ? 0.18 : 0.12).cgColor)
        ctx.setLineWidth(0.75)
        ctx.addPath(tilePath)
        ctx.strokePath()
    }
}

// MARK: - DashboardCardView

/// Reusable Mole-caliber elevated translucent card container with icon/title header,
/// optional right badge/caption, hairline border, and dynamic Dark/Light appearance updates.
@MainActor
public final class DashboardCardView: NSView {
    public let iconView: NSImageView
    public let titleLabel: NSTextField
    public let rightBadge: PillBadgeView
    public let rightSubtitle: NSTextField
    public let contentView: NSView

    private let headerStack: NSStackView

    public override var wantsUpdateLayer: Bool { true }

    public override func makeBackingLayer() -> CALayer {
        let layer = super.makeBackingLayer()
        layer.contentsFormat = .RGBA8Uint
        return layer
    }

    public init(
        title: String,
        symbolName: String,
        accentColor: NSColor,
        showsBadge: Bool = false
    ) {
        self.iconView = VaneLabels.makeSymbol(symbolName, pointSize: 11.5, weight: .semibold, tint: accentColor)
        self.titleLabel = VaneLabels.make(title, font: VaneTheme.cardTitleFont, color: VaneTheme.secondaryText)
        self.rightBadge = PillBadgeView(text: "", tint: accentColor)
        self.rightSubtitle = VaneLabels.make("", font: VaneTheme.captionMediumFont, color: VaneTheme.tertiaryText, alignment: .right)
        self.contentView = LayerBackedEmptyView()

        let spacer = LayerBackedEmptyView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)

        self.headerStack = NSStackView(views: [iconView, titleLabel, spacer, rightSubtitle, rightBadge])
        self.headerStack.orientation = .horizontal
        self.headerStack.alignment = .centerY
        self.headerStack.spacing = 5
        self.headerStack.translatesAutoresizingMaskIntoConstraints = false

        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        layer?.cornerRadius = VaneTheme.cardCornerRadius
        layer?.borderWidth = 0.75

        rightBadge.isHidden = !showsBadge
        rightSubtitle.isHidden = true

        titleLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        rightSubtitle.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)

        addSubview(headerStack)
        addSubview(contentView)

        let pad = VaneTheme.cardInnerPadding
        NSLayoutConstraint.activate([
            iconView.widthAnchor.constraint(equalToConstant: 14),
            iconView.heightAnchor.constraint(equalToConstant: 14),

            headerStack.topAnchor.constraint(equalTo: topAnchor, constant: pad - 2),
            headerStack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: pad),
            headerStack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -pad),
            headerStack.heightAnchor.constraint(greaterThanOrEqualToConstant: 17),

            contentView.topAnchor.constraint(equalTo: headerStack.bottomAnchor, constant: 5),
            contentView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: pad),
            contentView.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -pad),
            contentView.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -pad)
        ])

        updateLayer()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    public func setBadge(text: String?, tint: NSColor) {
        if let text, !text.isEmpty {
            if rightBadge.isHidden { rightBadge.isHidden = false }
            rightBadge.update(text: text, tint: tint)
        } else {
            if !rightBadge.isHidden { rightBadge.isHidden = true }
        }
    }

    public func setRightSubtitle(_ text: String?) {
        if let text, !text.isEmpty {
            if rightSubtitle.isHidden { rightSubtitle.isHidden = false }
            VaneLabels.set(rightSubtitle, text)
        } else {
            if !rightSubtitle.isHidden { rightSubtitle.isHidden = true }
        }
    }

    public override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    public override func updateLayer() {
        layer?.backgroundColor = VaneTheme.resolvedCGColor(VaneTheme.cardBackground, for: effectiveAppearance)
        layer?.borderColor = VaneTheme.resolvedCGColor(VaneTheme.cardBorder, for: effectiveAppearance)
    }
}

/// Zero-backing-store layout container view (`wantsUpdateLayer = true`, draws nothing).
@MainActor
final class LayerBackedEmptyView: NSView {
    override var wantsUpdateLayer: Bool { true }

    override func makeBackingLayer() -> CALayer {
        let layer = super.makeBackingLayer()
        layer.contentsFormat = .RGBA8Uint
        return layer
    }

    init() {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }
}

/// Standard `NSTextField` label using 8-bit `RGBA8Uint` backing stores on XDR displays
/// with pure-Swift `cachedText` / `cachedColor` dirty-checking.
@MainActor
private final class Standard8BitLabel: NSTextField {
    var cachedText: String = ""
    var cachedColor: NSColor?

    override func makeBackingLayer() -> CALayer {
        let layer = super.makeBackingLayer()
        layer.contentsFormat = .RGBA8Uint
        return layer
    }
}

/// Standard `NSImageView` using 8-bit `RGBA8Uint` backing stores on XDR displays.
@MainActor
private final class Standard8BitImageView: NSImageView {
    override func makeBackingLayer() -> CALayer {
        let layer = super.makeBackingLayer()
        layer.contentsFormat = .RGBA8Uint
        return layer
    }
}

/// High-frequency numeric `NSTextField` that suppresses AutoLayout constraint invalidation
/// when text updates on 1 Hz telemetry ticks, avoiding full-window layout walks.
@MainActor
public final class FixedMetricLabel: NSTextField {
    var cachedText: String = ""
    var cachedColor: NSColor?

    public override func makeBackingLayer() -> CALayer {
        let layer = super.makeBackingLayer()
        layer.contentsFormat = .RGBA8Uint
        return layer
    }

    private let fixedWidth: CGFloat?
    private let fixedHeight: CGFloat
    private let alwaysSuppressInvalidation: Bool
    var suppressLayoutInvalidation: Bool = false

    init(
        text: String,
        font: NSFont,
        color: NSColor,
        alignment: NSTextAlignment,
        fixedWidth: CGFloat?,
        alwaysSuppressInvalidation: Bool = true
    ) {
        self.cachedText = text
        self.cachedColor = color
        self.fixedWidth = fixedWidth
        self.fixedHeight = ceil(font.ascender - font.descender + font.leading) + 1.0
        self.alwaysSuppressInvalidation = alwaysSuppressInvalidation
        super.init(frame: .zero)
        self.font = font
        self.textColor = color
        self.alignment = alignment
        self.lineBreakMode = .byTruncatingTail
        self.maximumNumberOfLines = 1
        self.drawsBackground = false
        self.isBezeled = false
        self.isEditable = false
        self.isSelectable = false
        self.translatesAutoresizingMaskIntoConstraints = false
        self.stringValue = text
        if let fixedWidth {
            widthAnchor.constraint(equalToConstant: fixedWidth).isActive = true
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    public override var intrinsicContentSize: NSSize {
        if alwaysSuppressInvalidation {
            return NSSize(width: fixedWidth ?? NSView.noIntrinsicMetric, height: fixedHeight)
        }
        return super.intrinsicContentSize
    }

    public override func invalidateIntrinsicContentSize() {
        if alwaysSuppressInvalidation || suppressLayoutInvalidation {
            return
        }
        super.invalidateIntrinsicContentSize()
    }
}
