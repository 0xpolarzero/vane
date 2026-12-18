import AppKit
import Foundation
import VaneCore

/// Owns Vane's single native `NSStatusItem` with pre-cached typography attributes,
/// cached Retina micro-bar `NSImage`s, left-click panel toggle, right-click native `NSMenu`,
/// and automatic macOS Dark/Light appearance observation.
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
    private let cachedTextAttributes: [NSAttributedString.Key: Any]
    private let fallbackGlyphImage: NSImage?

    private var lastAppliedState: MenuBarRenderState?
    private var cachedBarsKey: ([MicroBarDescriptor], Bool)?
    private var cachedBarsImage: NSImage?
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
        self.statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)

        let font = NSFont.monospacedDigitSystemFont(ofSize: 12.0, weight: .medium)
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byClipping
        self.cachedTextAttributes = [
            .font: font,
            .baselineOffset: 0.0,
            .paragraphStyle: paragraph
        ]
        self.fallbackGlyphImage = MicroBarImageRenderer.renderVaneGlyphTemplate(scale: 2.0)

        let initialDark = Self.resolveIsDark(for: statusItem.button)
        self.lastObservedDarkAppearance = initialDark

        super.init()

        if let button = statusItem.button {
            button.target = self
            button.action = #selector(handleStatusButtonAction(_:))
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
            button.imagePosition = .imageLeading
            button.imageHugsTitle = true
            button.image = fallbackGlyphImage
            button.toolTip = "Vane System Monitor"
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

    /// Applies a dirty-checked `MenuBarRenderState` to the `NSStatusBarButton`.
    /// Must only be invoked when `MenuBarRenderer.renderIfDirty(...)` returned a non-nil change.
    public func apply(_ state: MenuBarRenderState) {
        guard state != lastAppliedState, let button = statusItem.button else { return }
        lastAppliedState = state

        if state.showsFallbackGlyph {
            button.attributedTitle = NSAttributedString(string: "")
            button.image = fallbackGlyphImage
            button.imagePosition = .imageOnly
            return
        }

        if state.style == .microBars && !state.bars.isEmpty {
            let image: NSImage?
            if let key = cachedBarsKey, key.0 == state.bars, key.1 == state.isDarkAppearance {
                image = cachedBarsImage
            } else {
                let scale = button.window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2.0
                let rendered = MicroBarImageRenderer.render(
                    bars: state.bars,
                    isDarkAppearance: state.isDarkAppearance,
                    scale: scale
                )
                cachedBarsKey = (state.bars, state.isDarkAppearance)
                cachedBarsImage = rendered
                image = rendered
            }
            button.image = image
            button.imagePosition = state.text.isEmpty ? .imageOnly : .imageLeading
        } else {
            button.image = nil
            button.imagePosition = .noImage
        }

        if state.text.isEmpty {
            button.attributedTitle = NSAttributedString(string: "")
        } else {
            let prefixed = (state.style == .microBars && !state.bars.isEmpty) ? " \(state.text)" : state.text
            button.attributedTitle = NSAttributedString(string: prefixed, attributes: cachedTextAttributes)
        }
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
        cachedBarsKey = nil
        cachedBarsImage = nil
        lastAppliedState = nil
        callbacks.onAppearanceChanged(isDark)
    }

    private static func resolveIsDark(for button: NSStatusBarButton?) -> Bool {
        let appearance = button?.effectiveAppearance ?? NSApp?.effectiveAppearance
        return appearance?.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
    }
}
