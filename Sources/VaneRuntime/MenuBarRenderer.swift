import Foundation
import VaneCore

/// Complete value-type snapshot of what is currently displayed in the macOS menu bar.
/// Strict `Equatable` comparison lets Vane skip `DispatchQueue.main` and `NSStatusItem` updates
/// completely whenever a tick produces no visible change.
public struct MenuBarRenderState: Sendable, Equatable {
    public let text: String
    public let bars: [MicroBarDescriptor]
    public let style: MenuBarDisplayStyle
    public let isDarkAppearance: Bool
    public let showsFallbackGlyph: Bool

    public init(
        text: String,
        bars: [MicroBarDescriptor],
        style: MenuBarDisplayStyle,
        isDarkAppearance: Bool,
        showsFallbackGlyph: Bool
    ) {
        self.text = text
        self.bars = bars
        self.style = style
        self.isDarkAppearance = isDarkAppearance
        self.showsFallbackGlyph = showsFallbackGlyph
    }
}

/// Zero-`NumberFormatter`, aggressively dirty-checked menu bar renderer.
/// Designed to run directly on the background telemetry serial queue so identical ticks
/// never dispatch onto `DispatchQueue.main` and never touch `NSStatusItem`.
public final class MenuBarRenderer: @unchecked Sendable {
    private var lastRenderedState: MenuBarRenderState?
    private var byteBuffer: [UInt8] = []
    private var barBuffer: [MicroBarDescriptor] = []

    public init() {
        byteBuffer.reserveCapacity(96)
        barBuffer.reserveCapacity(7)
    }

    /// Clears the cached last-rendered state so the next tick forces a fresh UI update
    /// (e.g., after appearance change or explicit refresh).
    public func invalidate() {
        lastRenderedState = nil
    }

    /// Most recently emitted `MenuBarRenderState`, if any.
    public var lastState: MenuBarRenderState? {
        lastRenderedState
    }

    /// Computes the next `MenuBarRenderState` and returns it ONLY if it differs from `lastRenderedState`.
    /// Returns `nil` when visually identical — callers MUST NOT dispatch to MainActor when `nil`.
    public func renderIfDirty(
        snapshot: TelemetrySnapshot,
        settings: VaneSettings,
        isDarkAppearance: Bool
    ) -> MenuBarRenderState? {
        let next = computeState(
            snapshot: snapshot,
            settings: settings,
            isDarkAppearance: isDarkAppearance
        )
        if next == lastRenderedState {
            return nil
        }
        lastRenderedState = next
        return next
    }

    /// Pure computation of `MenuBarRenderState` for a telemetry snapshot, settings, and theme.
    public func computeState(
        snapshot: TelemetrySnapshot,
        settings: VaneSettings,
        isDarkAppearance: Bool
    ) -> MenuBarRenderState {
        guard settings.hasAnyMenuBarMetricEnabled else {
            return MenuBarRenderState(
                text: "",
                bars: [],
                style: settings.menuBarStyle,
                isDarkAppearance: isDarkAppearance,
                showsFallbackGlyph: true
            )
        }

        byteBuffer.removeAll(keepingCapacity: true)
        barBuffer.removeAll(keepingCapacity: true)

        switch settings.menuBarStyle {
        case .minimal:
            formatMinimal(snapshot: snapshot, settings: settings)
        case .compactText:
            formatCompactText(snapshot: snapshot, settings: settings)
        case .microBars:
            formatMicroBars(snapshot: snapshot, settings: settings)
        }

        let text = String(decoding: byteBuffer, as: UTF8.self)
        let showFallback = text.isEmpty && barBuffer.isEmpty

        return MenuBarRenderState(
            text: text,
            bars: barBuffer,
            style: settings.menuBarStyle,
            isDarkAppearance: isDarkAppearance,
            showsFallbackGlyph: showFallback
        )
    }

    // MARK: - Style Formatters

    private func formatMinimal(snapshot: TelemetrySnapshot, settings: VaneSettings) {
        let separator: StaticString = " · "
        var hasSegment = false

        let multiplePercentMetrics =
            (settings.showCPU ? 1 : 0)
            + (settings.showGPU ? 1 : 0)
            + (settings.showMemory && settings.memoryDisplayMode == .percentage ? 1 : 0)
            + (settings.showBattery && snapshot.battery.isPresent ? 1 : 0) > 1

        if settings.showCPU {
            appendSeparatorIfNeeded(separator, hasSegment: &hasSegment)
            MenuBarFormatter.appendPercent(snapshot.cpu.totalUsagePercent, to: &byteBuffer)
        }

        if settings.showGPU {
            appendSeparatorIfNeeded(separator, hasSegment: &hasSegment)
            if multiplePercentMetrics {
                MenuBarFormatter.appendLiteral("G ", to: &byteBuffer)
            }
            MenuBarFormatter.appendPercent(snapshot.gpu.deviceUtilizationPercent, to: &byteBuffer)
        }

        if settings.showMemory {
            appendSeparatorIfNeeded(separator, hasSegment: &hasSegment)
            switch settings.memoryDisplayMode {
            case .gigabytes:
                MenuBarFormatter.appendGigabytes(snapshot.memory.usedBytes, compactDecimal: false, to: &byteBuffer)
            case .percentage:
                if multiplePercentMetrics {
                    MenuBarFormatter.appendLiteral("M ", to: &byteBuffer)
                }
                MenuBarFormatter.appendPercent(snapshot.memory.usedPercent, to: &byteBuffer)
            }
        }

        if settings.showTemperature, let temp = snapshot.thermals.primaryTemperatureCelsius {
            appendSeparatorIfNeeded(separator, hasSegment: &hasSegment)
            MenuBarFormatter.appendTempCelsius(temp, to: &byteBuffer)
        }

        if settings.showFanRPM, let rpm = snapshot.thermals.maxFanRPM {
            appendSeparatorIfNeeded(separator, hasSegment: &hasSegment)
            MenuBarFormatter.appendFanRPM(rpm, compact: true, to: &byteBuffer)
        }

        if settings.showNetwork {
            appendSeparatorIfNeeded(separator, hasSegment: &hasSegment)
            appendNetworkPair(snapshot.network)
        }

        if settings.showBattery, snapshot.battery.isPresent {
            appendSeparatorIfNeeded(separator, hasSegment: &hasSegment)
            if multiplePercentMetrics {
                MenuBarFormatter.appendLiteral("B ", to: &byteBuffer)
            }
            MenuBarFormatter.appendPercent(snapshot.battery.chargePercent, to: &byteBuffer)
            if snapshot.battery.isCharging {
                byteBuffer.append(0x2B) // '+'
            }
        }
    }

    private func formatCompactText(snapshot: TelemetrySnapshot, settings: VaneSettings) {
        let separator: StaticString = "  "
        var hasSegment = false

        if settings.showCPU {
            appendSeparatorIfNeeded(separator, hasSegment: &hasSegment)
            MenuBarFormatter.appendLiteral("CPU ", to: &byteBuffer)
            MenuBarFormatter.appendPercent(snapshot.cpu.totalUsagePercent, to: &byteBuffer)
        }

        if settings.showGPU {
            appendSeparatorIfNeeded(separator, hasSegment: &hasSegment)
            MenuBarFormatter.appendLiteral("GPU ", to: &byteBuffer)
            MenuBarFormatter.appendPercent(snapshot.gpu.deviceUtilizationPercent, to: &byteBuffer)
        }

        if settings.showMemory {
            appendSeparatorIfNeeded(separator, hasSegment: &hasSegment)
            MenuBarFormatter.appendLiteral("RAM ", to: &byteBuffer)
            switch settings.memoryDisplayMode {
            case .gigabytes:
                MenuBarFormatter.appendGigabytes(snapshot.memory.usedBytes, compactDecimal: true, to: &byteBuffer)
            case .percentage:
                MenuBarFormatter.appendPercent(snapshot.memory.usedPercent, to: &byteBuffer)
            }
        }

        if settings.showTemperature, let temp = snapshot.thermals.primaryTemperatureCelsius {
            appendSeparatorIfNeeded(separator, hasSegment: &hasSegment)
            MenuBarFormatter.appendTempCelsius(temp, to: &byteBuffer)
        }

        if settings.showFanRPM, let rpm = snapshot.thermals.maxFanRPM {
            appendSeparatorIfNeeded(separator, hasSegment: &hasSegment)
            MenuBarFormatter.appendLiteral("FAN ", to: &byteBuffer)
            MenuBarFormatter.appendFanRPM(rpm, compact: true, to: &byteBuffer)
        }

        if settings.showNetwork {
            appendSeparatorIfNeeded(separator, hasSegment: &hasSegment)
            appendNetworkPair(snapshot.network)
        }

        if settings.showBattery, snapshot.battery.isPresent {
            appendSeparatorIfNeeded(separator, hasSegment: &hasSegment)
            MenuBarFormatter.appendLiteral("BAT ", to: &byteBuffer)
            MenuBarFormatter.appendPercent(snapshot.battery.chargePercent, to: &byteBuffer)
            if snapshot.battery.isCharging {
                byteBuffer.append(0x2B) // '+'
            }
        }
    }

    private func formatMicroBars(snapshot: TelemetrySnapshot, settings: VaneSettings) {
        let separator: StaticString = " "
        var hasSegment = false

        if settings.showCPU {
            barBuffer.append(MicroBarDescriptor(
                kind: .cpu,
                level: MenuBarFormatter.quantizeBarLevel(snapshot.cpu.totalUsagePercent)
            ))
            appendSeparatorIfNeeded(separator, hasSegment: &hasSegment)
            MenuBarFormatter.appendPercent(snapshot.cpu.totalUsagePercent, to: &byteBuffer)
        }

        if settings.showGPU {
            barBuffer.append(MicroBarDescriptor(
                kind: .gpu,
                level: MenuBarFormatter.quantizeBarLevel(snapshot.gpu.deviceUtilizationPercent)
            ))
            appendSeparatorIfNeeded(separator, hasSegment: &hasSegment)
            MenuBarFormatter.appendPercent(snapshot.gpu.deviceUtilizationPercent, to: &byteBuffer)
        }

        if settings.showMemory {
            barBuffer.append(MicroBarDescriptor(
                kind: .memory,
                level: MenuBarFormatter.quantizeBarLevel(snapshot.memory.usedPercent)
            ))
            appendSeparatorIfNeeded(separator, hasSegment: &hasSegment)
            switch settings.memoryDisplayMode {
            case .gigabytes:
                MenuBarFormatter.appendGigabytes(snapshot.memory.usedBytes, compactDecimal: true, to: &byteBuffer)
            case .percentage:
                MenuBarFormatter.appendPercent(snapshot.memory.usedPercent, to: &byteBuffer)
            }
        }

        if settings.showTemperature, let temp = snapshot.thermals.primaryTemperatureCelsius {
            barBuffer.append(MicroBarDescriptor(
                kind: .thermal,
                level: Self.quantizeTemperature(temp)
            ))
            appendSeparatorIfNeeded(separator, hasSegment: &hasSegment)
            MenuBarFormatter.appendTempCelsius(temp, to: &byteBuffer)
        }

        if settings.showFanRPM, let rpm = snapshot.thermals.maxFanRPM {
            let maxUtilization = snapshot.thermals.fans.map(\.utilizationPercent).max() ?? 0
            barBuffer.append(MicroBarDescriptor(
                kind: .fan,
                level: MenuBarFormatter.quantizeBarLevel(maxUtilization)
            ))
            appendSeparatorIfNeeded(separator, hasSegment: &hasSegment)
            MenuBarFormatter.appendFanRPM(rpm, compact: true, to: &byteBuffer)
        }

        if settings.showNetwork {
            let combined = snapshot.network.downloadBytesPerSecond + snapshot.network.uploadBytesPerSecond
            barBuffer.append(MicroBarDescriptor(
                kind: .network,
                level: Self.quantizeNetworkThroughput(combined)
            ))
            appendSeparatorIfNeeded(separator, hasSegment: &hasSegment)
            appendNetworkPair(snapshot.network)
        }

        if settings.showBattery, snapshot.battery.isPresent {
            barBuffer.append(MicroBarDescriptor(
                kind: .battery,
                level: MenuBarFormatter.quantizeBarLevel(snapshot.battery.chargePercent)
            ))
            appendSeparatorIfNeeded(separator, hasSegment: &hasSegment)
            MenuBarFormatter.appendPercent(snapshot.battery.chargePercent, to: &byteBuffer)
        }
    }

    // MARK: - Helpers

    @inline(__always)
    private func appendSeparatorIfNeeded(_ separator: StaticString, hasSegment: inout Bool) {
        if hasSegment {
            MenuBarFormatter.appendLiteral(separator, to: &byteBuffer)
        } else {
            hasSegment = true
        }
    }

    private func appendNetworkPair(_ network: NetworkSnapshot) {
        // UTF-8 '↓' = E2 86 93, '↑' = E2 86 91
        byteBuffer.append(0xE2); byteBuffer.append(0x86); byteBuffer.append(0x93)
        MenuBarFormatter.appendRateBytesPerSec(network.downloadBytesPerSecond, to: &byteBuffer)
        byteBuffer.append(0x20)
        byteBuffer.append(0xE2); byteBuffer.append(0x86); byteBuffer.append(0x91)
        MenuBarFormatter.appendRateBytesPerSec(network.uploadBytesPerSecond, to: &byteBuffer)
    }

    /// Maps 30°C...105°C linearly into 0...10 micro-bar levels.
    @inline(__always)
    public static func quantizeTemperature(_ celsius: Double) -> UInt8 {
        guard celsius.isFinite else { return 0 }
        let normalized = ((celsius - 30.0) / 75.0) * 100.0
        return MenuBarFormatter.quantizeBarLevel(normalized)
    }

    /// Maps combined network bytes/sec on a perceptual log scale (1 KB/s ... 100 MB/s) into 0...10 levels.
    @inline(__always)
    public static func quantizeNetworkThroughput(_ bytesPerSec: Double) -> UInt8 {
        guard bytesPerSec.isFinite, bytesPerSec >= 1_024.0 else { return 0 }
        // log10(1 KB) = 3.0, log10(100 MB) = 8.0 -> span of 5 decades
        let decade = log10(bytesPerSec) - 3.0
        let percent = (decade / 5.0) * 100.0
        return MenuBarFormatter.quantizeBarLevel(percent)
    }
}
