import AppKit
import Foundation
import os
import VaneCore
import VaneUI

/// Master AppKit runtime coordinator tying together `TelemetryEngine`, `RuntimeStateMachine`,
/// the single coalesced `DispatchSourceTimer`, dirty-checked `MenuBarRenderer`,
/// `StatusItemController`, `VanePanelController`, `WorkspaceSleepObserver`,
/// `LoginItemManager`, and opt-in `RunawayProcessMonitor`.
@MainActor
public final class VaneRuntimeController {
    private struct SharedState: Sendable {
        var stateMachine: RuntimeStateMachine
        var isDarkAppearance: Bool
        var processSortKey: ProcessSortKey
        var processFilter: String
    }

    public let engine: TelemetryEngine
    public let loginItemManager: LoginItemManager
    public let statusItemController: StatusItemController
    public let panelController: VanePanelController

    private let options: LaunchOptions
    private let sharedState: OSAllocatedUnfairLock<SharedState>
    private let menuBarRenderer = MenuBarRenderer()
    private let runawayMonitor: RunawayProcessMonitor
    private let coalescedTimer: CoalescedTimer
    private var sleepObserver: WorkspaceSleepObserver?
    private var isStarted: Bool = false
    private var hasInstalledEditMenu: Bool = false

    public init(
        options: LaunchOptions = .default,
        engine: TelemetryEngine = TelemetryEngine(),
        loginItemManager: LoginItemManager = .shared,
        settings: VaneSettings? = nil
    ) {
        self.options = options
        self.engine = engine
        self.loginItemManager = loginItemManager

        var resolvedSettings = settings ?? VaneSettings.load()
        // Sync persisted Launch at Login toggle with live SMAppService state when bundled.
        if loginItemManager.isRunningFromAppBundle {
            resolvedSettings.launchAtLogin = loginItemManager.isEnabled
        }

        let statusItem = StatusItemController(
            appearanceOverride: options.appearance,
            initialSettings: resolvedSettings
        )
        self.statusItemController = statusItem

        let panel = VanePanelController(
            topology: engine.hardwareTopology,
            settings: resolvedSettings,
            launchAtLoginEnabled: loginItemManager.isEnabled
        )
        self.panelController = panel

        let initialDark = Self.resolveInitialDarkAppearance(
            override: options.appearance,
            statusItemDark: statusItem.isDarkAppearance
        )

        self.sharedState = OSAllocatedUnfairLock(initialState: SharedState(
            stateMachine: RuntimeStateMachine(
                initialState: .menubarOnly,
                settings: resolvedSettings,
                isPinned: false
            ),
            isDarkAppearance: initialDark,
            processSortKey: .cpu,
            processFilter: ""
        ))

        self.runawayMonitor = RunawayProcessMonitor(
            config: RunawayMonitorConfig(settings: resolvedSettings)
        )

        self.coalescedTimer = CoalescedTimer(
            label: "com.vane.monitor.telemetry",
            qos: .utility
        )

        self.coalescedTimer.setHandler { [weak self] in
            self?.performBackgroundTick()
        }

        wireCallbacks()
    }

    /// Starts sleep observers, applies launch options, and begins adaptive coalesced telemetry.
    public func start() {
        guard !isStarted else { return }
        isStarted = true

        applyLaunchAppearanceOverride()

        // Screenshot automation mode takes full ownership of sampling and exits cleanly.
        if let outputDir = options.captureScreenshotsDirectory {
            ScreenshotRunner.run(
                engine: engine,
                panelController: panelController,
                outputDirectory: outputDir,
                completion: {
                    NSApp.terminate(nil)
                }
            )
            return
        }

        // Observe display sleep, system sleep, and session resign for 0.00% CPU / 0 wakeups.
        let observer = WorkspaceSleepObserver(
            onEnterSleep: { [weak self] in
                self?.handleEnterSleep()
            },
            onExitSleep: { [weak self] in
                self?.handleExitSleep()
            }
        )
        observer.start()
        self.sleepObserver = observer

        if let initialTab = options.initialTab {
            panelController.selectTab(initialTab.vaneTab)
        }

        if options.openPanelOnLaunch {
            openFloatingPanelForLaunch()
        } else {
            let (plan, style, isDark) = sharedState.withLock { state in
                (state.stateMachine.currentPlan, state.stateMachine.settings.menuBarStyle, state.isDarkAppearance)
            }
            if plan.isTimerActive {
                // Prime one immediate lightweight idle tick so the menu bar shows real metrics right away.
                applyTimerPlan(plan, fireImmediately: true)
            } else {
                statusItemController.apply(MenuBarRenderState(
                    text: "",
                    bars: [],
                    style: style,
                    isDarkAppearance: isDark,
                    showsFallbackGlyph: true
                ))
            }
        }
    }

    /// Cleanly cancels the timer, unregisters observers, tears down UI, and releases buffers.
    public func shutdown() {
        sleepObserver?.stop()
        sleepObserver = nil
        coalescedTimer.cancel()
        panelController.teardown()
        statusItemController.invalidate()
        engine.releaseTransientBuffers()
    }

    // MARK: - Wiring

    private func wireCallbacks() {
        statusItemController.callbacks = StatusItemController.Callbacks(
            onTogglePanel: { [weak self] in
                self?.handleTogglePanel()
            },
            onOpenPanel: { [weak self] in
                self?.handleOpenPanel(tab: nil)
            },
            onTogglePin: { [weak self] in
                self?.handleTogglePinFromMenu()
            },
            onOpenSettings: { [weak self] in
                self?.handleOpenPanel(tab: .settings)
            },
            onQuit: { [weak self] in
                self?.requestQuit()
            },
            onAppearanceChanged: { [weak self] isDark in
                self?.handleAppearanceChanged(isDark: isDark)
            }
        )

        panelController.onTabChanged = { [weak self] tab in
            self?.handleTabChanged(tab)
        }

        panelController.onSettingsChanged = { [weak self] newSettings in
            self?.handleSettingsChanged(newSettings)
        }

        panelController.onLaunchAtLoginChanged = { [weak self] enabled in
            self?.handleLaunchAtLoginChanged(enabled)
        }

        panelController.onPinStateChanged = { [weak self] pinned in
            self?.handlePinStateChanged(pinned)
        }

        panelController.onTerminateProcess = { [weak self] pid, force in
            guard let self else { return .failure(.processNotFound(pid: pid)) }
            let result = self.engine.terminateProcess(pid: pid, force: force)
            if case .success = result {
                // Refresh process table shortly after signaling so terminated process disappears promptly.
                self.coalescedTimer.triggerNow()
            }
            return result
        }

        panelController.onProcessQueryChanged = { [weak self] sortKey, filter in
            self?.handleProcessQueryChanged(sortKey: sortKey, filter: filter)
        }

        panelController.onRequestQuit = { [weak self] in
            self?.requestQuit()
        }

        panelController.onClosed = { [weak self] in
            self?.handlePanelDidClose()
        }
    }

    // MARK: - UI & Lifecycle Handlers (MainActor)

    private func applyLaunchAppearanceOverride() {
        guard let override = options.appearance else { return }
        let name: NSAppearance.Name = (override == .dark) ? .darkAqua : .aqua
        let appearance = NSAppearance(named: name)
        NSApp.appearance = appearance
        panelController.applyAppearance(appearance)
    }

    private func ensureEditMenuInstalled() {
        guard !hasInstalledEditMenu else { return }
        hasInstalledEditMenu = true
        let mainMenu = NSMenu()
        let editMenuItem = NSMenuItem(title: "Edit", action: nil, keyEquivalent: "")
        let editMenu = NSMenu(title: "Edit")
        editMenu.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        editMenu.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editMenuItem.submenu = editMenu
        mainMenu.addItem(editMenuItem)
        NSApp.mainMenu = mainMenu
    }

    private func openFloatingPanelForLaunch() {
        ensureEditMenuInstalled()
        let tab = options.initialTab?.vaneTab ?? .overview
        panelController.selectTab(tab)
        panelController.showFloatingPanel(centered: true)

        let transition = sharedState.withLock { state -> RuntimeTransitionResult in
            state.stateMachine.setPinned(true)
            return state.stateMachine.openPanel(tab: tab)
        }
        statusItemController.updatePanelMenuState(isOpen: true, isPinned: true)
        applyTimerPlan(transition.plan, fireImmediately: true)
    }

    private func handleTogglePanel() {
        if panelController.isShown {
            panelController.close(forceIfPinned: true)
        } else {
            handleOpenPanel(tab: nil)
        }
    }

    private func handleOpenPanel(tab: VaneTab?) {
        ensureEditMenuInstalled()
        if let tab {
            panelController.selectTab(tab)
        }
        let targetTab = tab ?? panelController.activeTab

        if panelController.isPinned {
            panelController.showFloatingPanel(centered: false)
        } else if let button = statusItemController.statusBarButton {
            panelController.showPopover(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        } else {
            panelController.showFloatingPanel(centered: true)
        }

        let pinned = panelController.isPinned
        let transition = sharedState.withLock { state -> RuntimeTransitionResult in
            state.stateMachine.setPinned(pinned)
            return state.stateMachine.openPanel(tab: targetTab)
        }
        statusItemController.updatePanelMenuState(isOpen: true, isPinned: pinned)
        applyTimerPlan(transition.plan, fireImmediately: true)
    }

    private func handleTogglePinFromMenu() {
        if panelController.isShown {
            panelController.setPinned(!panelController.isPinned)
        } else {
            ensureEditMenuInstalled()
            let targetTab = panelController.activeTab
            panelController.showFloatingPanel(centered: false)
            let transition = sharedState.withLock { state -> RuntimeTransitionResult in
                state.stateMachine.setPinned(true)
                return state.stateMachine.openPanel(tab: targetTab)
            }
            statusItemController.updatePanelMenuState(isOpen: true, isPinned: true)
            applyTimerPlan(transition.plan, fireImmediately: true)
        }
    }

    private func handlePinStateChanged(_ pinned: Bool) {
        sharedState.withLock { state in
            state.stateMachine.setPinned(pinned)
        }
        statusItemController.updatePanelMenuState(isOpen: panelController.isShown, isPinned: pinned)
    }

    private func handleTabChanged(_ tab: VaneTab) {
        let transition = sharedState.withLock { state in
            state.stateMachine.selectTab(tab)
        }
        if transition.shouldReleaseTransientBuffers {
            coalescedTimer.async { [engine] in
                engine.releaseTransientBuffers()
            }
        }
        applyTimerPlan(transition.plan, fireImmediately: transition.shouldTriggerImmediateTick)
    }

    private func handlePanelDidClose() {
        let transition = sharedState.withLock { state in
            state.stateMachine.closePanel(force: true)
        }
        statusItemController.updatePanelMenuState(isOpen: false, isPinned: false)

        if transition.shouldReleaseTransientBuffers {
            coalescedTimer.async { [engine] in
                engine.releaseTransientBuffers()
            }
        }
        applyTimerPlan(transition.plan, fireImmediately: false)
    }

    private func handleSettingsChanged(_ newSettings: VaneSettings) {
        newSettings.save()

        let transition = sharedState.withLock { state in
            state.stateMachine.updateSettings(newSettings)
        }

        let runawayConfig = RunawayMonitorConfig(settings: newSettings)
        coalescedTimer.async { [menuBarRenderer, runawayMonitor] in
            menuBarRenderer.invalidate()
            runawayMonitor.updateConfig(runawayConfig)
        }

        if transition.plan.isTimerActive {
            applyTimerPlan(transition.plan, fireImmediately: true)
        } else {
            // All menu bar modules disabled in idle state -> render fallback Vane glyph once and suspend timer.
            coalescedTimer.suspend()
            let isDark = sharedState.withLock { $0.isDarkAppearance }
            let fallback = MenuBarRenderState(
                text: "",
                bars: [],
                style: newSettings.menuBarStyle,
                isDarkAppearance: isDark,
                showsFallbackGlyph: true
            )
            statusItemController.apply(fallback)
        }
    }

    private func handleLaunchAtLoginChanged(_ enabled: Bool) {
        _ = loginItemManager.setEnabled(enabled)
        let effective = loginItemManager.isRunningFromAppBundle ? loginItemManager.isEnabled : enabled

        let updatedSettings = sharedState.withLock { state -> VaneSettings in
            var s = state.stateMachine.settings
            s.launchAtLogin = effective
            _ = state.stateMachine.updateSettings(s)
            return s
        }
        updatedSettings.save()
        panelController.updateSettings(updatedSettings, launchAtLoginEnabled: effective)
    }

    private func handleProcessQueryChanged(sortKey: ProcessSortKey, filter: String) {
        let shouldTrigger = sharedState.withLock { state -> Bool in
            state.processSortKey = sortKey
            state.processFilter = filter
            return state.stateMachine.state == .panelOpen(activeTab: .processes)
        }
        if shouldTrigger {
            coalescedTimer.triggerNow()
        }
    }

    private func handleAppearanceChanged(isDark: Bool) {
        // Respect explicit CLI override if provided.
        if options.appearance != nil { return }
        sharedState.withLock { state in
            state.isDarkAppearance = isDark
        }
        coalescedTimer.async { [menuBarRenderer] in
            menuBarRenderer.invalidate()
        }
        let isActive = sharedState.withLock { $0.stateMachine.currentPlan.isTimerActive }
        if isActive {
            coalescedTimer.triggerNow()
        }
    }

    private func handleEnterSleep() {
        let transition = sharedState.withLock { state in
            state.stateMachine.enterSleep()
        }

        // Suspend timer immediately -> 0.00% CPU, 0 wakeups/sec.
        coalescedTimer.suspend()

        if transition.shouldCloseUnpinnedPanel {
            panelController.close(forceIfPinned: false)
            statusItemController.updatePanelMenuState(isOpen: false, isPinned: false)
        }

        if transition.shouldReleaseTransientBuffers {
            coalescedTimer.async { [engine] in
                engine.releaseTransientBuffers()
            }
        }
    }

    private func handleExitSleep() {
        let transition = sharedState.withLock { state in
            state.stateMachine.exitSleep()
        }

        if transition.shouldResetDeltas {
            coalescedTimer.async { [engine] in
                engine.resetDeltas()
            }
        }

        applyTimerPlan(transition.plan, fireImmediately: transition.shouldTriggerImmediateTick)
    }

    private func requestQuit() {
        shutdown()
        NSApp.terminate(nil)
    }

    // MARK: - Timer Scheduling

    private func applyTimerPlan(_ plan: RuntimeTickPlan, fireImmediately: Bool) {
        if !plan.isTimerActive || plan.state == .sleeping {
            coalescedTimer.suspend()
            return
        }
        coalescedTimer.schedule(
            interval: plan.dispatchInterval,
            leeway: plan.dispatchLeeway,
            fireImmediately: fireImmediately
        )
    }

    // MARK: - Background Telemetry Tick (.utility serial queue)

    private nonisolated func performBackgroundTick() {
        let now = CFAbsoluteTimeGetCurrent()

        let tickContext = sharedState.withLock { state -> (
            plan: RuntimeTickPlan,
            settings: VaneSettings,
            isDark: Bool,
            sortKey: ProcessSortKey,
            filter: String
        ) in
            let plan = state.stateMachine.currentPlan
            return (
                plan: plan,
                settings: state.stateMachine.settings,
                isDark: state.isDarkAppearance,
                sortKey: state.processSortKey,
                filter: state.processFilter
            )
        }

        let plan = tickContext.plan
        guard plan.isTimerActive, plan.state != .sleeping else { return }

        // 1. Sample ONLY the exact required `MetricMask` bits for the current state.
        let snapshot = engine.sample(mask: plan.metricMask)

        // 2. Dirty-check menu bar rendering on the background queue (zero MainActor traffic if unchanged!).
        let dirtyMenuBar = menuBarRenderer.renderIfDirty(
            snapshot: snapshot,
            settings: tickContext.settings,
            isDarkAppearance: tickContext.isDark
        )

        // 3. Panel-specific lazy sampling (ZERO work in `.menubarOnly` idle state!).
        var processes: [ProcessSample]? = nil
        var history: TelemetryHistory? = nil

        if plan.state.isPanelOpen {
            history = engine.history
            if plan.shouldSampleProcesses {
                processes = engine.sampleProcesses(
                    sortBy: tickContext.sortKey,
                    limit: 80,
                    filter: tickContext.filter
                )
            }
        }

        // 4. Opt-in low-cost Runaway Process check (fast-paths to false when disabled or total CPU is low).
        if runawayMonitor.shouldInspectProcesses(
            totalCPUPercent: snapshot.cpu.totalUsagePercent,
            logicalCoreCount: engine.hardwareTopology.totalCoreCount,
            now: now
        ) {
            let candidates = processes ?? engine.sampleProcesses(sortBy: .cpu, limit: 20, filter: "")
            runawayMonitor.evaluate(processes: candidates, now: now)
        }

        // 5. Fast-exit with ZERO MainActor dispatch if popover is closed and menu bar text/bars did not change!
        let needsMainDispatch = (dirtyMenuBar != nil) || plan.state.isPanelOpen
        guard needsMainDispatch else { return }

        let finalProcesses = processes
        let finalHistory = history
        let panelOpen = plan.state.isPanelOpen

        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                if let dirtyMenuBar {
                    self.statusItemController.apply(dirtyMenuBar)
                }
                if panelOpen && self.panelController.isShown {
                    if let finalHistory {
                        self.panelController.update(snapshot: snapshot, history: finalHistory)
                    }
                    if let finalProcesses {
                        self.panelController.updateProcesses(finalProcesses)
                    }
                }
            }
        }
    }

    private static func resolveInitialDarkAppearance(
        override: LaunchAppearanceOverride?,
        statusItemDark: Bool
    ) -> Bool {
        switch override {
        case .dark: return true
        case .light: return false
        case nil: return statusItemDark
        }
    }
}
