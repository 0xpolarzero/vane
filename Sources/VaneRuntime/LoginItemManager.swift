import Foundation
import ServiceManagement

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
}
