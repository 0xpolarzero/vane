import Dispatch
import Foundation
import VaneCore

/// Adaptive runtime lifecycle states enforcing Vane's zero-work background bar.
public enum RuntimeState: Sendable, Equatable, Hashable {
    /// Display off, system asleep, or user session resigned: 0.00% CPU, 0 wakeups/sec.
    case sleeping
    /// Popover closed & unpinned: minimal idle `MetricMask`, coalesced 3s (+500ms leeway) timer.
    case menubarOnly
    /// Dashboard popover or pinned floating panel visible: 1s (+100ms leeway) tab-scoped telemetry.
    case panelOpen(activeTab: VaneTab)

    public var isPanelOpen: Bool {
        if case .panelOpen = self { return true }
        return false
    }

    public var activeTab: VaneTab? {
        if case .panelOpen(let tab) = self { return tab }
        return nil
    }
}

/// Pure, immutable description of how the runtime timer and telemetry engine should execute for a state + settings.
public struct RuntimeTickPlan: Sendable, Equatable {
    public let state: RuntimeState
    public let isTimerActive: Bool
    public let intervalSeconds: Int
    public let leewayMilliseconds: Int
    public let metricMask: MetricMask
    public let shouldSampleProcesses: Bool
    public let bluetoothRefreshIntervalSeconds: TimeInterval?

    public var dispatchInterval: DispatchTimeInterval {
        .seconds(max(1, intervalSeconds))
    }

    public var dispatchLeeway: DispatchTimeInterval {
        .milliseconds(max(10, leewayMilliseconds))
    }

    public init(
        state: RuntimeState,
        isTimerActive: Bool,
        intervalSeconds: Int,
        leewayMilliseconds: Int,
        metricMask: MetricMask,
        shouldSampleProcesses: Bool,
        bluetoothRefreshIntervalSeconds: TimeInterval?
    ) {
        self.state = state
        self.isTimerActive = isTimerActive
        self.intervalSeconds = intervalSeconds
        self.leewayMilliseconds = leewayMilliseconds
        self.metricMask = metricMask
        self.shouldSampleProcesses = shouldSampleProcesses
        self.bluetoothRefreshIntervalSeconds = bluetoothRefreshIntervalSeconds
    }
}

/// Side-effect directives emitted by `RuntimeStateMachine` transitions so callers execute
/// timer suspension/resumption, delta resets, and UI/buffer teardown deterministically.
public struct RuntimeTransitionResult: Sendable, Equatable {
    public let previousState: RuntimeState
    public let newState: RuntimeState
    public let plan: RuntimeTickPlan
    public let shouldTriggerImmediateTick: Bool
    public let shouldResetDeltas: Bool
    public let shouldTeardownPanelUI: Bool
    public let shouldReleaseTransientBuffers: Bool
    public let shouldCloseUnpinnedPanel: Bool

    public var stateChanged: Bool { previousState != newState }
}

/// Pure, deterministic state machine governing Vane's adaptive telemetry masks, timer cadences,
/// Bluetooth throttling, sleep/wake transitions, and panel teardown lifecycle.
public struct RuntimeStateMachine: Sendable {
    public static let idleLeewayMilliseconds = 500
    public static let activeLeewayMilliseconds = 100
    public static let overviewBluetoothIntervalSeconds: TimeInterval = 15.0

    public private(set) var state: RuntimeState
    public private(set) var settings: VaneSettings
    public private(set) var isPinned: Bool
    private var stateBeforeSleep: RuntimeState
    private var lastBluetoothSampleTime: TimeInterval = -.infinity

    public init(
        initialState: RuntimeState = .menubarOnly,
        settings: VaneSettings = .default,
        isPinned: Bool = false
    ) {
        self.state = initialState
        self.settings = settings
        self.isPinned = isPinned
        self.stateBeforeSleep = initialState == .sleeping ? .menubarOnly : initialState
    }

    /// Computes the exact `RuntimeTickPlan` for the current state and settings.
    public var currentPlan: RuntimeTickPlan {
        Self.computePlan(for: state, settings: settings)
    }

    /// Pure function computing exact `MetricMask`, cadence, leeway, and lazy collector policies.
    public static func computePlan(for state: RuntimeState, settings: VaneSettings) -> RuntimeTickPlan {
        var idleMask = settings.requiredIdleMetricMask
        if settings.runawayAlertEnabled {
            // Fast ~2us aggregate CPU load needed to evaluate the zero-syscall runaway floor gate.
            idleMask.insert(.cpuSummary)
        }

        switch state {
        case .sleeping:
            return RuntimeTickPlan(
                state: .sleeping,
                isTimerActive: false,
                intervalSeconds: settings.idleCadenceSeconds,
                leewayMilliseconds: idleLeewayMilliseconds,
                metricMask: [],
                shouldSampleProcesses: false,
                bluetoothRefreshIntervalSeconds: nil
            )

        case .menubarOnly:
            let timerActive = !idleMask.isEmpty
            return RuntimeTickPlan(
                state: .menubarOnly,
                isTimerActive: timerActive,
                intervalSeconds: settings.idleCadenceSeconds,
                leewayMilliseconds: idleLeewayMilliseconds,
                metricMask: idleMask,
                shouldSampleProcesses: false,
                bluetoothRefreshIntervalSeconds: nil
            )

        case .panelOpen(let activeTab):
            let activeCadence = settings.activeCadenceSeconds
            switch activeTab {
            case .overview:
                // Full dashboard telemetry (excludes `.processes` and lazy `.bluetooth`).
                let mask = MetricMask.overviewDashboard.union(idleMask)
                return RuntimeTickPlan(
                    state: .panelOpen(activeTab: .overview),
                    isTimerActive: true,
                    intervalSeconds: activeCadence,
                    leewayMilliseconds: activeLeewayMilliseconds,
                    metricMask: mask,
                    shouldSampleProcesses: false,
                    bluetoothRefreshIntervalSeconds: overviewBluetoothIntervalSeconds
                )

            case .processes:
                // Processes + lightweight summary metrics for header/menu bar.
                var mask = idleMask
                mask.formUnion([.cpuSummary, .memory, .processes])
                return RuntimeTickPlan(
                    state: .panelOpen(activeTab: .processes),
                    isTimerActive: true,
                    intervalSeconds: activeCadence,
                    leewayMilliseconds: activeLeewayMilliseconds,
                    metricMask: mask,
                    shouldSampleProcesses: true,
                    bluetoothRefreshIntervalSeconds: nil
                )

            case .sensors:
                // Fans, thermals, battery + enabled menu bar metrics.
                let mask = MetricMask.sensorsTab.union(idleMask)
                return RuntimeTickPlan(
                    state: .panelOpen(activeTab: .sensors),
                    isTimerActive: true,
                    intervalSeconds: activeCadence,
                    leewayMilliseconds: activeLeewayMilliseconds,
                    metricMask: mask,
                    shouldSampleProcesses: false,
                    bluetoothRefreshIntervalSeconds: nil
                )

            case .settings:
                // Enabled menu bar metrics only (keep active cadence minimal and light).
                let timerActive = !idleMask.isEmpty
                return RuntimeTickPlan(
                    state: .panelOpen(activeTab: .settings),
                    isTimerActive: timerActive,
                    intervalSeconds: activeCadence,
                    leewayMilliseconds: activeLeewayMilliseconds,
                    metricMask: idleMask,
                    shouldSampleProcesses: false,
                    bluetoothRefreshIntervalSeconds: nil
                )
            }
        }
    }

    /// Transitions to `.panelOpen(activeTab: tab)`.
    @discardableResult
    public mutating func openPanel(tab: VaneTab = .overview) -> RuntimeTransitionResult {
        let previous = state
        state = .panelOpen(activeTab: tab)
        stateBeforeSleep = state
        if tab == .overview && previous.activeTab != .overview {
            lastBluetoothSampleTime = -.infinity
        }
        let plan = currentPlan
        return RuntimeTransitionResult(
            previousState: previous,
            newState: state,
            plan: plan,
            shouldTriggerImmediateTick: previous != state && plan.isTimerActive,
            shouldResetDeltas: false,
            shouldTeardownPanelUI: false,
            shouldReleaseTransientBuffers: false,
            shouldCloseUnpinnedPanel: false
        )
    }

    /// Switches the active dashboard tab while the panel is open.
    @discardableResult
    public mutating func selectTab(_ tab: VaneTab) -> RuntimeTransitionResult {
        let previous = state
        guard case .panelOpen(let currentTab) = state else {
            return openPanel(tab: tab)
        }
        if currentTab == tab {
            return RuntimeTransitionResult(
                previousState: previous,
                newState: state,
                plan: currentPlan,
                shouldTriggerImmediateTick: false,
                shouldResetDeltas: false,
                shouldTeardownPanelUI: false,
                shouldReleaseTransientBuffers: false,
                shouldCloseUnpinnedPanel: false
            )
        }

        let leavingTransientTab = (currentTab == .processes && tab != .processes)
            || (currentTab == .sensors && tab != .sensors)
        state = .panelOpen(activeTab: tab)
        stateBeforeSleep = state
        if tab == .overview {
            lastBluetoothSampleTime = -.infinity
        }
        let plan = currentPlan
        return RuntimeTransitionResult(
            previousState: previous,
            newState: state,
            plan: plan,
            shouldTriggerImmediateTick: plan.isTimerActive,
            shouldResetDeltas: false,
            shouldTeardownPanelUI: false,
            shouldReleaseTransientBuffers: leavingTransientTab,
            shouldCloseUnpinnedPanel: false
        )
    }

    /// Updates pinned floating-window status.
    public mutating func setPinned(_ pinned: Bool) {
        isPinned = pinned
    }

    /// Closes the panel (unless pinned and `force == false`), requesting full UI teardown
    /// and transient telemetry buffer release so `phys_footprint` drops back to idle baseline.
    @discardableResult
    public mutating func closePanel(force: Bool = false) -> RuntimeTransitionResult {
        let previous = state
        if isPinned && !force {
            return RuntimeTransitionResult(
                previousState: previous,
                newState: state,
                plan: currentPlan,
                shouldTriggerImmediateTick: false,
                shouldResetDeltas: false,
                shouldTeardownPanelUI: false,
                shouldReleaseTransientBuffers: false,
                shouldCloseUnpinnedPanel: false
            )
        }

        if force {
            isPinned = false
        }

        let wasOpen = previous.isPanelOpen
        if state != .sleeping {
            state = .menubarOnly
        }
        stateBeforeSleep = .menubarOnly
        lastBluetoothSampleTime = -.infinity

        return RuntimeTransitionResult(
            previousState: previous,
            newState: state,
            plan: currentPlan,
            shouldTriggerImmediateTick: false,
            shouldResetDeltas: false,
            shouldTeardownPanelUI: wasOpen,
            shouldReleaseTransientBuffers: wasOpen,
            shouldCloseUnpinnedPanel: false
        )
    }

    /// Enters `.sleeping` on screen sleep / system sleep / session resign.
    /// Suspends the timer completely and requests closing an unpinned popover.
    @discardableResult
    public mutating func enterSleep() -> RuntimeTransitionResult {
        let previous = state
        if previous == .sleeping {
            return RuntimeTransitionResult(
                previousState: previous,
                newState: state,
                plan: currentPlan,
                shouldTriggerImmediateTick: false,
                shouldResetDeltas: false,
                shouldTeardownPanelUI: false,
                shouldReleaseTransientBuffers: false,
                shouldCloseUnpinnedPanel: false
            )
        }

        let closingUnpinned = previous.isPanelOpen && !isPinned
        stateBeforeSleep = closingUnpinned ? .menubarOnly : previous
        state = .sleeping
        lastBluetoothSampleTime = -.infinity

        return RuntimeTransitionResult(
            previousState: previous,
            newState: state,
            plan: currentPlan,
            shouldTriggerImmediateTick: false,
            shouldResetDeltas: false,
            shouldTeardownPanelUI: closingUnpinned,
            shouldReleaseTransientBuffers: closingUnpinned,
            shouldCloseUnpinnedPanel: closingUnpinned
        )
    }

    /// Exits `.sleeping` on wake / session active, restoring pre-sleep state and requesting delta reset.
    @discardableResult
    public mutating func exitSleep() -> RuntimeTransitionResult {
        let previous = state
        guard previous == .sleeping else {
            return RuntimeTransitionResult(
                previousState: previous,
                newState: state,
                plan: currentPlan,
                shouldTriggerImmediateTick: false,
                shouldResetDeltas: false,
                shouldTeardownPanelUI: false,
                shouldReleaseTransientBuffers: false,
                shouldCloseUnpinnedPanel: false
            )
        }

        state = stateBeforeSleep == .sleeping ? .menubarOnly : stateBeforeSleep
        lastBluetoothSampleTime = -.infinity
        let plan = currentPlan

        return RuntimeTransitionResult(
            previousState: previous,
            newState: state,
            plan: plan,
            shouldTriggerImmediateTick: plan.isTimerActive,
            shouldResetDeltas: true,
            shouldTeardownPanelUI: false,
            shouldReleaseTransientBuffers: false,
            shouldCloseUnpinnedPanel: false
        )
    }

    /// Updates `VaneSettings` and recomputes the active `RuntimeTickPlan`.
    @discardableResult
    public mutating func updateSettings(_ newSettings: VaneSettings) -> RuntimeTransitionResult {
        let previous = state
        let oldPlan = currentPlan
        settings = newSettings
        let newPlan = currentPlan
        let needsImmediate = state != .sleeping
            && newPlan.isTimerActive
            && (oldPlan.metricMask != newPlan.metricMask || !oldPlan.isTimerActive)

        return RuntimeTransitionResult(
            previousState: previous,
            newState: state,
            plan: newPlan,
            shouldTriggerImmediateTick: needsImmediate,
            shouldResetDeltas: false,
            shouldTeardownPanelUI: false,
            shouldReleaseTransientBuffers: false,
            shouldCloseUnpinnedPanel: false
        )
    }

    /// Returns `true` when lazy Bluetooth peripheral telemetry should be refreshed on this tick
    /// (throttled to ~10s strictly while on `.panelOpen(.overview)`).
    public mutating func consumeBluetoothRefreshIfDue(now: TimeInterval) -> Bool {
        guard let interval = currentPlan.bluetoothRefreshIntervalSeconds else {
            return false
        }
        if now - lastBluetoothSampleTime >= interval {
            lastBluetoothSampleTime = now
            return true
        }
        return false
    }
}
