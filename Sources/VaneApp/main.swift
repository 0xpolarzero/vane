import AppKit
import Darwin
import Foundation
import VaneRuntime

let launchOptions = LaunchOptions.parse()

// Fast CLI diagnostics mode: dump one live JSON telemetry snapshot and exit without touching AppKit UI.
if launchOptions.dumpMetrics {
    print(MetricsDumper.dump())
    Darwin.exit(0)
}

MainActor.assumeIsolated {
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    let delegate = VaneAppDelegate(options: launchOptions)
    app.delegate = delegate
    withExtendedLifetime(delegate) {
        app.run()
    }
}
