import Foundation
import VaneCore

/// Appearance override parsed from `--appearance dark|light`.
public enum LaunchAppearanceOverride: String, Sendable, Equatable {
    case dark
    case light
}

/// Logical tab identifier used across CLI parsing and runtime state transitions.
public enum LaunchTabName: String, Sendable, Equatable, CaseIterable {
    case overview
    case processes
    case sensors
    case settings

    public var vaneTab: VaneTab {
        switch self {
        case .overview: return .overview
        case .processes: return .processes
        case .sensors: return .sensors
        case .settings: return .settings
        }
    }
}

/// CLI options parsed ONCE at process startup with zero steady-state overhead.
public struct LaunchOptions: Sendable, Equatable {
    public var openPanelOnLaunch: Bool
    public var initialTab: LaunchTabName?
    public var appearance: LaunchAppearanceOverride?
    public var captureScreenshotsDirectory: String?
    public var dumpMetrics: Bool

    public static let `default` = LaunchOptions(
        openPanelOnLaunch: false,
        initialTab: nil,
        appearance: nil,
        captureScreenshotsDirectory: nil,
        dumpMetrics: false
    )

    public init(
        openPanelOnLaunch: Bool = false,
        initialTab: LaunchTabName? = nil,
        appearance: LaunchAppearanceOverride? = nil,
        captureScreenshotsDirectory: String? = nil,
        dumpMetrics: Bool = false
    ) {
        self.openPanelOnLaunch = openPanelOnLaunch
        self.initialTab = initialTab
        self.appearance = appearance
        self.captureScreenshotsDirectory = captureScreenshotsDirectory
        self.dumpMetrics = dumpMetrics
    }

    /// Parses process arguments (`CommandLine.arguments`) without allocating when no flags are passed.
    public static func parse(arguments: [String] = CommandLine.arguments) -> LaunchOptions {
        guard arguments.count > 1 else {
            return .default
        }

        var options = LaunchOptions.default
        var index = 1
        while index < arguments.count {
            let arg = arguments[index]
            switch arg {
            case "--open-panel":
                options.openPanelOnLaunch = true
            case "--dump-metrics":
                options.dumpMetrics = true
            case "--tab":
                if index + 1 < arguments.count {
                    index += 1
                    options.initialTab = LaunchTabName(rawValue: arguments[index].lowercased())
                }
            case "--appearance":
                if index + 1 < arguments.count {
                    index += 1
                    options.appearance = LaunchAppearanceOverride(rawValue: arguments[index].lowercased())
                }
            case "--capture-screenshots":
                if index + 1 < arguments.count {
                    index += 1
                    options.captureScreenshotsDirectory = arguments[index]
                }
            default:
                if arg.hasPrefix("--tab=") {
                    let value = String(arg.dropFirst("--tab=".count)).lowercased()
                    options.initialTab = LaunchTabName(rawValue: value)
                } else if arg.hasPrefix("--appearance=") {
                    let value = String(arg.dropFirst("--appearance=".count)).lowercased()
                    options.appearance = LaunchAppearanceOverride(rawValue: value)
                } else if arg.hasPrefix("--capture-screenshots=") {
                    options.captureScreenshotsDirectory = String(arg.dropFirst("--capture-screenshots=".count))
                }
            }
            index += 1
        }
        return options
    }
}
