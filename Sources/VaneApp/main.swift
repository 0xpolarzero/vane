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

// Fast CLI login-item registration mode: configure Launch at Login, sync settings, and exit without launching UI.
if let enableLoginItem = launchOptions.setLoginItem {
    let outcome = LoginItemManager.shared.applyCLISetting(enabled: enableLoginItem)
    print(outcome.output)
    Darwin.exit(outcome.exitCode)
}

// Fast CLI menu bar visual preview generator: renders 3x Retina Dark & Light preview sheets and exits cleanly.
if let previewDir = launchOptions.captureMenuBarPreviewDirectory {
    let code = MenuBarPreviewRunner.run(outputDirectory: previewDir)
    Darwin.exit(code)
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
