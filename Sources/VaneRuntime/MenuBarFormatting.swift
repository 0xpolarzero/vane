import AppKit
import CoreGraphics
import Foundation

/// Zero-`NumberFormatter`, zero-`String(format:)` ASCII formatter for menu bar readouts.
/// Writes digits directly into a tiny stack/reused byte buffer to minimize heap churn on idle ticks.
public enum MenuBarFormatter {
    /// Clamps and rounds a percentage (0...100) to an integer.
    @inline(__always)
    public static func roundedPercent(_ value: Double) -> Int {
        if !value.isFinite || value <= 0 { return 0 }
        if value >= 100 { return 100 }
        return Int((value + 0.5).rounded(.down))
    }

    /// Quantizes a 0...100 percentage into 11 discrete bar heights (0...10) for dirty-checking.
    @inline(__always)
    public static func quantizeBarLevel(_ percent: Double) -> UInt8 {
        if !percent.isFinite || percent <= 0 { return 0 }
        if percent >= 100 { return 10 }
        return UInt8(((percent / 10.0) + 0.5).rounded(.down))
    }

    /// Appends a non-negative integer as ASCII digits into `buffer`.
    @inline(__always)
    public static func appendUInt(_ value: Int, to buffer: inout [UInt8]) {
        let v = max(0, value)
        if v < 10 {
            buffer.append(UInt8(48 + v))
            return
        }
        var digits: (UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
                     UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8) =
            (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0)
        var count = 0
        var n = v
        withUnsafeMutableBytes(of: &digits) { raw in
            while n > 0 && count < 20 {
                let q = n / 10
                let r = n - q * 10
                raw[count] = UInt8(48 + r)
                count += 1
                n = q
            }
            var i = count - 1
            while i >= 0 {
                buffer.append(raw[i])
                i -= 1
            }
        }
    }

    /// Appends a value rounded to 1 decimal place (e.g., `24.8`), optionally omitting `.0` when `trimZeroDecimal` is true.
    @inline(__always)
    public static func appendTenths(_ value: Double, trimZeroDecimal: Bool = false, to buffer: inout [UInt8]) {
        let clamped = value.isFinite ? max(0.0, value) : 0.0
        let tenths = Int((clamped * 10.0 + 0.5).rounded(.down))
        let whole = tenths / 10
        let frac = tenths - whole * 10
        appendUInt(whole, to: &buffer)
        if frac != 0 || !trimZeroDecimal {
            buffer.append(0x2E) // '.'
            buffer.append(UInt8(48 + frac))
        }
    }

    /// Appends an ASCII literal string's UTF-8 bytes into `buffer`.
    @inline(__always)
    public static func appendLiteral(_ string: StaticString, to buffer: inout [UInt8]) {
        string.withUTF8Buffer { utf8 in
            buffer.append(contentsOf: utf8)
        }
    }

    /// Formats percentage as `12%` (minimal/compact).
    public static func appendPercent(_ percent: Double, to buffer: inout [UInt8]) {
        appendUInt(roundedPercent(percent), to: &buffer)
        buffer.append(0x25) // '%'
    }

    /// Formats gigabytes: e.g., `24.8G` (compact) or `25G` (minimal).
    public static func appendGigabytes(_ bytes: UInt64, compactDecimal: Bool, to buffer: inout [UInt8]) {
        let gb = Double(bytes) / 1_073_741_824.0
        if compactDecimal && gb < 100.0 {
            appendTenths(gb, trimZeroDecimal: false, to: &buffer)
        } else {
            appendUInt(Int((gb + 0.5).rounded(.down)), to: &buffer)
        }
        buffer.append(0x47) // 'G'
    }

    /// Formats Celsius temperature as `48°`.
    public static func appendTempCelsius(_ celsius: Double, to buffer: inout [UInt8]) {
        let rounded = celsius.isFinite ? max(0, Int((celsius + 0.5).rounded(.down))) : 0
        appendUInt(rounded, to: &buffer)
        // UTF-8 for '°' (U+00B0) is 0xC2 0xB0
        buffer.append(0xC2)
        buffer.append(0xB0)
    }

    /// Formats Fan RPM: e.g., `2.4k` (minimal) or `2400` (compact), `0` if stopped.
    public static func appendFanRPM(_ rpm: Double, compact: Bool, to buffer: inout [UInt8]) {
        let clamped = rpm.isFinite ? max(0.0, rpm) : 0.0
        if clamped < 50.0 {
            buffer.append(0x30) // '0'
            return
        }
        if compact && clamped >= 1000.0 {
            appendTenths(clamped / 1000.0, trimZeroDecimal: true, to: &buffer)
            buffer.append(0x6B) // 'k'
        } else {
            let rounded = Int(((clamped / 10.0) + 0.5).rounded(.down)) * 10
            appendUInt(rounded, to: &buffer)
        }
    }

    /// Formats network throughput in bytes/sec compactly: `0K`, `420K`, `12.4M`, `1.2G`.
    public static func appendRateBytesPerSec(_ bytesPerSec: Double, to buffer: inout [UInt8]) {
        let rate = bytesPerSec.isFinite ? max(0.0, bytesPerSec) : 0.0
        if rate < 1_024.0 {
            if rate < 100.0 {
                buffer.append(0x30) // '0'
                buffer.append(0x4B) // 'K'
            } else {
                appendUInt(Int((rate + 0.5).rounded(.down)), to: &buffer)
                buffer.append(0x42) // 'B'
            }
        } else if rate < 1_048_576.0 {
            let kb = rate / 1_024.0
            if kb < 10.0 {
                appendTenths(kb, trimZeroDecimal: true, to: &buffer)
            } else {
                appendUInt(Int((kb + 0.5).rounded(.down)), to: &buffer)
            }
            buffer.append(0x4B) // 'K'
        } else if rate < 1_073_741_824.0 {
            let mb = rate / 1_048_576.0
            if mb < 100.0 {
                appendTenths(mb, trimZeroDecimal: false, to: &buffer)
            } else {
                appendUInt(Int((mb + 0.5).rounded(.down)), to: &buffer)
            }
            buffer.append(0x4D) // 'M'
        } else {
            let gb = rate / 1_073_741_824.0
            appendTenths(gb, trimZeroDecimal: false, to: &buffer)
            buffer.append(0x47) // 'G'
        }
    }

    /// Convenience single-value string formatters for testing and one-off uses.
    public static func formatPercent(_ percent: Double) -> String {
        var buf: [UInt8] = []
        buf.reserveCapacity(8)
        appendPercent(percent, to: &buf)
        return String(decoding: buf, as: UTF8.self)
    }

    public static func formatGigabytes(_ bytes: UInt64, compactDecimal: Bool = true) -> String {
        var buf: [UInt8] = []
        buf.reserveCapacity(8)
        appendGigabytes(bytes, compactDecimal: compactDecimal, to: &buf)
        return String(decoding: buf, as: UTF8.self)
    }

    public static func formatTempCelsius(_ celsius: Double) -> String {
        var buf: [UInt8] = []
        buf.reserveCapacity(8)
        appendTempCelsius(celsius, to: &buf)
        return String(decoding: buf, as: UTF8.self)
    }

    public static func formatFanRPM(_ rpm: Double, compact: Bool = true) -> String {
        var buf: [UInt8] = []
        buf.reserveCapacity(8)
        appendFanRPM(rpm, compact: compact, to: &buf)
        return String(decoding: buf, as: UTF8.self)
    }

    public static func formatRateBytesPerSec(_ bytesPerSec: Double) -> String {
        var buf: [UInt8] = []
        buf.reserveCapacity(10)
        appendRateBytesPerSec(bytesPerSec, to: &buf)
        return String(decoding: buf, as: UTF8.self)
    }
}

/// Semantic kind for a single static vertical micro-bar in `.microBars` menu bar style.
public enum MicroBarKind: UInt8, Sendable, Equatable, Hashable {
    case cpu = 0
    case gpu = 1
    case memory = 2
    case thermal = 3
    case fan = 4
    case network = 5
    case battery = 6
}

/// Value-type descriptor for one vertical micro-bar (level quantized to 0...10 for strict dirty-checking).
public struct MicroBarDescriptor: Sendable, Equatable, Hashable {
    public let kind: MicroBarKind
    public let level: UInt8 // 0...10

    public init(kind: MicroBarKind, level: UInt8) {
        self.kind = kind
        self.level = min(10, level)
    }
}

/// Draws crisp, Retina-ready static vertical micro-bars into a lightweight `NSImage` (zero frame animations).
/// Invoked ONLY when `MenuBarRenderState` actually changes.
public enum MicroBarImageRenderer {
    private static let colorSpace = CGColorSpaceCreateDeviceRGB()

    /// Renders `bars` at 2x Retina scale into a compact `NSImage` tailored for the macOS menu bar.
    /// Returns `nil` when `bars` is empty.
    public static func render(
        bars: [MicroBarDescriptor],
        isDarkAppearance: Bool,
        scale: CGFloat = 2.0
    ) -> NSImage? {
        guard !bars.isEmpty else { return nil }

        let barWidth: CGFloat = 3.5
        let barSpacing: CGFloat = 2.0
        let barHeight: CGFloat = 13.0
        let horizontalPad: CGFloat = 1.0
        let verticalPad: CGFloat = 2.5

        let widthPt = horizontalPad * 2.0
            + CGFloat(bars.count) * barWidth
            + CGFloat(max(0, bars.count - 1)) * barSpacing
        let heightPt = barHeight + verticalPad * 2.0

        let pixelWidth = max(1, Int((widthPt * scale).rounded(.up)))
        let pixelHeight = max(1, Int((heightPt * scale).rounded(.up)))

        guard let ctx = CGContext(
            data: nil,
            width: pixelWidth,
            height: pixelHeight,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return nil
        }

        ctx.scaleBy(x: scale, y: scale)
        ctx.setAllowsAntialiasing(true)
        ctx.setShouldAntialias(true)

        let trackRGBA: (CGFloat, CGFloat, CGFloat, CGFloat) = isDarkAppearance
            ? (1.0, 1.0, 1.0, 0.20)
            : (0.0, 0.0, 0.0, 0.16)

        for (index, bar) in bars.enumerated() {
            let x = horizontalPad + CGFloat(index) * (barWidth + barSpacing)
            let trackRect = CGRect(x: x, y: verticalPad, width: barWidth, height: barHeight)
            let radius = barWidth * 0.45

            // Draw subtle pill track
            ctx.setFillColor(red: trackRGBA.0, green: trackRGBA.1, blue: trackRGBA.2, alpha: trackRGBA.3)
            let trackPath = CGPath(roundedRect: trackRect, cornerWidth: radius, cornerHeight: radius, transform: nil)
            ctx.addPath(trackPath)
            ctx.fillPath()

            // Draw filled level from bottom up (minimum visible sliver when level > 0)
            if bar.level > 0 {
                let fraction = CGFloat(bar.level) / 10.0
                let fillHeight = max(2.2, (barHeight * fraction).rounded(.toNearestOrAwayFromZero))
                let fillRect = CGRect(x: x, y: verticalPad, width: barWidth, height: min(barHeight, fillHeight))
                let fillColor = rgbaColor(for: bar, isDark: isDarkAppearance)
                ctx.setFillColor(red: fillColor.0, green: fillColor.1, blue: fillColor.2, alpha: fillColor.3)
                let fillRadius = min(radius, fillRect.height * 0.45)
                let fillPath = CGPath(roundedRect: fillRect, cornerWidth: fillRadius, cornerHeight: fillRadius, transform: nil)
                ctx.addPath(fillPath)
                ctx.fillPath()
            }
        }

        guard let cgImage = ctx.makeImage() else { return nil }
        let image = NSImage(cgImage: cgImage, size: NSSize(width: widthPt, height: heightPt))
        image.isTemplate = false
        return image
    }

    /// Generates a crisp monochrome Vane icon template image for `.minimal` mode when no metrics are enabled or as status fallback.
    public static func renderVaneGlyphTemplate(scale: CGFloat = 2.0) -> NSImage? {
        let sizePt = NSSize(width: 16.0, height: 16.0)
        let pxW = Int((sizePt.width * scale).rounded(.up))
        let pxH = Int((sizePt.height * scale).rounded(.up))
        guard let ctx = CGContext(
            data: nil,
            width: pxW,
            height: pxH,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return nil
        }

        ctx.scaleBy(x: scale, y: scale)
        ctx.setAllowsAntialiasing(true)
        ctx.setStrokeColor(red: 0, green: 0, blue: 0, alpha: 1)
        ctx.setFillColor(red: 0, green: 0, blue: 0, alpha: 1)
        ctx.setLineWidth(1.5)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)

        // Minimal precision gauge arc + Vane needle
        ctx.addArc(center: CGPoint(x: 8, y: 7.5), radius: 5.5, startAngle: .pi * 0.15, endAngle: .pi * 0.85, clockwise: false)
        ctx.strokePath()
        ctx.move(to: CGPoint(x: 8, y: 7.5))
        ctx.addLine(to: CGPoint(x: 11.4, y: 11.2))
        ctx.strokePath()
        ctx.fillEllipse(in: CGRect(x: 6.7, y: 6.2, width: 2.6, height: 2.6))

        guard let cgImage = ctx.makeImage() else { return nil }
        let image = NSImage(cgImage: cgImage, size: sizePt)
        image.isTemplate = true
        return image
    }

    private static func rgbaColor(for bar: MicroBarDescriptor, isDark: Bool) -> (CGFloat, CGFloat, CGFloat, CGFloat) {
        // High-load semantic warning/critical colors override base accents for instant glanceability.
        if bar.kind == .battery {
            if bar.level <= 2 {
                return isDark ? (1.0, 0.34, 0.32, 1.0) : (0.85, 0.15, 0.15, 1.0)
            }
            return isDark ? (0.30, 0.85, 0.48, 1.0) : (0.14, 0.64, 0.30, 1.0)
        }

        if bar.level >= 9 {
            return isDark ? (1.0, 0.34, 0.32, 1.0) : (0.85, 0.15, 0.15, 1.0)
        }
        if bar.level >= 7 {
            return isDark ? (1.0, 0.68, 0.22, 1.0) : (0.86, 0.48, 0.04, 1.0)
        }

        switch bar.kind {
        case .cpu:
            return isDark ? (0.32, 0.72, 1.0, 1.0) : (0.04, 0.48, 0.90, 1.0)
        case .gpu:
            return isDark ? (0.72, 0.52, 1.0, 1.0) : (0.48, 0.26, 0.86, 1.0)
        case .memory:
            return isDark ? (0.28, 0.84, 0.72, 1.0) : (0.06, 0.60, 0.52, 1.0)
        case .thermal:
            return isDark ? (1.0, 0.56, 0.30, 1.0) : (0.85, 0.36, 0.10, 1.0)
        case .fan:
            return isDark ? (0.45, 0.82, 0.95, 1.0) : (0.12, 0.56, 0.74, 1.0)
        case .network:
            return isDark ? (0.36, 0.86, 0.52, 1.0) : (0.14, 0.64, 0.32, 1.0)
        case .battery:
            return isDark ? (0.30, 0.85, 0.48, 1.0) : (0.14, 0.64, 0.30, 1.0)
        }
    }
}
