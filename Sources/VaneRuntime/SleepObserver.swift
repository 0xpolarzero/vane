import AppKit
import Foundation

/// Tracks macOS display sleep, system sleep, and fast-user-switching session resign state.
/// Pure state struct separated from `NSWorkspace` notification wiring for deterministic unit testing.
public struct PowerSleepState: Sendable, Equatable {
    public var isScreenAsleep: Bool
    public var isSystemAsleep: Bool
    public var isSessionInactive: Bool

    public init(
        isScreenAsleep: Bool = false,
        isSystemAsleep: Bool = false,
        isSessionInactive: Bool = false
    ) {
        self.isScreenAsleep = isScreenAsleep
        self.isSystemAsleep = isSystemAsleep
        self.isSessionInactive = isSessionInactive
    }

    /// True whenever Vane should enter `.sleeping` (0.00% CPU, 0 wakeups/sec).
    public var shouldSleep: Bool {
        isScreenAsleep || isSystemAsleep || isSessionInactive
    }

    /// Events raised by `NSWorkspace.shared.notificationCenter`.
    public enum Event: Sendable, Equatable {
        case screensDidSleep
        case screensDidWake
        case systemWillSleep
        case systemDidWake
        case sessionDidResignActive
        case sessionDidBecomeActive
    }

    /// Applies a power/session event and returns `(enteredSleep, exitedSleep)`.
    @discardableResult
    public mutating func apply(_ event: Event) -> (enteredSleep: Bool, exitedSleep: Bool) {
        let wasSleeping = shouldSleep

        switch event {
        case .screensDidSleep:
            isScreenAsleep = true
        case .screensDidWake:
            isScreenAsleep = false
            // If display explicitly woke up, the system is also awake.
            isSystemAsleep = false
        case .systemWillSleep:
            isSystemAsleep = true
        case .systemDidWake:
            isSystemAsleep = false
            // Note: deliberately keeps `isScreenAsleep` as-is so Power Nap / Dark Wake stays at 0 wakeups.
        case .sessionDidResignActive:
            isSessionInactive = true
        case .sessionDidBecomeActive:
            isSessionInactive = false
        }

        let isNowSleeping = shouldSleep
        return (
            enteredSleep: !wasSleeping && isNowSleeping,
            exitedSleep: wasSleeping && !isNowSleeping
        )
    }
}

/// Observes `NSWorkspace.shared.notificationCenter` sleep/wake/session events on the main thread
/// and forwards edge-triggered transitions (`onEnterSleep` / `onExitSleep`).
@MainActor
public final class WorkspaceSleepObserver {
    private var state = PowerSleepState()
    // Mutated exclusively on MainActor; read in deinit when self has exclusive ownership.
    private nonisolated(unsafe) var tokens: [NSObjectProtocol] = []
    private let onEnterSleep: @MainActor () -> Void
    private let onExitSleep: @MainActor () -> Void

    public init(
        onEnterSleep: @escaping @MainActor () -> Void,
        onExitSleep: @escaping @MainActor () -> Void
    ) {
        self.onEnterSleep = onEnterSleep
        self.onExitSleep = onExitSleep
    }

    deinit {
        let center = NSWorkspace.shared.notificationCenter
        for token in tokens {
            center.removeObserver(token)
        }
    }

    public var isSleeping: Bool { state.shouldSleep }

    public func start() {
        guard tokens.isEmpty else { return }
        let center = NSWorkspace.shared.notificationCenter

        let mappings: [(NSNotification.Name, PowerSleepState.Event)] = [
            (NSWorkspace.screensDidSleepNotification, .screensDidSleep),
            (NSWorkspace.screensDidWakeNotification, .screensDidWake),
            (NSWorkspace.willSleepNotification, .systemWillSleep),
            (NSWorkspace.didWakeNotification, .systemDidWake),
            (NSWorkspace.sessionDidResignActiveNotification, .sessionDidResignActive),
            (NSWorkspace.sessionDidBecomeActiveNotification, .sessionDidBecomeActive)
        ]

        tokens.reserveCapacity(mappings.count)
        for (name, event) in mappings {
            let token = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.handle(event)
                }
            }
            tokens.append(token)
        }
    }

    public func stop() {
        let center = NSWorkspace.shared.notificationCenter
        for token in tokens {
            center.removeObserver(token)
        }
        tokens.removeAll(keepingCapacity: false)
    }

    private func handle(_ event: PowerSleepState.Event) {
        let transition = state.apply(event)
        if transition.enteredSleep {
            onEnterSleep()
        } else if transition.exitedSleep {
            onExitSleep()
        }
    }
}
