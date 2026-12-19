import AppKit
import CoreGraphics

/// Semantic design tokens, adaptive Light/Dark color palette, typography scale,
/// and zero-allocation formatting helpers for Vane's pure AppKit dashboard.
@MainActor
public enum VaneTheme {
    // MARK: - Panel Geometry

    public static let panelWidth: CGFloat = 540
    public static let panelHeight: CGFloat = 644
    public static let headerHeight: CGFloat = 46
    public static let outerPadding: CGFloat = 11
    public static let cardSpacing: CGFloat = 9
    public static let cardInnerPadding: CGFloat = 10
    public static let cardCornerRadius: CGFloat = 11
    public static let badgeCornerRadius: CGFloat = 5
    public static let barCornerRadius: CGFloat = 3

    // MARK: - Appearance Detection

    public static func isDark(_ appearance: NSAppearance?) -> Bool {
        guard let appearance else { return true }
        let name = appearance.name
        if name == .darkAqua || name == .vibrantDark || name == .accessibilityHighContrastDarkAqua || name == .accessibilityHighContrastVibrantDark {
            return true
        }
        if name == .aqua || name == .vibrantLight || name == .accessibilityHighContrastAqua || name == .accessibilityHighContrastVibrantLight {
            return false
        }
        return appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
    }

    private static func dynamicColor(
        dark: NSColor,
        light: NSColor
    ) -> NSColor {
        NSColor(name: nil) { appearance in
            isDark(appearance) ? dark : light
        }
    }

    private static func rgba(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1.0) -> NSColor {
        NSColor(srgbRed: r / 255.0, green: g / 255.0, blue: b / 255.0, alpha: a)
    }

    private static func srgbWhite(_ w: CGFloat, alpha: CGFloat) -> NSColor {
        NSColor(srgbRed: w, green: w, blue: w, alpha: alpha)
    }

    // MARK: - Surfaces & Borders

    /// Subtle tint applied behind cards over the NSVisualEffectView vibrancy backdrop.
    public static let backdropTint = dynamicColor(
        dark: rgba(18, 20, 25, 0.58),
        light: rgba(244, 246, 250, 0.52)
    )

    /// Elevated translucent card background.
    public static let cardBackground = dynamicColor(
        dark: srgbWhite(1.0, alpha: 0.055),
        light: srgbWhite(1.0, alpha: 0.76)
    )

    /// Slightly stronger surface for hovered/selected controls and tab bar pill wells.
    public static let controlWell = dynamicColor(
        dark: srgbWhite(1.0, alpha: 0.075),
        light: srgbWhite(0.0, alpha: 0.055)
    )

    /// Active pill tab fill.
    public static let activeTabBackground = dynamicColor(
        dark: srgbWhite(1.0, alpha: 0.14),
        light: srgbWhite(1.0, alpha: 0.96)
    )

    /// Crisp subtle card border.
    public static let cardBorder = dynamicColor(
        dark: srgbWhite(1.0, alpha: 0.105),
        light: srgbWhite(0.0, alpha: 0.085)
    )

    /// Hairline divider between sections or header and body.
    public static let divider = dynamicColor(
        dark: srgbWhite(1.0, alpha: 0.09),
        light: srgbWhite(0.0, alpha: 0.08)
    )

    /// Track fill for segmented progress bars and core meters.
    public static let barTrack = dynamicColor(
        dark: srgbWhite(1.0, alpha: 0.09),
        light: srgbWhite(0.0, alpha: 0.075)
    )

    /// Subtle horizontal gridlines inside sparklines.
    public static let sparklineGrid = dynamicColor(
        dark: srgbWhite(1.0, alpha: 0.06),
        light: srgbWhite(0.0, alpha: 0.06)
    )

    /// Alternate table row tint for Processes & Sensors lists.
    public static let rowHighlight = dynamicColor(
        dark: srgbWhite(1.0, alpha: 0.035),
        light: srgbWhite(0.0, alpha: 0.028)
    )

    // MARK: - Text Colors

    public static let primaryText = dynamicColor(
        dark: rgba(245, 247, 250, 0.96),
        light: rgba(18, 22, 29, 0.94)
    )

    public static let secondaryText = dynamicColor(
        dark: rgba(196, 204, 218, 0.86),
        light: rgba(68, 77, 92, 0.88)
    )

    public static let tertiaryText = dynamicColor(
        dark: rgba(160, 170, 186, 0.76),
        light: rgba(102, 112, 128, 0.78)
    )

    // MARK: - Semantic Status Colors

    public static let nominal = dynamicColor(
        dark: rgba(50, 215, 75),
        light: rgba(22, 163, 74)
    )

    public static let warm = dynamicColor(
        dark: rgba(255, 159, 10),
        light: rgba(217, 119, 6)
    )

    public static let alert = dynamicColor(
        dark: rgba(255, 69, 58),
        light: rgba(220, 38, 38)
    )

    // MARK: - Telemetry Metric Accents

    public static let cpuAccent = dynamicColor(
        dark: rgba(56, 189, 248),
        light: rgba(2, 132, 199)
    )

    public static let pCore = dynamicColor(
        dark: rgba(56, 189, 248),
        light: rgba(2, 132, 199)
    )

    public static let eCore = dynamicColor(
        dark: rgba(45, 212, 191),
        light: rgba(13, 148, 136)
    )

    public static let gpuAccent = dynamicColor(
        dark: rgba(167, 139, 250),
        light: rgba(124, 58, 237)
    )

    public static let memApp = dynamicColor(
        dark: rgba(96, 165, 250),
        light: rgba(37, 99, 235)
    )

    public static let memWired = dynamicColor(
        dark: rgba(251, 146, 60),
        light: rgba(234, 88, 12)
    )

    public static let memCompressed = dynamicColor(
        dark: rgba(192, 132, 252),
        light: rgba(147, 51, 234)
    )

    public static let memCached = dynamicColor(
        dark: rgba(45, 212, 191),
        light: rgba(13, 148, 136)
    )

    public static let diskUsed = dynamicColor(
        dark: rgba(96, 165, 250),
        light: rgba(37, 99, 235)
    )

    public static let diskPurgeable = dynamicColor(
        dark: rgba(251, 191, 36),
        light: rgba(217, 119, 6)
    )

    public static let netDown = dynamicColor(
        dark: rgba(52, 211, 153),
        light: rgba(5, 150, 105)
    )

    public static let netUp = dynamicColor(
        dark: rgba(96, 165, 250),
        light: rgba(37, 99, 235)
    )

    public static let fanAccent = dynamicColor(
        dark: rgba(56, 189, 248),
        light: rgba(2, 132, 199)
    )

    public static let batteryCharging = dynamicColor(
        dark: rgba(50, 215, 75),
        light: rgba(22, 163, 74)
    )

    public static let batteryHold = dynamicColor(
        dark: rgba(56, 189, 248),
        light: rgba(2, 132, 199)
    )

    // MARK: - Value-to-Color Helpers

    public static func storageRemainingColor(freePercent: Double) -> NSColor {
        if freePercent < 8.0 { return alert }
        if freePercent < 15.0 { return warm }
        if freePercent < 20.0 { return cpuAccent }
        return nominal
    }

    public static func thermalColor(celsius: Double) -> NSColor {
        if celsius >= 90.0 { return alert }
        if celsius >= 72.0 { return warm }
        if celsius >= 55.0 { return cpuAccent }
        return nominal
    }

    public static func utilizationColor(percent: Double, base: NSColor) -> NSColor {
        if percent >= 90.0 { return alert }
        if percent >= 75.0 { return warm }
        return base
    }

    public static func batteryColor(percent: Double, isCharging: Bool, isHold: Bool) -> NSColor {
        if isHold { return batteryHold }
        if isCharging { return batteryCharging }
        if percent <= 15.0 { return alert }
        if percent <= 30.0 { return warm }
        return nominal
    }

    /// Resolves an NSColor to CGColor using a specific appearance so layer-backed
    /// views stay accurate across Dark and Light theme transitions.
    public static func resolvedCGColor(_ color: NSColor, for appearance: NSAppearance) -> CGColor {
        var resolved: CGColor = color.cgColor
        appearance.performAsCurrentDrawingAppearance {
            resolved = color.cgColor
        }
        return resolved
    }

    // MARK: - Typography Scale (Pre-cached, Tabular Digits)

    public static let brandTitleFont = NSFont.systemFont(ofSize: 13.5, weight: .semibold)
    public static let tabFont = NSFont.systemFont(ofSize: 11.5, weight: .medium)
    public static let cardTitleFont = NSFont.systemFont(ofSize: 11, weight: .semibold)
    public static let sectionHeaderFont = NSFont.systemFont(ofSize: 10.5, weight: .semibold)
    public static let badgeFont = NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .semibold)

    public static let metricHeroFont = NSFont.monospacedDigitSystemFont(ofSize: 22, weight: .semibold)
    public static let metricLargeFont = NSFont.monospacedDigitSystemFont(ofSize: 16, weight: .semibold)
    public static let metricMediumFont = NSFont.monospacedDigitSystemFont(ofSize: 12.5, weight: .medium)
    public static let metricSmallFont = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium)
    public static let metricMicroFont = NSFont.monospacedDigitSystemFont(ofSize: 9.5, weight: .medium)

    public static let labelFont = NSFont.systemFont(ofSize: 11.5, weight: .regular)
    public static let labelMediumFont = NSFont.systemFont(ofSize: 11.5, weight: .medium)
    public static let captionFont = NSFont.systemFont(ofSize: 10, weight: .regular)
    public static let captionMediumFont = NSFont.systemFont(ofSize: 10, weight: .medium)
}

// MARK: - Zero-Allocation Numeric Formatters

/// Fast value formatting helpers with zero `NumberFormatter` or `DateFormatter` allocations.
public enum VaneFormat {
    /// Formats a percentage value with 0 or 1 decimal place.
    @inline(__always)
    public static func percent(_ value: Double, decimals: Int = 0) -> String {
        guard value.isFinite else { return "--%" }
        let clamped = max(0.0, min(9999.0, value))
        if decimals <= 0 {
            return "\(Int(clamped.rounded()))%"
        }
        let scaled = Int((clamped * 10.0).rounded())
        return "\(scaled / 10).\(scaled % 10)%"
    }

    /// Formats a value with 1 decimal place (no suffix).
    @inline(__always)
    public static func oneDecimal(_ value: Double) -> String {
        guard value.isFinite else { return "--" }
        let negative = value < 0
        let scaled = Int((abs(value) * 10.0).rounded())
        return negative ? "-\(scaled / 10).\(scaled % 10)" : "\(scaled / 10).\(scaled % 10)"
    }

    /// Formats a value with 2 decimal places (no suffix).
    @inline(__always)
    public static func twoDecimals(_ value: Double) -> String {
        guard value.isFinite else { return "--" }
        let negative = value < 0
        let scaled = Int((abs(value) * 100.0).rounded())
        let frac = scaled % 100
        let fracStr = frac < 10 ? "0\(frac)" : "\(frac)"
        return negative ? "-\(scaled / 100).\(fracStr)" : "\(scaled / 100).\(fracStr)"
    }

    /// Formats byte counts in binary GB/MB/KB/TB units (1024 base for memory, or decimal 1000 for storage).
    public static func bytes(_ value: UInt64, decimal: Bool = false) -> String {
        let base: Double = decimal ? 1000.0 : 1024.0
        let d = Double(value)
        if d >= base * base * base * base {
            return "\(oneDecimal(d / (base * base * base * base))) TB"
        } else if d >= base * base * base {
            return "\(oneDecimal(d / (base * base * base))) GB"
        } else if d >= base * base {
            let mb = d / (base * base)
            return mb >= 100.0 ? "\(Int(mb.rounded())) MB" : "\(oneDecimal(mb)) MB"
        } else if d >= base {
            return "\(Int((d / base).rounded())) KB"
        } else {
            return "\(value) B"
        }
    }

    /// Formats byte counts specifically in GB with 1 decimal (e.g., "24.8 GB").
    public static func gigabytes(_ value: UInt64, decimal: Bool = false, showUnit: Bool = true) -> String {
        let divisor: Double = decimal ? 1_000_000_000.0 : 1_073_741_824.0
        let gb = Double(value) / divisor
        let num = gb >= 100.0 ? "\(Int(gb.rounded()))" : oneDecimal(gb)
        return showUnit ? "\(num) GB" : num
    }

    /// Formats throughput in bytes/sec (e.g., "12.4 MB/s", "420 KB/s", "0 B/s").
    public static func bytesPerSec(_ bps: Double) -> String {
        guard bps.isFinite, bps > 0.5 else { return "0 B/s" }
        if bps >= 1_000_000_000.0 {
            return "\(oneDecimal(bps / 1_000_000_000.0)) GB/s"
        } else if bps >= 1_000_000.0 {
            let mb = bps / 1_000_000.0
            return mb >= 100.0 ? "\(Int(mb.rounded())) MB/s" : "\(oneDecimal(mb)) MB/s"
        } else if bps >= 1_000.0 {
            let kb = bps / 1_000.0
            return kb >= 100.0 ? "\(Int(kb.rounded())) KB/s" : "\(oneDecimal(kb)) KB/s"
        } else {
            return "\(Int(bps.rounded())) B/s"
        }
    }

    /// Formats Celsius temperature (e.g., "48°C" or "48.2°C").
    public static func temperature(_ celsius: Double, decimals: Int = 0) -> String {
        guard celsius.isFinite, celsius > 0 else { return "--°C" }
        if decimals <= 0 {
            return "\(Int(celsius.rounded()))°C"
        }
        return "\(oneDecimal(celsius))°C"
    }

    /// Formats integer with thousands separator without NumberFormatter (e.g., "2,140").
    public static func groupedInt(_ value: Int) -> String {
        let negative = value < 0
        var n = abs(value)
        if n < 1000 { return negative ? "-\(n)" : "\(n)" }
        var parts: [String] = []
        parts.reserveCapacity(4)
        while n >= 1000 {
            let rem = n % 1000
            if rem < 10 {
                parts.append("00\(rem)")
            } else if rem < 100 {
                parts.append("0\(rem)")
            } else {
                parts.append("\(rem)")
            }
            n /= 1000
        }
        parts.append("\(n)")
        let joined = parts.reversed().joined(separator: ",")
        return negative ? "-\(joined)" : joined
    }

    /// Formats fan speed in RPM (e.g., "2,140 RPM").
    public static func rpm(_ value: Double) -> String {
        guard value.isFinite, value >= 0 else { return "-- RPM" }
        return "\(groupedInt(Int(value.rounded()))) RPM"
    }

    /// Formats power in Watts (e.g., "18.4 W").
    public static func watts(_ value: Double) -> String {
        guard value.isFinite else { return "-- W" }
        return "\(oneDecimal(abs(value))) W"
    }

    /// Formats compact IOPS count (e.g., "1.4K", "340").
    public static func iops(_ value: Double) -> String {
        guard value.isFinite, value > 0.5 else { return "0" }
        if value >= 1_000_000 {
            return "\(oneDecimal(value / 1_000_000))M"
        } else if value >= 1_000 {
            return "\(oneDecimal(value / 1_000))K"
        }
        return "\(Int(value.rounded()))"
    }

    /// Formats battery remaining time in minutes (e.g., "4h 18m", "42m").
    public static func minutesRemaining(_ minutes: Int?) -> String {
        guard let minutes, minutes > 0, minutes < 60 * 48 else { return "--" }
        let h = minutes / 60
        let m = minutes % 60
        if h > 0 {
            return "\(h)h \(m)m"
        }
        return "\(m)m"
    }

    /// Formats cumulative process CPU time in seconds (e.g., "12:04.3", "2h 14m").
    public static func cpuTime(_ seconds: TimeInterval) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "0:00" }
        let totalSecs = Int(seconds)
        let hours = totalSecs / 3600
        let mins = (totalSecs % 3600) / 60
        let secs = totalSecs % 60
        if hours > 0 {
            return "\(hours)h \(mins < 10 ? "0" : "")\(mins)m"
        }
        let tenths = Int(((seconds - Double(totalSecs)) * 10.0).rounded()) % 10
        let secStr = secs < 10 ? "0\(secs)" : "\(secs)"
        return "\(mins):\(secStr).\(tenths)"
    }
}
