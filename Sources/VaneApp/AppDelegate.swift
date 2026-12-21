import AppKit
import Foundation
import VaneRuntime

/// Pure AppKit application delegate hosting Vane's zero-work menu bar runtime.
@MainActor
public final class VaneAppDelegate: NSObject, NSApplicationDelegate {
    private let options: LaunchOptions
    private var runtimeController: VaneRuntimeController?

    public init(options: LaunchOptions) {
        self.options = options
        super.init()
    }

    public func applicationDidFinishLaunching(_ notification: Notification) {
        // Keep Vane strictly out of the Dock and App Switcher (accessory menu bar agent).
        NSApp.setActivationPolicy(.accessory)

        let controller = VaneRuntimeController(options: options)
        self.runtimeController = controller
        controller.start()
    }

    public func applicationWillTerminate(_ notification: Notification) {
        runtimeController?.shutdown()
        runtimeController = nil
    }

    public func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }
}
