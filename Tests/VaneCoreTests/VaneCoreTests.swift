import Darwin
import XCTest
@testable import VaneCore

final class VaneCoreTests: XCTestCase {
    func testRingBufferAppendWrapAndZeroReallocCopy() {
        var ring = RingBuffer<Float>(capacity: 4)
        XCTAssertTrue(ring.isEmpty)
        XCTAssertEqual(ring.count, 0)
        XCTAssertNil(ring.latest)
        XCTAssertNil(ring.oldest)

        ring.append(10)
        ring.append(20)
        ring.append(30)
        XCTAssertEqual(ring.count, 3)
        XCTAssertEqual(ring.toArray(), [10, 20, 30])
        XCTAssertEqual(ring.latest, 30)
        XCTAssertEqual(ring.oldest, 10)

        ring.append(40)
        XCTAssertTrue(ring.isFull)
        XCTAssertEqual(ring.toArray(), [10, 20, 30, 40])

        ring.append(50)
        ring.append(60)
        XCTAssertEqual(ring.count, 4)
        XCTAssertEqual(ring.toArray(), [30, 40, 50, 60])
        XCTAssertEqual(ring[0], 30)
        XCTAssertEqual(ring[3], 60)
        XCTAssertEqual(ring.latest, 60)
        XCTAssertEqual(ring.oldest, 30)
        XCTAssertEqual(ring.minValue, 30)
        XCTAssertEqual(ring.maxValue, 60)

        // Verify copyValues reuses caller capacity without reallocating
        var scratch: [Float] = []
        scratch.reserveCapacity(16)
        let initialCap = scratch.capacity
        ring.copyValues(into: &scratch)
        XCTAssertEqual(scratch, [30, 40, 50, 60])
        XCTAssertEqual(scratch.capacity, initialCap)

        // Stress wrap-around over 10,000 appends
        var stress = RingBuffer<Float>(capacity: 60)
        for i in 0..<10_000 {
            stress.append(Float(i))
        }
        XCTAssertEqual(stress.count, 60)
        XCTAssertEqual(stress.oldest, 9_940)
        XCTAssertEqual(stress.latest, 9_999)

        ring.reset()
        XCTAssertTrue(ring.isEmpty)
        XCTAssertEqual(ring.count, 0)
        XCTAssertNil(ring.latest)
    }

    func testSettingsPersistenceAndIdleMetricMask() {
        var settings = VaneSettings.default
        XCTAssertEqual(settings.requiredIdleMetricMask, [.cpuSummary, .memory])
        XCTAssertFalse(settings.requiredIdleMetricMask.contains(.cpuPerCore))
        XCTAssertFalse(settings.requiredIdleMetricMask.contains(.processes))
        XCTAssertFalse(settings.requiredIdleMetricMask.contains(.bluetooth))
        XCTAssertFalse(settings.requiredIdleMetricMask.contains(.networkDetails))
        XCTAssertFalse(settings.requiredIdleMetricMask.contains(.diskSpace))
        XCTAssertFalse(settings.requiredIdleMetricMask.contains(.diskIO))

        settings.showGPU = true
        settings.showTemperature = true
        settings.showFanRPM = true
        settings.showNetwork = true
        settings.showBattery = true
        settings.menuBarStyle = .microBars
        settings.memoryDisplayMode = .percentage
        settings.activeCadenceSeconds = 2
        settings.idleCadenceSeconds = 5
        settings.runawayAlertEnabled = true
        settings.runawayCPUThreshold = 95
        settings.runawayDurationSeconds = 180

        XCTAssertEqual(
            settings.requiredIdleMetricMask,
            [.cpuSummary, .gpu, .memory, .thermals, .fans, .network, .battery]
        )

        let suiteName = "com.vane.monitor.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        settings.save(to: defaults)
        let loaded = VaneSettings.load(from: defaults)
        XCTAssertEqual(loaded, settings)
    }

    func testHardwareTopologyDetection() {
        let engine = TelemetryEngine()
        let topo = engine.hardwareTopology

        XCTAssertFalse(topo.modelIdentifier.isEmpty)
        XCTAssertFalse(topo.chipName.isEmpty)
        XCTAssertGreaterThan(topo.totalCoreCount, 0)
        XCTAssertEqual(topo.performanceCoreCount + topo.efficiencyCoreCount, topo.totalCoreCount)
        XCTAssertGreaterThan(topo.totalMemoryBytes, 1_073_741_824)
        XCTAssertFalse(topo.osVersionString.isEmpty)
        if topo.isAppleSilicon {
            XCTAssertGreaterThan(topo.performanceCoreCount, 0)
            XCTAssertGreaterThan(topo.gpuCoreCount, 0)
        }

        print("[Topology] \(topo.modelIdentifier) | \(topo.chipName) | \(topo.performanceCoreCount)P+\(topo.efficiencyCoreCount)E | \(topo.gpuName) (\(topo.gpuCoreCount)C GPU) | \(String(format: "%.0f", topo.totalMemoryGB)) GB | \(topo.fanCount) fans | \(topo.osVersionString)")
    }

    func testSelectiveSamplingAndIdleMicrobenchmark() {
        let engine = TelemetryEngine()

        // First verify strict selective sampling: `.cpuSummary` must NOT touch per-core, disk, GPU, thermals, battery, or bluetooth.
        let summarySnap = engine.sample(mask: .cpuSummary)
        XCTAssertEqual(summarySnap.sampledMask, .cpuSummary)
        XCTAssertTrue(summarySnap.cpu.performanceCoreUsages.isEmpty)
        XCTAssertTrue(summarySnap.cpu.efficiencyCoreUsages.isEmpty)
        XCTAssertEqual(summarySnap.disk.totalBytes, 0)
        XCTAssertTrue(summarySnap.thermals.sensors.isEmpty)
        XCTAssertTrue(summarySnap.thermals.fans.isEmpty)
        XCTAssertTrue(summarySnap.bluetooth.isEmpty)
        XCTAssertEqual(summarySnap.memory.totalBytes, 0)

        // Warmup
        for _ in 0..<20 {
            _ = engine.sample(mask: .cpuSummary)
        }

        // Microbenchmark `.cpuSummary` (must be well under 100 us/tick)
        let iterations = 500
        let t0 = DispatchTime.now().uptimeNanoseconds
        for _ in 0..<iterations {
            _ = engine.sample(mask: .cpuSummary)
        }
        let t1 = DispatchTime.now().uptimeNanoseconds
        let avgCPUOnlyUs = Double(t1 - t0) / Double(iterations) / 1_000.0

        // Microbenchmark default idle mask `[.cpuSummary, .memory]`
        let t2 = DispatchTime.now().uptimeNanoseconds
        for _ in 0..<iterations {
            _ = engine.sample(mask: [.cpuSummary, .memory])
        }
        let t3 = DispatchTime.now().uptimeNanoseconds
        let avgIdleUs = Double(t3 - t2) / Double(iterations) / 1_000.0

        print(String(format: "[Benchmark] .cpuSummary = %.2f us/tick | [.cpuSummary, .memory] = %.2f us/tick", avgCPUOnlyUs, avgIdleUs))
        XCTAssertLessThan(avgCPUOnlyUs, 100.0, ".cpuSummary hot path must be < 100 us/tick")
        XCTAssertLessThan(avgIdleUs, 250.0, "default idle [.cpuSummary, .memory] must be < 250 us/tick")

        // Verify throttled `.overviewDashboard` intermediate ticks avoid blocking IOHID/SMC/CoreWLAN IPC
        _ = engine.sample(mask: .overviewDashboard) // prime caches
        let overviewIterations = 50
        let t4 = DispatchTime.now().uptimeNanoseconds
        for _ in 0..<overviewIterations {
            _ = engine.sample(mask: .overviewDashboard)
        }
        let t5 = DispatchTime.now().uptimeNanoseconds
        let avgOverviewThrottledUs = Double(t5 - t4) / Double(overviewIterations) / 1_000.0
        print(String(format: "[Benchmark] throttled .overviewDashboard = %.2f us/tick", avgOverviewThrottledUs))
        XCTAssertLessThan(avgOverviewThrottledUs, 1500.0, "throttled .overviewDashboard tick must be < 1.5 ms")
    }

    func testImmediateOverviewSampleNonZeroCPU() {
        // Simulates `--dump-metrics`: immediate single `sample(mask: .overviewDashboard)` right after `init()`.
        let engine = TelemetryEngine()
        let snap = engine.sample(mask: .overviewDashboard)
        let perCoreMean = (snap.cpu.performanceCoreUsages + snap.cpu.efficiencyCoreUsages)
        if !perCoreMean.isEmpty {
            let avg = perCoreMean.reduce(0, +) / Double(perCoreMean.count)
            if avg > 0.1 {
                XCTAssertGreaterThan(
                    snap.cpu.totalUsagePercent,
                    0.0,
                    "Summary CPU % must not report 0.0% when per-core usage is non-zero (\(avg)%)"
                )
            }
        }
        XCTAssertFalse(snap.thermals.sensors.isEmpty)
        XCTAssertGreaterThan(snap.memory.usedBytes, 0)
        print(String(format: "[Immediate Sample] CPU=%.1f%% (P=%.1f%% E=%.1f%%) Sensors=%d Fans=%d", snap.cpu.totalUsagePercent, snap.cpu.performanceCoreAverage, snap.cpu.efficiencyCoreAverage, snap.thermals.sensors.count, snap.thermals.fans.count))
    }

    func testLiveOverviewDashboardReadings() {
        let engine = TelemetryEngine()
        let topo = engine.hardwareTopology

        // Tick 1 establishes disk I/O & network rate baselines; short delay; Tick 2 measures live rates.
        _ = engine.sample(mask: .overviewDashboard)
        Thread.sleep(forTimeInterval: 0.25)
        let snap = engine.sample(mask: .overviewDashboard)

        // CPU
        XCTAssertGreaterThanOrEqual(snap.cpu.totalUsagePercent, 0.0)
        XCTAssertLessThanOrEqual(snap.cpu.totalUsagePercent, 100.0)
        XCTAssertGreaterThan(snap.cpu.loadAverage1m, 0.0)
        XCTAssertGreaterThan(snap.cpu.uptimeSeconds, 0.0)
        XCTAssertEqual(snap.cpu.performanceCoreUsages.count, topo.performanceCoreCount)
        XCTAssertEqual(snap.cpu.efficiencyCoreUsages.count, topo.efficiencyCoreCount)
        let pctSum = snap.cpu.userPercent + snap.cpu.systemPercent + snap.cpu.idlePercent + snap.cpu.nicePercent
        XCTAssertEqual(pctSum, 100.0, accuracy: 0.5)

        // GPU
        XCTAssertTrue(snap.gpu.isAvailable)
        XCTAssertGreaterThanOrEqual(snap.gpu.deviceUtilizationPercent, 0.0)
        XCTAssertLessThanOrEqual(snap.gpu.deviceUtilizationPercent, 100.0)
        XCTAssertGreaterThan(snap.gpu.allocatedMemoryBytes, 0)

        // Memory
        XCTAssertEqual(snap.memory.totalBytes, topo.totalMemoryBytes)
        XCTAssertGreaterThan(snap.memory.usedBytes, 0)
        XCTAssertGreaterThan(snap.memory.appBytes, 0)
        XCTAssertGreaterThan(snap.memory.wiredBytes, 0)
        XCTAssertGreaterThan(snap.memory.usedPercent, 1.0)
        XCTAssertLessThanOrEqual(snap.memory.usedPercent, 100.0)

        // Disk
        XCTAssertGreaterThan(snap.disk.totalBytes, 0)
        XCTAssertGreaterThan(snap.disk.usedBytes, 0)
        XCTAssertGreaterThan(snap.disk.availableBytes, 0)
        XCTAssertFalse(snap.disk.volumeName.isEmpty)

        // Network
        XCTAssertGreaterThanOrEqual(snap.network.downloadBytesPerSecond, 0.0)
        XCTAssertGreaterThanOrEqual(snap.network.uploadBytesPerSecond, 0.0)

        // Thermals & Fans (Overview uses fast SMC summary; Sensors tab runs full SMC+IOHID sweep)
        XCTAssertFalse(snap.thermals.sensors.isEmpty, "Expected live summary thermal sensors on Overview")
        XCTAssertNotNil(snap.thermals.primaryTemperatureCelsius)
        let sensorsSnap = engine.sample(mask: .sensorsTab)
        XCTAssertGreaterThan(sensorsSnap.thermals.sensors.count, 10, "Expected full SMC + IOHID sensor list on .sensorsTab")
        for sensor in sensorsSnap.thermals.sensors {
            XCTAssertGreaterThan(sensor.temperatureCelsius, 5.0, "Bogus low temp for \(sensor.name)")
            XCTAssertLessThan(sensor.temperatureCelsius, 125.0, "Bogus high temp for \(sensor.name)")
        }
        if topo.fanCount > 0 {
            XCTAssertEqual(snap.thermals.fans.count, topo.fanCount)
            for fan in snap.thermals.fans {
                XCTAssertGreaterThan(fan.maxRPM, 0.0)
                XCTAssertGreaterThanOrEqual(fan.currentRPM, 0.0)
            }
        }

        // Battery (present on MacBooks)
        if snap.battery.isPresent {
            XCTAssertGreaterThanOrEqual(snap.battery.chargePercent, 0.0)
            XCTAssertLessThanOrEqual(snap.battery.chargePercent, 100.0)
            XCTAssertGreaterThan(snap.battery.healthPercent, 20.0)
            XCTAssertGreaterThanOrEqual(snap.battery.cycleCount, 0)
            XCTAssertNotNil(snap.battery.systemPowerWatts)
            XCTAssertNotNil(snap.battery.temperatureCelsius)
        }

        // History RingBuffers populated
        let history = engine.history
        XCTAssertEqual(history.cpuUsage.count, 2)
        XCTAssertEqual(history.gpuUsage.count, 2)
        XCTAssertEqual(history.memoryUsage.count, 2)
        XCTAssertEqual(history.networkDownBytesPerSec.count, 2)
        XCTAssertEqual(history.diskReadBytesPerSec.count, 2)

        // Live summary log for audit inspection
        print("""
        [Live M4 Max Snapshot]
          CPU: \(String(format: "%.1f%% (User %.1f%% / Sys %.1f%%) | P-avg %.1f%% / E-avg %.1f%% | Load %.2f %.2f %.2f", snap.cpu.totalUsagePercent, snap.cpu.userPercent, snap.cpu.systemPercent, snap.cpu.performanceCoreAverage, snap.cpu.efficiencyCoreAverage, snap.cpu.loadAverage1m, snap.cpu.loadAverage5m, snap.cpu.loadAverage15m))
          GPU: \(snap.gpu.gpuName) (\(snap.gpu.gpuCoreCount)C) Dev=\(String(format: "%.0f%%", snap.gpu.deviceUtilizationPercent)) Rend=\(String(format: "%.0f%%", snap.gpu.rendererUtilizationPercent)) Tiler=\(String(format: "%.0f%%", snap.gpu.tilerUtilizationPercent)) InUse=\(String(format: "%.2f", Double(snap.gpu.inUseMemoryBytes)/1_073_741_824.0)) GB
          MEM: \(String(format: "%.2f / %.0f GB (%.1f%%) | App %.2f Wired %.2f Comp %.2f Cached %.2f | Swap %.2f GB | Pressure %@", snap.memory.usedGB, snap.memory.totalGB, snap.memory.usedPercent, Double(snap.memory.appBytes)/1_073_741_824.0, Double(snap.memory.wiredBytes)/1_073_741_824.0, Double(snap.memory.compressedBytes)/1_073_741_824.0, Double(snap.memory.cachedBytes)/1_073_741_824.0, Double(snap.memory.swapUsedBytes)/1_073_741_824.0, snap.memory.pressureLevel.label))
          DISK: \(snap.disk.volumeName) \(String(format: "%.1f / %.1f GB (Purgeable %.1f GB, Avail %.1f GB) | R %.2f MB/s W %.2f MB/s | SSD %@", Double(snap.disk.usedBytes)/1e9, Double(snap.disk.totalBytes)/1e9, Double(snap.disk.purgeableBytes)/1e9, Double(snap.disk.availableBytes)/1e9, snap.disk.readBytesPerSecond/1e6, snap.disk.writeBytesPerSecond/1e6, snap.disk.ssdTemperatureCelsius.map { String(format: "%.1f°C", $0) } ?? "n/a"))
          NET: \(snap.network.interfaceDisplayName) IP=\(snap.network.localIPAddress ?? "none") VPN=\(snap.network.activeVPNInterface ?? "none") RSSI=\(snap.network.wifiRSSI.map(String.init) ?? "n/a") Link=\(snap.network.wifiLinkSpeedMbps.map { String(format: "%.0f Mbps", $0) } ?? "n/a")
          THERMAL: \(snap.thermals.sensors.count) sensors | CPU=\(snap.thermals.cpuTemperatureCelsius.map { String(format: "%.1f°C", $0) } ?? "n/a") (Peak \(snap.thermals.cpuPeakTemperatureCelsius.map { String(format: "%.1f°C", $0) } ?? "n/a")) GPU=\(snap.thermals.gpuTemperatureCelsius.map { String(format: "%.1f°C", $0) } ?? "n/a") SoC=\(snap.thermals.socTemperatureCelsius.map { String(format: "%.1f°C", $0) } ?? "n/a") SSD=\(snap.thermals.ssdTemperatureCelsius.map { String(format: "%.1f°C", $0) } ?? "n/a") Batt=\(snap.thermals.batteryTemperatureCelsius.map { String(format: "%.1f°C", $0) } ?? "n/a")
          FANS: \(snap.thermals.fans.map { "\($0.name)=\(Int($0.currentRPM))/\(Int($0.maxRPM)) RPM" }.joined(separator: ", "))
          BATTERY: present=\(snap.battery.isPresent) \(String(format: "%.0f%%", snap.battery.chargePercent)) state=\(snap.battery.chargingState.label) hold80=\(snap.battery.isOptimizedChargingHold) sysPwr=\(snap.battery.systemPowerWatts.map { String(format: "%.1fW", $0) } ?? "n/a") adapter=\(snap.battery.adapterWatts.map { "\($0)W" } ?? "n/a") health=\(String(format: "%.1f%%", snap.battery.healthPercent)) cycles=\(snap.battery.cycleCount) temp=\(snap.battery.temperatureCelsius.map { String(format: "%.1f°C", $0) } ?? "n/a")
        """)
    }

    func testProcessesAndTransientBufferReleaseAndGuardrails() {
        let engine = TelemetryEngine()

        // First call establishes baselines; second call yields live delta CPU %.
        let first = engine.sampleProcesses(sortBy: .memory, limit: 30)
        XCTAssertFalse(first.isEmpty, "Expected active OS processes")
        Thread.sleep(forTimeInterval: 0.15)
        let second = engine.sampleProcesses(sortBy: .cpu, limit: 30)
        XCTAssertFalse(second.isEmpty)

        // Check memory sort monotonicity
        let byMemory = engine.sampleProcesses(sortBy: .memory, limit: 20)
        for i in 1..<byMemory.count {
            XCTAssertGreaterThanOrEqual(byMemory[i - 1].memoryBytes, byMemory[i].memoryBytes)
        }
        XCTAssertGreaterThan(byMemory[0].memoryBytes, 0)

        // Verify filter works
        let selfPID = getpid()
        let filtered = engine.sampleProcesses(sortBy: .cpu, limit: 20, filter: String(selfPID))
        XCTAssertTrue(filtered.contains(where: { $0.pid == selfPID }))
        if let selfProc = filtered.first(where: { $0.pid == selfPID }) {
            XCTAssertFalse(selfProc.canTerminate, "Vane must never mark itself terminable")
        }

        // Verify resetDeltas + releaseTransientBuffers work cleanly without breaking future sampling
        engine.resetDeltas()
        engine.releaseTransientBuffers()
        let afterRelease = engine.sample(mask: [.cpuSummary, .memory, .thermals])
        XCTAssertGreaterThan(afterRelease.memory.totalBytes, 0)
        XCTAssertFalse(afterRelease.thermals.sensors.isEmpty)

        // Bluetooth lazy call works without throwing/leaking
        let bt = engine.sampleBluetooth()
        for dev in bt {
            XCTAssertFalse(dev.name.isEmpty)
            if let pct = dev.batteryPercent {
                XCTAssertTrue((0...100).contains(pct))
            }
        }

        // Process termination guardrails
        func assertTerminationFailure(_ result: Result<Void, ProcessTerminationError>, equals expected: ProcessTerminationError, line: UInt = #line) {
            if case .failure(let err) = result {
                XCTAssertEqual(err, expected, line: line)
            } else {
                XCTFail("Expected failure \(expected), got success", line: line)
            }
        }
        assertTerminationFailure(engine.terminateProcess(pid: 0, force: false), equals: .protectedProcess(pid: 0))
        assertTerminationFailure(engine.terminateProcess(pid: 1, force: false), equals: .protectedProcess(pid: 1))
        assertTerminationFailure(engine.terminateProcess(pid: selfPID, force: true), equals: .protectedProcess(pid: selfPID))
        assertTerminationFailure(engine.terminateProcess(pid: 999_999, force: false), equals: .processNotFound(pid: 999_999))

        // Root-owned process must fail with permissionDenied (if running non-root)
        if getuid() != 0, let rootProc = byMemory.first(where: { $0.uid == 0 && $0.pid > 1 }) {
            XCTAssertFalse(rootProc.canTerminate)
            let result = engine.terminateProcess(pid: rootProc.pid, force: false)
            if case .failure(.permissionDenied(let pid, let ownerUID, let currentUID)) = result {
                XCTAssertEqual(pid, rootProc.pid)
                XCTAssertEqual(ownerUID, 0)
                XCTAssertEqual(currentUID, getuid())
            } else {
                XCTFail("Expected permissionDenied for root PID \(rootProc.pid), got \(result)")
            }
        }
    }
}
