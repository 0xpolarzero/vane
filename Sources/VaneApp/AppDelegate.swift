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
        installMinimalEditMenu()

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

    /// Provides native Cut/Copy/Paste/Select All shortcuts for the Processes search field.
    private func installMinimalEditMenu() {
        let mainMenu = NSMenu()
        let editMenuItem = NSMenuItem(title: "Edit", action: nil, keyEquivalent: "")
        let editMenu = NSMenu(title: "Edit")
        editMenu.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        editMenu.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editMenuItem.submenu = editMenu
        mainMenu.addItem(editMenuItem)
        NSApp.mainMenu = mainMenu
    }
}
