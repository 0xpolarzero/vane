import AppKit
import Foundation
import VaneCore
import XCTest
@testable import VaneRuntime

final class RuntimeStateMachineAndRendererTests: XCTestCase {
    // MARK: - RuntimeStateMachine Exact MetricMask Tests

    func testMenubarOnlyDefaultMaskIsStrictlyMinimal() {
        let settings = VaneSettings.default // showCPU=true, showMemory=true, runaway=false
        let machine = RuntimeStateMachine(initialState: .menubarOnly, settings: settings)
        let plan = machine.currentPlan

        XCTAssertEqual(plan.state, .menubarOnly)
        XCTAssertTrue(plan.isTimerActive)
        XCTAssertEqual(plan.intervalSeconds, 3)
        XCTAssertEqual(plan.leewayMilliseconds, 500)
        XCTAssertEqual(plan.metricMask, [.cpuSummary, .memory])
        XCTAssertFalse(plan.metricMask.contains(.cpuPerCore))
        XCTAssertFalse(plan.metricMask.contains(.processes))
        XCTAssertFalse(plan.metricMask.contains(.diskSpace))
        XCTAssertFalse(plan.metricMask.contains(.diskIO))
        XCTAssertFalse(plan.metricMask.contains(.networkDetails))
        XCTAssertFalse(plan.shouldSampleProcesses)
    }

    func testMenubarOnlyMaskTracksExactEnabledModules() {
        let custom = VaneSettings(
            showCPU: false,
            showGPU: true,
            showMemory: false,
            showTemperature: true,
            showFanRPM: true,
            showNetwork: true,
            showBattery: true,
            idleCadenceSeconds: 5,
            runawayAlertEnabled: false
        )
        let plan = RuntimeStateMachine.computePlan(for: .menubarOnly, settings: custom)
        XCTAssertEqual(plan.metricMask, [.gpu, .thermals, .fans, .network, .battery])
        XCTAssertFalse(plan.metricMask.contains(.cpuSummary))
        XCTAssertFalse(plan.metricMask.contains(.cpuPerCore))
        XCTAssertFalse(plan.metricMask.contains(.memory))
        XCTAssertEqual(plan.intervalSeconds, 5)
        XCTAssertEqual(plan.leewayMilliseconds, 500)
    }

    func testMenubarOnlySuspendsTimerWhenAllMetricsDisabledAndRunawayOff() {
        let minimal = VaneSettings(
            showCPU: false,
            showGPU: false,
            showMemory: false,
            showTemperature: false,
            showFanRPM: false,
            showNetwork: false,
            showBattery: false,
            runawayAlertEnabled: false
        )
        let plan = RuntimeStateMachine.computePlan(for: .menubarOnly, settings: minimal)
        XCTAssertFalse(plan.isTimerActive)
        XCTAssertTrue(plan.metricMask.isEmpty)

        // Enabling runaway monitor adds only `.cpuSummary` to feed the fast floor gate.
        var withRunaway = minimal
        withRunaway.runawayAlertEnabled = true
        let runawayPlan = RuntimeStateMachine.computePlan(for: .menubarOnly, settings: withRunaway)
        XCTAssertTrue(runawayPlan.isTimerActive)
        XCTAssertEqual(runawayPlan.metricMask, [.cpuSummary])
    }

    func testPanelOpenTabMasksAndCadence() {
        let settings = VaneSettings(
            showCPU: true,
            showGPU: false,
            showMemory: true,
            activeCadenceSeconds: 1,
            idleCadenceSeconds: 3
        )

        // Overview: full dashboard, NO processes
        let overview = RuntimeStateMachine.computePlan(for: .panelOpen(activeTab: .overview), settings: settings)
        XCTAssertTrue(overview.isTimerActive)
        XCTAssertEqual(overview.intervalSeconds, 1)
        XCTAssertEqual(overview.leewayMilliseconds, 100)
        XCTAssertEqual(overview.metricMask, MetricMask.overviewDashboard)
        XCTAssertFalse(overview.metricMask.contains(.processes))
        XCTAssertFalse(overview.shouldSampleProcesses)

        // Processes: `.processes` + lightweight summary metrics for header/menu bar
        let processes = RuntimeStateMachine.computePlan(for: .panelOpen(activeTab: .processes), settings: settings)
        XCTAssertTrue(processes.shouldSampleProcesses)
        XCTAssertEqual(processes.metricMask, [.cpuSummary, .memory, .processes])
        XCTAssertFalse(processes.metricMask.contains(.cpuPerCore))
        XCTAssertFalse(processes.metricMask.contains(.diskSpace))

        // Sensors: fans, thermals, battery + enabled menu bar metrics
        let sensors = RuntimeStateMachine.computePlan(for: .panelOpen(activeTab: .sensors), settings: settings)
        XCTAssertFalse(sensors.shouldSampleProcesses)
        XCTAssertEqual(sensors.metricMask, [.fans, .thermals, .battery, .cpuSummary, .memory])
        XCTAssertFalse(sensors.metricMask.contains(.processes))
        XCTAssertFalse(sensors.metricMask.contains(.cpuPerCore))

        // Settings: enabled menu bar metrics only
        let settingsPlan = RuntimeStateMachine.computePlan(for: .panelOpen(activeTab: .settings), settings: settings)
        XCTAssertFalse(settingsPlan.shouldSampleProcesses)
        XCTAssertEqual(settingsPlan.metricMask, [.cpuSummary, .memory])
    }

    // MARK: - RuntimeStateMachine Lifecycle Transitions

    func testStateTransitionsAndTeardownDirectives() {
        var machine = RuntimeStateMachine(initialState: .menubarOnly, settings: .default)

        // Open panel to Overview
        let openTx = machine.openPanel(tab: .overview)
        XCTAssertEqual(openTx.newState, .panelOpen(activeTab: .overview))
        XCTAssertTrue(openTx.shouldTriggerImmediateTick)
        XCTAssertFalse(openTx.shouldTeardownPanelUI)

        // Switch to Processes, then Sensors -> releases process buffers; leaving Sensors -> releases IOHID buffers
        let toProc = machine.selectTab(.processes)
        XCTAssertTrue(toProc.shouldTriggerImmediateTick)
        XCTAssertFalse(toProc.shouldReleaseTransientBuffers)

        let toSensors = machine.selectTab(.sensors)
        XCTAssertTrue(toSensors.shouldReleaseTransientBuffers)
        XCTAssertEqual(toSensors.newState, .panelOpen(activeTab: .sensors))

        let backToOverview = machine.selectTab(.overview)
        XCTAssertTrue(backToOverview.shouldReleaseTransientBuffers)
        XCTAssertEqual(backToOverview.newState, .panelOpen(activeTab: .overview))

        // Close unpinned panel -> teardown UI + release transient buffers + drop to menubarOnly
        let closeTx = machine.closePanel()
        XCTAssertEqual(closeTx.newState, .menubarOnly)
        XCTAssertTrue(closeTx.shouldTeardownPanelUI)
        XCTAssertTrue(closeTx.shouldReleaseTransientBuffers)
        XCTAssertEqual(closeTx.plan.intervalSeconds, 3)
        XCTAssertEqual(closeTx.plan.leewayMilliseconds, 500)
    }

    func testSleepWakeAndPinnedBehavior() {
        var machine = RuntimeStateMachine(initialState: .menubarOnly, settings: .default)

        // Unpinned open popover closes on sleep and resumes to menubarOnly
        machine.openPanel(tab: .overview)
        let sleepUnpinned = machine.enterSleep()
        XCTAssertEqual(sleepUnpinned.newState, .sleeping)
        XCTAssertFalse(sleepUnpinned.plan.isTimerActive)
        XCTAssertTrue(sleepUnpinned.plan.metricMask.isEmpty)
        XCTAssertTrue(sleepUnpinned.shouldCloseUnpinnedPanel)
        XCTAssertTrue(sleepUnpinned.shouldTeardownPanelUI)
        XCTAssertTrue(sleepUnpinned.shouldReleaseTransientBuffers)

        let wake1 = machine.exitSleep()
        XCTAssertEqual(wake1.newState, .menubarOnly)
        XCTAssertTrue(wake1.shouldResetDeltas)
        XCTAssertTrue(wake1.plan.isTimerActive)

        // Pinned floating panel does NOT close on unforced closePanel or sleep, and restores on wake
        machine.openPanel(tab: .sensors)
        machine.setPinned(true)

        let ignoredClose = machine.closePanel(force: false)
        XCTAssertEqual(ignoredClose.newState, .panelOpen(activeTab: .sensors))
        XCTAssertFalse(ignoredClose.shouldTeardownPanelUI)

        let sleepPinned = machine.enterSleep()
        XCTAssertEqual(sleepPinned.newState, .sleeping)
        XCTAssertFalse(sleepPinned.shouldCloseUnpinnedPanel)
        XCTAssertFalse(sleepPinned.shouldTeardownPanelUI)

        let wakePinned = machine.exitSleep()
        XCTAssertEqual(wakePinned.newState, .panelOpen(activeTab: .sensors))
        XCTAssertTrue(wakePinned.shouldResetDeltas)
        XCTAssertTrue(wakePinned.shouldTriggerImmediateTick)
    }

    // MARK: - MenuBarRenderer Dirty-Check & Style Formatting

    private func makeSampleSnapshot() -> TelemetrySnapshot {
        TelemetrySnapshot(
            timestamp: 1000,
            sampledMask: MetricMask.overviewDashboard,
            cpu: CPUSnapshot(totalUsagePercent: 12.2),
            gpu: GPUSnapshot(isAvailable: true, deviceUtilizationPercent: 8.4),
            memory: MemorySnapshot(
                totalBytes: 64 * 1_073_741_824,
                usedBytes: UInt64(24.8 * 1_073_741_824.0)
            ),
            disk: .empty,
            network: NetworkSnapshot(
                primaryInterface: "en0",
                interfaceKind: .wifi,
                isConnected: true,
                downloadBytesPerSecond: 1.2 * 1_048_576,
                uploadBytesPerSecond: 420 * 1_024
            ),
            thermals: ThermalSnapshot(
                fans: [FanReading(index: 0, name: "Fan 0", currentRPM: 2400, minRPM: 1200, maxRPM: 5200, targetRPM: 2400)],
                cpuTemperatureCelsius: 48.2
            ),
            battery: BatterySnapshot(
                isPresent: true,
                chargePercent: 84.0,
                isExternalPowerConnected: true,
                isCharging: true,
                chargingState: .charging
            )
        )
    }

    func testDirtyCheckSuppressesIdenticalTicks() {
        let renderer = MenuBarRenderer()
        let settings = VaneSettings.default // compactText, CPU + RAM (%)
        let snap1 = makeSampleSnapshot()

        // First render always produces state.
        let first = renderer.renderIfDirty(snapshot: snap1, settings: settings, isDarkAppearance: true)
        XCTAssertNotNil(first)
        XCTAssertEqual(first?.text, "CPU 12%  RAM 39%")

        // Identical snapshot returns nil -> zero main-thread dispatch!
        XCTAssertNil(renderer.renderIfDirty(snapshot: snap1, settings: settings, isDarkAppearance: true))

        // Tiny sub-rounding jitter (12.2% -> 12.4%) STILL renders "12%" -> returns nil!
        var snapJitter = snap1
        snapJitter.cpu.totalUsagePercent = 12.4
        XCTAssertNil(renderer.renderIfDirty(snapshot: snapJitter, settings: settings, isDarkAppearance: true))

        // Appearance change (Dark -> Light) invalidates dirty check!
        let lightRender = renderer.renderIfDirty(snapshot: snapJitter, settings: settings, isDarkAppearance: false)
        XCTAssertNotNil(lightRender)
        XCTAssertEqual(lightRender?.isDarkAppearance, false)

        // Visible CPU change (12.4% -> 15.0%) triggers update.
        var snapChanged = snap1
        snapChanged.cpu.totalUsagePercent = 15.0
        let changed = renderer.renderIfDirty(snapshot: snapChanged, settings: settings, isDarkAppearance: false)
        XCTAssertEqual(changed?.text, "CPU 15%  RAM 39%")
    }

    func testMinimalCompactTextAndMicroBarsStyles() {
        let renderer = MenuBarRenderer()
        let snap = makeSampleSnapshot()

        // 1. Minimal style: structured items with clean tabular values (icon drawn by bitmap renderer)
        let minimalSettings = VaneSettings(
            showCPU: true,
            showMemory: true,
            memoryDisplayMode: .gigabytes,
            menuBarStyle: .minimal
        )
        let minimalState = renderer.computeState(snapshot: snap, settings: minimalSettings, isDarkAppearance: true)
        XCTAssertEqual(minimalState.items.count, 2)
        XCTAssertEqual(minimalState.items[0].kind, .cpu)
        XCTAssertEqual(minimalState.items[0].value, "12%")
        XCTAssertEqual(minimalState.items[1].kind, .memory)
        XCTAssertEqual(minimalState.items[1].value, "25G")
        XCTAssertEqual(minimalState.text, "12% 25G")
        XCTAssertTrue(minimalState.bars.isEmpty)
        XCTAssertFalse(minimalState.showsFallbackGlyph)

        // 2. Stacked (`.compactText`) style: CPU + RAM + Temp
        let compactSettings = VaneSettings(
            showCPU: true,
            showMemory: true,
            memoryDisplayMode: .gigabytes,
            showTemperature: true,
            menuBarStyle: .compactText
        )
        let compactState = renderer.computeState(snapshot: snap, settings: compactSettings, isDarkAppearance: true)
        XCTAssertEqual(compactState.items.map(\.label), ["CPU", "RAM", "TMP"])
        XCTAssertEqual(compactState.items.map(\.value), ["12%", "24.8G", "48°"])
        XCTAssertEqual(compactState.text, "CPU 12%  RAM 24.8G  TMP 48°")
        XCTAssertTrue(compactState.bars.isEmpty)

        // 3. Stacked with all 7 modules enabled (including structured Network down/up)
        let allSettings = VaneSettings(
            showCPU: true,
            showGPU: true,
            showMemory: true,
            memoryDisplayMode: .percentage,
            showTemperature: true,
            showFanRPM: true,
            showNetwork: true,
            showBattery: true,
            menuBarStyle: .compactText
        )
        let allCompact = renderer.computeState(snapshot: snap, settings: allSettings, isDarkAppearance: true)
        XCTAssertEqual(allCompact.items.count, 7)
        XCTAssertEqual(allCompact.items[5].kind, .network)
        XCTAssertEqual(allCompact.items[5].value, "↓1.2M")
        XCTAssertEqual(allCompact.items[5].secondaryValue, "↑420K")
        XCTAssertEqual(allCompact.items[6].kind, .battery)
        XCTAssertEqual(allCompact.items[6].value, "84%")
        XCTAssertTrue(allCompact.items[6].isCharging)
        XCTAssertEqual(allCompact.text, "CPU 12%  GPU 8%  RAM 39%  TMP 48°  FAN 2.4k  ↓1.2M ↑420K  BAT 84%")

        // 4. Micro-bars style: paired vertical gauges + structured items
        var microSettings = allSettings
        microSettings.menuBarStyle = .microBars
        let microState = renderer.computeState(snapshot: snap, settings: microSettings, isDarkAppearance: true)
        XCTAssertEqual(microState.items.count, 7)
        XCTAssertEqual(microState.bars.count, 7)
        XCTAssertEqual(microState.bars[0], MicroBarDescriptor(kind: .cpu, level: 1))
        XCTAssertEqual(microState.bars[1], MicroBarDescriptor(kind: .gpu, level: 1))
        XCTAssertEqual(microState.bars[2], MicroBarDescriptor(kind: .memory, level: 4))
        XCTAssertEqual(microState.bars[6], MicroBarDescriptor(kind: .battery, level: 8))
        XCTAssertEqual(microState.items[0].barLevel, 1)
        XCTAssertEqual(microState.items[2].barLevel, 4)
        XCTAssertEqual(microState.items[6].barLevel, 8)

        // 5. All modules disabled -> fallback Vane glyph so user can never lose the status item
        let emptySettings = VaneSettings(
            showCPU: false,
            showGPU: false,
            showMemory: false,
            showTemperature: false,
            showFanRPM: false,
            showNetwork: false,
            showBattery: false
        )
        let fallbackState = renderer.computeState(snapshot: snap, settings: emptySettings, isDarkAppearance: true)
        XCTAssertTrue(fallbackState.showsFallbackGlyph)
        XCTAssertTrue(fallbackState.items.isEmpty)
        XCTAssertEqual(fallbackState.text, "")
        XCTAssertTrue(fallbackState.bars.isEmpty)
    }

    func testSeverityClassificationAndInvalidate() {
        let renderer = MenuBarRenderer()
        var hotSnap = makeSampleSnapshot()
        hotSnap.cpu.totalUsagePercent = 94.0
        hotSnap.gpu.deviceUtilizationPercent = 82.0
        hotSnap.memory.pressureLevel = .warning
        hotSnap.thermals.cpuTemperatureCelsius = 88.0
        hotSnap.battery.isCharging = false
        hotSnap.battery.chargePercent = 12.0

        let settings = VaneSettings(
            showCPU: true,
            showGPU: true,
            showMemory: true,
            memoryDisplayMode: .percentage,
            showTemperature: true,
            showBattery: true,
            menuBarStyle: .compactText
        )

        let rendered = renderer.renderIfDirty(snapshot: hotSnap, settings: settings, isDarkAppearance: true)
        XCTAssertEqual(rendered?.items.map(\.severity), [.critical, .elevated, .elevated, .elevated, .critical])
        XCTAssertNil(renderer.renderIfDirty(snapshot: hotSnap, settings: settings, isDarkAppearance: true))

        renderer.invalidate()
        let afterInvalidate = renderer.renderIfDirty(snapshot: hotSnap, settings: settings, isDarkAppearance: true)
        XCTAssertEqual(afterInvalidate, rendered)
    }

    func testThermalAndNetworkMicroBarQuantization() {
        XCTAssertEqual(MenuBarRenderer.quantizeTemperature(25.0), 0)
        XCTAssertEqual(MenuBarRenderer.quantizeTemperature(67.5), 5)
        XCTAssertEqual(MenuBarRenderer.quantizeTemperature(105.0), 10)
        XCTAssertEqual(MenuBarRenderer.quantizeTemperature(120.0), 10)

        XCTAssertEqual(MenuBarRenderer.quantizeNetworkThroughput(0), 0)
        XCTAssertEqual(MenuBarRenderer.quantizeNetworkThroughput(500), 0)
        XCTAssertEqual(MenuBarRenderer.quantizeNetworkThroughput(10_000), 2)
        XCTAssertEqual(MenuBarRenderer.quantizeNetworkThroughput(1_000_000), 6)
        XCTAssertEqual(MenuBarRenderer.quantizeNetworkThroughput(100_000_000), 10)
    }

    func testSettingsUpdateDirectives() {
        var machine = RuntimeStateMachine(initialState: .menubarOnly, settings: .default)
        var updated = VaneSettings.default
        updated.showGPU = true
        updated.idleCadenceSeconds = 5

        let tx = machine.updateSettings(updated)
        XCTAssertTrue(tx.shouldTriggerImmediateTick)
        XCTAssertEqual(tx.plan.metricMask, [.cpuSummary, .gpu, .memory])
        XCTAssertEqual(tx.plan.intervalSeconds, 5)
        XCTAssertEqual(tx.plan.leewayMilliseconds, 500)
    }

    func testLoginItemManagerGracefulDegradationOutsideAppBundle() {
        let manager = LoginItemManager()
        XCTAssertFalse(manager.isRunningFromAppBundle)
        XCTAssertFalse(manager.isEnabled)
        if case .unavailable = manager.status {
            // Expected in swift test environment
        } else {
            XCTFail("Expected .unavailable when running outside .app bundle, got \(manager.status)")
        }
        let result = manager.setEnabled(true)
        switch result {
        case .success(let status):
            if case .unavailable = status {
                // Expected graceful no-op
            } else {
                XCTFail("Expected .unavailable status")
            }
        case .failure(let error):
            XCTFail("Should not fail outside app bundle: \(error)")
        }
    }

    func testMetricsDumperOutputsValidJSON() throws {
        let jsonString = MetricsDumper.dump()
        let data = try XCTUnwrap(jsonString.data(using: .utf8))
        let object = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertNotNil(object["hardware"])
        XCTAssertNotNil(object["cpu"])
        XCTAssertNotNil(object["gpu"])
        XCTAssertNotNil(object["memory"])
        XCTAssertNotNil(object["disk"])
        XCTAssertNotNil(object["network"])
        XCTAssertNotNil(object["thermals"])
        XCTAssertNotNil(object["battery"])
        XCTAssertNotNil(object["topProcesses"])
    }

    func testMenuBarBitmapRendererDrawsAllStylesCrispRetina() {
        let bitmapRenderer = MenuBarBitmapRenderer()
        let renderer = MenuBarRenderer()
        let snap = makeSampleSnapshot()

        let styles: [MenuBarDisplayStyle] = [.minimal, .compactText, .microBars]
        for style in styles {
            let settings = VaneSettings(
                showCPU: true,
                showGPU: true,
                showMemory: true,
                showTemperature: true,
                showFanRPM: true,
                showNetwork: true,
                showBattery: true,
                menuBarStyle: style
            )
            for isDark in [true, false] {
                let state = renderer.computeState(snapshot: snap, settings: settings, isDarkAppearance: isDark)
                let width = bitmapRenderer.measureContentWidth(for: state)
                XCTAssertGreaterThan(width, 40.0)
                let bucket = StatusItemLengthCalculator.nextLength(
                    neededWidth: width + StatusItemLengthCalculator.horizontalPadding,
                    currentLength: 0
                )
                for heightPt: CGFloat in [24.0, 37.0] {
                    let image = bitmapRenderer.renderImage(state: state, widthPt: bucket, heightPt: heightPt, scale: 2.0)
                    XCTAssertNotNil(image)
                    XCTAssertEqual(image?.width, Int((bucket * 2.0).rounded(.up)))
                    XCTAssertEqual(image?.height, Int((heightPt * 2.0).rounded(.up)))
                }
            }
        }

        // Default Stacked CPU + RAM stays compact (under 88pt total with fixed 100% slots)
        let defaultState = renderer.computeState(snapshot: snap, settings: .default, isDarkAppearance: true)
        let defaultLen = StatusItemLengthCalculator.nextLength(
            neededWidth: bitmapRenderer.measureContentWidth(for: defaultState) + StatusItemLengthCalculator.horizontalPadding,
            currentLength: 0
        )
        XCTAssertLessThanOrEqual(defaultLen, 88.0)

        let fallback = MenuBarRenderState(
            text: "",
            bars: [],
            style: .minimal,
            isDarkAppearance: true,
            showsFallbackGlyph: true
        )
        let fallbackImg = bitmapRenderer.renderImage(state: fallback, widthPt: 28.0, heightPt: 24.0, scale: 2.0)
        XCTAssertNotNil(fallbackImg)
        XCTAssertEqual(fallbackImg?.width, 56)
        XCTAssertEqual(fallbackImg?.height, 48)
    }

    func testFixedSlotWidthsAreBitIdenticalFromZeroToHundredPercentAcrossAllStyles() {
        let bitmapRenderer = MenuBarBitmapRenderer()
        let stateRenderer = MenuBarRenderer()
        let baseSnap = makeSampleSnapshot()

        let styles: [MenuBarDisplayStyle] = [.compactText, .microBars, .minimal]
        let memoryModes: [MemoryDisplayMode] = [.percentage, .gigabytes]
        let cpuValues: [Double] = [0.0, 4.0, 9.0, 18.0, 99.0, 100.0]

        for style in styles {
            for memoryMode in memoryModes {
                let settings = VaneSettings(
                    showCPU: true,
                    showGPU: true,
                    showMemory: true,
                    memoryDisplayMode: memoryMode,
                    showTemperature: true,
                    showFanRPM: true,
                    showNetwork: true,
                    showBattery: true,
                    menuBarStyle: style
                )

                var baselineWidth: CGFloat?
                var baselineLength: CGFloat?

                for (idx, cpuPct) in cpuValues.enumerated() {
                    var snap = baseSnap
                    snap.cpu.totalUsagePercent = cpuPct
                    snap.gpu.deviceUtilizationPercent = cpuPct
                    snap.memory.usedBytes = UInt64((cpuPct / 100.0) * Double(snap.memory.totalBytes))
                    snap.thermals.cpuTemperatureCelsius = 30.0 + cpuPct * 0.7 // 30° .. 100°
                    snap.thermals.fans[0].currentRPM = idx == 0 ? 0 : (Double(idx) * 1100.0)
                    snap.network.downloadBytesPerSecond = idx == 0 ? 0 : (Double(idx) * 18.5 * 1_048_576)
                    snap.network.uploadBytesPerSecond = idx == 0 ? 0 : (Double(idx) * 2.1 * 1_048_576)
                    snap.battery.chargePercent = cpuPct

                    let state = stateRenderer.computeState(snapshot: snap, settings: settings, isDarkAppearance: true)
                    let width = bitmapRenderer.measureContentWidth(for: state)
                    let length = StatusItemLengthCalculator.nextLength(
                        neededWidth: width + StatusItemLengthCalculator.horizontalPadding,
                        currentLength: baselineLength ?? 0
                    )

                    if let expectedWidth = baselineWidth, let expectedLength = baselineLength {
                        XCTAssertEqual(
                            width,
                            expectedWidth,
                            "Content width drifted for style \(style) (\(memoryMode)) at \(cpuPct)%"
                        )
                        XCTAssertEqual(
                            length,
                            expectedLength,
                            "Status item length drifted for style \(style) (\(memoryMode)) at \(cpuPct)%"
                        )
                    } else {
                        baselineWidth = width
                        baselineLength = length
                    }
                }
            }
        }
    }
}
