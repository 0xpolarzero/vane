import Foundation

public enum MenuBarDisplayStyle: String, CaseIterable, Codable, Sendable, Hashable {
    case minimal
    case compactText
    case microBars

    public var title: String {
        switch self {
        case .minimal: return "Minimal"
        case .compactText: return "Compact Text"
        case .microBars: return "Micro-Bars"
        }
    }
}

public enum MemoryDisplayMode: String, CaseIterable, Codable, Sendable, Hashable {
    case gigabytes
    case percentage

    public var title: String {
        switch self {
        case .gigabytes: return "GB"
        case .percentage: return "%"
        }
    }
}

/// Persistent user configuration for Vane's menu bar display, sampling cadences,
/// and opt-in runaway process monitoring.
public struct VaneSettings: Codable, Equatable, Sendable {
    public static let storageKey = "com.vane.monitor.settings.v1"

    public static let allowedActiveCadences: [Int] = [1, 2, 3]
    public static let allowedIdleCadences: [Int] = [2, 3, 5]

    // Menu bar module toggles
    public var showCPU: Bool
    public var showGPU: Bool
    public var showMemory: Bool
    public var memoryDisplayMode: MemoryDisplayMode
    public var showTemperature: Bool
    public var showFanRPM: Bool
    public var showNetwork: Bool
    public var showBattery: Bool

    // Menu bar visual style
    public var menuBarStyle: MenuBarDisplayStyle

    // Adaptive sampling cadences (seconds)
    public var activeCadenceSeconds: Int
    public var idleCadenceSeconds: Int

    // Opt-in runaway process alerts
    public var runawayAlertEnabled: Bool
    public var runawayCPUThreshold: Double
    public var runawayDurationSeconds: Int

    // General
    public var launchAtLogin: Bool

    public init(
        showCPU: Bool = true,
        showGPU: Bool = false,
        showMemory: Bool = true,
        memoryDisplayMode: MemoryDisplayMode = .gigabytes,
        showTemperature: Bool = false,
        showFanRPM: Bool = false,
        showNetwork: Bool = false,
        showBattery: Bool = false,
        menuBarStyle: MenuBarDisplayStyle = .compactText,
        activeCadenceSeconds: Int = 1,
        idleCadenceSeconds: Int = 3,
        runawayAlertEnabled: Bool = false,
        runawayCPUThreshold: Double = 90.0,
        runawayDurationSeconds: Int = 120,
        launchAtLogin: Bool = false
    ) {
        self.showCPU = showCPU
        self.showGPU = showGPU
        self.showMemory = showMemory
        self.memoryDisplayMode = memoryDisplayMode
        self.showTemperature = showTemperature
        self.showFanRPM = showFanRPM
        self.showNetwork = showNetwork
        self.showBattery = showBattery
        self.menuBarStyle = menuBarStyle
        self.activeCadenceSeconds = Self.clampActiveCadence(activeCadenceSeconds)
        self.idleCadenceSeconds = Self.clampIdleCadence(idleCadenceSeconds)
        self.runawayAlertEnabled = runawayAlertEnabled
        self.runawayCPUThreshold = min(400.0, max(20.0, runawayCPUThreshold))
        self.runawayDurationSeconds = min(3600, max(15, runawayDurationSeconds))
        self.launchAtLogin = launchAtLogin
    }

    public static let `default` = VaneSettings()

    /// Exact minimal `MetricMask` needed to render the currently enabled menu bar modules
    /// in `.menubarOnly` idle state. Never requests `.cpuPerCore`, `.processes`, `.bluetooth`,
    /// `.diskSpace`, `.diskIO`, or `.networkDetails`.
    public var requiredIdleMetricMask: MetricMask {
        var mask: MetricMask = []
        if showCPU { mask.insert(.cpuSummary) }
        if showGPU { mask.insert(.gpu) }
        if showMemory { mask.insert(.memory) }
        if showTemperature { mask.insert(.thermals) }
        if showFanRPM { mask.insert(.fans) }
        if showNetwork { mask.insert(.network) }
        if showBattery { mask.insert(.battery) }
        return mask
    }

    public var hasAnyMenuBarMetricEnabled: Bool {
        showCPU || showGPU || showMemory || showTemperature || showFanRPM || showNetwork || showBattery
    }

    public static func clampActiveCadence(_ seconds: Int) -> Int {
        if allowedActiveCadences.contains(seconds) { return seconds }
        return min(3, max(1, seconds))
    }

    public static func clampIdleCadence(_ seconds: Int) -> Int {
        if allowedIdleCadences.contains(seconds) { return seconds }
        if seconds <= 2 { return 2 }
        if seconds <= 3 { return 3 }
        return 5
    }

    public static func load(from defaults: UserDefaults = .standard) -> VaneSettings {
        guard let data = defaults.data(forKey: storageKey),
              var decoded = try? JSONDecoder().decode(VaneSettings.self, from: data) else {
            return .default
        }
        decoded.activeCadenceSeconds = clampActiveCadence(decoded.activeCadenceSeconds)
        decoded.idleCadenceSeconds = clampIdleCadence(decoded.idleCadenceSeconds)
        decoded.runawayCPUThreshold = min(400.0, max(20.0, decoded.runawayCPUThreshold))
        decoded.runawayDurationSeconds = min(3600, max(15, decoded.runawayDurationSeconds))
        return decoded
    }

    public func save(to defaults: UserDefaults = .standard) {
        if let data = try? JSONEncoder().encode(self) {
            defaults.set(data, forKey: Self.storageKey)
        }
    }
}
