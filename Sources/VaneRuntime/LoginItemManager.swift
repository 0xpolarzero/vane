import Foundation
import ServiceManagement
import VaneCore

/// Result of querying or updating the macOS Login Item registration state.
public enum LoginItemStatus: Sendable, Equatable {
    case enabled
    case disabled
    case requiresApproval
    case unavailable(String)

    public var isEffectivelyEnabled: Bool {
        switch self {
        case .enabled, .requiresApproval:
            return true
        case .disabled, .unavailable:
            return false
        }
    }

    /// Concise CLI/log representation of the registration status.
    public var cliDescription: String {
        switch self {
        case .enabled:
            return "enabled"
        case .disabled:
            return "disabled"
        case .requiresApproval:
            return "requiresApproval"
        case .unavailable(let reason):
            return "unavailable: \(reason)"
        }
    }
}

/// Manages Vane's native macOS "Launch at Login" registration via `SMAppService.mainApp`.
/// Gracefully degrades when executed outside a signed `.app` bundle during local development.
public final class LoginItemManager: Sendable {
    public static let shared = LoginItemManager()

    public init() {}

    /// Returns whether the current process is running from inside an `.app` bundle.
    public var isRunningFromAppBundle: Bool {
        Bundle.main.bundleURL.pathExtension.caseInsensitiveCompare("app") == .orderedSame
    }

    /// Current `SMAppService.mainApp` registration status.
    public var status: LoginItemStatus {
        guard isRunningFromAppBundle else {
            return .unavailable("Not running inside an .app bundle")
        }
        switch SMAppService.mainApp.status {
        case .enabled:
            return .enabled
        case .notRegistered:
            return .disabled
        case .requiresApproval:
            return .requiresApproval
        case .notFound:
            return .unavailable("App bundle not registered with LaunchServices")
        @unknown default:
            return .unavailable("Unknown SMAppService status")
        }
    }

    /// Convenience boolean matching whether launch-at-login is currently enabled.
    public var isEnabled: Bool {
        status.isEffectivelyEnabled
    }

    /// Registers or unregisters Vane as a login item using `SMAppService.mainApp`.
    /// Never crashes when invoked from an unbundled `swift run` executable.
    @discardableResult
    public func setEnabled(_ enabled: Bool) -> Result<LoginItemStatus, Error> {
        guard isRunningFromAppBundle else {
            return .success(.unavailable("Launch at Login requires Vane.app"))
        }

        let service = SMAppService.mainApp
        do {
            if enabled {
                if service.status != .enabled {
                    try service.register()
                }
            } else {
                if service.status == .enabled || service.status == .requiresApproval {
                    try service.unregister()
                }
            }
            return .success(status)
        } catch {
            return .failure(error)
        }
    }

    /// Applies `--set-login-item on|off`, syncs `VaneSettings.launchAtLogin`, and returns
    /// the CLI status string + process exit code (`0` on enabled/requiresApproval/disabled, `1` on error/unavailable).
    public func applyCLISetting(
        enabled: Bool,
        defaults: UserDefaults = .standard
    ) -> (output: String, exitCode: Int32) {
        let result = setEnabled(enabled)
        return Self.finalizeCLISetting(
            result: result,
            fallbackEnabledState: isEnabled,
            defaults: defaults
        )
    }

    /// Pure testable finalizer mapping a `setEnabled(_:)` result to settings persistence + CLI output/exit code.
    public static func finalizeCLISetting(
        result: Result<LoginItemStatus, Error>,
        fallbackEnabledState: Bool = false,
        defaults: UserDefaults = .standard
    ) -> (output: String, exitCode: Int32) {
        var settings = VaneSettings.load(from: defaults)
        switch result {
        case .success(let status):
            settings.launchAtLogin = status.isEffectivelyEnabled
            settings.save(to: defaults)
            switch status {
            case .enabled, .requiresApproval, .disabled:
                return (status.cliDescription, 0)
            case .unavailable:
                return (status.cliDescription, 1)
            }
        case .failure(let error):
            settings.launchAtLogin = fallbackEnabledState
            settings.save(to: defaults)
            return ("error: \(error.localizedDescription)", 1)
        }
    }
}
