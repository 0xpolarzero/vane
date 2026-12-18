import Foundation

/// Bitmask controlling exactly which telemetry subsystems `TelemetryEngine.sample(mask:)`
/// executes on a given tick. Unrequested collectors perform zero syscalls and zero allocations.
public struct MetricMask: OptionSet, Sendable, Hashable {
    public let rawValue: UInt32

    public init(rawValue: UInt32) {
        self.rawValue = rawValue
    }

    /// Fast aggregate CPU load (`host_statistics64(HOST_CPU_LOAD_INFO)` + load averages + thermal state).
    public static let cpuSummary     = MetricMask(rawValue: 1 << 0)
    /// Per-core P-core / E-core breakdown (`host_processor_info`).
    public static let cpuPerCore     = MetricMask(rawValue: 1 << 1)
    /// GPU utilization & VRAM stats (`IOAccelerator` `PerformanceStatistics`).
    public static let gpu            = MetricMask(rawValue: 1 << 2)
    /// VM memory stats, swap usage, and memory pressure (`host_statistics64(HOST_VM_INFO64)`).
    public static let memory         = MetricMask(rawValue: 1 << 3)
    /// Volume capacity / used / purgeable / available (`statfs` + URL resource values).
    public static let diskSpace      = MetricMask(rawValue: 1 << 4)
    /// Disk throughput MB/s & IOPS (`IOBlockStorageDriver` statistics).
    public static let diskIO         = MetricMask(rawValue: 1 << 5)
    /// Network interface counters & primary interface / IP / VPN detection (`getifaddrs`).
    public static let network        = MetricMask(rawValue: 1 << 6)
    /// Wi-Fi RSSI / noise / link speed (`CoreWLAN`, panel-only).
    public static let networkDetails = MetricMask(rawValue: 1 << 7)
    /// AppleSMC fan RPM readings.
    public static let fans           = MetricMask(rawValue: 1 << 8)
    /// Apple Silicon IOHID + SMC thermal sensors.
    public static let thermals       = MetricMask(rawValue: 1 << 9)
    /// `AppleSmartBattery` charge, power draw, health, cycles, adapter wattage.
    public static let battery        = MetricMask(rawValue: 1 << 10)
    /// Lazy IORegistry Bluetooth peripheral battery readings (panel-only).
    public static let bluetooth      = MetricMask(rawValue: 1 << 11)
    /// Process list sampling indicator (process rows are fetched via `sampleProcesses(...)`).
    public static let processes      = MetricMask(rawValue: 1 << 12)

    /// Full Overview dashboard mask (excludes `.processes` and lazy `.bluetooth`).
    public static let overviewDashboard: MetricMask = [
        .cpuSummary, .cpuPerCore, .gpu, .memory,
        .diskSpace, .diskIO, .network, .networkDetails,
        .fans, .thermals, .battery
    ]

    /// Sensors deep-dive tab mask.
    public static let sensorsTab: MetricMask = [
        .fans, .thermals, .battery
    ]
}
