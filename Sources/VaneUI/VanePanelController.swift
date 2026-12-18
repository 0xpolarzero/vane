import AppKit
import CoreGraphics
import VaneCore

/// Coordinates Vane's attached `NSPopover` and detachable floating HUD `NSPanel`.
///
/// Designed for zero-idle-overhead lifecycle management:
/// - Views and sub-controllers are created lazily only when opened.
/// - Closing an unpinned popover immediately calls `teardown()` so AppKit backing
///   stores release back to the `< 15 MB` idle baseline.
/// - Pinning detaches seamlessly into a borderless draggable floating `NSPanel`,
///   and unpinning snaps cleanly back to the menu bar popover.
@MainActor
public final class VanePanelController: NSObject, NSPopoverDelegate, NSWindowDelegate {
    // MARK: - Public Callbacks for VaneRuntime

    public var onTabChanged: ((VaneTab) -> Void)?
    public var onSettingsChanged: ((VaneSettings) -> Void)?
    public var onLaunchAtLoginChanged: ((Bool) -> Void)?
    public var onPinStateChanged: ((Bool) -> Void)?
    public var onTerminateProcess: ((pid_t, Bool) -> Result<Void, ProcessTerminationError>)?
    public var onProcessQueryChanged: ((ProcessSortKey, String) -> Void)?
    public var onRequestQuit: (() -> Void)?
    public var onClosed: (() -> Void)?

    // MARK: - Public Read-Only State

    public private(set) var isPinned: Bool = false
    public private(set) var activeTab: VaneTab = .overview

    public var isShown: Bool {
        if let popover, popover.isShown { return true }
        if let panel = floatingPanel, panel.isVisible { return true }
        return false
    }

    public var currentProcessSortKey: ProcessSortKey {
        rootViewController?.currentProcessSortKey ?? .cpu
    }

    public var currentProcessFilter: String {
        rootViewController?.currentProcessFilter ?? ""
    }

    // MARK: - Internal State

    private let topology: HardwareTopology
    private var settings: VaneSettings
    private var launchAtLoginEnabled: Bool
    private var appearanceOverride: NSAppearance?

    private var rootViewController: VaneRootViewController?
    private var popover: NSPopover?
    private var floatingPanel: VaneFloatingPanel?

    private weak var lastAnchorView: NSView?
    private var lastAnchorRect: NSRect = .zero
    private var lastAnchorEdge: NSRectEdge = .minY
    private var suppressCloseLifecycle: Bool = false

    public init(
        topology: HardwareTopology,
        settings: VaneSettings = .default,
        launchAtLoginEnabled: Bool = false
    ) {
        self.topology = topology
        self.settings = settings
        self.launchAtLoginEnabled = launchAtLoginEnabled
        super.init()
    }

    // MARK: - Presentation

    /// Toggles the popover (or brings the pinned floating panel to front / hides it).
    public func togglePopover(
        relativeTo positioningRect: NSRect,
        of positioningView: NSView,
        preferredEdge: NSRectEdge = .minY
    ) {
        lastAnchorView = positioningView
        lastAnchorRect = positioningRect
        lastAnchorEdge = preferredEdge

        if isPinned {
            if let panel = floatingPanel, panel.isVisible {
                close(forceIfPinned: true)
            } else {
                showFloatingPanel(centered: false)
            }
            return
        }

        if let popover, popover.isShown {
            close(forceIfPinned: false)
        } else {
            showPopover(relativeTo: positioningRect, of: positioningView, preferredEdge: preferredEdge)
        }
    }

    /// Shows the dashboard anchored to the menu bar status item as an `NSPopover`.
    public func showPopover(
        relativeTo positioningRect: NSRect,
        of positioningView: NSView,
        preferredEdge: NSRectEdge = .minY
    ) {
        lastAnchorView = positioningView
        lastAnchorRect = positioningRect
        lastAnchorEdge = preferredEdge

        if isPinned {
            showFloatingPanel(centered: false)
            return
        }

        let rootVC = ensureRootViewController()
        let pop = makePopover(contentViewController: rootVC)
        self.popover = pop

        pop.show(relativeTo: positioningRect, of: positioningView, preferredEdge: preferredEdge)
        pop.contentViewController?.view.window?.colorSpace = .sRGB
        if let appearanceOverride {
            pop.appearance = appearanceOverride
            rootVC.applyAppearance(appearanceOverride)
        }
        pop.contentViewController?.view.window?.makeKey()
    }

    /// Shows the dashboard as a detached floating HUD `NSPanel` (used for Pin, `--open-panel`, and `--capture-screenshots`).
    public func showFloatingPanel(centered: Bool = false) {
        isPinned = true
        let rootVC = ensureRootViewController()
        rootVC.updatePinState(true)

        if let pop = popover, pop.isShown {
            suppressCloseLifecycle = true
            pop.performClose(nil)
            pop.contentViewController = nil
            self.popover = nil
            suppressCloseLifecycle = false
        }

        let panel = ensureFloatingPanel(contentViewController: rootVC)
        if centered {
            panel.center()
        } else if !panel.hasPositionedOnce {
            positionPanelNearAnchorOrCenter(panel)
        }

        if let appearanceOverride {
            panel.appearance = appearanceOverride
            rootVC.applyAppearance(appearanceOverride)
        }

        panel.orderFrontRegardless()
        panel.makeKey()
    }

    /// Switches between attached `NSPopover` and detached floating `NSPanel`.
    public func setPinned(_ pinned: Bool) {
        guard pinned != isPinned else { return }

        if pinned {
            // Capture current popover screen origin before detaching so transition feels seamless
            let capturedOrigin = popover?.contentViewController?.view.window?.frame.origin
            isPinned = true
            let rootVC = ensureRootViewController()
            rootVC.updatePinState(true)

            suppressCloseLifecycle = true
            popover?.performClose(nil)
            popover?.contentViewController = nil
            popover = nil
            suppressCloseLifecycle = false

            let panel = ensureFloatingPanel(contentViewController: rootVC)
            if let origin = capturedOrigin {
                panel.setFrameOrigin(origin)
                panel.hasPositionedOnce = true
            } else {
                positionPanelNearAnchorOrCenter(panel)
            }

            if let appearanceOverride {
                panel.appearance = appearanceOverride
                rootVC.applyAppearance(appearanceOverride)
            }

            panel.orderFrontRegardless()
            panel.makeKey()
            onPinStateChanged?(true)
        } else {
            isPinned = false
            rootViewController?.updatePinState(false)

            suppressCloseLifecycle = true
            floatingPanel?.orderOut(nil)
            floatingPanel?.contentViewController = nil
            floatingPanel = nil
            suppressCloseLifecycle = false

            onPinStateChanged?(false)

            // Snap cleanly back into the menu bar popover if anchor is still valid
            if let anchorView = lastAnchorView, anchorView.window != nil {
                showPopover(relativeTo: lastAnchorRect, of: anchorView, preferredEdge: lastAnchorEdge)
            } else {
                teardown()
                onClosed?()
            }
        }
    }

    /// Closes the popover or floating panel. Unpinned close immediately triggers `teardown()`.
    public func close(forceIfPinned: Bool = false) {
        if isPinned && !forceIfPinned {
            return
        }

        if let pop = popover, pop.isShown {
            pop.performClose(nil)
            // popoverDidClose will run teardown + onClosed
            return
        }

        if let panel = floatingPanel, panel.isVisible {
            suppressCloseLifecycle = true
            panel.orderOut(nil)
            suppressCloseLifecycle = false
            isPinned = false
            teardown()
            onClosed?()
        }
    }

    /// Completely destroys UI view hierarchy and backing stores to reclaim memory back to idle baseline.
    public func teardown() {
        suppressCloseLifecycle = true
        if let pop = popover {
            if pop.isShown { pop.close() }
            pop.contentViewController = nil
            pop.delegate = nil
            self.popover = nil
        }
        if let panel = floatingPanel {
            panel.orderOut(nil)
            panel.contentViewController = nil
            panel.delegate = nil
            self.floatingPanel = nil
        }
        rootViewController = nil
        suppressCloseLifecycle = false
    }

    // MARK: - Live Data Updates (In-Place, Zero Recreation)

    public func update(snapshot: TelemetrySnapshot, history: TelemetryHistory) {
        rootViewController?.update(snapshot: snapshot, history: history)
    }

    public func updateProcesses(_ processes: [ProcessSample]) {
        rootViewController?.updateProcesses(processes)
    }

    public func updateBluetooth(_ devices: [BluetoothDeviceReading]) {
        rootViewController?.updateBluetooth(devices)
    }

    public func updateSettings(_ newSettings: VaneSettings, launchAtLoginEnabled: Bool? = nil) {
        self.settings = newSettings
        if let login = launchAtLoginEnabled {
            self.launchAtLoginEnabled = login
        }
        rootViewController?.updateSettings(newSettings, launchAtLoginEnabled: self.launchAtLoginEnabled)
    }

    // MARK: - QA / Appearance / Navigation Helpers

    public func selectTab(_ tab: VaneTab) {
        let changed = (tab != activeTab)
        activeTab = tab
        rootViewController?.selectTab(tab, notify: false)
        if changed {
            onTabChanged?(tab)
        }
    }

    public func applyAppearance(_ appearance: NSAppearance?) {
        appearanceOverride = appearance
        popover?.appearance = appearance
        floatingPanel?.appearance = appearance
        rootViewController?.applyAppearance(appearance)
    }

    /// Renders a full-resolution Retina `NSImage` of the current dashboard window for visual QA.
    public func renderWindowImage() -> NSImage? {
        let rootVC = ensureRootViewController()
        if let appearanceOverride {
            rootVC.applyAppearance(appearanceOverride)
        }
        return rootVC.renderSnapshotImage()
    }

    // MARK: - NSPopoverDelegate & NSWindowDelegate

    public func popoverDidClose(_ notification: Notification) {
        guard !suppressCloseLifecycle else { return }
        teardown()
        onClosed?()
    }

    public func windowWillClose(_ notification: Notification) {
        guard !suppressCloseLifecycle else { return }
        isPinned = false
        teardown()
        onClosed?()
    }

    // MARK: - Internal Builders

    private func ensureRootViewController() -> VaneRootViewController {
        if let existing = rootViewController {
            return existing
        }
        let vc = VaneRootViewController(
            topology: topology,
            settings: settings,
            launchAtLoginEnabled: launchAtLoginEnabled,
            initialTab: activeTab,
            isPinned: isPinned
        )
        vc.onTabChanged = { [weak self] tab in
            self?.activeTab = tab
            self?.onTabChanged?(tab)
        }
        vc.onSettingsChanged = { [weak self] updated in
            self?.settings = updated
            self?.onSettingsChanged?(updated)
        }
        vc.onLaunchAtLoginChanged = { [weak self] enabled in
            self?.launchAtLoginEnabled = enabled
            self?.onLaunchAtLoginChanged?(enabled)
        }
        vc.onTogglePin = { [weak self] in
            guard let self else { return }
            self.setPinned(!self.isPinned)
        }
        vc.onTerminateProcess = { [weak self] pid, force in
            self?.onTerminateProcess?(pid, force) ?? .failure(.processNotFound(pid: pid))
        }
        vc.onProcessQueryChanged = { [weak self] sortKey, filter in
            self?.onProcessQueryChanged?(sortKey, filter)
        }
        vc.onRequestQuit = { [weak self] in
            self?.onRequestQuit?()
        }
        vc.onRequestEscapeClose = { [weak self] in
            self?.close(forceIfPinned: false)
        }
        // Load view eagerly so appearance & data updates apply immediately
        _ = vc.view
        if let appearanceOverride {
            vc.applyAppearance(appearanceOverride)
        }
        rootViewController = vc
        return vc
    }

    private func makePopover(contentViewController: NSViewController) -> NSPopover {
        let pop = NSPopover()
        pop.behavior = .transient
        pop.animates = true
        pop.contentSize = NSSize(width: VaneTheme.panelWidth, height: VaneTheme.panelHeight)
        pop.contentViewController = contentViewController
        pop.delegate = self
        return pop
    }

    private func ensureFloatingPanel(contentViewController: NSViewController) -> VaneFloatingPanel {
        if let existing = floatingPanel {
            if existing.contentViewController !== contentViewController {
                existing.contentViewController = contentViewController
            }
            return existing
        }
        let panel = VaneFloatingPanel(
            contentRect: NSRect(x: 0, y: 0, width: VaneTheme.panelWidth, height: VaneTheme.panelHeight)
        )
        panel.contentViewController = contentViewController
        panel.delegate = self
        floatingPanel = panel
        return panel
    }

    private func positionPanelNearAnchorOrCenter(_ panel: VaneFloatingPanel) {
        if let anchorView = lastAnchorView, let anchorWindow = anchorView.window {
            let rectInWindow = anchorView.convert(lastAnchorRect, to: nil)
            let screenRect = anchorWindow.convertToScreen(rectInWindow)
            let panelSize = panel.frame.size
            let screenFrame = anchorWindow.screen?.visibleFrame ?? NSScreen.main?.visibleFrame ?? .zero

            var x = screenRect.midX - panelSize.width * 0.5
            var y = screenRect.minY - panelSize.height - 6.0

            if screenFrame.width > 0 {
                x = max(screenFrame.minX + 8, min(screenFrame.maxX - panelSize.width - 8, x))
                y = max(screenFrame.minY + 8, min(screenFrame.maxY - panelSize.height - 8, y))
            }
            panel.setFrameOrigin(NSPoint(x: x, y: y))
            panel.hasPositionedOnce = true
        } else {
            panel.center()
            panel.hasPositionedOnce = true
        }
    }
}

// MARK: - VaneFloatingPanel

/// Borderless, translucent, draggable HUD floating `NSPanel` for pinned monitoring.
@MainActor
private final class VaneFloatingPanel: NSPanel {
    var hasPositionedOnce: Bool = false

    init(contentRect: NSRect) {
        super.init(
            contentRect: contentRect,
            styleMask: [.titled, .closable, .fullSizeContentView, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        titleVisibility = .hidden
        titlebarAppearsTransparent = true
        isMovableByWindowBackground = false
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        colorSpace = .sRGB
        backgroundColor = .clear
        isOpaque = false
        hasShadow = true

        // Hide native traffic lights; Vane's sleek header provides Pin & Quit controls
        standardWindowButton(.closeButton)?.isHidden = true
        standardWindowButton(.miniaturizeButton)?.isHidden = true
        standardWindowButton(.zoomButton)?.isHidden = true
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}
