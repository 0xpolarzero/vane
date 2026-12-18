#!/usr/bin/env swift
// Generates Vane's native macOS AppIcon.icns using pure CoreGraphics + ImageIO + iconutil.
// Usage: swift Scripts/generate-icon.swift [output-icns-path] [--preview-png <path>]

import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

// MARK: - Color Helpers

private let sRGBColorSpace = CGColorSpace(name: CGColorSpace.sRGB)!

private func rgba(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1.0) -> CGColor {
    CGColor(colorSpace: sRGBColorSpace, components: [r / 255.0, g / 255.0, b / 255.0, a])!
}

private func makeGradient(_ stops: [(CGFloat, CGColor)]) -> CGGradient {
    let colors = stops.map { $0.1 } as CFArray
    let locations = stops.map { $0.0 }
    return CGGradient(colorsSpace: sRGBColorSpace, colors: colors, locations: locations)!
}

// MARK: - Continuous macOS Squircle Path

/// Builds a smooth macOS continuous squircle centered in `rect`.
private func makeSquirclePath(in rect: CGRect, exponent n: CGFloat = 5.4, segments: Int = 256) -> CGPath {
    let path = CGMutablePath()
    let cx = rect.midX
    let cy = rect.midY
    let rx = rect.width * 0.5
    let ry = rect.height * 0.5
    let power = 2.0 / n

    for i in 0...segments {
        let theta = (CGFloat(i) / CGFloat(segments)) * 2.0 * .pi
        let ct = cos(theta)
        let st = sin(theta)
        let x = cx + rx * (ct >= 0 ? 1.0 : -1.0) * pow(abs(ct), power)
        let y = cy + ry * (st >= 0 ? 1.0 : -1.0) * pow(abs(st), power)
        if i == 0 {
            path.move(to: CGPoint(x: x, y: y))
        } else {
            path.addLine(to: CGPoint(x: x, y: y))
        }
    }
    path.closeSubpath()
    return path
}

// MARK: - CoreGraphics Vector Icon Renderer (1024x1024 logical canvas)

private func renderIcon(pixelSize: Int) -> CGImage {
    let width = pixelSize
    let height = pixelSize
    let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue

    guard let ctx = CGContext(
        data: nil,
        width: width,
        height: height,
        bitsPerComponent: 8,
        bytesPerRow: width * 4,
        space: sRGBColorSpace,
        bitmapInfo: bitmapInfo
    ) else {
        fatalError("Failed to create CGContext for size \(pixelSize)")
    }

    ctx.interpolationQuality = .high
    ctx.setAllowsAntialiasing(true)
    ctx.setShouldAntialias(true)

    let scale = CGFloat(pixelSize) / 1024.0
    ctx.scaleBy(x: scale, y: scale)

    // Standard macOS icon grid: 824x824 tile centered on 1024x1024 canvas
    let tileRect = CGRect(x: 100, y: 100, width: 824, height: 824)
    let squircle = makeSquirclePath(in: tileRect)

    // 1. Subtle ambient drop shadow beneath squircle
    ctx.saveGState()
    ctx.setShadow(
        offset: CGSize(width: 0, height: -18 * scale),
        blur: 34 * scale,
        color: rgba(0, 0, 0, 0.48)
    )
    ctx.addPath(squircle)
    ctx.setFillColor(rgba(14, 18, 25, 1.0))
    ctx.fillPath()
    ctx.restoreGState()

    // 2. Clip inside squircle for all interior artwork
    ctx.saveGState()
    ctx.addPath(squircle)
    ctx.clip()

    // 2a. Anodized metallic slate vertical base gradient
    let baseGradient = makeGradient([
        (0.00, rgba(38, 46, 59)),
        (0.35, rgba(22, 27, 37)),
        (0.75, rgba(13, 17, 24)),
        (1.00, rgba(9, 12, 18)),
    ])
    ctx.drawLinearGradient(
        baseGradient,
        start: CGPoint(x: 512, y: 924),
        end: CGPoint(x: 512, y: 100),
        options: []
    )

    // 2b. Top specular metallic sheen
    let topSheen = makeGradient([
        (0.0, rgba(148, 184, 232, 0.16)),
        (0.55, rgba(56, 189, 248, 0.05)),
        (1.0, rgba(56, 189, 248, 0.0)),
    ])
    ctx.drawRadialGradient(
        topSheen,
        startCenter: CGPoint(x: 512, y: 900),
        startRadius: 0,
        endCenter: CGPoint(x: 512, y: 780),
        endRadius: 560,
        options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
    )

    // 2c. Subtle center telemetry aura
    let dialCenter = CGPoint(x: 512, y: 552)
    let centerGlow = makeGradient([
        (0.0, rgba(56, 189, 248, 0.14)),
        (0.55, rgba(45, 212, 191, 0.04)),
        (1.0, rgba(15, 23, 42, 0.0)),
    ])
    ctx.drawRadialGradient(
        centerGlow,
        startCenter: dialCenter,
        startRadius: 0,
        endCenter: dialCenter,
        endRadius: 340,
        options: [.drawsBeforeStartLocation]
    )

    // 3. Concentric precision instrument hairline rings
    if pixelSize >= 64 {
        ctx.saveGState()
        ctx.setLineWidth(2.0)
        ctx.setStrokeColor(rgba(255, 255, 255, 0.055))
        ctx.addArc(center: dialCenter, radius: 190, startAngle: 0, endAngle: .pi * 2, clockwise: false)
        ctx.strokePath()

        ctx.setStrokeColor(rgba(255, 255, 255, 0.04))
        ctx.addArc(center: dialCenter, radius: 332, startAngle: 0, endAngle: .pi * 2, clockwise: false)
        ctx.strokePath()
        ctx.restoreGState()
    }

    // 4. Precision Radial Dial Ticks (240° sweep: 210° -> -30°)
    let startDeg: CGFloat = 210.0
    let endDeg: CGFloat = -30.0
    let activeEndDeg: CGFloat = 38.0

    if pixelSize >= 64 {
        let tickCount = 24
        for i in 0...tickCount {
            let t = CGFloat(i) / CGFloat(tickCount)
            let deg = startDeg + (endDeg - startDeg) * t
            let rad = deg * .pi / 180.0
            let isMajor = (i % 6 == 0)
            let isActive = deg >= activeEndDeg

            let innerR: CGFloat = isMajor ? 298 : 306
            let outerR: CGFloat = isMajor ? 324 : 319
            let p1 = CGPoint(x: dialCenter.x + cos(rad) * innerR, y: dialCenter.y + sin(rad) * innerR)
            let p2 = CGPoint(x: dialCenter.x + cos(rad) * outerR, y: dialCenter.y + sin(rad) * outerR)

            ctx.saveGState()
            ctx.setLineCap(.round)
            ctx.setLineWidth(isMajor ? 5.5 : 3.0)
            if isActive {
                ctx.setStrokeColor(isMajor ? rgba(186, 230, 253, 0.78) : rgba(125, 211, 252, 0.42))
            } else {
                ctx.setStrokeColor(isMajor ? rgba(148, 163, 184, 0.42) : rgba(100, 116, 139, 0.28))
            }
            ctx.move(to: p1)
            ctx.addLine(to: p2)
            ctx.strokePath()
            ctx.restoreGState()
        }
    }

    // 5. Recessed Gauge Track Arc
    let gaugeRadius: CGFloat = 256.0
    let trackWidth: CGFloat = pixelSize < 64 ? 42.0 : 30.0
    let startRad = startDeg * .pi / 180.0
    let endRad = endDeg * .pi / 180.0
    let activeEndRad = activeEndDeg * .pi / 180.0

    // Outer subtle groove bevel
    ctx.saveGState()
    ctx.setLineCap(.round)
    ctx.setLineWidth(trackWidth + 6.0)
    ctx.setStrokeColor(rgba(255, 255, 255, 0.06))
    ctx.addArc(center: dialCenter, radius: gaugeRadius, startAngle: startRad, endAngle: endRad, clockwise: true)
    ctx.strokePath()

    // Recessed dark track
    ctx.setLineWidth(trackWidth)
    ctx.setStrokeColor(rgba(7, 10, 16, 0.92))
    ctx.addArc(center: dialCenter, radius: gaugeRadius, startAngle: startRad, endAngle: endRad, clockwise: true)
    ctx.strokePath()
    ctx.restoreGState()

    // 6. Luminous Active Gauge Arc (Emerald-Teal -> Sky Cyan -> Cool Indigo-Blue)
    let activeArcPath = CGMutablePath()
    activeArcPath.addArc(
        center: dialCenter,
        radius: gaugeRadius,
        startAngle: startRad,
        endAngle: activeEndRad,
        clockwise: true
    )
    let strokedActiveArc = activeArcPath.copy(
        strokingWithWidth: trackWidth - 4.0,
        lineCap: .round,
        lineJoin: .round,
        miterLimit: 10
    )

    // Soft cyan bloom behind active arc
    ctx.saveGState()
    ctx.setShadow(
        offset: .zero,
        blur: 24 * scale,
        color: rgba(56, 189, 248, 0.55)
    )
    ctx.addPath(strokedActiveArc)
    ctx.setFillColor(rgba(56, 189, 248, 0.85))
    ctx.fillPath()
    ctx.restoreGState()

    // Multi-stop metallic/luminous fill across active arc
    ctx.saveGState()
    ctx.addPath(strokedActiveArc)
    ctx.clip()
    let arcGradient = makeGradient([
        (0.00, rgba(45, 212, 191)),   // teal-400
        (0.52, rgba(56, 189, 248)),   // sky-400
        (1.00, rgba(129, 140, 248)),  // indigo-400
    ])
    ctx.drawLinearGradient(
        arcGradient,
        start: CGPoint(x: dialCenter.x - 260, y: dialCenter.y - 120),
        end: CGPoint(x: dialCenter.x + 250, y: dialCenter.y + 180),
        options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
    )
    ctx.restoreGState()

    // Active endpoint bright beacon dot
    let tipDotCenter = CGPoint(
        x: dialCenter.x + cos(activeEndRad) * gaugeRadius,
        y: dialCenter.y + sin(activeEndRad) * gaugeRadius
    )
    ctx.saveGState()
    ctx.setShadow(offset: .zero, blur: 16 * scale, color: rgba(224, 242, 254, 0.95))
    ctx.setFillColor(rgba(240, 249, 255, 0.96))
    ctx.fillEllipse(in: CGRect(x: tipDotCenter.x - 8, y: tipDotCenter.y - 8, width: 16, height: 16))
    ctx.restoreGState()

    // 7. Minimalist Telemetry Waveform Accent in lower third
    let wavePoints: [CGPoint] = [
        CGPoint(x: 238, y: 244),
        CGPoint(x: 318, y: 246),
        CGPoint(x: 368, y: 266),
        CGPoint(x: 416, y: 232),
        CGPoint(x: 468, y: 316),
        CGPoint(x: 522, y: 256),
        CGPoint(x: 574, y: 294),
        CGPoint(x: 632, y: 242),
        CGPoint(x: 702, y: 252),
        CGPoint(x: 786, y: 244),
    ]

    func buildSmoothWavePath(_ pts: [CGPoint]) -> CGMutablePath {
        let p = CGMutablePath()
        guard pts.count >= 2 else { return p }
        p.move(to: pts[0])
        for i in 0..<(pts.count - 1) {
            let p0 = pts[max(0, i - 1)]
            let p1 = pts[i]
            let p2 = pts[i + 1]
            let p3 = pts[min(pts.count - 1, i + 2)]

            let cp1 = CGPoint(
                x: p1.x + (p2.x - p0.x) / 6.0,
                y: p1.y + (p2.y - p0.y) / 6.0
            )
            let cp2 = CGPoint(
                x: p2.x - (p3.x - p1.x) / 6.0,
                y: p2.y - (p3.y - p1.y) / 6.0
            )
            p.addCurve(to: p2, control1: cp1, control2: cp2)
        }
        return p
    }

    let waveStrokePath = buildSmoothWavePath(wavePoints)
    let waveAreaPath = waveStrokePath.mutableCopy()!
    waveAreaPath.addLine(to: CGPoint(x: wavePoints.last!.x, y: 175))
    waveAreaPath.addLine(to: CGPoint(x: wavePoints.first!.x, y: 175))
    waveAreaPath.closeSubpath()

    // Soft area gradient under waveform
    ctx.saveGState()
    ctx.addPath(waveAreaPath)
    ctx.clip()
    let waveFillGrad = makeGradient([
        (0.0, rgba(56, 189, 248, 0.28)),
        (0.55, rgba(45, 212, 191, 0.08)),
        (1.0, rgba(45, 212, 191, 0.0)),
    ])
    ctx.drawLinearGradient(
        waveFillGrad,
        start: CGPoint(x: 512, y: 318),
        end: CGPoint(x: 512, y: 222),
        options: []
    )
    ctx.restoreGState()

    // Crisp waveform line with soft cyan glow
    let strokedWave = waveStrokePath.copy(
        strokingWithWidth: pixelSize < 64 ? 14.0 : 9.0,
        lineCap: .round,
        lineJoin: .round,
        miterLimit: 10
    )
    ctx.saveGState()
    ctx.setShadow(offset: .zero, blur: 12 * scale, color: rgba(56, 189, 248, 0.45))
    ctx.addPath(strokedWave)
    ctx.clip()
    let waveLineGrad = makeGradient([
        (0.0, rgba(45, 212, 191, 0.0)),
        (0.18, rgba(45, 212, 191, 0.92)),
        (0.52, rgba(125, 211, 252, 1.0)),
        (0.82, rgba(96, 165, 250, 0.92)),
        (1.0, rgba(96, 165, 250, 0.0)),
    ])
    ctx.drawLinearGradient(
        waveLineGrad,
        start: CGPoint(x: 238, y: 250),
        end: CGPoint(x: 786, y: 250),
        options: []
    )
    ctx.restoreGState()

    // 8. Sculpted Precision Vane Needle (faceted brushed titanium aesthetic)
    ctx.saveGState()
    ctx.translateBy(x: dialCenter.x, y: dialCenter.y)
    ctx.rotate(by: activeEndRad)

    let tipX: CGFloat = 220.0
    let tailX: CGFloat = -72.0
    let halfW: CGFloat = pixelSize < 64 ? 26.0 : 20.0

    // Shadow under needle
    let fullNeedle = CGMutablePath()
    fullNeedle.move(to: CGPoint(x: tipX, y: 0))
    fullNeedle.addLine(to: CGPoint(x: 0, y: halfW))
    fullNeedle.addLine(to: CGPoint(x: tailX, y: 0))
    fullNeedle.addLine(to: CGPoint(x: 0, y: -halfW))
    fullNeedle.closeSubpath()

    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -10 * scale), blur: 18 * scale, color: rgba(0, 0, 0, 0.65))
    ctx.addPath(fullNeedle)
    ctx.setFillColor(rgba(226, 232, 240, 1.0))
    ctx.fillPath()
    ctx.restoreGState()

    // Upper lit facet
    let upperFacet = CGMutablePath()
    upperFacet.move(to: CGPoint(x: tipX, y: 0))
    upperFacet.addLine(to: CGPoint(x: 0, y: halfW))
    upperFacet.addLine(to: CGPoint(x: tailX, y: 0))
    upperFacet.closeSubpath()
    ctx.saveGState()
    ctx.addPath(upperFacet)
    ctx.clip()
    let upperGrad = makeGradient([
        (0.0, rgba(248, 250, 252)),
        (0.65, rgba(226, 232, 240)),
        (1.0, rgba(148, 163, 184)),
    ])
    ctx.drawLinearGradient(
        upperGrad,
        start: CGPoint(x: tipX, y: 0),
        end: CGPoint(x: tailX, y: 0),
        options: []
    )
    ctx.restoreGState()

    // Lower shaded facet
    let lowerFacet = CGMutablePath()
    lowerFacet.move(to: CGPoint(x: tipX, y: 0))
    lowerFacet.addLine(to: CGPoint(x: tailX, y: 0))
    lowerFacet.addLine(to: CGPoint(x: 0, y: -halfW))
    lowerFacet.closeSubpath()
    ctx.saveGState()
    ctx.addPath(lowerFacet)
    ctx.clip()
    let lowerGrad = makeGradient([
        (0.0, rgba(186, 230, 253)),
        (0.45, rgba(148, 163, 184)),
        (1.0, rgba(71, 85, 105)),
    ])
    ctx.drawLinearGradient(
        lowerGrad,
        start: CGPoint(x: tipX, y: 0),
        end: CGPoint(x: tailX, y: 0),
        options: []
    )
    ctx.restoreGState()

    ctx.restoreGState() // un-rotate needle

    // 9. Machined Center Hub
    ctx.saveGState()
    let outerHubR: CGFloat = pixelSize < 64 ? 46.0 : 40.0
    let outerHubRect = CGRect(
        x: dialCenter.x - outerHubR,
        y: dialCenter.y - outerHubR,
        width: outerHubR * 2,
        height: outerHubR * 2
    )
    ctx.setShadow(offset: CGSize(width: 0, height: -6 * scale), blur: 12 * scale, color: rgba(0, 0, 0, 0.55))
    ctx.setFillColor(rgba(30, 41, 59, 1.0))
    ctx.fillEllipse(in: outerHubRect)
    ctx.restoreGState()

    // Hub metallic ring fill
    ctx.saveGState()
    ctx.addEllipse(in: outerHubRect)
    ctx.clip()
    let hubGrad = makeGradient([
        (0.0, rgba(71, 85, 105)),
        (0.5, rgba(30, 41, 59)),
        (1.0, rgba(15, 23, 42)),
    ])
    ctx.drawLinearGradient(
        hubGrad,
        start: CGPoint(x: dialCenter.x, y: dialCenter.y + outerHubR),
        end: CGPoint(x: dialCenter.x, y: dialCenter.y - outerHubR),
        options: []
    )
    ctx.restoreGState()

    // Hub rim stroke
    ctx.saveGState()
    ctx.setLineWidth(3.0)
    ctx.setStrokeColor(rgba(255, 255, 255, 0.25))
    ctx.strokeEllipse(in: outerHubRect.insetBy(dx: 1.5, dy: 1.5))
    ctx.restoreGState()

    // Hub inner luminous core
    let innerHubR: CGFloat = pixelSize < 64 ? 20.0 : 17.0
    let innerHubRect = CGRect(
        x: dialCenter.x - innerHubR,
        y: dialCenter.y - innerHubR,
        width: innerHubR * 2,
        height: innerHubR * 2
    )
    ctx.saveGState()
    ctx.addEllipse(in: innerHubRect)
    ctx.clip()
    let coreGrad = makeGradient([
        (0.0, rgba(240, 249, 255)),
        (0.55, rgba(56, 189, 248)),
        (1.0, rgba(14, 165, 233)),
    ])
    ctx.drawRadialGradient(
        coreGrad,
        startCenter: CGPoint(x: dialCenter.x - 4, y: dialCenter.y + 5),
        startRadius: 0,
        endCenter: dialCenter,
        endRadius: innerHubR,
        options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
    )
    ctx.restoreGState()

    // 10. Crisp Metallic Rim Bevel inside Squircle
    let rimStroke = squircle.copy(strokingWithWidth: 5.0, lineCap: .round, lineJoin: .round, miterLimit: 10)
    ctx.saveGState()
    ctx.addPath(rimStroke)
    ctx.clip()
    let rimGrad = makeGradient([
        (0.00, rgba(255, 255, 255, 0.28)),
        (0.35, rgba(255, 255, 255, 0.08)),
        (0.85, rgba(255, 255, 255, 0.04)),
        (1.00, rgba(148, 163, 184, 0.14)),
    ])
    ctx.drawLinearGradient(
        rimGrad,
        start: CGPoint(x: 512, y: 924),
        end: CGPoint(x: 512, y: 100),
        options: []
    )
    ctx.restoreGState()

    ctx.restoreGState() // end squircle clip

    guard let image = ctx.makeImage() else {
        fatalError("Failed to create CGImage for size \(pixelSize)")
    }
    return image
}

private func writePNG(_ image: CGImage, to url: URL) throws {
    guard let destination = CGImageDestinationCreateWithURL(
        url as CFURL,
        UTType.png.identifier as CFString,
        1,
        nil
    ) else {
        throw NSError(domain: "VaneIconGen", code: 1, userInfo: [
            NSLocalizedDescriptionKey: "Could not create PNG destination at \(url.path)"
        ])
    }
    CGImageDestinationAddImage(destination, image, nil)
    guard CGImageDestinationFinalize(destination) else {
        throw NSError(domain: "VaneIconGen", code: 2, userInfo: [
            NSLocalizedDescriptionKey: "Failed to finalize PNG at \(url.path)"
        ])
    }
}

// MARK: - CLI Entrypoint

var outputPath = "Resources/AppIcon.icns"
var previewPNGPath: String?

let args = Array(CommandLine.arguments.dropFirst())
var idx = 0
while idx < args.count {
    if args[idx] == "--preview-png", idx + 1 < args.count {
        previewPNGPath = args[idx + 1]
        idx += 2
    } else if !args[idx].hasPrefix("-") {
        outputPath = args[idx]
        idx += 1
    } else {
        idx += 1
    }
}

let outputURL = URL(fileURLWithPath: outputPath)
let fm = FileManager.default
try fm.createDirectory(at: outputURL.deletingLastPathComponent(), withIntermediateDirectories: true)

let tempDir = fm.temporaryDirectory.appendingPathComponent("VaneIcon-\(UUID().uuidString)")
let iconsetURL = tempDir.appendingPathComponent("AppIcon.iconset")
try fm.createDirectory(at: iconsetURL, withIntermediateDirectories: true)
defer { try? fm.removeItem(at: tempDir) }

let iconSpecs: [(name: String, pixels: Int)] = [
    ("icon_16x16.png", 16),
    ("icon_16x16@2x.png", 32),
    ("icon_32x32.png", 32),
    ("icon_32x32@2x.png", 64),
    ("icon_128x128.png", 128),
    ("icon_128x128@2x.png", 256),
    ("icon_256x256.png", 256),
    ("icon_256x256@2x.png", 512),
    ("icon_512x512.png", 512),
    ("icon_512x512@2x.png", 1024),
]

var renderedCache: [Int: CGImage] = [:]

for spec in iconSpecs {
    let image: CGImage
    if let cached = renderedCache[spec.pixels] {
        image = cached
    } else {
        image = renderIcon(pixelSize: spec.pixels)
        renderedCache[spec.pixels] = image
    }
    try writePNG(image, to: iconsetURL.appendingPathComponent(spec.name))
}

if let previewPath = previewPNGPath, let master = renderedCache[1024] {
    let previewURL = URL(fileURLWithPath: previewPath)
    try fm.createDirectory(at: previewURL.deletingLastPathComponent(), withIntermediateDirectories: true)
    try writePNG(master, to: previewURL)
}

let task = Process()
task.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
task.arguments = ["-c", "icns", iconsetURL.path, "-o", outputURL.path]
try task.run()
task.waitUntilExit()

guard task.terminationStatus == 0 else {
    fputs("error: iconutil failed with exit code \(task.terminationStatus)\n", stderr)
    exit(task.terminationStatus)
}

print("Generated \(outputURL.path)")
