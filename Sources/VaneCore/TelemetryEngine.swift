import CVaneTelemetry
import Darwin
import Foundation
import os

/// Thread-safe, zero-allocation-hot-path native macOS telemetry engine.
///
/// All sampling is driven by `MetricMask` so idle ticks touch only the exact Mach/IOKit
/// primitives required for active menu bar modules.
public final class TelemetryEngine: @unchecked Sendable {
    public let hardwareTopology: HardwareTopology

    private let lock = OSAllocatedUnfairLock()
    private var lastSnapshot: TelemetrySnapshot
    private var historyStore: TelemetryHistory

    public init() {
        let topology = Self.detectInitialTopology()
        self.hardwareTopology = topology
        self.lastSnapshot = TelemetrySnapshot()
        self.historyStore = TelemetryHistory(capacity: TelemetryHistory.defaultCapacity)
    }

    /// Samples ONLY the subsystems requested in `mask` and returns an updated snapshot.
    /// Unrequested fields preserve their most recent cached values.
    public func sample(mask: MetricMask) -> TelemetrySnapshot {
        lock.withLock {
            lastSnapshot.timestamp = CFAbsoluteTimeGetCurrent()
            lastSnapshot.sampledMask = mask
            return lastSnapshot
        }
    }

    /// Samples active OS processes. Intended to be called ONLY when the Processes tab is visible
    /// or when the opt-in RunawayProcessMonitor gate triggers.
    public func sampleProcesses(
        sortBy: ProcessSortKey = .cpu,
        limit: Int = 50,
        filter: String = ""
    ) -> [ProcessSample] {
        _ = (sortBy, limit, filter)
        return []
    }

    /// Lazily reads connected Bluetooth peripheral battery info from IORegistry.
    /// Intended to be called ONLY on panel open / throttled refresh (~10s).
    public func sampleBluetooth() -> [BluetoothDeviceReading] {
        return []
    }

    /// Returns a value snapshot of the 60-sample ring buffers for dashboard sparklines.
    public var history: TelemetryHistory {
        lock.withLock { historyStore }
    }

    /// Resets delta counters (CPU ticks, disk I/O, network bytes, process CPU times) so
    /// resuming after system/screen sleep never produces artificial rate spikes.
    public func resetDeltas() {
        lock.withLock {
            // Populated in Phase 2 with all collector delta states.
        }
    }

    /// Releases transient process-tracking dictionaries and temporary caches when the
    /// dashboard panel closes, allowing `phys_footprint` to drop back to idle baseline.
    public func releaseTransientBuffers() {
        lock.withLock {
            // Populated in Phase 2 with transient buffer release.
        }
    }

    /// Safely terminates a user-owned process after verifying ownership (`uid == getuid()`).
    public func terminateProcess(pid: pid_t, force: Bool) -> Result<Void, ProcessTerminationError> {
        let currentPID = getpid()
        if pid <= 1 || pid == currentPID {
            return .failure(.protectedProcess(pid: pid))
        }
        var ownerUID: uid_t = 0
        guard vane_get_process_uid(pid, &ownerUID) else {
            return .failure(.processNotFound(pid: pid))
        }
        let currentUID = getuid()
        guard ownerUID == currentUID else {
            return .failure(.permissionDenied(pid: pid, ownerUID: ownerUID, currentUID: currentUID))
        }
        let sig: Int32 = force ? SIGKILL : SIGTERM
        if Darwin.kill(pid, sig) == 0 {
            return .success(())
        }
        let err = errno
        if err == ESRCH {
            return .failure(.processNotFound(pid: pid))
        }
        if err == EPERM {
            return .failure(.permissionDenied(pid: pid, ownerUID: ownerUID, currentUID: currentUID))
        }
        return .failure(.systemError(errno: err))
    }

    private static func detectInitialTopology() -> HardwareTopology {
        let totalCores = ProcessInfo.processInfo.processorCount
        let memBytes = ProcessInfo.processInfo.physicalMemory
        let ver = ProcessInfo.processInfo.operatingSystemVersion
        let osStr = "macOS \(ver.majorVersion).\(ver.minorVersion).\(ver.patchVersion)"
        return HardwareTopology(
            modelIdentifier: "Mac",
            chipName: "Apple Silicon",
            shortChipName: "Apple Silicon",
            performanceCoreCount: totalCores,
            efficiencyCoreCount: 0,
            totalCoreCount: totalCores,
            gpuName: "Apple GPU",
            gpuCoreCount: 0,
            totalMemoryBytes: memBytes,
            osVersionString: osStr,
            fanCount: 0,
            isAppleSilicon: true
        )
    }
}
