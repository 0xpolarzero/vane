import AppKit
import CoreGraphics
import CoreText
import Foundation
import VaneCore

/// Renders high-resolution Retina preview sheets (`menubar-preview-dark.png` and
/// `menubar-preview-light.png`) showcasing all 3 Vane menu bar styles (`Stacked`,
/// `Micro-Bars`, `Minimal`) across default and expanded/alert telemetry states,
/// composited onto realistic macOS Dark and Light menu bar strips alongside a native
/// reference clock so optical alignment, contrast, and spacing can be audited pixel-by-pixel.
public enum MenuBarPreviewRunner {
    private static let sRGBSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()

    private struct PreviewRow {
        let title: String
        let subtitle: String
        let snapshot: TelemetrySnapshot
        let settings: VaneSettings
        let showHoverPill: Bool
    }

    public static func run(outputDirectory: String) -> Int32 {
        let outputURL = URL(fileURLWithPath: outputDirectory, isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: outputURL, withIntermediateDirectories: true)
        } catch {
            fputs("Vane preview error: failed to create \(outputDirectory): \(error)\n", stderr)
            return 1
        }

        let stateRenderer = MenuBarRenderer()
        let bitmapRenderer = MenuBarBitmapRenderer()
        let rows = makePreviewRows()

        var exitCode: Int32 = 0
        for (slug, isDark) in [("dark", true), ("light", false)] {
            guard let cgImage = renderSheet(
                rows: rows,
                isDark: isDark,
                stateRenderer: stateRenderer,
                bitmapRenderer: bitmapRenderer
            ) else {
                fputs("Vane preview error: failed to render \(slug) sheet\n", stderr)
                exitCode = 1
                continue
            }

            let rep = NSBitmapImageRep(cgImage: cgImage)
            guard let pngData = rep.representation(using: .png, properties: [:]) else {
                fputs("Vane preview error: failed to encode PNG for \(slug)\n", stderr)
                exitCode = 1
                continue
            }

            let fileURL = outputURL.appendingPathComponent("menubar-preview-\(slug).png")
            do {
                try pngData.write(to: fileURL, options: .atomic)
                print("Captured \(fileURL.path)")
            } catch {
                fputs("Vane preview error: failed to write \(fileURL.path): \(error)\n", stderr)
                exitCode = 1
            }
        }
        return exitCode
    }

    // MARK: - Realistic Preview Scenarios

    private static func makePreviewRows() -> [PreviewRow] {
        let nominalSnap = TelemetrySnapshot(
            timestamp: 1000,
            sampledMask: .overviewDashboard,
            cpu: CPUSnapshot(totalUsagePercent: 18.0),
            gpu: GPUSnapshot(isAvailable: true, deviceUtilizationPercent: 42.0),
            memory: MemorySnapshot(
                totalBytes: 64 * 1_073_741_824,
                usedBytes: UInt64(34.6 * 1_073_741_824.0),
                pressureLevel: .normal
            ),
            disk: .empty,
            network: NetworkSnapshot(
                primaryInterface: "en0",
                interfaceKind: .wifi,
                isConnected: true,
                downloadBytesPerSecond: 14.2 * 1_048_576,
                uploadBytesPerSecond: 1.8 * 1_048_576
            ),
            thermals: ThermalSnapshot(
                fans: [FanReading(index: 0, name: "Fan 0", currentRPM: 2400, minRPM: 1350, maxRPM: 5777, targetRPM: 2400)],
                cpuTemperatureCelsius: 58.0
            ),
            battery: BatterySnapshot(
                isPresent: true,
                chargePercent: 80.0,
                isExternalPowerConnected: true,
                isCharging: false,
                chargingState: .onHold80
            )
        )

        let heavySnap = TelemetrySnapshot(
            timestamp: 1001,
            sampledMask: .overviewDashboard,
            cpu: CPUSnapshot(totalUsagePercent: 84.0),
            gpu: GPUSnapshot(isAvailable: true, deviceUtilizationPercent: 68.0),
            memory: MemorySnapshot(
                totalBytes: 64 * 1_073_741_824,
                usedBytes: UInt64(52.5 * 1_073_741_824.0),
                pressureLevel: .warning
            ),
            disk: .empty,
            network: NetworkSnapshot(
                primaryInterface: "en0",
                interfaceKind: .wifi,
                isConnected: true,
                downloadBytesPerSecond: 8.4 * 1_048_576,
                uploadBytesPerSecond: 620 * 1_024
            ),
            thermals: ThermalSnapshot(
                fans: [FanReading(index: 0, name: "Fan 0", currentRPM: 4100, minRPM: 1350, maxRPM: 5777, targetRPM: 4100)],
                cpuTemperatureCelsius: 86.0
            ),
            battery: BatterySnapshot(
                isPresent: true,
                chargePercent: 80.0,
                isExternalPowerConnected: true,
                isCharging: false,
                chargingState: .onHold80
            )
        )

        let criticalSnap = TelemetrySnapshot(
            timestamp: 1002,
            sampledMask: .overviewDashboard,
            cpu: CPUSnapshot(totalUsagePercent: 95.0),
            gpu: GPUSnapshot(isAvailable: true, deviceUtilizationPercent: 74.0),
            memory: MemorySnapshot(
                totalBytes: 64 * 1_073_741_824,
                usedBytes: UInt64(53.1 * 1_073_741_824.0),
                pressureLevel: .warning
            ),
            disk: .empty,
            network: NetworkSnapshot(
                primaryInterface: "en0",
                interfaceKind: .wifi,
                isConnected: true,
                downloadBytesPerSecond: 24.6 * 1_048_576,
                uploadBytesPerSecond: 3.1 * 1_048_576
            ),
            thermals: ThermalSnapshot(
                fans: [FanReading(index: 0, name: "Fan 0", currentRPM: 4950, minRPM: 1350, maxRPM: 5777, targetRPM: 4950)],
                cpuTemperatureCelsius: 96.0
            ),
            battery: BatterySnapshot(
                isPresent: true,
                chargePercent: 14.0,
                isExternalPowerConnected: false,
                isCharging: false,
                chargingState: .discharging
            )
        )

        let defaultStacked = VaneSettings(
            showCPU: true,
            showMemory: true,
            memoryDisplayMode: .percentage,
            menuBarStyle: .compactText
        )

        let expandedStacked = VaneSettings(
            showCPU: true,
            showGPU: true,
            showMemory: true,
            memoryDisplayMode: .percentage,
            showTemperature: true,
            showNetwork: true,
            menuBarStyle: .compactText
        )

        let defaultBars = VaneSettings(
            showCPU: true,
            showMemory: true,
            memoryDisplayMode: .percentage,
            menuBarStyle: .microBars
        )

        let expandedBars = VaneSettings(
            showCPU: true,
            showGPU: true,
            showMemory: true,
            memoryDisplayMode: .percentage,
            showTemperature: true,
            showNetwork: true,
            menuBarStyle: .microBars
        )

        let defaultMinimal = VaneSettings(
            showCPU: true,
            showMemory: true,
            memoryDisplayMode: .percentage,
            menuBarStyle: .minimal
        )

        let expandedMinimal = VaneSettings(
            showCPU: true,
            showGPU: true,
            showMemory: true,
            memoryDisplayMode: .percentage,
            showTemperature: true,
            showFanRPM: true,
            showNetwork: true,
            showBattery: true,
            menuBarStyle: .minimal
        )

        return [
            PreviewRow(
                title: "Stacked (Default)",
                subtitle: "CPU + RAM · Normal",
                snapshot: nominalSnap,
                settings: defaultStacked,
                showHoverPill: true
            ),
            PreviewRow(
                title: "Stacked (Expanded)",
                subtitle: "CPU + GPU + RAM + TMP + NET · Elevated",
                snapshot: heavySnap,
                settings: expandedStacked,
                showHoverPill: false
            ),
            PreviewRow(
                title: "Micro-Bars (Default)",
                subtitle: "Paired gauges + CPU + RAM · Normal",
                snapshot: nominalSnap,
                settings: defaultBars,
                showHoverPill: true
            ),
            PreviewRow(
                title: "Micro-Bars (Expanded)",
                subtitle: "Paired gauges + 5 metrics · Critical/Elevated",
                snapshot: criticalSnap,
                settings: expandedBars,
                showHoverPill: false
            ),
            PreviewRow(
                title: "Minimal (Default)",
                subtitle: "Vector icons + CPU + RAM · Normal",
                snapshot: nominalSnap,
                settings: defaultMinimal,
                showHoverPill: true
            ),
            PreviewRow(
                title: "Minimal (All Modules)",
                subtitle: "All 7 metrics · Icons + Tabular values",
                snapshot: nominalSnap,
                settings: expandedMinimal,
                showHoverPill: false
            )
        ]
    }

    // MARK: - Sheet Compositing

    private static func renderSheet(
        rows: [PreviewRow],
        isDark: Bool,
        stateRenderer: MenuBarRenderer,
        bitmapRenderer: MenuBarBitmapRenderer
    ) -> CGImage? {
        let scale: CGFloat = 3.0
        let widthPt: CGFloat = 760.0
        let outerPad: CGFloat = 24.0
        let headerH: CGFloat = 38.0
        let barHeight: CGFloat = 28.0
        let rowBlockH: CGFloat = 54.0
        let rowSpacing: CGFloat = 10.0

        let heightPt = outerPad * 2.0 + headerH + CGFloat(rows.count) * rowBlockH + CGFloat(rows.count - 1) * rowSpacing

        let pxW = Int((widthPt * scale).rounded())
        let pxH = Int((heightPt * scale).rounded())

        guard let ctx = CGContext(
            data: nil,
            width: pxW,
            height: pxH,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: sRGBSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return nil
        }

        ctx.scaleBy(x: scale, y: scale)
        ctx.setAllowsAntialiasing(true)
        ctx.setShouldAntialias(true)
        ctx.setAllowsFontSmoothing(false)
        ctx.setShouldSmoothFonts(false)

        // 1. Subtle desktop-inspired backdrop behind the preview sheet
        let bgColors: [CGColor] = isDark
            ? [
                makeColor(0.08, 0.10, 0.14, 1.0),
                makeColor(0.05, 0.06, 0.09, 1.0)
            ]
            : [
                makeColor(0.86, 0.90, 0.96, 1.0),
                makeColor(0.92, 0.93, 0.97, 1.0)
            ]
        if let grad = CGGradient(colorsSpace: sRGBSpace, colors: bgColors as CFArray, locations: [0, 1]) {
            ctx.drawLinearGradient(
                grad,
                start: CGPoint(x: 0, y: heightPt),
                end: CGPoint(x: widthPt, y: 0),
                options: []
            )
        }

        // 2. Sheet header
        let titleFont = NSFont.systemFont(ofSize: 15.0, weight: .semibold) as CTFont
        let subFont = NSFont.systemFont(ofSize: 11.0, weight: .regular) as CTFont
        let headingText = isDark ? "Vane Menu Bar · Dark Mode" : "Vane Menu Bar · Light Mode"
        let headingSub = "3× Retina · macOS 28pt bar strip with live native clock baseline reference"

        drawText(
            headingText,
            font: titleFont,
            color: isDark ? makeColor(1, 1, 1, 0.94) : makeColor(0.08, 0.09, 0.12, 0.92),
            at: CGPoint(x: outerPad, y: heightPt - outerPad - 14.0),
            in: ctx
        )
        drawText(
            headingSub,
            font: subFont,
            color: isDark ? makeColor(1, 1, 1, 0.56) : makeColor(0.12, 0.14, 0.18, 0.58),
            at: CGPoint(x: outerPad, y: heightPt - outerPad - 30.0),
            in: ctx
        )

        let rowTitleFont = NSFont.systemFont(ofSize: 11.5, weight: .semibold) as CTFont
        let rowMetaFont = NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .regular) as CTFont
        let clockFont = NSFont.systemFont(ofSize: 13.0, weight: .medium) as CTFont
        let clockCap = CTFontGetCapHeight(clockFont)
        let clockColor = isDark ? makeColor(1, 1, 1, 0.92) : makeColor(0, 0, 0, 0.86)
        let clockLine = makeLine("Mon 12:34", font: clockFont, color: clockColor)

        // 3. Render each menu bar showcase strip
        var currentTopY = heightPt - outerPad - headerH - 6.0

        for row in rows {
            let stripRect = CGRect(
                x: outerPad,
                y: currentTopY - barHeight,
                width: widthPt - outerPad * 2.0,
                height: barHeight
            )

            let state = stateRenderer.computeState(
                snapshot: row.snapshot,
                settings: row.settings,
                isDarkAppearance: isDark
            )
            let contentW = bitmapRenderer.measureContentWidth(for: state)
            let itemLength = StatusItemLengthCalculator.nextLength(
                neededWidth: contentW + StatusItemLengthCalculator.horizontalPadding,
                currentLength: 0
            )

            // Row label above/below strip
            let labelY = stripRect.minY - 16.0
            drawText(
                row.title,
                font: rowTitleFont,
                color: isDark ? makeColor(1, 1, 1, 0.88) : makeColor(0.08, 0.10, 0.14, 0.88),
                at: CGPoint(x: outerPad + 2.0, y: labelY),
                in: ctx
            )
            let metaString = "\(row.subtitle)   ·   width \(Int(itemLength))pt (content \(Int(contentW))pt)"
            let metaLine = makeLine(
                metaString,
                font: rowMetaFont,
                color: isDark ? makeColor(1, 1, 1, 0.50) : makeColor(0.12, 0.14, 0.18, 0.55)
            )
            ctx.textPosition = CGPoint(x: widthPt - outerPad - metaLine.width - 2.0, y: labelY)
            CTLineDraw(metaLine.line, ctx)

            // Translucent macOS menu bar strip background
            let stripPath = CGPath(roundedRect: stripRect, cornerWidth: 6.0, cornerHeight: 6.0, transform: nil)
            ctx.saveGState()
            ctx.addPath(stripPath)
            ctx.clip()

            let barColors: [CGColor] = isDark
                ? [makeColor(0.16, 0.18, 0.23, 0.94), makeColor(0.13, 0.15, 0.20, 0.94)]
                : [makeColor(0.95, 0.96, 0.99, 0.92), makeColor(0.91, 0.93, 0.97, 0.92)]
            if let barGrad = CGGradient(colorsSpace: sRGBSpace, colors: barColors as CFArray, locations: [0, 1]) {
                ctx.drawLinearGradient(
                    barGrad,
                    start: CGPoint(x: stripRect.minX, y: stripRect.maxY),
                    end: CGPoint(x: stripRect.maxX, y: stripRect.minY),
                    options: []
                )
            }

            // Left macOS Apple menu hint
            drawText(
                "Vane",
                font: NSFont.systemFont(ofSize: 12.5, weight: .semibold) as CTFont,
                color: isDark ? makeColor(1, 1, 1, 0.40) : makeColor(0, 0, 0, 0.36),
                at: CGPoint(x: stripRect.minX + 12.0, y: stripRect.minY + ((barHeight - clockCap) * 0.5).rounded()),
                in: ctx
            )

            // Right-side simulated native macOS clock + Control Center icon + Wi-Fi icon
            let rightEdge = stripRect.maxX - 12.0
            let clockX = rightEdge - clockLine.width
            let clockBaselineY = stripRect.minY + ((barHeight - clockCap) * 0.5).rounded()
            ctx.textPosition = CGPoint(x: clockX, y: clockBaselineY)
            CTLineDraw(clockLine.line, ctx)

            let ccX = clockX - 24.0
            drawControlCenterReference(
                at: CGPoint(x: ccX, y: stripRect.midY),
                color: isDark ? (1, 1, 1, 0.84) : (0, 0, 0, 0.78),
                in: ctx
            )

            // Vane status item positioned directly to the left of Control Center (just like real macOS!)
            let vaneX = ccX - 12.0 - itemLength
            if row.showHoverPill {
                let pillRect = CGRect(x: vaneX, y: stripRect.minY + 3.0, width: itemLength, height: barHeight - 6.0)
                let pillColor = isDark ? makeColor(1, 1, 1, 0.12) : makeColor(0, 0, 0, 0.08)
                ctx.setFillColor(pillColor)
                ctx.addPath(CGPath(roundedRect: pillRect, cornerWidth: 4.5, cornerHeight: 4.5, transform: nil))
                ctx.fillPath()
            }

            bitmapRenderer.drawContent(
                state: state,
                in: ctx,
                originX: vaneX,
                originY: stripRect.minY,
                widthPt: itemLength,
                heightPt: barHeight,
                scale: scale
            )

            ctx.restoreGState()

            // Crisp hairline border around strip
            ctx.setStrokeColor(isDark ? makeColor(1, 1, 1, 0.12) : makeColor(0, 0, 0, 0.10))
            ctx.setLineWidth(0.75)
            ctx.addPath(stripPath)
            ctx.strokePath()

            currentTopY -= (rowBlockH + rowSpacing)
        }

        return ctx.makeImage()
    }

    private static func drawControlCenterReference(
        at center: CGPoint,
        color: (CGFloat, CGFloat, CGFloat, CGFloat),
        in ctx: CGContext
    ) {
        ctx.saveGState()
        ctx.setStrokeColor(red: color.0, green: color.1, blue: color.2, alpha: color.3)
        ctx.setFillColor(red: color.0, green: color.1, blue: color.2, alpha: color.3)
        ctx.setLineWidth(1.0)

        // Two stacked macOS toggle pills (Control Center icon)
        let topPill = CGRect(x: center.x - 6.5, y: center.y + 1.2, width: 13.0, height: 5.0)
        ctx.addPath(CGPath(roundedRect: topPill, cornerWidth: 2.5, cornerHeight: 2.5, transform: nil))
        ctx.strokePath()
        ctx.fillEllipse(in: CGRect(x: topPill.minX + 1.0, y: topPill.minY + 1.0, width: 3.0, height: 3.0))

        let botPill = CGRect(x: center.x - 6.5, y: center.y - 6.2, width: 13.0, height: 5.0)
        ctx.addPath(CGPath(roundedRect: botPill, cornerWidth: 2.5, cornerHeight: 2.5, transform: nil))
        ctx.strokePath()
        ctx.fillEllipse(in: CGRect(x: botPill.maxX - 4.0, y: botPill.minY + 1.0, width: 3.0, height: 3.0))

        ctx.restoreGState()
    }

    private static func makeColor(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat) -> CGColor {
        CGColor(colorSpace: sRGBSpace, components: [r, g, b, a])!
    }

    private static func makeLine(_ text: String, font: CTFont, color: CGColor) -> (line: CTLine, width: CGFloat) {
        let attrs = ([
            kCTFontAttributeName: font,
            kCTForegroundColorAttributeName: color
        ] as [CFString: Any]) as CFDictionary
        let attr = CFAttributedStringCreate(kCFAllocatorDefault, text as CFString, attrs)!
        let line = CTLineCreateWithAttributedString(attr)
        let width = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
        return (line, width)
    }

    private static func drawText(_ text: String, font: CTFont, color: CGColor, at point: CGPoint, in ctx: CGContext) {
        let pair = makeLine(text, font: font, color: color)
        ctx.textPosition = point
        CTLineDraw(pair.line, ctx)
    }
}
