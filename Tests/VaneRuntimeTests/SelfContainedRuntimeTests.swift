import AppKit
import Foundation
import VaneCore
import XCTest
@testable import VaneRuntime

final class SelfContainedRuntimeTests: XCTestCase {
    // MARK: - MenuBarFormatter

    func testPercentFormattingAndQuantization() {
        XCTAssertEqual(MenuBarFormatter.formatPercent(-3.0), "0%")
        XCTAssertEqual(MenuBarFormatter.formatPercent(.nan), "0%")
        XCTAssertEqual(MenuBarFormatter.formatPercent(0.0), "0%")
        XCTAssertEqual(MenuBarFormatter.formatPercent(12.4), "12%")
        XCTAssertEqual(MenuBarFormatter.formatPercent(12.6), "13%")
        XCTAssertEqual(MenuBarFormatter.formatPercent(104.0), "100%")

        XCTAssertEqual(MenuBarFormatter.quantizeBarLevel(-1), 0)
        XCTAssertEqual(MenuBarFormatter.quantizeBarLevel(0), 0)
        XCTAssertEqual(MenuBarFormatter.quantizeBarLevel(4.9), 0)
        XCTAssertEqual(MenuBarFormatter.quantizeBarLevel(5.0), 1)
        XCTAssertEqual(MenuBarFormatter.quantizeBarLevel(50.0), 5)
        XCTAssertEqual(MenuBarFormatter.quantizeBarLevel(99.0), 10)
        XCTAssertEqual(MenuBarFormatter.quantizeBarLevel(140.0), 10)
    }

    func testGigabyteFormatting() {
        let bytes24_8GB = UInt64(24.8 * 1_073_741_824.0)
        XCTAssertEqual(MenuBarFormatter.formatGigabytes(bytes24_8GB, compactDecimal: true), "24.8G")
        XCTAssertEqual(MenuBarFormatter.formatGigabytes(bytes24_8GB, compactDecimal: false), "25G")

        let bytes128GB = UInt64(128.0 * 1_073_741_824.0)
        XCTAssertEqual(MenuBarFormatter.formatGigabytes(bytes128GB, compactDecimal: true), "128G")
    }

    func testTemperatureAndFanFormatting() {
        XCTAssertEqual(MenuBarFormatter.formatTempCelsius(47.6), "48°")
        XCTAssertEqual(MenuBarFormatter.formatTempCelsius(-5.0), "0°")

        XCTAssertEqual(MenuBarFormatter.formatFanRPM(0, compact: true), "0")
        XCTAssertEqual(MenuBarFormatter.formatFanRPM(40, compact: true), "0")
        XCTAssertEqual(MenuBarFormatter.formatFanRPM(840, compact: true), "840")
        XCTAssertEqual(MenuBarFormatter.formatFanRPM(2420, compact: true), "2.4k")
        XCTAssertEqual(MenuBarFormatter.formatFanRPM(2000, compact: true), "2k")
        XCTAssertEqual(MenuBarFormatter.formatFanRPM(2420, compact: false), "2420")
    }

    func testNetworkRateFormatting() {
        XCTAssertEqual(MenuBarFormatter.formatRateBytesPerSec(0), "0K")
        XCTAssertEqual(MenuBarFormatter.formatRateBytesPerSec(50), "0K")
        XCTAssertEqual(MenuBarFormatter.formatRateBytesPerSec(512), "512B")
        XCTAssertEqual(MenuBarFormatter.formatRateBytesPerSec(4.2 * 1024), "4.2K")
        XCTAssertEqual(MenuBarFormatter.formatRateBytesPerSec(420 * 1024), "420K")
        XCTAssertEqual(MenuBarFormatter.formatRateBytesPerSec(12.4 * 1_048_576), "12.4M")
        XCTAssertEqual(MenuBarFormatter.formatRateBytesPerSec(1.25 * 1_073_741_824), "1.3G")
    }

    func testMicroBarImageRendering() {
        XCTAssertNil(MicroBarImageRenderer.render(bars: [], isDarkAppearance: true))

        let bars = [
            MicroBarDescriptor(kind: .cpu, level: 3),
            MicroBarDescriptor(kind: .gpu, level: 7),
            MicroBarDescriptor(kind: .memory, level: 9),
            MicroBarDescriptor(kind: .battery, level: 2)
        ]

        let darkImg = MicroBarImageRenderer.render(bars: bars, isDarkAppearance: true)
        let lightImg = MicroBarImageRenderer.render(bars: bars, isDarkAppearance: false)
        XCTAssertNotNil(darkImg)
        XCTAssertNotNil(lightImg)
        XCTAssertEqual(darkImg?.size, lightImg?.size)
        XCTAssertGreaterThan(darkImg?.size.width ?? 0, 15.0)
        XCTAssertEqual(darkImg?.size.height ?? 0, 18.0, accuracy: 0.1)

        let glyph = MicroBarImageRenderer.renderVaneGlyphTemplate()
        XCTAssertNotNil(glyph)
        XCTAssertEqual(glyph?.isTemplate, true)
    }

    func testStatusItemLengthBucketHysteresisPreventsResizeThrash() {
        // Initial sizing rounds up into tight 4pt bucket with 2pt growth headroom.
        let initial = StatusItemLengthCalculator.nextLength(neededWidth: 69.0, currentLength: 0)
        XCTAssertEqual(initial, 72.0)
        XCTAssertGreaterThan(initial, 0) // Never NSStatusItem.variableLength (-1)

        // Minor width fluctuation stays inside 8pt shrink hysteresis band -> zero resize!
        let slightlyNarrower = StatusItemLengthCalculator.nextLength(neededWidth: 65.0, currentLength: initial)
        XCTAssertEqual(slightlyNarrower, 72.0)

        // Small increase still within bucket does not resize!
        let slightlyWider = StatusItemLengthCalculator.nextLength(neededWidth: 72.0, currentLength: initial)
        XCTAssertEqual(slightlyWider, 72.0)

        // Crossing above bucket grows cleanly to next 4pt bucket.
        let grew = StatusItemLengthCalculator.nextLength(neededWidth: 75.0, currentLength: initial)
        XCTAssertEqual(grew, 80.0)

        // Large drop (e.g., disabling a menu bar metric) shrinks cleanly.
        let shrunk = StatusItemLengthCalculator.nextLength(neededWidth: 42.0, currentLength: grew)
        XCTAssertEqual(shrunk, 44.0)

        // Minimum width clamps cleanly for glyph-only mode (24 + 2 -> 28pt bucket).
        let minLen = StatusItemLengthCalculator.nextLength(neededWidth: 14.0, currentLength: 0)
        XCTAssertEqual(minLen, 28.0)
    }

    // MARK: - LaunchOptions

    func testLaunchOptionsParsing() {
        XCTAssertEqual(LaunchOptions.parse(arguments: ["Vane"]), .default)

        let parsed = LaunchOptions.parse(arguments: [
            "Vane",
            "--open-panel",
            "--tab", "processes",
            "--appearance", "dark",
            "--capture-screenshots", "/tmp/vane-shots",
            "--capture-menubar-preview", "/tmp/vane-mb",
            "--dump-metrics",
            "--set-login-item", "on"
        ])
        XCTAssertTrue(parsed.openPanelOnLaunch)
        XCTAssertEqual(parsed.initialTab, .processes)
        XCTAssertEqual(parsed.appearance, .dark)
        XCTAssertEqual(parsed.captureScreenshotsDirectory, "/tmp/vane-shots")
        XCTAssertEqual(parsed.captureMenuBarPreviewDirectory, "/tmp/vane-mb")
        XCTAssertTrue(parsed.dumpMetrics)
        XCTAssertEqual(parsed.setLoginItem, true)

        let equalsParsed = LaunchOptions.parse(arguments: [
            "Vane",
            "--tab=SENSORS",
            "--appearance=Light",
            "--capture-screenshots=/var/tmp/out",
            "--capture-menubar-preview=/var/tmp/mb",
            "--set-login-item=OFF"
        ])
        XCTAssertEqual(equalsParsed.initialTab, .sensors)
        XCTAssertEqual(equalsParsed.appearance, .light)
        XCTAssertEqual(equalsParsed.captureScreenshotsDirectory, "/var/tmp/out")
        XCTAssertEqual(equalsParsed.captureMenuBarPreviewDirectory, "/var/tmp/mb")
        XCTAssertEqual(equalsParsed.setLoginItem, false)
    }

    func testLoginItemCLIFinalizerAndSettingsSync() throws {
        let suiteName = "com.vane.tests.loginItem.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let enabled = LoginItemManager.finalizeCLISetting(result: .success(.enabled), defaults: defaults)
        XCTAssertEqual(enabled.output, "enabled")
        XCTAssertEqual(enabled.exitCode, 0)
        XCTAssertTrue(VaneSettings.load(from: defaults).launchAtLogin)

        let approval = LoginItemManager.finalizeCLISetting(result: .success(.requiresApproval), defaults: defaults)
        XCTAssertEqual(approval.output, "requiresApproval")
        XCTAssertEqual(approval.exitCode, 0)
        XCTAssertTrue(VaneSettings.load(from: defaults).launchAtLogin)

        let disabled = LoginItemManager.finalizeCLISetting(result: .success(.disabled), defaults: defaults)
        XCTAssertEqual(disabled.output, "disabled")
        XCTAssertEqual(disabled.exitCode, 0)
        XCTAssertFalse(VaneSettings.load(from: defaults).launchAtLogin)

        let unavailable = LoginItemManager.finalizeCLISetting(
            result: .success(.unavailable("Launch at Login requires Vane.app")),
            defaults: defaults
        )
        XCTAssertTrue(unavailable.output.hasPrefix("unavailable:"))
        XCTAssertEqual(unavailable.exitCode, 1)
        XCTAssertFalse(VaneSettings.load(from: defaults).launchAtLogin)

        struct DummyError: LocalizedError {
            var errorDescription: String? { "registration denied" }
        }
        let failed = LoginItemManager.finalizeCLISetting(
            result: .failure(DummyError()),
            fallbackEnabledState: false,
            defaults: defaults
        )
        XCTAssertEqual(failed.output, "error: registration denied")
        XCTAssertEqual(failed.exitCode, 1)
        XCTAssertFalse(VaneSettings.load(from: defaults).launchAtLogin)

        // Direct call outside .app bundle must degrade gracefully with exitCode 1.
        let unbundled = LoginItemManager().applyCLISetting(enabled: true, defaults: defaults)
        XCTAssertEqual(unbundled.exitCode, 1)
        XCTAssertTrue(unbundled.output.hasPrefix("unavailable:"))
        XCTAssertFalse(VaneSettings.load(from: defaults).launchAtLogin)
    }

    // MARK: - PowerSleepState

    func testPowerSleepStateTransitionsIncludingDarkWake() {
        var power = PowerSleepState()
        XCTAssertFalse(power.shouldSleep)

        // Screen sleeps -> enters sleep
        let t1 = power.apply(.screensDidSleep)
        XCTAssertEqual(t1.enteredSleep, true)
        XCTAssertEqual(t1.exitedSleep, false)
        XCTAssertTrue(power.shouldSleep)

        // System also sleeps -> already asleep, no duplicate edge
        let t2 = power.apply(.systemWillSleep)
        XCTAssertEqual(t2.enteredSleep, false)
        XCTAssertEqual(t2.exitedSleep, false)
        XCTAssertTrue(power.shouldSleep)

        // Power Nap / Dark Wake: systemDidWake while screen still off -> stays asleep!
        let t3 = power.apply(.systemDidWake)
        XCTAssertEqual(t3.enteredSleep, false)
        XCTAssertEqual(t3.exitedSleep, false)
        XCTAssertTrue(power.shouldSleep)

        // Screen wakes -> exits sleep!
        let t4 = power.apply(.screensDidWake)
        XCTAssertEqual(t4.enteredSleep, false)
        XCTAssertEqual(t4.exitedSleep, true)
        XCTAssertFalse(power.shouldSleep)

        // Session resign / restore
        XCTAssertTrue(power.apply(.sessionDidResignActive).enteredSleep)
        XCTAssertTrue(power.apply(.sessionDidBecomeActive).exitedSleep)
        XCTAssertFalse(power.shouldSleep)
    }

    // MARK: - CoalescedTimer

    private final class AtomicCounter: @unchecked Sendable {
        private let lock = NSLock()
        private var count = 0
        func increment() -> Int {
            lock.lock()
            defer { lock.unlock() }
            count += 1
            return count
        }
    }

    func testCoalescedTimerBalancedSuspendResumeAndCancel() {
        let tickExpectation = expectation(description: "Timer fires at least twice")
        tickExpectation.assertForOverFulfill = false

        let counter = AtomicCounter()

        let timer = CoalescedTimer(label: "com.vane.test.timer") {
            if counter.increment() == 2 {
                tickExpectation.fulfill()
            }
        }

        // Calling suspend while already suspended must be safe (no dispatch trap).
        timer.suspend()
        timer.suspend()

        timer.schedule(interval: .milliseconds(25), leeway: .milliseconds(5), fireImmediately: true)
        wait(for: [tickExpectation], timeout: 2.0)

        // Suspend cleanly, verify repeated suspend does not crash, and cancel while suspended.
        timer.suspend()
        timer.suspend()
        timer.cancel()
        // Double cancel is a safe no-op.
        timer.cancel()
    }

    // MARK: - RunawayProcessMonitor

    private final class SpyNotifier: RunawayNotificationDelivering, @unchecked Sendable {
        private let lock = NSLock()
        private var _alerts: [RunawayProcessAlert] = []
        var alerts: [RunawayProcessAlert] {
            lock.lock()
            defer { lock.unlock() }
            return _alerts
        }

        func deliver(_ alert: RunawayProcessAlert) {
            lock.lock()
            _alerts.append(alert)
            lock.unlock()
        }
    }

    func testRunawayMonitorZeroCostGateAndSustainedAlert() {
        let spy = SpyNotifier()
        let monitor = RunawayProcessMonitor(
            config: RunawayMonitorConfig(
                enabled: false,
                cpuThresholdPercent: 90.0,
                durationSeconds: 120.0,
                checkIntervalSeconds: 15.0,
                cooldownSeconds: 600.0
            ),
            notifier: spy
        )

        // Disabled -> never inspects processes.
        XCTAssertFalse(monitor.shouldInspectProcesses(totalCPUPercent: 80.0, logicalCoreCount: 16, now: 100))

        // Enable monitor.
        monitor.updateConfig(RunawayMonitorConfig(
            enabled: true,
            cpuThresholdPercent: 90.0,
            durationSeconds: 120.0,
            checkIntervalSeconds: 15.0,
            cooldownSeconds: 600.0
        ))

        // On 16 cores, 90% single core = 5.625% total CPU (* 0.85 = 4.78125%).
        // At 2.5% total CPU -> short-circuits with ZERO process inspection!
        XCTAssertFalse(monitor.shouldInspectProcesses(totalCPUPercent: 2.5, logicalCoreCount: 16, now: 100))

        // Still inside 15s throttle window -> does not inspect even if CPU rises.
        XCTAssertFalse(monitor.shouldInspectProcesses(totalCPUPercent: 12.0, logicalCoreCount: 16, now: 110))

        // After 15s throttle window + total CPU >= floor -> inspects!
        XCTAssertTrue(monitor.shouldInspectProcesses(totalCPUPercent: 12.0, logicalCoreCount: 16, now: 120))

        let runaway = RunawayProcessCandidate(pid: 4242, name: "RunawayTask", cpuPercent: 98.5)

        // t=120: starts streak, no alert yet.
        XCTAssertTrue(monitor.evaluate(candidates: [runaway], now: 120).isEmpty)

        // t=200 (80s sustained < 120s): still no alert.
        XCTAssertTrue(monitor.evaluate(candidates: [runaway], now: 200).isEmpty)

        // t=240 (120s sustained >= 120s): fires 1 alert!
        let fired = monitor.evaluate(candidates: [runaway], now: 240)
        XCTAssertEqual(fired.count, 1)
        XCTAssertEqual(fired.first?.pid, 4242)
        XCTAssertEqual(fired.first?.name, "RunawayTask")
        XCTAssertEqual(spy.alerts.count, 1)

        // t=260: inside 600s cooldown -> does NOT spam another alert.
        XCTAssertTrue(monitor.evaluate(candidates: [runaway], now: 260).isEmpty)
        XCTAssertEqual(spy.alerts.count, 1)

        // t=845: cooldown elapsed -> fires again if still runaway.
        let secondFire = monitor.evaluate(candidates: [runaway], now: 845)
        XCTAssertEqual(secondFire.count, 1)
        XCTAssertEqual(spy.alerts.count, 2)

        // Process drops below threshold -> streak resets cleanly.
        let calm = RunawayProcessCandidate(pid: 4242, name: "RunawayTask", cpuPercent: 12.0)
        XCTAssertTrue(monitor.evaluate(candidates: [calm], now: 900).isEmpty)
        // Re-exceeding at t=920 starts a new streak (no immediate alert even though cooldown would pass later).
        XCTAssertTrue(monitor.evaluate(candidates: [runaway], now: 920).isEmpty)
    }
}
