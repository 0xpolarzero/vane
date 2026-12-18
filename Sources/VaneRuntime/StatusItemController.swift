import AppKit
import CoreGraphics
import CoreText
import Foundation
import QuartzCore
import VaneCore

/// Pure hysteresis-bucketed status item width calculator.
/// Eliminates `NSStatusItem.variableLength` so normal digit updates NEVER trigger
/// `CoreAutoLayout`, `-[NSStatusItem _adjustLength]`, or `FBSScene` resize XPCs.
public enum StatusItemLengthCalculator {
    public static let minimumLength: CGFloat = 26.0
    public static let bucketStep: CGFloat = 10.0
    public static let horizontalPadding: CGFloat = 14.0
    public static let imageTitleSpacing: CGFloat = 5.0
    public static let growthHeadroom: CGFloat = 4.0
    public static let shrinkHysteresis: CGFloat = 16.0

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
        // Shrink ONLY when content is substantially narrower than current bucket (e.g., user toggled modules off).
        if clampedNeeded < currentLength - shrinkHysteresis {
            return target
        }
        return currentLength
    }
}

/// Pre-cached Retina CoreText + CoreGraphics menu bar renderer.
/// Draws tabular text, static vertical micro-bars, or the fallback Vane glyph into a single
/// reusable bitmap `CGContext` with ZERO `NSAttributedString`, ZERO `UIFoundation`,
/// ZERO `NSStatusBarButtonCell` mutations, and ZERO `CoreAutoLayout` passes.
final class MenuBarBitmapRenderer {
    private static let colorSpace = CGColorSpaceCreateDeviceRGB()
    private static let barWidth: CGFloat = 3.5
    private static let barSpacing: CGFloat = 2.0
    private static let barHeight: CGFloat = 12.5

    private let ctFont: CTFont
    private let fontAscent: CGFloat
    private let fontDescent: CGFloat
    private let asciiGlyphs: [CGGlyph]      // indexed 0..<96 for ASCII 0x20...0x7F
    private let asciiAdvances: [CGFloat]
    private var extraGlyphs: [UInt16: (glyph: CGGlyph, advance: CGFloat)] = [:]

    // Reusable scratch buffers (zero per-tick heap allocations)
    private var glyphScratch: [CGGlyph] = []
    private var posScratch: [CGPoint] = []
    private var context: CGContext?
    private var contextPixelWidth: Int = 0
    private var contextPixelHeight: Int = 0

    init(font: NSFont) {
        let ct = font as CTFont
        self.ctFont = ct
        self.fontAscent = CTFontGetAscent(ct)
        self.fontDescent = CTFontGetDescent(ct)

        var chars = [UniChar](repeating: 0, count: 96)
        for i in 0..<96 {
            chars[i] = UniChar(0x20 + i)
        }
        var glyphs = [CGGlyph](repeating: 0, count: 96)
        var advances = [CGSize](repeating: .zero, count: 96)
        CTFontGetGlyphsForCharacters(ct, &chars, &glyphs, 96)
        CTFontGetAdvancesForGlyphs(ct, .horizontal, &glyphs, &advances, 96)

        self.asciiGlyphs = glyphs
        self.asciiAdvances = advances.map(\.width)

        // Pre-cache common non-ASCII menu bar glyphs: '°' (00B0), '·' (00B7), '↓' (2193), '↑' (2191)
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

        glyphScratch.reserveCapacity(96)
        posScratch.reserveCapacity(96)
    }

    /// Measures exact content width in points (text + optional micro-bars) using the cached glyph table.
    func measureContentWidth(for state: MenuBarRenderState) -> CGFloat {
        if state.showsFallbackGlyph {
            return 16.0
        }
        let barsWidth = microBarsWidth(count: state.style == .microBars ? state.bars.count : 0)
        let textWidth = measureTextWidth(state.text)
        let gap: CGFloat = (barsWidth > 0 && textWidth > 0) ? StatusItemLengthCalculator.imageTitleSpacing : 0
        return ceil(barsWidth + gap + textWidth)
    }

    /// Renders `state` into a crisp Retina `CGImage` sized to `(widthPt, heightPt)`.
    func renderImage(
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

        let fg: (CGFloat, CGFloat, CGFloat, CGFloat) = state.isDarkAppearance
            ? (1.0, 1.0, 1.0, 0.96)
            : (0.0, 0.0, 0.0, 0.88)

        if state.showsFallbackGlyph {
            drawVaneGlyph(in: ctx, widthPt: widthPt, heightPt: heightPt, color: fg)
        } else {
            let showBars = (state.style == .microBars && !state.bars.isEmpty)
            let barsWidth = microBarsWidth(count: showBars ? state.bars.count : 0)
            let textWidth = measureTextWidth(state.text)
            let gap: CGFloat = (barsWidth > 0 && textWidth > 0) ? StatusItemLengthCalculator.imageTitleSpacing : 0
            let totalContentWidth = barsWidth + gap + textWidth
            var cursorX = max(4.0, ((widthPt - totalContentWidth) * 0.5).rounded(.down))

            if showBars {
                drawMicroBars(
                    state.bars,
                    atX: cursorX,
                    heightPt: heightPt,
                    isDark: state.isDarkAppearance,
                    in: ctx
                )
                cursorX += barsWidth + gap
            }

            if !state.text.isEmpty {
                let baselineY = ((heightPt - (fontAscent + fontDescent)) * 0.5 + fontDescent).rounded(.toNearestOrAwayFromZero)
                drawText(state.text, atX: cursorX, baselineY: baselineY, color: fg, in: ctx)
            }
        }

        ctx.restoreGState()
        return ctx.makeImage()
    }

    // MARK: - Private Drawing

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
            space: Self.colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return nil
        }
        context = created
        contextPixelWidth = pixelWidth
        contextPixelHeight = pixelHeight
        return created
    }

    private func microBarsWidth(count: Int) -> CGFloat {
        guard count > 0 else { return 0 }
        return CGFloat(count) * Self.barWidth + CGFloat(max(0, count - 1)) * Self.barSpacing
    }

    private func measureTextWidth(_ text: String) -> CGFloat {
        guard !text.isEmpty else { return 0 }
        var total: CGFloat = 0
        for codeUnit in text.utf16 {
            if codeUnit >= 0x20 && codeUnit <= 0x7F {
                let idx = Int(codeUnit - 0x20)
                if asciiGlyphs[idx] != 0 {
                    total += asciiAdvances[idx]
                    continue
                }
            } else if let cached = extraGlyphs[codeUnit] {
                total += cached.advance
                continue
            }
            return measureTextFallback(text)
        }
        return total
    }

    private func measureTextFallback(_ text: String) -> CGFloat {
        let attr = CFAttributedStringCreate(
            kCFAllocatorDefault,
            text as CFString,
            [kCTFontAttributeName: ctFont] as CFDictionary
        )!
        let line = CTLineCreateWithAttributedString(attr)
        return CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
    }

    private func drawText(
        _ text: String,
        atX startX: CGFloat,
        baselineY: CGFloat,
        color: (CGFloat, CGFloat, CGFloat, CGFloat),
        in ctx: CGContext
    ) {
        glyphScratch.removeAll(keepingCapacity: true)
        posScratch.removeAll(keepingCapacity: true)

        var x = startX
        var allCached = true

        for codeUnit in text.utf16 {
            let glyph: CGGlyph
            let advance: CGFloat
            if codeUnit >= 0x20 && codeUnit <= 0x7F {
                let idx = Int(codeUnit - 0x20)
                glyph = asciiGlyphs[idx]
                advance = asciiAdvances[idx]
            } else if let cached = extraGlyphs[codeUnit] {
                glyph = cached.glyph
                advance = cached.advance
            } else {
                allCached = false
                break
            }
            if glyph == 0 && codeUnit != 0x20 {
                allCached = false
                break
            }
            glyphScratch.append(glyph)
            posScratch.append(CGPoint(x: x, y: baselineY))
            x += advance
        }

        if allCached {
            guard !glyphScratch.isEmpty else { return }
            ctx.setFillColor(red: color.0, green: color.1, blue: color.2, alpha: color.3)
            glyphScratch.withUnsafeBufferPointer { gBuf in
                posScratch.withUnsafeBufferPointer { pBuf in
                    CTFontDrawGlyphs(ctFont, gBuf.baseAddress!, pBuf.baseAddress!, gBuf.count, ctx)
                }
            }
        } else {
            let cgColor = CGColor(colorSpace: Self.colorSpace, components: [color.0, color.1, color.2, color.3])!
            let attr = CFAttributedStringCreate(
                kCFAllocatorDefault,
                text as CFString,
                [
                    kCTFontAttributeName: ctFont,
                    kCTForegroundColorAttributeName: cgColor
                ] as CFDictionary
            )!
            let line = CTLineCreateWithAttributedString(attr)
            ctx.textPosition = CGPoint(x: startX, y: baselineY)
            CTLineDraw(line, ctx)
        }
    }

    private func drawMicroBars(
        _ bars: [MicroBarDescriptor],
        atX startX: CGFloat,
        heightPt: CGFloat,
        isDark: Bool,
        in ctx: CGContext
    ) {
        let baseY = ((heightPt - Self.barHeight) * 0.5).rounded(.toNearestOrAwayFromZero)
        let trackRGBA: (CGFloat, CGFloat, CGFloat, CGFloat) = isDark
            ? (1.0, 1.0, 1.0, 0.22)
            : (0.0, 0.0, 0.0, 0.16)
        let radius = Self.barWidth * 0.45

        for (index, bar) in bars.enumerated() {
            let x = startX + CGFloat(index) * (Self.barWidth + Self.barSpacing)
            let trackRect = CGRect(x: x, y: baseY, width: Self.barWidth, height: Self.barHeight)

            ctx.setFillColor(red: trackRGBA.0, green: trackRGBA.1, blue: trackRGBA.2, alpha: trackRGBA.3)
            ctx.addPath(CGPath(roundedRect: trackRect, cornerWidth: radius, cornerHeight: radius, transform: nil))
            ctx.fillPath()

            if bar.level > 0 {
                let fraction = CGFloat(bar.level) / 10.0
                let fillHeight = max(2.2, (Self.barHeight * fraction).rounded(.toNearestOrAwayFromZero))
                let fillRect = CGRect(x: x, y: baseY, width: Self.barWidth, height: min(Self.barHeight, fillHeight))
                let c = barColor(for: bar, isDark: isDark)
                ctx.setFillColor(red: c.0, green: c.1, blue: c.2, alpha: c.3)
                let fillRadius = min(radius, fillRect.height * 0.45)
                ctx.addPath(CGPath(roundedRect: fillRect, cornerWidth: fillRadius, cornerHeight: fillRadius, transform: nil))
                ctx.fillPath()
            }
        }
    }

    private func drawVaneGlyph(
        in ctx: CGContext,
        widthPt: CGFloat,
        heightPt: CGFloat,
        color: (CGFloat, CGFloat, CGFloat, CGFloat)
    ) {
        let cx = widthPt * 0.5
        let cy = heightPt * 0.5 - 0.5
        ctx.setStrokeColor(red: color.0, green: color.1, blue: color.2, alpha: color.3)
        ctx.setFillColor(red: color.0, green: color.1, blue: color.2, alpha: color.3)
        ctx.setLineWidth(1.5)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)

        ctx.addArc(center: CGPoint(x: cx, y: cy), radius: 5.5, startAngle: .pi * 0.15, endAngle: .pi * 0.85, clockwise: false)
        ctx.strokePath()
        ctx.move(to: CGPoint(x: cx, y: cy))
        ctx.addLine(to: CGPoint(x: cx + 3.4, y: cy + 3.7))
        ctx.strokePath()
        ctx.fillEllipse(in: CGRect(x: cx - 1.3, y: cy - 1.3, width: 2.6, height: 2.6))
    }

    private func barColor(for bar: MicroBarDescriptor, isDark: Bool) -> (CGFloat, CGFloat, CGFloat, CGFloat) {
        if bar.kind == .battery {
            if bar.level <= 2 {
                return isDark ? (1.0, 0.34, 0.32, 1.0) : (0.85, 0.15, 0.15, 1.0)
            }
            return isDark ? (0.30, 0.85, 0.48, 1.0) : (0.14, 0.64, 0.30, 1.0)
        }
        if bar.level >= 9 {
            return isDark ? (1.0, 0.34, 0.32, 1.0) : (0.85, 0.15, 0.15, 1.0)
        }
        if bar.level >= 7 {
            return isDark ? (1.0, 0.68, 0.22, 1.0) : (0.86, 0.48, 0.04, 1.0)
        }
        switch bar.kind {
        case .cpu: return isDark ? (0.32, 0.72, 1.0, 1.0) : (0.04, 0.48, 0.90, 1.0)
        case .gpu: return isDark ? (0.72, 0.52, 1.0, 1.0) : (0.48, 0.26, 0.86, 1.0)
        case .memory: return isDark ? (0.28, 0.84, 0.72, 1.0) : (0.06, 0.60, 0.52, 1.0)
        case .thermal: return isDark ? (1.0, 0.56, 0.30, 1.0) : (0.85, 0.36, 0.10, 1.0)
        case .fan: return isDark ? (0.45, 0.82, 0.95, 1.0) : (0.12, 0.56, 0.74, 1.0)
        case .network: return isDark ? (0.36, 0.86, 0.52, 1.0) : (0.14, 0.64, 0.32, 1.0)
        case .battery: return isDark ? (0.30, 0.85, 0.48, 1.0) : (0.14, 0.64, 0.30, 1.0)
        }
    }
}

/// Click-through layer-backed subview inside `NSStatusBarButton` that displays the pre-rendered
/// Retina `CGImage` directly via `CALayer.contents` without ever touching `NSStatusBarButtonCell`
/// or triggering `CoreAutoLayout` / `-[NSStatusItem _adjustLength]`.
@MainActor
private final class MenuBarDisplayView: NSView {
    var onAppearanceChanged: (() -> Void)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        translatesAutoresizingMaskIntoConstraints = true
        autoresizingMask = [.width, .height]
        wantsLayer = true
        layerContentsRedrawPolicy = .never
        layer?.contentsGravity = .center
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
/// - Zero-AutoLayout direct `CALayer.contents` rendering via pre-cached CoreText glyphs,
/// - Lazy right-click native `NSMenu` and passive Dark/Light appearance observation.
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
    private var lastObservedDarkAppearance: Bool
    private var isPanelOpenForMenu: Bool = false
    private var isPinnedForMenu: Bool = false

    // Lazy context menu allocated only on first right-click to keep idle footprint minimal.
    private var contextMenu: NSMenu?
    private var openMenuItem: NSMenuItem?
    private var pinMenuItem: NSMenuItem?

    private nonisolated(unsafe) var themeObserver: NSObjectProtocol?
    private nonisolated(unsafe) var appearanceObservation: NSKeyValueObservation?

    public init(callbacks: Callbacks = Callbacks()) {
        self.callbacks = callbacks
        // Fixed numeric length from creation — NEVER `NSStatusItem.variableLength`!
        let initialLength = StatusItemLengthCalculator.minimumLength
        self.statusItem = NSStatusBar.system.statusItem(withLength: initialLength)
        self.appliedLength = initialLength

        let font = NSFont.monospacedDigitSystemFont(ofSize: 12.0, weight: .medium)
        self.bitmapRenderer = MenuBarBitmapRenderer(font: font)

        let initialDark = Self.resolveIsDark(for: statusItem.button)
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

    /// Current menu bar dark/light state.
    public var isDarkAppearance: Bool {
        Self.resolveIsDark(for: statusItem.button)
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
        guard state != lastAppliedState,
              let button = statusItem.button,
              let displayView else {
            return
        }
        lastAppliedState = state

        // 1. Measure via cached glyph advance table (~5 ns) and update bucketed length ONLY on bucket crossing.
        let contentWidth = bitmapRenderer.measureContentWidth(for: state)
        let neededWidth = contentWidth + StatusItemLengthCalculator.horizontalPadding
        let nextLength = StatusItemLengthCalculator.nextLength(
            neededWidth: neededWidth,
            currentLength: appliedLength
        )
        if nextLength != appliedLength {
            appliedLength = nextLength
            statusItem.length = nextLength
            displayView.frame = NSRect(x: 0, y: 0, width: nextLength, height: max(22.0, button.bounds.height))
        }

        // 2. Render crisp Retina CGImage into the reusable CGContext and assign directly to CALayer.contents.
        let heightPt = max(22.0, button.bounds.height)
        let scale = button.window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2.0
        let cgImage = bitmapRenderer.renderImage(
            state: state,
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

    // MARK: - Appearance Observation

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

    private func checkAppearanceDidChange() {
        let isDark = Self.resolveIsDark(for: statusItem.button)
        guard isDark != lastObservedDarkAppearance else { return }
        lastObservedDarkAppearance = isDark
        lastAppliedState = nil
        callbacks.onAppearanceChanged(isDark)
    }

    private static func resolveIsDark(for button: NSStatusBarButton?) -> Bool {
        let appearance = button?.effectiveAppearance ?? NSApp?.effectiveAppearance
        if let name = appearance?.name {
            if name == .darkAqua || name == .vibrantDark { return true }
            if name == .aqua || name == .vibrantLight { return false }
        }
        return appearance?.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
    }
}
