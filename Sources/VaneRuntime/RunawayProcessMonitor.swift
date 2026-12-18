import Foundation
import UserNotifications
import VaneCore

/// Configuration for the opt-in low-cost runaway process detector.
public struct RunawayMonitorConfig: Sendable, Equatable {
    public var enabled: Bool
    /// Per-process CPU % threshold (where 100% = 1 full core). Default 90%.
    public var cpuThresholdPercent: Double
    /// Sustained duration (in seconds) before firing an alert. Default 120s (2 minutes).
    public var durationSeconds: TimeInterval
    /// Minimum interval between expensive process inspections. Default 15s.
    public var checkIntervalSeconds: TimeInterval
    /// Minimum cooldown between repeat alerts for the same PID. Default 600s (10 minutes).
    public var cooldownSeconds: TimeInterval

    public init(
        enabled: Bool = false,
        cpuThresholdPercent: Double = 90.0,
        durationSeconds: TimeInterval = 120.0,
        checkIntervalSeconds: TimeInterval = 15.0,
        cooldownSeconds: TimeInterval = 600.0
    ) {
        self.enabled = enabled
        self.cpuThresholdPercent = max(10.0, cpuThresholdPercent)
        self.durationSeconds = max(10.0, durationSeconds)
        self.checkIntervalSeconds = max(5.0, checkIntervalSeconds)
        self.cooldownSeconds = max(30.0, cooldownSeconds)
    }

    public init(settings: VaneSettings) {
        self.init(
            enabled: settings.runawayAlertEnabled,
            cpuThresholdPercent: settings.runawayCPUThreshold,
            durationSeconds: TimeInterval(settings.runawayDurationSeconds)
        )
    }
}

/// Minimal process sample consumed by `RunawayProcessMonitor`.
public struct RunawayProcessCandidate: Sendable, Equatable {
    public let pid: pid_t
    public let name: String
    public let cpuPercent: Double

    public init(pid: pid_t, name: String, cpuPercent: Double) {
        self.pid = pid
        self.name = name
        self.cpuPercent = cpuPercent
    }
}

/// Alert emitted when a process exceeds the configured CPU threshold for the configured duration.
public struct RunawayProcessAlert: Sendable, Equatable {
    public let pid: pid_t
    public let name: String
    public let cpuPercent: Double
    public let sustainedSeconds: TimeInterval

    public init(pid: pid_t, name: String, cpuPercent: Double, sustainedSeconds: TimeInterval) {
        self.pid = pid
        self.name = name
        self.cpuPercent = cpuPercent
        self.sustainedSeconds = sustainedSeconds
    }
}

/// Abstraction for delivering runaway process notifications (injectable for tests).
public protocol RunawayNotificationDelivering: Sendable {
    func deliver(_ alert: RunawayProcessAlert)
}

/// Native `UNUserNotificationCenter` notifier.
/// Lazily touches `UNUserNotificationCenter` ONLY when an alert actually fires AND running inside `.app`.
public final class SystemRunawayNotifier: RunawayNotificationDelivering, @unchecked Sendable {
    private let lock = NSLock()
    private var authorizationRequested = false

    public init() {}

    public func deliver(_ alert: RunawayProcessAlert) {
        guard Bundle.main.bundleIdentifier != nil,
              Bundle.main.bundleURL.pathExtension.caseInsensitiveCompare("app") == .orderedSame else {
            return
        }

        var needsAuth = false
        lock.lock()
        if !authorizationRequested {
            authorizationRequested = true
            needsAuth = true
        }
        lock.unlock()

        let postBlock: @Sendable () -> Void = {
            let content = UNMutableNotificationContent()
            content.title = "High CPU Usage Detected"
            let cpuRounded = Int((alert.cpuPercent + 0.5).rounded(.down))
            let minutes = max(1, Int((alert.sustainedSeconds / 60.0).rounded()))
            content.body = "\(alert.name) (PID \(alert.pid)) has used \(cpuRounded)% CPU for \(minutes)m."
            content.sound = .default

            let request = UNNotificationRequest(
                identifier: "com.vane.monitor.runaway.\(alert.pid)",
                content: content,
                trigger: nil
            )
            UNUserNotificationCenter.current().add(request, withCompletionHandler: nil)
        }

        if needsAuth {
            UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { granted, _ in
                if granted {
                    postBlock()
                }
            }
        } else {
            postBlock()
        }
    }
}

/// Opt-in, ultra-low-overhead runaway process detector.
///
/// Zero-cost guarantees:
/// 1. When `config.enabled == false`, `shouldInspectProcesses(...)` returns `false` immediately and all maps stay empty.
/// 2. Throttled to at most once every `config.checkIntervalSeconds` (default 15s).
/// 3. Short-circuits with ZERO `proc_listallpids` syscalls whenever total system CPU % is below
///    `(threshold / logicalCoreCount) * 0.85`, since no single process can sustain `threshold%` when overall CPU is low.
public final class RunawayProcessMonitor: @unchecked Sendable {
    private struct TrackedEntry {
        var name: String
        var firstExceededAt: TimeInterval
        var lastSeenAt: TimeInterval
    }

    private var config: RunawayMonitorConfig
    private var lastInspectionTime: TimeInterval = -.infinity
    private var trackedOverThreshold: [pid_t: TrackedEntry] = [:]
    private var lastAlertTimeByPID: [pid_t: TimeInterval] = [:]
    private let notifier: (any RunawayNotificationDelivering)?

    public init(
        config: RunawayMonitorConfig = RunawayMonitorConfig(),
        notifier: (any RunawayNotificationDelivering)? = SystemRunawayNotifier()
    ) {
        self.config = config
        self.notifier = notifier
    }

    /// Updates monitor configuration. Disabling clears all tracking state immediately to free memory.
    public func updateConfig(_ newConfig: RunawayMonitorConfig) {
        config = newConfig
        if !newConfig.enabled {
            reset()
        }
    }

    public var currentConfig: RunawayMonitorConfig { config }

    /// Clears all internal PID tracking and cooldown buffers.
    public func reset() {
        lastInspectionTime = -.infinity
        trackedOverThreshold.removeAll(keepingCapacity: false)
        lastAlertTimeByPID.removeAll(keepingCapacity: false)
    }

    /// Fast-path zero-syscall gate evaluated on telemetry ticks.
    /// Returns `true` ONLY when runaway monitoring is enabled, the throttle interval has elapsed,
    /// AND total system CPU % is high enough that a single process could plausibly exceed `cpuThresholdPercent`.
    public func shouldInspectProcesses(
        totalCPUPercent: Double,
        logicalCoreCount: Int,
        now: TimeInterval
    ) -> Bool {
        guard config.enabled else { return false }
        guard now - lastInspectionTime >= config.checkIntervalSeconds else { return false }

        let cores = max(1, logicalCoreCount)
        // A single process consuming `threshold%` of 1 core contributes `threshold / cores` % of total system CPU.
        // Multiply by 0.85 safety margin to account for minor windowing skew between host and process counters.
        let minPossibleTotalCPU = (config.cpuThresholdPercent / Double(cores)) * 0.85

        if !totalCPUPercent.isFinite || totalCPUPercent < minPossibleTotalCPU {
            // If system CPU is below the mathematical floor, no process is sustaining runaway CPU.
            // Advance timestamp and drop stale streaks so a brief future spike starts fresh.
            lastInspectionTime = now
            if !trackedOverThreshold.isEmpty {
                trackedOverThreshold.removeAll(keepingCapacity: false)
            }
            return false
        }

        return true
    }

    /// Evaluates sampled processes when `shouldInspectProcesses` returned `true`,
    /// delivers any newly triggered notifications, and returns the fired alerts.
    @discardableResult
    public func evaluate(
        candidates: [RunawayProcessCandidate],
        now: TimeInterval
    ) -> [RunawayProcessAlert] {
        guard config.enabled else {
            reset()
            return []
        }

        lastInspectionTime = now

        var activeOverThresholdPIDs = Set<pid_t>()
        var firedAlerts: [RunawayProcessAlert] = []

        for candidate in candidates where candidate.cpuPercent >= config.cpuThresholdPercent {
            activeOverThresholdPIDs.insert(candidate.pid)

            if var existing = trackedOverThreshold[candidate.pid] {
                existing.name = candidate.name
                existing.lastSeenAt = now
                trackedOverThreshold[candidate.pid] = existing

                let sustained = now - existing.firstExceededAt
                if sustained >= config.durationSeconds {
                    let lastAlerted = lastAlertTimeByPID[candidate.pid] ?? -.infinity
                    if now - lastAlerted >= config.cooldownSeconds {
                        lastAlertTimeByPID[candidate.pid] = now
                        let alert = RunawayProcessAlert(
                            pid: candidate.pid,
                            name: candidate.name,
                            cpuPercent: candidate.cpuPercent,
                            sustainedSeconds: sustained
                        )
                        firedAlerts.append(alert)
                        notifier?.deliver(alert)
                    }
                }
            } else {
                trackedOverThreshold[candidate.pid] = TrackedEntry(
                    name: candidate.name,
                    firstExceededAt: now,
                    lastSeenAt: now
                )
            }
        }

        // Prune processes that dropped below threshold or exited.
        if !trackedOverThreshold.isEmpty {
            trackedOverThreshold = trackedOverThreshold.filter { activeOverThresholdPIDs.contains($0.key) }
        }

        // Prune expired cooldown entries to prevent unbounded growth over days/weeks.
        if !lastAlertTimeByPID.isEmpty {
            let cooldownCutoff = now - config.cooldownSeconds * 2.0
            lastAlertTimeByPID = lastAlertTimeByPID.filter { $0.value >= cooldownCutoff }
        }

        return firedAlerts
    }

    /// Convenience overload accepting `VaneCore.ProcessSample` rows directly.
    @discardableResult
    public func evaluate(
        processes: [ProcessSample],
        now: TimeInterval
    ) -> [RunawayProcessAlert] {
        var candidates: [RunawayProcessCandidate] = []
        candidates.reserveCapacity(min(processes.count, 8))
        for process in processes where process.cpuPercent >= config.cpuThresholdPercent {
            candidates.append(RunawayProcessCandidate(
                pid: process.pid,
                name: process.name,
                cpuPercent: process.cpuPercent
            ))
        }
        return evaluate(candidates: candidates, now: now)
    }
}
