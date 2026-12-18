import AppKit
import CoreGraphics
import QuartzCore
import VaneCore

/// Root dashboard view controller managing the native vibrancy backdrop, Mole-caliber
/// header bar (Vane glyph, hardware badge, pill tab bar, Pin & Quit buttons),
/// keyboard shortcuts, and lazily instantiated tab controllers.
@MainActor
public final class VaneRootViewController: NSViewController {
    var onTabChanged: ((VaneTab) -> Void)?
    var onSettingsChanged: ((VaneSettings) -> Void)?
    var onLaunchAtLoginChanged: ((Bool) -> Void)?
    var onTogglePin: (() -> Void)?
    var onTerminateProcess: ((pid_t, Bool) -> Result<Void, ProcessTerminationError>)?
    var onProcessQueryChanged: ((ProcessSortKey, String) -> Void)?
    var onRequestQuit: (() -> Void)?
    var onRequestEscapeClose: (() -> Void)?

    private let topology: HardwareTopology
    private var settings: VaneSettings
    private var launchAtLoginEnabled: Bool
    private(set) var activeTab: VaneTab = .overview
    private(set) var currentProcessSortKey: ProcessSortKey = .cpu
    private(set) var currentProcessFilter: String = ""

    // Latest cached telemetry so newly switched tabs hydrate immediately
    private var lastSnapshot: TelemetrySnapshot = .empty
    private var lastHistory: TelemetryHistory = TelemetryHistory()
    private var lastProcesses: [ProcessSample] = []
    private var lastBluetooth: [BluetoothDeviceReading] = []
    private var hasReceivedSnapshot: Bool = false

    // Chrome subviews
    private var rootContainer: VaneRootContainerView!
    private var visualEffectView: NSVisualEffectView!
    private var backdropTintView: BackdropTintView!
    private var headerView: NSView!
    private var hardwareBadge: PillBadgeView!
    private var tabBar: PillTabBarView!
    private var pinButton: HeaderIconButton!
    private var quitButton: HeaderIconButton!
    private var contentContainer: NSView!

    // Tab controllers (secondary tabs built lazily to minimize memory footprint)
    private var overviewVC: OverviewViewController?
    private var processesVC: ProcessesViewController?
    private var sensorsVC: SensorsViewController?
    private var settingsVC: SettingsViewController?
    private weak var currentTabVC: NSViewController?

    init(
        topology: HardwareTopology,
        settings: VaneSettings,
        launchAtLoginEnabled: Bool,
        initialTab: VaneTab = .overview,
        isPinned: Bool = false
    ) {
        self.topology = topology
        self.settings = settings
        self.launchAtLoginEnabled = launchAtLoginEnabled
        self.activeTab = initialTab
        super.init(nibName: nil, bundle: nil)
        self.initialPinState = isPinned
    }

    private var initialPinState: Bool = false

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    public override func loadView() {
        rootContainer = VaneRootContainerView(
            frame: NSRect(x: 0, y: 0, width: VaneTheme.panelWidth, height: VaneTheme.panelHeight)
        )
        rootContainer.onSelectTabShortcut = { [weak self] tab in
            self?.selectTab(tab, notify: true)
        }
        rootContainer.onQuitShortcut = { [weak self] in
            self?.onRequestQuit?()
        }
        rootContainer.onEscapeShortcut = { [weak self] in
            self?.onRequestEscapeClose?()
        }
        self.view = rootContainer

        // 1. Native macOS vibrancy backdrop
        visualEffectView = NSVisualEffectView()
        visualEffectView.translatesAutoresizingMaskIntoConstraints = false
        visualEffectView.material = .hudWindow
        visualEffectView.blendingMode = .behindWindow
        visualEffectView.state = .active
        rootContainer.addSubview(visualEffectView)

        // 2. Subtle tinted surface layer ensuring consistent Dark/Light contrast
        backdropTintView = BackdropTintView()
        rootContainer.addSubview(backdropTintView)

        // 3. Header bar (~46pt)
        headerView = buildHeaderView()
        rootContainer.addSubview(headerView)

        let headerDivider = HairlineDividerView()
        rootContainer.addSubview(headerDivider)

        // 4. Tab content host
        contentContainer = LayerBackedEmptyView()
        rootContainer.addSubview(contentContainer)

        NSLayoutConstraint.activate([
            visualEffectView.topAnchor.constraint(equalTo: rootContainer.topAnchor),
            visualEffectView.leadingAnchor.constraint(equalTo: rootContainer.leadingAnchor),
            visualEffectView.trailingAnchor.constraint(equalTo: rootContainer.trailingAnchor),
            visualEffectView.bottomAnchor.constraint(equalTo: rootContainer.bottomAnchor),

            backdropTintView.topAnchor.constraint(equalTo: rootContainer.topAnchor),
            backdropTintView.leadingAnchor.constraint(equalTo: rootContainer.leadingAnchor),
            backdropTintView.trailingAnchor.constraint(equalTo: rootContainer.trailingAnchor),
            backdropTintView.bottomAnchor.constraint(equalTo: rootContainer.bottomAnchor),

            headerView.topAnchor.constraint(equalTo: rootContainer.topAnchor),
            headerView.leadingAnchor.constraint(equalTo: rootContainer.leadingAnchor),
            headerView.trailingAnchor.constraint(equalTo: rootContainer.trailingAnchor),
            headerView.heightAnchor.constraint(equalToConstant: VaneTheme.headerHeight),

            headerDivider.topAnchor.constraint(equalTo: headerView.bottomAnchor),
            headerDivider.leadingAnchor.constraint(equalTo: rootContainer.leadingAnchor),
            headerDivider.trailingAnchor.constraint(equalTo: rootContainer.trailingAnchor),

            contentContainer.topAnchor.constraint(equalTo: headerDivider.bottomAnchor),
            contentContainer.leadingAnchor.constraint(equalTo: rootContainer.leadingAnchor),
            contentContainer.trailingAnchor.constraint(equalTo: rootContainer.trailingAnchor),
            contentContainer.bottomAnchor.constraint(equalTo: rootContainer.bottomAnchor)
        ])

        updatePinState(initialPinState)
        selectTab(activeTab, notify: false)
        enforce8BitContentsFormat(on: rootContainer)
    }

    public override func viewDidAppear() {
        super.viewDidAppear()
        view.window?.colorSpace = .sRGB
        enforce8BitContentsFormat(on: rootContainer)
    }

    private func enforce8BitContentsFormat(on target: NSView) {
        if !(target is NSVisualEffectView), let layer = target.layer {
            if layer.contentsFormat != .RGBA8Uint {
                layer.contentsFormat = .RGBA8Uint
            }
        }
        for child in target.subviews {
            enforce8BitContentsFormat(on: child)
        }
    }

    private func buildHeaderView() -> NSView {
        let header = HeaderDragView()

        let glyph = VaneGlyphView(size: 20)
        let titleLabel = VaneLabels.make("Vane", font: VaneTheme.brandTitleFont, color: VaneTheme.primaryText)
        hardwareBadge = PillBadgeView(text: topology.summaryBadge, tint: VaneTheme.cpuAccent)

        let brandStack = NSStackView(views: [glyph, titleLabel, hardwareBadge])
        brandStack.orientation = .horizontal
        brandStack.alignment = .centerY
        brandStack.spacing = 6
        brandStack.translatesAutoresizingMaskIntoConstraints = false

        tabBar = PillTabBarView()
        tabBar.onSelectTab = { [weak self] tab in
            self?.selectTab(tab, notify: true)
        }

        pinButton = HeaderIconButton(
            symbolName: "pin",
            activeSymbolName: "pin.fill",
            activeTint: VaneTheme.cpuAccent,
            toolTip: "Pin / Detach Floating Window"
        )
        pinButton.onClick = { [weak self] in
            self?.onTogglePin?()
        }

        quitButton = HeaderIconButton(
            symbolName: "power",
            activeTint: VaneTheme.alert,
            toolTip: "Quit Vane (⌘Q)"
        )
        quitButton.onClick = { [weak self] in
            self?.onRequestQuit?()
        }

        let actionsStack = NSStackView(views: [pinButton, quitButton])
        actionsStack.orientation = .horizontal
        actionsStack.alignment = .centerY
        actionsStack.spacing = 5
        actionsStack.translatesAutoresizingMaskIntoConstraints = false

        header.addSubview(brandStack)
        header.addSubview(tabBar)
        header.addSubview(actionsStack)

        NSLayoutConstraint.activate([
            brandStack.leadingAnchor.constraint(equalTo: header.leadingAnchor, constant: VaneTheme.outerPadding),
            brandStack.centerYAnchor.constraint(equalTo: header.centerYAnchor),

            actionsStack.trailingAnchor.constraint(equalTo: header.trailingAnchor, constant: -VaneTheme.outerPadding),
            actionsStack.centerYAnchor.constraint(equalTo: header.centerYAnchor),

            tabBar.trailingAnchor.constraint(equalTo: actionsStack.leadingAnchor, constant: -8),
            tabBar.centerYAnchor.constraint(equalTo: header.centerYAnchor),
            tabBar.leadingAnchor.constraint(greaterThanOrEqualTo: brandStack.trailingAnchor, constant: 8)
        ])

        return header
    }

    // MARK: - Tab Management

    func selectTab(_ tab: VaneTab, notify: Bool) {
        let changed = (tab != activeTab)
        activeTab = tab
        if isViewLoaded {
            tabBar.select(tab, notify: false)
            mountTabViewController(for: tab)
        }
        if notify && changed {
            onTabChanged?(tab)
        }
    }

    private func mountTabViewController(for tab: VaneTab) {
        let nextVC = controller(for: tab)
        if currentTabVC === nextVC {
            hydrate(tab: tab)
            return
        }

        if let prev = currentTabVC {
            prev.view.removeFromSuperview()
            prev.removeFromParent()
        }

        addChild(nextVC)
        let childView = nextVC.view
        childView.translatesAutoresizingMaskIntoConstraints = false
        contentContainer.addSubview(childView)

        NSLayoutConstraint.activate([
            childView.topAnchor.constraint(equalTo: contentContainer.topAnchor),
            childView.leadingAnchor.constraint(equalTo: contentContainer.leadingAnchor),
            childView.trailingAnchor.constraint(equalTo: contentContainer.trailingAnchor),
            childView.bottomAnchor.constraint(equalTo: contentContainer.bottomAnchor)
        ])

        currentTabVC = nextVC
        enforce8BitContentsFormat(on: childView)
        hydrate(tab: tab)
    }

    private func controller(for tab: VaneTab) -> NSViewController {
        switch tab {
        case .overview:
            if let vc = overviewVC { return vc }
            let vc = OverviewViewController(topology: topology)
            overviewVC = vc
            return vc

        case .processes:
            if let vc = processesVC { return vc }
            let vc = ProcessesViewController()
            vc.onQueryChanged = { [weak self] sortKey, filter in
                self?.currentProcessSortKey = sortKey
                self?.currentProcessFilter = filter
                self?.onProcessQueryChanged?(sortKey, filter)
            }
            vc.onTerminateProcess = { [weak self] pid, force in
                self?.onTerminateProcess?(pid, force) ?? .failure(.processNotFound(pid: pid))
            }
            processesVC = vc
            return vc

        case .sensors:
            if let vc = sensorsVC { return vc }
            let vc = SensorsViewController()
            sensorsVC = vc
            return vc

        case .settings:
            if let vc = settingsVC { return vc }
            let vc = SettingsViewController(
                topology: topology,
                settings: settings,
                launchAtLoginEnabled: launchAtLoginEnabled
            )
            vc.onSettingsChanged = { [weak self] updated in
                self?.settings = updated
                self?.onSettingsChanged?(updated)
            }
            vc.onLaunchAtLoginChanged = { [weak self] enabled in
                self?.launchAtLoginEnabled = enabled
                self?.onLaunchAtLoginChanged?(enabled)
            }
            vc.onRequestQuit = { [weak self] in
                self?.onRequestQuit?()
            }
            settingsVC = vc
            return vc
        }
    }

    private func hydrate(tab: VaneTab) {
        switch tab {
        case .overview:
            if hasReceivedSnapshot {
                overviewVC?.update(snapshot: lastSnapshot, history: lastHistory)
            }
            overviewVC?.updateBluetooth(lastBluetooth)
        case .processes:
            processesVC?.updateProcesses(lastProcesses)
        case .sensors:
            if hasReceivedSnapshot {
                sensorsVC?.update(snapshot: lastSnapshot)
            }
        case .settings:
            settingsVC?.apply(settings: settings, launchAtLoginEnabled: launchAtLoginEnabled)
        }
    }

    // MARK: - Live In-Place Updates

    func update(snapshot: TelemetrySnapshot, history: TelemetryHistory) {
        lastSnapshot = snapshot
        lastHistory = history
        hasReceivedSnapshot = true

        guard isViewLoaded else { return }
        switch activeTab {
        case .overview:
            overviewVC?.update(snapshot: snapshot, history: history)
        case .sensors:
            sensorsVC?.update(snapshot: snapshot)
        case .processes, .settings:
            break
        }
    }

    func updateProcesses(_ processes: [ProcessSample]) {
        lastProcesses = processes
        if activeTab == .processes {
            processesVC?.updateProcesses(processes)
        }
    }

    func updateBluetooth(_ devices: [BluetoothDeviceReading]) {
        lastBluetooth = devices
        if activeTab == .overview {
            overviewVC?.updateBluetooth(devices)
        }
    }

    func updateSettings(_ newSettings: VaneSettings, launchAtLoginEnabled: Bool? = nil) {
        self.settings = newSettings
        if let login = launchAtLoginEnabled {
            self.launchAtLoginEnabled = login
        }
        settingsVC?.apply(settings: newSettings, launchAtLoginEnabled: self.launchAtLoginEnabled)
    }

    func updatePinState(_ pinned: Bool) {
        initialPinState = pinned
        guard isViewLoaded else { return }
        pinButton.isActive = pinned
        pinButton.toolTip = pinned ? "Unpin (Snap Back to Menu Bar)" : "Pin / Detach Floating Window"
    }

    func applyAppearance(_ appearance: NSAppearance?) {
        guard isViewLoaded else { return }
        view.appearance = appearance
        let isDark = VaneTheme.isDark(view.effectiveAppearance)
        visualEffectView.material = isDark ? .hudWindow : .popover
        refreshAppearanceRecursively(view)
    }

    private func refreshAppearanceRecursively(_ target: NSView) {
        target.viewDidChangeEffectiveAppearance()
        if target.wantsUpdateLayer {
            target.updateLayer()
        }
        for child in target.subviews {
            refreshAppearanceRecursively(child)
        }
    }

    // MARK: - Crisp Retina Offscreen Rendering (Visual QA Screenshots)

    func renderSnapshotImage() -> NSImage? {
        guard isViewLoaded else { return nil }

        let targetSize = NSSize(width: VaneTheme.panelWidth, height: VaneTheme.panelHeight)
        if view.frame.size != targetSize {
            view.setFrameSize(targetSize)
        }
        view.layoutSubtreeIfNeeded()

        let effAppearance = view.effectiveAppearance
        let isDark = VaneTheme.isDark(effAppearance)
        let scale: CGFloat = 2.0
        let pixelW = Int((targetSize.width * scale).rounded())
        let pixelH = Int((targetSize.height * scale).rounded())

        guard let contentRep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: pixelW,
            pixelsHigh: pixelH,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ),
        let finalRep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: pixelW,
            pixelsHigh: pixelH,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ) else {
            return nil
        }

        contentRep.size = targetSize
        finalRep.size = targetSize

        // Hide NSVisualEffectView momentarily so offscreen capture composites cleanly
        // over an accurate rich frosted Dark/Light backdrop without WindowServer artifacts.
        let prevHidden = visualEffectView.isHidden
        visualEffectView.isHidden = true
        defer { visualEffectView.isHidden = prevHidden }

        effAppearance.performAsCurrentDrawingAppearance {
            refreshAppearanceRecursively(view)
            view.layoutSubtreeIfNeeded()
            view.displayIfNeeded()
            view.cacheDisplay(in: view.bounds, to: contentRep)
        }

        guard let gfx = NSGraphicsContext(bitmapImageRep: finalRep) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = gfx
        let ctx = gfx.cgContext
        let fullRect = CGRect(origin: .zero, size: targetSize)
        let cornerRadius: CGFloat = 12.0
        let clipPath = CGPath(roundedRect: fullRect, cornerWidth: cornerRadius, cornerHeight: cornerRadius, transform: nil)

        ctx.saveGState()
        ctx.addPath(clipPath)
        ctx.clip()

        // Rich frosted window base simulating native macOS Dark/Light vibrancy
        let baseTop = isDark
            ? NSColor(srgbRed: 22.0 / 255.0, green: 25.0 / 255.0, blue: 32.0 / 255.0, alpha: 1.0).cgColor
            : NSColor(srgbRed: 237.0 / 255.0, green: 240.0 / 255.0, blue: 246.0 / 255.0, alpha: 1.0).cgColor
        let baseBot = isDark
            ? NSColor(srgbRed: 15.0 / 255.0, green: 17.0 / 255.0, blue: 23.0 / 255.0, alpha: 1.0).cgColor
            : NSColor(srgbRed: 229.0 / 255.0, green: 233.0 / 255.0, blue: 241.0 / 255.0, alpha: 1.0).cgColor
        let cs = CGColorSpaceCreateDeviceRGB()
        if let grad = CGGradient(colorsSpace: cs, colors: [baseTop, baseBot] as CFArray, locations: [0, 1]) {
            ctx.drawLinearGradient(
                grad,
                start: CGPoint(x: fullRect.midX, y: fullRect.maxY),
                end: CGPoint(x: fullRect.midX, y: fullRect.minY),
                options: []
            )
        }

        // Composite captured AppKit view tree using .sourceOver so translucent layers
        // blend over the opaque frosted base instead of copying partial alpha.
        contentRep.draw(
            in: fullRect,
            from: .zero,
            operation: .sourceOver,
            fraction: 1.0,
            respectFlipped: true,
            hints: nil
        )
        ctx.restoreGState()

        // Subtle crisp outer window rim
        let rimColor = isDark
            ? NSColor(white: 1.0, alpha: 0.14).cgColor
            : NSColor(white: 0.0, alpha: 0.12).cgColor
        ctx.setStrokeColor(rimColor)
        ctx.setLineWidth(1.0)
        ctx.addPath(CGPath(roundedRect: fullRect.insetBy(dx: 0.5, dy: 0.5), cornerWidth: cornerRadius - 0.5, cornerHeight: cornerRadius - 0.5, transform: nil))
        ctx.strokePath()

        NSGraphicsContext.restoreGraphicsState()

        let image = NSImage(size: targetSize)
        image.addRepresentation(finalRep)
        return image
    }
}

// MARK: - Root Helper Views

@MainActor
private final class BackdropTintView: NSView {
    override var wantsUpdateLayer: Bool { true }

    override func makeBackingLayer() -> CALayer {
        let layer = super.makeBackingLayer()
        layer.contentsFormat = .RGBA8Uint
        return layer
    }

    init() {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        updateLayer()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func updateLayer() {
        layer?.backgroundColor = VaneTheme.resolvedCGColor(VaneTheme.backdropTint, for: effectiveAppearance)
    }
}

/// Header bar view supporting smooth floating-panel dragging via `performDrag(with:)`
/// without enabling window-wide `isMovableByWindowBackground` (which triggers `_resetDragMargins`).
@MainActor
private final class HeaderDragView: NSView {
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

    override func mouseDown(with event: NSEvent) {
        if let window, window is NSPanel {
            window.performDrag(with: event)
        } else {
            super.mouseDown(with: event)
        }
    }
}

/// Root container intercepting keyboard shortcuts (`Cmd+1..4`, `Cmd+,`, `Cmd+Q`, `Esc`).
@MainActor
private final class VaneRootContainerView: NSView {
    override var wantsUpdateLayer: Bool { true }

    override func makeBackingLayer() -> CALayer {
        let layer = super.makeBackingLayer()
        layer.contentsFormat = .RGBA8Uint
        return layer
    }

    var onSelectTabShortcut: ((VaneTab) -> Void)?
    var onQuitShortcut: (() -> Void)?
    var onEscapeShortcut: (() -> Void)?

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)

        if flags == .command, let chars = event.charactersIgnoringModifiers?.lowercased() {
            switch chars {
            case "1":
                onSelectTabShortcut?(.overview)
                return true
            case "2":
                onSelectTabShortcut?(.processes)
                return true
            case "3":
                onSelectTabShortcut?(.sensors)
                return true
            case "4", ",":
                onSelectTabShortcut?(.settings)
                return true
            case "q":
                onQuitShortcut?()
                return true
            default:
                break
            }
        }

        // Escape without modifiers closes unpinned popover
        if flags.isEmpty && event.keyCode == 53 {
            onEscapeShortcut?()
            return true
        }

        return super.performKeyEquivalent(with: event)
    }
}
