import CVaneTelemetry
import Darwin
import Dispatch
import Foundation
import os

/// Thread-safe, zero-allocation-hot-path native macOS telemetry engine.
///
/// All sampling is strictly gated by `MetricMask`: unrequested collectors execute zero
/// syscalls and zero allocations. IOKit, AppleSMC, and IOHID contexts are cached across
/// ticks (and lazily initialized on first demand) to avoid per-tick IORegistry enumeration.
public final class TelemetryEngine: @unchecked Sendable {
    public let hardwareTopology: HardwareTopology

    private let lock = OSAllocatedUnfairLock()
    private let coreIsPerformance: [Bool]

    // Cached native C contexts (non-nil once created; freed in deinit).
    private var gpuCtx: OpaquePointer?
    private var smcCtx: OpaquePointer?
    private var hidThermalCtx: OpaquePointer?
    private var diskIOCtx: OpaquePointer?
    private var batteryCtx: OpaquePointer?
    private var attemptedHIDInit = false
    private var attemptedDiskIOInit = false
    private var attemptedBatteryInit = false

    // Kernel-pushed memory pressure source (0 timer wakeups).
    private var memoryPressureSource: DispatchSourceMemoryPressure?
    private var kernelPressureHint: MemoryPressureLevel?

    // Stateful Swift collectors (exclusively mutated under `lock`).
    private let networkCollector = NetworkCollector()
    private let diskSpaceCollector = DiskSpaceCollector()
    private let processCollector = ProcessCollector()

    // Pre-allocated scratch buffers (zero per-tick heap allocations on hot paths).
    private var prevSummaryTicks = VaneCPUTicks()
    private var hasSummaryBaseline = false
    private var prevPerCoreTicks: [VaneCPUTicks]
    private var perCoreScratch: [VaneCPUTicks]
    private var hasPerCoreBaseline = false
    private var pCoreScratch: [Double]
    private var eCoreScratch: [Double]

    private var prevDiskCounters = VaneDiskIOCounters()
    private var prevDiskTimestampNs: UInt64 = 0
    private var hasDiskIOBaseline = false

    // Internal throttle intervals for high-latency kernel/IPC collectors so 1 Hz active mode
    // stays well under 1% CPU while preserving crisp, live telemetry.
    private static let fanThrottleNs: UInt64 = 2_800_000_000               // ~3s at 1 Hz
    private static let batteryThrottleNs: UInt64 = 1_800_000_000           // ~2s (powerd refresh cadence)
    private static let summaryThermalThrottleNs: UInt64 = 2_800_000_000    // ~3s for fast 6-key SMC summary
    private static let fullThermalSensorsThrottleNs: UInt64 = 3_800_000_000 // ~4s when Sensors tab is active

    private var fanScratch: [VaneSMCFanReading]
    private var smcThermalScratch: [VaneThermalSensorSample]
    private var hidThermalScratch: [VaneThermalSensorSample]
    private var cachedSMCReadings: [ThermalSensorReading] = []
    private var cachedHIDReadings: [ThermalSensorReading] = []
    private var lastFanSampleNs: UInt64 = 0
    private var lastBatterySampleNs: UInt64 = 0
    private var lastSummaryThermalSampleNs: UInt64 = 0
    private var lastFullThermalSampleNs: UInt64 = 0
    private var smcProvidesPrimaryDieTemps: Bool

    private var lastSnapshot: TelemetrySnapshot
    private var historyStore: TelemetryHistory

    public init() {
        // Capture CPU tick baselines FIRST (before SMC/GPU probing takes ~10ms) so even an
        // immediate first `sample(mask:)` call observes a real non-zero scheduler window.
        var initialSummary = VaneCPUTicks()
        let gotInitialSummary = vane_read_cpu_summary_ticks(&initialSummary)
        var earlyPerCore = Array(repeating: VaneCPUTicks(), count: 64)
        let earlyCoreCount = earlyPerCore.withUnsafeMutableBufferPointer { buf -> Int in
            guard let base = buf.baseAddress else { return 0 }
            return Int(vane_read_cpu_per_core_ticks(base, Int32(buf.count)))
        }

        let gpu = vane_gpu_create()
        let smc = vane_smc_create()
        self.gpuCtx = gpu
        self.smcCtx = smc
        self.smcProvidesPrimaryDieTemps = smc.map { vane_smc_has_primary_die_temps($0) } ?? false

        let detected = HardwareTopologyDetector.detect(gpuContext: gpu, smcContext: smc)
        self.hardwareTopology = detected.topology
        self.coreIsPerformance = detected.coreIsPerformance

        let totalCores = max(1, detected.topology.totalCoreCount)
        let pCount = max(0, detected.topology.performanceCoreCount)
        let eCount = max(0, detected.topology.efficiencyCoreCount)

        var initialPerCore = Array(repeating: VaneCPUTicks(), count: totalCores)
        if earlyCoreCount > 0 {
            let copyCount = min(totalCores, earlyCoreCount)
            for i in 0..<copyCount {
                initialPerCore[i] = earlyPerCore[i]
            }
        }

        self.prevSummaryTicks = initialSummary
        self.hasSummaryBaseline = gotInitialSummary
        self.prevPerCoreTicks = initialPerCore
        self.hasPerCoreBaseline = earlyCoreCount > 0
        self.perCoreScratch = Array(repeating: VaneCPUTicks(), count: totalCores)
        self.pCoreScratch = Array(repeating: 0.0, count: pCount)
        self.eCoreScratch = Array(repeating: 0.0, count: eCount)

        self.fanScratch = Array(repeating: VaneSMCFanReading(), count: 8)
        self.smcThermalScratch = Array(repeating: VaneThermalSensorSample(), count: 64)
        self.hidThermalScratch = Array(repeating: VaneThermalSensorSample(), count: 96)

        self.lastSnapshot = TelemetrySnapshot(
            gpu: GPUSnapshot(
                isAvailable: gpu != nil,
                gpuName: detected.topology.gpuName,
                gpuCoreCount: detected.topology.gpuCoreCount
            )
        )
        self.historyStore = TelemetryHistory(capacity: TelemetryHistory.defaultCapacity)

        // Kernel-event-driven memory pressure observer (0 idle wakeups).
        let source = DispatchSource.makeMemoryPressureSource(
            eventMask: [.normal, .warning, .critical],
            queue: DispatchQueue.global(qos: .utility)
        )
        source.setEventHandler { [weak self] in
            guard let self else { return }
            let event = source.data
            let level: MemoryPressureLevel
            if event.contains(.critical) {
                level = .critical
            } else if event.contains(.warning) {
                level = .warning
            } else {
                level = .normal
            }
            self.lock.withLock {
                self.kernelPressureHint = level
            }
        }
        source.resume()
        self.memoryPressureSource = source
    }

    deinit {
        memoryPressureSource?.cancel()
        memoryPressureSource = nil
        vane_gpu_destroy(gpuCtx)
        vane_smc_destroy(smcCtx)
        vane_hid_thermal_destroy(hidThermalCtx)
        vane_disk_io_destroy(diskIOCtx)
        vane_battery_destroy(batteryCtx)
    }

    /// Samples ONLY the subsystems requested in `mask` and returns an updated snapshot.
    /// Unrequested subsystems perform zero syscalls and preserve their cached values.
    public func sample(mask: MetricMask) -> TelemetrySnapshot {
        lock.withLock {
            let now = CFAbsoluteTimeGetCurrent()
            lastSnapshot.timestamp = now
            lastSnapshot.sampledMask = mask

            if mask.isEmpty {
                return lastSnapshot
            }

            // Sample per-core BEFORE summary when both are requested so coarse HOST_CPU_LOAD_INFO
            // ticks can fall back to exact summed per-core deltas without reporting 0.0%.
            var perCoreDeltaTotals: (user: UInt64, system: UInt64, idle: UInt64, nice: UInt64)?
            if mask.contains(.cpuPerCore) {
                perCoreDeltaTotals = sampleCPUPerCoreLocked()
            }
            if mask.contains(.cpuSummary) {
                sampleCPUSummaryLocked(fallbackPerCoreDeltas: perCoreDeltaTotals)
            }
            if mask.contains(.gpu) {
                sampleGPULocked()
            }
            if mask.contains(.memory) {
                sampleMemoryLocked()
            }
            if mask.contains(.diskSpace) {
                sampleDiskSpaceLocked()
            }
            if mask.contains(.diskIO) {
                sampleDiskIOLocked()
            }
            if mask.contains(.network) || mask.contains(.networkDetails) {
                sampleNetworkLocked(includeDetails: mask.contains(.networkDetails))
            }
            if mask.contains(.fans) {
                sampleFansLocked()
            }
            if mask.contains(.thermals) {
                let isSensorsTab = mask.contains(.fans) && mask.contains(.battery) && !mask.contains(.cpuPerCore) && !mask.contains(.diskIO)
                sampleThermalsLocked(preferFullSweep: isSensorsTab)
            }
            if mask.contains(.battery) {
                sampleBatteryLocked()
            }
            if mask.contains(.bluetooth) {
                lastSnapshot.bluetooth = readBluetoothDevicesLocked()
            }

            return lastSnapshot
        }
    }

    /// Samples active OS processes. Intended to be called ONLY when the Processes tab is
    /// visible or when the opt-in RunawayProcessMonitor gate triggers.
    public func sampleProcesses(
        sortBy: ProcessSortKey = .cpu,
        limit: Int = 50,
        filter: String = ""
    ) -> [ProcessSample] {
        lock.withLock {
            processCollector.sample(sortBy: sortBy, limit: limit, filter: filter)
        }
    }

    /// Lazily scans connected Bluetooth peripheral batteries from IORegistry.
    /// Intended to be called ONLY on panel open / throttled refresh (~10s).
    public func sampleBluetooth() -> [BluetoothDeviceReading] {
        lock.withLock {
            let devices = readBluetoothDevicesLocked()
            lastSnapshot.bluetooth = devices
            return devices
        }
    }

    /// Returns a snapshot of the 60-sample ring buffers for dashboard sparklines.
    public var history: TelemetryHistory {
        lock.withLock { historyStore }
    }

    /// Resets delta counters (CPU ticks, disk I/O, network bytes, process CPU times) so
    /// resuming after system/screen sleep never produces artificial rate spikes.
    public func resetDeltas() {
        lock.withLock {
            var currentSummary = VaneCPUTicks()
            if vane_read_cpu_summary_ticks(&currentSummary) {
                prevSummaryTicks = currentSummary
                hasSummaryBaseline = true
            } else {
                hasSummaryBaseline = false
            }

            let count = prevPerCoreTicks.withUnsafeMutableBufferPointer { buf -> Int32 in
                guard let base = buf.baseAddress else { return 0 }
                return vane_read_cpu_per_core_ticks(base, Int32(buf.count))
            }
            hasPerCoreBaseline = count > 0

            hasDiskIOBaseline = false
            prevDiskTimestampNs = 0
            lastFanSampleNs = 0
            lastBatterySampleNs = 0
            lastSummaryThermalSampleNs = 0
            lastFullThermalSampleNs = 0
            networkCollector.resetDeltas()
            processCollector.resetDeltas()
        }
    }

    /// Releases transient process-tracking buffers and panel-only IOHID clients when the
    /// dashboard panel closes so `phys_footprint` drops back to idle baseline.
    public func releaseTransientBuffers() {
        lock.withLock {
            processCollector.releaseTransientBuffers()
            if let hid = hidThermalCtx {
                vane_hid_thermal_destroy(hid)
                hidThermalCtx = nil
                attemptedHIDInit = false
                cachedHIDReadings.removeAll(keepingCapacity: false)
                cachedSMCReadings.removeAll(keepingCapacity: false)
                lastFullThermalSampleNs = 0
            }
        }
    }

    /// Safely terminates a user-owned process after strictly verifying `uid == getuid()`.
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

    // MARK: - Private Locked Collectors

    private func sampleCPUSummaryLocked(
        fallbackPerCoreDeltas: (user: UInt64, system: UInt64, idle: UInt64, nice: UInt64)?
    ) {
        var curr = VaneCPUTicks()
        guard vane_read_cpu_summary_ticks(&curr) else { return }

        var userPct = lastSnapshot.cpu.userPercent
        var sysPct = lastSnapshot.cpu.systemPercent
        var idlePct = lastSnapshot.cpu.idlePercent
        var nicePct = lastSnapshot.cpu.nicePercent
        var totalPct = lastSnapshot.cpu.totalUsagePercent

        var computedFromSummary = false
        if hasSummaryBaseline {
            let dUser = curr.user >= prevSummaryTicks.user ? (curr.user - prevSummaryTicks.user) : 0
            let dSys = curr.system >= prevSummaryTicks.system ? (curr.system - prevSummaryTicks.system) : 0
            let dIdle = curr.idle >= prevSummaryTicks.idle ? (curr.idle - prevSummaryTicks.idle) : 0
            let dNice = curr.nice >= prevSummaryTicks.nice ? (curr.nice - prevSummaryTicks.nice) : 0
            let totalTicks = dUser &+ dSys &+ dIdle &+ dNice

            if totalTicks > 0 {
                let inv = 100.0 / Double(totalTicks)
                userPct = Double(dUser) * inv
                sysPct = Double(dSys) * inv
                idlePct = Double(dIdle) * inv
                nicePct = Double(dNice) * inv
                totalPct = min(100.0, max(0.0, Double(dUser &+ dSys &+ dNice) * inv))
                computedFromSummary = true
            }
        }

        // On macOS 27, HOST_CPU_LOAD_INFO can update more coarsely than PROCESSOR_CPU_LOAD_INFO.
        // If summary delta ticks were 0 on a short tick, derive exact summary from summed per-core deltas.
        if !computedFromSummary, let fb = fallbackPerCoreDeltas {
            let totalTicks = fb.user &+ fb.system &+ fb.idle &+ fb.nice
            if totalTicks > 0 {
                let inv = 100.0 / Double(totalTicks)
                userPct = Double(fb.user) * inv
                sysPct = Double(fb.system) * inv
                idlePct = Double(fb.idle) * inv
                nicePct = Double(fb.nice) * inv
                totalPct = min(100.0, max(0.0, Double(fb.user &+ fb.system &+ fb.nice) * inv))
            }
        }

        prevSummaryTicks = curr
        hasSummaryBaseline = true

        // Stack-only getloadavg (zero heap allocations).
        var loads: (Double, Double, Double) = (0, 0, 0)
        withUnsafeMutablePointer(to: &loads) { ptr in
            ptr.withMemoryRebound(to: Double.self, capacity: 3) { dPtr in
                _ = getloadavg(dPtr, 3)
            }
        }

        let thermalState: ThermalPressureLevel
        switch ProcessInfo.processInfo.thermalState {
        case .nominal: thermalState = .nominal
        case .fair: thermalState = .fair
        case .serious: thermalState = .serious
        case .critical: thermalState = .critical
        @unknown default: thermalState = .nominal
        }

        lastSnapshot.cpu.totalUsagePercent = totalPct
        lastSnapshot.cpu.userPercent = userPct
        lastSnapshot.cpu.systemPercent = sysPct
        lastSnapshot.cpu.idlePercent = idlePct
        lastSnapshot.cpu.nicePercent = nicePct
        lastSnapshot.cpu.loadAverage1m = loads.0
        lastSnapshot.cpu.loadAverage5m = loads.1
        lastSnapshot.cpu.loadAverage15m = loads.2
        lastSnapshot.cpu.thermalState = thermalState
        lastSnapshot.cpu.uptimeSeconds = vane_read_uptime_seconds()

        historyStore.cpuUsage.append(Float(totalPct))
    }

    private func sampleCPUPerCoreLocked() -> (user: UInt64, system: UInt64, idle: UInt64, nice: UInt64)? {
        let count = perCoreScratch.withUnsafeMutableBufferPointer { buf -> Int in
            guard let base = buf.baseAddress else { return 0 }
            return Int(vane_read_cpu_per_core_ticks(base, Int32(buf.count)))
        }
        guard count > 0 else { return nil }

        var sumUser: UInt64 = 0
        var sumSys: UInt64 = 0
        var sumIdle: UInt64 = 0
        var sumNice: UInt64 = 0

        if hasPerCoreBaseline {
            var pIdx = 0
            var eIdx = 0
            var pSum = 0.0
            var eSum = 0.0

            let limit = min(count, min(prevPerCoreTicks.count, coreIsPerformance.count))
            for i in 0..<limit {
                let curr = perCoreScratch[i]
                let prev = prevPerCoreTicks[i]
                let dUser = curr.user >= prev.user ? (curr.user - prev.user) : 0
                let dSys = curr.system >= prev.system ? (curr.system - prev.system) : 0
                let dIdle = curr.idle >= prev.idle ? (curr.idle - prev.idle) : 0
                let dNice = curr.nice >= prev.nice ? (curr.nice - prev.nice) : 0
                let total = dUser &+ dSys &+ dIdle &+ dNice

                sumUser &+= dUser
                sumSys &+= dSys
                sumIdle &+= dIdle
                sumNice &+= dNice

                let usage = total > 0
                    ? min(100.0, max(0.0, Double(dUser &+ dSys &+ dNice) / Double(total) * 100.0))
                    : 0.0

                if coreIsPerformance[i] {
                    if pIdx < pCoreScratch.count {
                        pCoreScratch[pIdx] = usage
                    }
                    pSum += usage
                    pIdx &+= 1
                } else {
                    if eIdx < eCoreScratch.count {
                        eCoreScratch[eIdx] = usage
                    }
                    eSum += usage
                    eIdx &+= 1
                }
            }

            lastSnapshot.cpu.performanceCoreUsages = pCoreScratch
            lastSnapshot.cpu.efficiencyCoreUsages = eCoreScratch
            lastSnapshot.cpu.performanceCoreAverage = pIdx > 0 ? (pSum / Double(pIdx)) : 0.0
            lastSnapshot.cpu.efficiencyCoreAverage = eIdx > 0 ? (eSum / Double(eIdx)) : 0.0
        }

        let copyLimit = min(count, prevPerCoreTicks.count)
        for i in 0..<copyLimit {
            prevPerCoreTicks[i] = perCoreScratch[i]
        }
        hasPerCoreBaseline = true

        return (sumUser, sumSys, sumIdle, sumNice)
    }

    private func sampleGPULocked() {
        guard let ctx = gpuCtx else {
            lastSnapshot.gpu.isAvailable = false
            return
        }
        var raw = VaneGPUSample()
        guard vane_gpu_read(ctx, &raw) else { return }

        lastSnapshot.gpu.isAvailable = raw.available
        lastSnapshot.gpu.deviceUtilizationPercent = raw.device_utilization
        lastSnapshot.gpu.rendererUtilizationPercent = raw.renderer_utilization
        lastSnapshot.gpu.tilerUtilizationPercent = raw.tiler_utilization
        lastSnapshot.gpu.allocatedMemoryBytes = raw.allocated_memory_bytes
        lastSnapshot.gpu.inUseMemoryBytes = raw.in_use_memory_bytes
        if raw.core_count > 0 {
            lastSnapshot.gpu.gpuCoreCount = Int(raw.core_count)
        }

        historyStore.gpuUsage.append(Float(raw.device_utilization))
    }

    private func sampleMemoryLocked() {
        var raw = VaneMemorySample()
        guard vane_read_memory(&raw), raw.valid else { return }

        let usedBytes = raw.app_bytes &+ raw.wired_bytes &+ raw.compressed_bytes

        let sysctlPressure: MemoryPressureLevel
        switch raw.pressure_level {
        case 4...: sysctlPressure = .critical
        case 2: sysctlPressure = .warning
        default: sysctlPressure = .normal
        }
        let pressure = kernelPressureHint ?? sysctlPressure

        lastSnapshot.memory = MemorySnapshot(
            totalBytes: raw.total_bytes,
            usedBytes: usedBytes,
            appBytes: raw.app_bytes,
            wiredBytes: raw.wired_bytes,
            compressedBytes: raw.compressed_bytes,
            cachedBytes: raw.cached_bytes,
            freeBytes: raw.free_bytes,
            swapUsedBytes: raw.swap_used_bytes,
            swapTotalBytes: raw.swap_total_bytes,
            pressureLevel: pressure
        )

        historyStore.memoryUsage.append(Float(lastSnapshot.memory.usedPercent))
    }

    private func sampleDiskSpaceLocked() {
        let info = diskSpaceCollector.sample()
        lastSnapshot.disk.mountPoint = "/"
        lastSnapshot.disk.volumeName = info.volumeName
        lastSnapshot.disk.totalBytes = info.totalBytes
        lastSnapshot.disk.usedBytes = info.usedBytes
        lastSnapshot.disk.purgeableBytes = info.purgeableBytes
        lastSnapshot.disk.availableBytes = info.availableBytes
        lastSnapshot.disk.freeBytes = info.freeBytes
    }

    private func sampleDiskIOLocked() {
        if diskIOCtx == nil && !attemptedDiskIOInit {
            attemptedDiskIOInit = true
            diskIOCtx = vane_disk_io_create()
        }
        guard let ctx = diskIOCtx else { return }

        var curr = VaneDiskIOCounters()
        guard vane_disk_io_read(ctx, &curr), curr.valid else { return }

        let nowNs = vane_monotonic_time_ns()
        var readBps = 0.0
        var writeBps = 0.0
        var readIOPS = 0.0
        var writeIOPS = 0.0

        if hasDiskIOBaseline && nowNs > prevDiskTimestampNs {
            let dtSec = Double(nowNs - prevDiskTimestampNs) / 1_000_000_000.0
            if dtSec > 0.05 {
                let dRB = curr.bytes_read >= prevDiskCounters.bytes_read ? (curr.bytes_read - prevDiskCounters.bytes_read) : 0
                let dWB = curr.bytes_written >= prevDiskCounters.bytes_written ? (curr.bytes_written - prevDiskCounters.bytes_written) : 0
                let dRO = curr.operations_read >= prevDiskCounters.operations_read ? (curr.operations_read - prevDiskCounters.operations_read) : 0
                let dWO = curr.operations_written >= prevDiskCounters.operations_written ? (curr.operations_written - prevDiskCounters.operations_written) : 0

                readBps = Double(dRB) / dtSec
                writeBps = Double(dWB) / dtSec
                readIOPS = Double(dRO) / dtSec
                writeIOPS = Double(dWO) / dtSec
            }
        }

        prevDiskCounters = curr
        prevDiskTimestampNs = nowNs
        hasDiskIOBaseline = true

        lastSnapshot.disk.readBytesPerSecond = readBps
        lastSnapshot.disk.writeBytesPerSecond = writeBps
        lastSnapshot.disk.readIOPS = readIOPS
        lastSnapshot.disk.writeIOPS = writeIOPS

        historyStore.diskReadBytesPerSec.append(Float(readBps))
        historyStore.diskWriteBytesPerSec.append(Float(writeBps))
    }

    private func sampleNetworkLocked(includeDetails: Bool) {
        let updated = networkCollector.sample(
            includeDetails: includeDetails,
            previousSnapshot: lastSnapshot.network
        )
        lastSnapshot.network = updated
        historyStore.networkDownBytesPerSec.append(Float(updated.downloadBytesPerSecond))
        historyStore.networkUpBytesPerSec.append(Float(updated.uploadBytesPerSecond))
    }

    private func sampleFansLocked() {
        guard let smc = smcCtx else {
            lastSnapshot.thermals.fans = []
            return
        }
        let nowNs = vane_monotonic_time_ns()
        if lastFanSampleNs != 0 && nowNs > lastFanSampleNs &&
            (nowNs - lastFanSampleNs) < Self.fanThrottleNs {
            return
        }

        let count = fanScratch.withUnsafeMutableBufferPointer { buf -> Int in
            guard let base = buf.baseAddress else { return 0 }
            return Int(vane_smc_read_fans(smc, base, Int32(buf.count)))
        }
        lastFanSampleNs = nowNs

        guard count > 0 else {
            lastSnapshot.thermals.fans = []
            return
        }

        var fans: [FanReading] = []
        fans.reserveCapacity(count)
        for i in 0..<count {
            let raw = fanScratch[i]
            guard raw.valid else { continue }
            fans.append(
                FanReading(
                    index: Int(raw.index),
                    name: "Fan \(raw.index)",
                    currentRPM: raw.current_rpm,
                    minRPM: raw.min_rpm,
                    maxRPM: raw.max_rpm,
                    targetRPM: raw.target_rpm
                )
            )
        }
        lastSnapshot.thermals.fans = fans
    }

    private func sampleThermalsLocked(preferFullSweep: Bool) {
        let nowNs = vane_monotonic_time_ns()

        let summaryDue = (lastSummaryThermalSampleNs == 0) ||
            (nowNs > lastSummaryThermalSampleNs && (nowNs - lastSummaryThermalSampleNs) >= Self.summaryThermalThrottleNs)

        // Overview & menu bar fast path: when SMC already supplies primary CPU/GPU/SoC/SSD/Battery
        // temperatures, read ONLY the 5-6 summary SMC keys every ~3s and NEVER initialize or poll
        // IOHIDEventSystemClient (~2-3 MB heap + blocking Mach IPC). Full 60-sensor SMC+IOHID sweeps
        // run strictly on demand for the Sensors tab (or on Macs lacking SMC CPU/GPU die keys).
        if !preferFullSweep && smcProvidesPrimaryDieTemps {
            if !summaryDue && !lastSnapshot.thermals.sensors.isEmpty {
                return
            }
            guard let smc = smcCtx else { return }
            let count = smcThermalScratch.withUnsafeMutableBufferPointer { buf -> Int in
                guard let base = buf.baseAddress else { return 0 }
                return Int(vane_smc_read_summary_thermals(smc, base, 8))
            }
            lastSummaryThermalSampleNs = nowNs

            var summaryReadings: [ThermalSensorReading] = []
            if lastFullThermalSampleNs == 0 {
                summaryReadings.reserveCapacity(count)
            }

            var hottest: Double?
            for i in 0..<count {
                let s = smcThermalScratch[i]
                let temp = s.celsius
                guard temp.isFinite && temp > 5.0 && temp < 125.0 else { continue }
                let id = cStringFromTuple(s.id)
                let name = cStringFromTuple(s.name)
                let cat = ThermalCategory(rawValue: Int(s.category)) ?? .other

                if lastFullThermalSampleNs == 0 {
                    summaryReadings.append(
                        ThermalSensorReading(id: id, name: name, category: cat, temperatureCelsius: temp)
                    )
                }
                if hottest == nil || temp > hottest! {
                    hottest = temp
                }
                switch cat {
                case .cpu:
                    if id == "smc.TCMz" {
                        lastSnapshot.thermals.cpuPeakTemperatureCelsius = temp
                    } else {
                        lastSnapshot.thermals.cpuTemperatureCelsius = temp
                    }
                case .gpu:
                    lastSnapshot.thermals.gpuTemperatureCelsius = temp
                case .soc:
                    lastSnapshot.thermals.socTemperatureCelsius = temp
                case .storage:
                    lastSnapshot.thermals.ssdTemperatureCelsius = temp
                    lastSnapshot.disk.ssdTemperatureCelsius = temp
                case .battery:
                    lastSnapshot.thermals.batteryTemperatureCelsius = temp
                    lastSnapshot.battery.temperatureCelsius = temp
                case .other:
                    break
                }
            }
            if lastFullThermalSampleNs == 0 && !summaryReadings.isEmpty {
                lastSnapshot.thermals.sensors = summaryReadings
            }
            lastSnapshot.thermals.hottestTemperatureCelsius = hottest
            return
        }

        // Full SMC + IOHID sweep (Sensors tab or fallback Mac without SMC CPU/GPU die temps).
        let fullDue = (lastFullThermalSampleNs == 0) ||
            (nowNs > lastFullThermalSampleNs && (nowNs - lastFullThermalSampleNs) >= Self.fullThermalSensorsThrottleNs)
        if !fullDue && !lastSnapshot.thermals.sensors.isEmpty {
            return
        }
        var smcList: [ThermalSensorReading] = []
        var sawCPU = false
        var sawGPU = false
        if let smc = smcCtx {
            let smcCount = smcThermalScratch.withUnsafeMutableBufferPointer { buf -> Int in
                guard let base = buf.baseAddress else { return 0 }
                return Int(vane_smc_read_thermals(smc, base, Int32(buf.count)))
            }
            smcList.reserveCapacity(smcCount)
            for i in 0..<smcCount {
                let s = smcThermalScratch[i]
                guard s.celsius.isFinite && s.celsius > 5.0 && s.celsius < 125.0 else { continue }
                let cat = ThermalCategory(rawValue: Int(s.category)) ?? .other
                if cat == .cpu { sawCPU = true }
                if cat == .gpu { sawGPU = true }
                smcList.append(
                    ThermalSensorReading(
                        id: cStringFromTuple(s.id),
                        name: cStringFromTuple(s.name),
                        category: cat,
                        temperatureCelsius: s.celsius
                    )
                )
            }
        }
        cachedSMCReadings = smcList
        smcProvidesPrimaryDieTemps = sawCPU && sawGPU

        if hidThermalCtx == nil && !attemptedHIDInit {
            attemptedHIDInit = true
            hidThermalCtx = vane_hid_thermal_create()
        }
        var hidList: [ThermalSensorReading] = []
        if let hid = hidThermalCtx {
            let hidCount = hidThermalScratch.withUnsafeMutableBufferPointer { buf -> Int in
                guard let base = buf.baseAddress else { return 0 }
                return Int(vane_hid_thermal_read(hid, base, Int32(buf.count)))
            }
            hidList.reserveCapacity(hidCount)
            for i in 0..<hidCount {
                let s = hidThermalScratch[i]
                guard s.celsius.isFinite && s.celsius > 5.0 && s.celsius < 125.0 else { continue }
                let cat = ThermalCategory(rawValue: Int(s.category)) ?? .other
                hidList.append(
                    ThermalSensorReading(
                        id: cStringFromTuple(s.id),
                        name: cStringFromTuple(s.name),
                        category: cat,
                        temperatureCelsius: s.celsius
                    )
                )
            }
        }
        cachedHIDReadings = hidList
        lastFullThermalSampleNs = nowNs
        lastSummaryThermalSampleNs = nowNs

        var readings: [ThermalSensorReading] = []
        readings.reserveCapacity(cachedSMCReadings.count + cachedHIDReadings.count)
        readings.append(contentsOf: cachedSMCReadings)
        readings.append(contentsOf: cachedHIDReadings)

        var cpuAvgSum = 0.0
        var cpuAvgCount = 0
        var cpuPeak: Double?
        var gpuSum = 0.0
        var gpuCount = 0
        var socSum = 0.0
        var socCount = 0
        var ssdMax: Double?
        var batterySum = 0.0
        var batteryCount = 0
        var hottest: Double?

        for r in readings {
            let temp = r.temperatureCelsius
            if hottest == nil || temp > hottest! {
                hottest = temp
            }
            switch r.category {
            case .cpu:
                if cpuPeak == nil || temp > cpuPeak! {
                    cpuPeak = temp
                }
                if r.id != "smc.TCMz" {
                    cpuAvgSum += temp
                    cpuAvgCount &+= 1
                }
            case .gpu:
                gpuSum += temp
                gpuCount &+= 1
            case .soc:
                socSum += temp
                socCount &+= 1
            case .storage:
                if ssdMax == nil || temp > ssdMax! {
                    ssdMax = temp
                }
            case .battery:
                batterySum += temp
                batteryCount &+= 1
            case .other:
                break
            }
        }

        readings.sort {
            if $0.category.sortOrder != $1.category.sortOrder {
                return $0.category.sortOrder < $1.category.sortOrder
            }
            return $0.name < $1.name
        }

        let cpuTemp = cpuAvgCount > 0 ? (cpuAvgSum / Double(cpuAvgCount)) : cpuPeak
        let gpuTemp = gpuCount > 0 ? (gpuSum / Double(gpuCount)) : nil
        let socTemp = socCount > 0 ? (socSum / Double(socCount)) : nil
        let batteryTemp = batteryCount > 0 ? (batterySum / Double(batteryCount)) : nil

        lastSnapshot.thermals.sensors = readings
        lastSnapshot.thermals.cpuTemperatureCelsius = cpuTemp
        lastSnapshot.thermals.cpuPeakTemperatureCelsius = cpuPeak
        lastSnapshot.thermals.gpuTemperatureCelsius = gpuTemp
        lastSnapshot.thermals.socTemperatureCelsius = socTemp
        lastSnapshot.thermals.ssdTemperatureCelsius = ssdMax
        lastSnapshot.thermals.batteryTemperatureCelsius = batteryTemp
        lastSnapshot.thermals.hottestTemperatureCelsius = hottest

        if let ssdMax {
            lastSnapshot.disk.ssdTemperatureCelsius = ssdMax
        }
        if lastSnapshot.battery.temperatureCelsius == nil, let batteryTemp {
            lastSnapshot.battery.temperatureCelsius = batteryTemp
        }
    }

    private func sampleBatteryLocked() {
        let nowNs = vane_monotonic_time_ns()
        if lastBatterySampleNs != 0 && nowNs > lastBatterySampleNs &&
            (nowNs - lastBatterySampleNs) < Self.batteryThrottleNs {
            return
        }
        lastBatterySampleNs = nowNs

        if batteryCtx == nil && !attemptedBatteryInit {
            attemptedBatteryInit = true
            batteryCtx = vane_battery_create()
        }

        var raw = VaneBatterySample()
        let hasBattery = batteryCtx.map { vane_battery_read($0, &raw) } ?? false

        var systemWatts: Double? = raw.has_system_power ? raw.system_power_watts : nil
        if systemWatts == nil, let smc = smcCtx {
            var smcWatts = 0.0
            if vane_smc_read_system_power(smc, &smcWatts) {
                systemWatts = smcWatts
            }
        }

        if !hasBattery || !raw.present {
            lastSnapshot.battery = BatterySnapshot(
                isPresent: false,
                isExternalPowerConnected: true,
                chargingState: .acAttachedNotCharging,
                systemPowerWatts: systemWatts
            )
            return
        }

        var batteryTemp: Double? = raw.has_temperature ? raw.temperature_celsius : nil
        if batteryTemp == nil {
            batteryTemp = lastSnapshot.thermals.batteryTemperatureCelsius
        }
        if batteryTemp == nil, let smc = smcCtx {
            var tb0t = 0.0
            if vane_smc_read_key_double(smc, "TB0T", &tb0t), tb0t > 5.0 && tb0t < 90.0 {
                batteryTemp = tb0t
            }
        }

        let healthPercent: Double
        if raw.design_capacity_mah > 0 && raw.max_capacity_mah > 0 {
            healthPercent = min(100.0, Double(raw.max_capacity_mah) / Double(raw.design_capacity_mah) * 100.0)
        } else {
            healthPercent = 0.0
        }

        let notChargingReason = Int(raw.not_charging_reason)
        let isHold80 = raw.external_connected &&
            !raw.is_charging &&
            !raw.fully_charged &&
            notChargingReason != 0 &&
            raw.charge_percent >= 74.0 &&
            raw.charge_percent <= 86.0

        let state: BatteryChargingState
        if !raw.external_connected {
            state = .discharging
        } else if raw.is_charging {
            state = .charging
        } else if raw.fully_charged || raw.charge_percent >= 99.5 {
            state = .charged
        } else if isHold80 {
            state = .onHold80
        } else {
            state = .acAttachedNotCharging
        }

        lastSnapshot.battery = BatterySnapshot(
            isPresent: true,
            chargePercent: raw.charge_percent,
            isExternalPowerConnected: raw.external_connected,
            isCharging: raw.is_charging,
            chargingState: state,
            isOptimizedChargingHold: isHold80,
            notChargingReason: notChargingReason,
            systemPowerWatts: systemWatts,
            batteryPowerWatts: raw.has_battery_power ? raw.battery_power_watts : nil,
            adapterWatts: raw.has_adapter_watts ? Int(raw.adapter_watts) : nil,
            healthPercent: healthPercent,
            cycleCount: Int(raw.cycle_count),
            temperatureCelsius: batteryTemp,
            timeRemainingMinutes: raw.time_remaining_minutes > 0 ? Int(raw.time_remaining_minutes) : nil,
            currentCapacityMAh: Int(raw.current_capacity_mah),
            maxCapacityMAh: Int(raw.max_capacity_mah),
            designCapacityMAh: Int(raw.design_capacity_mah),
            voltageVolts: raw.voltage_volts,
            amperageAmps: raw.amperage_amps
        )
    }

    private func readBluetoothDevicesLocked() -> [BluetoothDeviceReading] {
        var rawDevices = Array(repeating: VaneBluetoothDeviceSample(), count: 16)
        let count = rawDevices.withUnsafeMutableBufferPointer { buf -> Int in
            guard let base = buf.baseAddress else { return 0 }
            return Int(vane_bluetooth_read_devices(base, Int32(buf.count)))
        }
        guard count > 0 else { return [] }

        var result: [BluetoothDeviceReading] = []
        result.reserveCapacity(count)
        for i in 0..<count {
            let raw = rawDevices[i]
            let id = cStringFromTuple(raw.identifier)
            let name = cStringFromTuple(raw.name)
            let hint = cStringFromTuple(raw.product_hint)
            let category = classifyBluetoothDevice(name: name, hint: hint)
            result.append(
                BluetoothDeviceReading(
                    id: id,
                    name: name,
                    category: category,
                    batteryPercent: raw.battery_percent >= 0 ? Int(raw.battery_percent) : nil,
                    leftBatteryPercent: raw.left_battery_percent >= 0 ? Int(raw.left_battery_percent) : nil,
                    rightBatteryPercent: raw.right_battery_percent >= 0 ? Int(raw.right_battery_percent) : nil,
                    caseBatteryPercent: raw.case_battery_percent >= 0 ? Int(raw.case_battery_percent) : nil,
                    isConnected: raw.connected
                )
            )
        }
        return result
    }

    private func classifyBluetoothDevice(name: String, hint: String) -> BluetoothDeviceCategory {
        let combined = "\(name) \(hint)".lowercased()
        if combined.contains("keyboard") { return .keyboard }
        if combined.contains("trackpad") { return .trackpad }
        if combined.contains("mouse") { return .mouse }
        if combined.contains("airpods") || combined.contains("beats") ||
            combined.contains("headphone") || combined.contains("earbud") ||
            combined.contains("buds") || combined.contains("wh-1000") || combined.contains("bose") {
            return .headphones
        }
        if combined.contains("controller") || combined.contains("dualsense") ||
            combined.contains("xbox") || combined.contains("gamepad") {
            return .gamepad
        }
        if combined.contains("pencil") || combined.contains("stylus") { return .stylus }
        return .other
    }
}
