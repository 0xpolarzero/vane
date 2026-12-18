import AppKit
import Foundation
import VaneCore
import VaneUI

/// Automated visual QA runner triggered ONLY by `--capture-screenshots <output-dir>`.
/// Opens the real live floating window with real Apple Silicon telemetry, lets multiple live ticks
/// populate sparklines, process deltas, and Bluetooth/sensor readings, then renders crisp Retina PNG
/// screenshots for Overview, Processes, Sensors, and Settings in both Dark and Light mode.
@MainActor
public enum ScreenshotRunner {
    private static let captureTabs: [(tab: VaneTab, slug: String)] = [
        (.overview, "overview"),
        (.processes, "processes"),
        (.sensors, "sensors"),
        (.settings, "settings")
    ]

    private static let captureThemes: [(slug: String, appearanceName: NSAppearance.Name)] = [
        ("dark", .darkAqua),
        ("light", .aqua)
    ]

    public static func run(
        engine: TelemetryEngine,
        panelController: VanePanelController,
        outputDirectory: String,
        completion: @escaping @MainActor () -> Void
    ) {
        let outputURL = URL(fileURLWithPath: outputDirectory, isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: outputURL, withIntermediateDirectories: true)
        } catch {
            fputs("Vane screenshot capture error: failed to create output directory \(outputDirectory): \(error)\n", stderr)
            completion()
            return
        }

        // Open the real floating window immediately so AppKit window traits & layout are live.
        panelController.selectTab(.overview)
        panelController.showFloatingPanel(centered: true)

        // Collect 6 real live ticks off the main thread (~1.5s total) so sparklines have real
        // multi-point curves and delta-based metrics (CPU, P/E cores, Disk I/O, Network, Processes) are accurate.
        DispatchQueue.global(qos: .userInitiated).async {
            var latestSnapshot = TelemetrySnapshot.empty
            var latestProcesses: [ProcessSample] = []
            var latestBluetooth: [BluetoothDeviceReading] = []

            let tickCount = 6
            for tick in 0..<tickCount {
                latestSnapshot = engine.sample(mask: .overviewDashboard)
                if tick == 0 || tick == tickCount - 1 {
                    latestProcesses = engine.sampleProcesses(sortBy: .cpu, limit: 80, filter: "")
                }
                if tick == tickCount - 1 {
                    latestBluetooth = engine.sampleBluetooth()
                }
                if tick < tickCount - 1 {
                    Thread.sleep(forTimeInterval: 0.28)
                }
            }

            // Trigger one `.sensorsTab` full IOHID+SMC sweep so Sensors screenshots display all 60+ sensors
            // while preserving all Overview CPU/GPU/Memory/Disk/Network readings in `latestSnapshot`.
            latestSnapshot = engine.sample(mask: .sensorsTab)

            let latestHistory = engine.history
            let snapshotCopy = latestSnapshot
            let processesCopy = latestProcesses
            let bluetoothCopy = latestBluetooth

            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    captureAllThemesAndTabs(
                        panelController: panelController,
                        snapshot: snapshotCopy,
                        history: latestHistory,
                        processes: processesCopy,
                        bluetooth: bluetoothCopy,
                        outputURL: outputURL
                    )
                    panelController.teardown()
                    completion()
                }
            }
        }
    }

    private static func captureAllThemesAndTabs(
        panelController: VanePanelController,
        snapshot: TelemetrySnapshot,
        history: TelemetryHistory,
        processes: [ProcessSample],
        bluetooth: [BluetoothDeviceReading],
        outputURL: URL
    ) {
        for theme in captureThemes {
            let appearance = NSAppearance(named: theme.appearanceName)
            NSApp.appearance = appearance
            panelController.applyAppearance(appearance)

            for item in captureTabs {
                panelController.selectTab(item.tab)
                panelController.update(snapshot: snapshot, history: history)
                panelController.updateProcesses(processes)
                panelController.updateBluetooth(bluetooth)

                // Let AppKit process layout, table reloads, and appearance propagation cleanly.
                RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.08))

                guard let image = panelController.renderWindowImage(),
                      let pngData = encodeRetinaPNG(image) else {
                    fputs("Vane screenshot warning: failed to render \(item.slug)-\(theme.slug)\n", stderr)
                    continue
                }

                let filename = "vane-\(item.slug)-\(theme.slug).png"
                let fileURL = outputURL.appendingPathComponent(filename)
                do {
                    try pngData.write(to: fileURL, options: .atomic)
                    print("Captured \(fileURL.path)")
                } catch {
                    fputs("Vane screenshot error: failed to write \(fileURL.path): \(error)\n", stderr)
                }
            }
        }
    }

    private static func encodeRetinaPNG(_ image: NSImage) -> Data? {
        if let bitmapRep = image.representations.compactMap({ $0 as? NSBitmapImageRep }).first,
           let png = bitmapRep.representation(using: .png, properties: [:]) {
            return png
        }
        guard let tiff = image.tiffRepresentation,
              let bitmap = NSBitmapImageRep(data: tiff) else {
            return nil
        }
        return bitmap.representation(using: .png, properties: [:])
    }
}
