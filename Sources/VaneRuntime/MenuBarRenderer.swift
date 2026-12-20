import Foundation
import VaneCore

/// Visual urgency tier for a menu bar metric readout.
/// Normal readings stay clean monochrome to harmonize with native macOS status items;
/// elevated/critical readings shift smoothly to warm amber and coral red.
public enum MenuBarMetricSeverity: UInt8, Sendable, Equatable, Hashable {
    case normal = 0
    case elevated = 1
    case critical = 2
}

/// Structured, immutable descriptor for a single menu bar metric slot.
/// Feeds all 3 rendering styles (`Stacked`, `Micro-Bars`, `Minimal`) and participates directly
/// in strict `Equatable` dirty-checking on the background telemetry queue.
public struct MenuBarMetricItem: Sendable, Equatable, Hashable {
    public let kind: MicroBarKind
    public let label: String
    public let value: String
    public let secondaryValue: String?
    public let barLevel: UInt8
    public let severity: MenuBarMetricSeverity
    public let isCharging: Bool

    public init(
        kind: MicroBarKind,
        label: String,
        value: String,
        secondaryValue: String? = nil,
        barLevel: UInt8 = 0,
        severity: MenuBarMetricSeverity = .normal,
        isCharging: Bool = false
    ) {
        self.kind = kind
        self.label = label
        self.value = value
        self.secondaryValue = secondaryValue
        self.barLevel = min(10, barLevel)
        self.severity = severity
        self.isCharging = isCharging
    }
}

/// Complete value-type snapshot of what is currently displayed in the macOS menu bar.
/// Strict `Equatable` comparison lets Vane skip `DispatchQueue.main` and `NSStatusItem` updates
/// completely whenever a tick produces no visible change.
public struct MenuBarRenderState: Sendable, Equatable {
    public let items: [MenuBarMetricItem]
    public let text: String
    public let bars: [MicroBarDescriptor]
    public let style: MenuBarDisplayStyle
    public let isDarkAppearance: Bool
    public let showsFallbackGlyph: Bool

    public init(
        items: [MenuBarMetricItem] = [],
        text: String,
        bars: [MicroBarDescriptor],
        style: MenuBarDisplayStyle,
        isDarkAppearance: Bool,
        showsFallbackGlyph: Bool
    ) {
        self.items = items
        self.text = text
        self.bars = bars
        self.style = style
        self.isDarkAppearance = isDarkAppearance
        self.showsFallbackGlyph = showsFallbackGlyph
    }
}

/// Zero-`NumberFormatter`, aggressively dirty-checked menu bar state builder.
/// Runs on the background telemetry serial queue so identical ticks never dispatch onto
/// `DispatchQueue.main` and never touch `NSStatusItem`.
public final class MenuBarRenderer: @unchecked Sendable {
    private var lastRenderedState: MenuBarRenderState?
    private var byteBuffer: [UInt8] = []
    private var itemBuffer: [MenuBarMetricItem] = []
    private var barBuffer: [MicroBarDescriptor] = []

    public init() {
        byteBuffer.reserveCapacity(64)
        itemBuffer.reserveCapacity(7)
        barBuffer.reserveCapacity(7)
    }

    /// Clears the cached last-rendered state so the next tick forces a fresh UI update.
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

    /// Pure computation of structured `MenuBarRenderState` for a telemetry snapshot, settings, and theme.
    public func computeState(
        snapshot: TelemetrySnapshot,
        settings: VaneSettings,
        isDarkAppearance: Bool
    ) -> MenuBarRenderState {
        guard settings.hasAnyMenuBarMetricEnabled else {
            return MenuBarRenderState(
                items: [],
                text: "",
                bars: [],
                style: settings.menuBarStyle,
                isDarkAppearance: isDarkAppearance,
                showsFallbackGlyph: true
            )
        }

        itemBuffer.removeAll(keepingCapacity: true)
        barBuffer.removeAll(keepingCapacity: true)

        let compactMemDecimal = (settings.menuBarStyle != .minimal)

        if settings.showCPU {
            let pct = snapshot.cpu.totalUsagePercent
            let level = MenuBarFormatter.quantizeBarLevel(pct)
            let value = formatString { MenuBarFormatter.appendPercent(pct, to: &$0) }
            let item = MenuBarMetricItem(
                kind: .cpu,
                label: "CPU",
                value: value,
                barLevel: level,
                severity: Self.loadSeverity(pct)
            )
            itemBuffer.append(item)
            if settings.menuBarStyle == .microBars {
                barBuffer.append(MicroBarDescriptor(kind: .cpu, level: level))
            }
        }

        if settings.showGPU {
            let pct = snapshot.gpu.deviceUtilizationPercent
            let level = MenuBarFormatter.quantizeBarLevel(pct)
            let value = formatString { MenuBarFormatter.appendPercent(pct, to: &$0) }
            let item = MenuBarMetricItem(
                kind: .gpu,
                label: "GPU",
                value: value,
                barLevel: level,
                severity: Self.loadSeverity(pct)
            )
            itemBuffer.append(item)
            if settings.menuBarStyle == .microBars {
                barBuffer.append(MicroBarDescriptor(kind: .gpu, level: level))
            }
        }

        if settings.showMemory {
            let pct = snapshot.memory.usedPercent
            let level = MenuBarFormatter.quantizeBarLevel(pct)
            let value: String
            switch settings.memoryDisplayMode {
            case .gigabytes:
                value = formatString {
                    MenuBarFormatter.appendGigabytes(
                        snapshot.memory.usedBytes,
                        compactDecimal: compactMemDecimal,
                        to: &$0
                    )
                }
            case .percentage:
                value = formatString { MenuBarFormatter.appendPercent(pct, to: &$0) }
            }
            let item = MenuBarMetricItem(
                kind: .memory,
                label: "RAM",
                value: value,
                barLevel: level,
                severity: Self.memorySeverity(percent: pct, pressure: snapshot.memory.pressureLevel)
            )
            itemBuffer.append(item)
            if settings.menuBarStyle == .microBars {
                barBuffer.append(MicroBarDescriptor(kind: .memory, level: level))
            }
        }

        if settings.showTemperature, let temp = snapshot.thermals.primaryTemperatureCelsius {
            let level = Self.quantizeTemperature(temp)
            let value = formatString { MenuBarFormatter.appendTempCelsius(temp, to: &$0) }
            let item = MenuBarMetricItem(
                kind: .thermal,
                label: "TMP",
                value: value,
                barLevel: level,
                severity: Self.temperatureSeverity(temp)
            )
            itemBuffer.append(item)
            if settings.menuBarStyle == .microBars {
                barBuffer.append(MicroBarDescriptor(kind: .thermal, level: level))
            }
        }

        if settings.showFanRPM, let rpm = snapshot.thermals.maxFanRPM {
            let maxUtilization = snapshot.thermals.fans.map(\.utilizationPercent).max() ?? 0
            let level = MenuBarFormatter.quantizeBarLevel(maxUtilization)
            let value = formatString { MenuBarFormatter.appendFanRPM(rpm, compact: true, to: &$0) }
            let item = MenuBarMetricItem(
                kind: .fan,
                label: "FAN",
                value: value,
                barLevel: level,
                severity: Self.fanSeverity(utilizationPercent: maxUtilization)
            )
            itemBuffer.append(item)
            if settings.menuBarStyle == .microBars {
                barBuffer.append(MicroBarDescriptor(kind: .fan, level: level))
            }
        }

        if settings.showNetwork {
            let combined = snapshot.network.downloadBytesPerSecond + snapshot.network.uploadBytesPerSecond
            let level = Self.quantizeNetworkThroughput(combined)
            let down = formatString { buf in
                // UTF-8 '↓' = E2 86 93
                buf.append(0xE2); buf.append(0x86); buf.append(0x93)
                MenuBarFormatter.appendRateBytesPerSec(snapshot.network.downloadBytesPerSecond, to: &buf)
            }
            let up = formatString { buf in
                // UTF-8 '↑' = E2 86 91
                buf.append(0xE2); buf.append(0x86); buf.append(0x91)
                MenuBarFormatter.appendRateBytesPerSec(snapshot.network.uploadBytesPerSecond, to: &buf)
            }
            let item = MenuBarMetricItem(
                kind: .network,
                label: "NET",
                value: down,
                secondaryValue: up,
                barLevel: level,
                severity: .normal
            )
            itemBuffer.append(item)
            if settings.menuBarStyle == .microBars {
                barBuffer.append(MicroBarDescriptor(kind: .network, level: level))
            }
        }

        if settings.showBattery, snapshot.battery.isPresent {
            let pct = snapshot.battery.chargePercent
            let level = MenuBarFormatter.quantizeBarLevel(pct)
            let value = formatString { MenuBarFormatter.appendPercent(pct, to: &$0) }
            let item = MenuBarMetricItem(
                kind: .battery,
                label: "BAT",
                value: value,
                barLevel: level,
                severity: Self.batterySeverity(percent: pct, isCharging: snapshot.battery.isCharging),
                isCharging: snapshot.battery.isCharging
            )
            itemBuffer.append(item)
            if settings.menuBarStyle == .microBars {
                barBuffer.append(MicroBarDescriptor(kind: .battery, level: level))
            }
        }

        let summaryText = buildSummaryText(items: itemBuffer, style: settings.menuBarStyle)
        let showFallback = itemBuffer.isEmpty

        return MenuBarRenderState(
            items: itemBuffer,
            text: summaryText,
            bars: barBuffer,
            style: settings.menuBarStyle,
            isDarkAppearance: isDarkAppearance,
            showsFallbackGlyph: showFallback
        )
    }

    // MARK: - Formatting & Threshold Helpers

    @inline(__always)
    private func formatString(_ writer: (inout [UInt8]) -> Void) -> String {
        byteBuffer.removeAll(keepingCapacity: true)
        writer(&byteBuffer)
        return String(decoding: byteBuffer, as: UTF8.self)
    }

    private func buildSummaryText(items: [MenuBarMetricItem], style: MenuBarDisplayStyle) -> String {
        guard !items.isEmpty else { return "" }
        byteBuffer.removeAll(keepingCapacity: true)

        for (index, item) in items.enumerated() {
            if index > 0 {
                byteBuffer.append(0x20)
                if style == .compactText {
                    byteBuffer.append(0x20)
                }
            }
            switch style {
            case .compactText:
                if item.kind == .network, let up = item.secondaryValue {
                    byteBuffer.append(contentsOf: item.value.utf8)
                    byteBuffer.append(0x20)
                    byteBuffer.append(contentsOf: up.utf8)
                } else {
                    byteBuffer.append(contentsOf: item.label.utf8)
                    byteBuffer.append(0x20)
                    byteBuffer.append(contentsOf: item.value.utf8)
                }
            case .minimal, .microBars:
                byteBuffer.append(contentsOf: item.value.utf8)
                if let up = item.secondaryValue {
                    byteBuffer.append(0x20)
                    byteBuffer.append(contentsOf: up.utf8)
                }
            }
        }
        return String(decoding: byteBuffer, as: UTF8.self)
    }

    /// Maps CPU/GPU load % to semantic visual severity.
    @inline(__always)
    public static func loadSeverity(_ percent: Double) -> MenuBarMetricSeverity {
        guard percent.isFinite else { return .normal }
        if percent >= 92.0 { return .critical }
        if percent >= 80.0 { return .elevated }
        return .normal
    }

    /// Maps Memory % + macOS pressure level to semantic visual severity.
    @inline(__always)
    public static func memorySeverity(percent: Double, pressure: MemoryPressureLevel) -> MenuBarMetricSeverity {
        if pressure == .critical || (percent.isFinite && percent >= 92.0) {
            return .critical
        }
        if pressure == .warning || (percent.isFinite && percent >= 80.0) {
            return .elevated
        }
        return .normal
    }

    /// Maps Celsius temperature to semantic visual severity.
    @inline(__always)
    public static func temperatureSeverity(_ celsius: Double) -> MenuBarMetricSeverity {
        guard celsius.isFinite else { return .normal }
        if celsius >= 95.0 { return .critical }
        if celsius >= 82.0 { return .elevated }
        return .normal
    }

    /// Maps fan speed utilization % to semantic visual severity.
    @inline(__always)
    public static func fanSeverity(utilizationPercent: Double) -> MenuBarMetricSeverity {
        guard utilizationPercent.isFinite else { return .normal }
        if utilizationPercent >= 92.0 { return .critical }
        if utilizationPercent >= 75.0 { return .elevated }
        return .normal
    }

    /// Maps battery charge % (when discharging) to semantic visual severity.
    @inline(__always)
    public static func batterySeverity(percent: Double, isCharging: Bool) -> MenuBarMetricSeverity {
        guard percent.isFinite, !isCharging else { return .normal }
        if percent <= 15.0 { return .critical }
        if percent <= 25.0 { return .elevated }
        return .normal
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
