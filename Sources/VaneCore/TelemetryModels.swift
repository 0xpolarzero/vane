import Foundation

// MARK: - Navigation Tab

public enum VaneTab: Int, CaseIterable, Sendable, Hashable {
    case overview = 0
    case processes = 1
    case sensors = 2
    case settings = 3

    public var title: String {
        switch self {
        case .overview: return "Overview"
        case .processes: return "Processes"
        case .sensors: return "Sensors"
        case .settings: return "Settings"
        }
    }
}

// MARK: - Hardware Topology

public struct HardwareTopology: Sendable, Equatable {
    public let modelIdentifier: String
    public let chipName: String
    public let shortChipName: String
    public let performanceCoreCount: Int
    public let efficiencyCoreCount: Int
    public let totalCoreCount: Int
    public let gpuName: String
    public let gpuCoreCount: Int
    public let totalMemoryBytes: UInt64
    public let osVersionString: String
    public let fanCount: Int
    public let isAppleSilicon: Bool

    public var totalMemoryGB: Double {
        Double(totalMemoryBytes) / 1_073_741_824.0
    }

    public var summaryBadge: String {
        "\(shortChipName) · \(totalCoreCount)C"
    }

    public init(
        modelIdentifier: String = "Mac",
        chipName: String = "Apple Silicon",
        shortChipName: String = "Apple Silicon",
        performanceCoreCount: Int = 0,
        efficiencyCoreCount: Int = 0,
        totalCoreCount: Int = 0,
        gpuName: String = "Apple GPU",
        gpuCoreCount: Int = 0,
        totalMemoryBytes: UInt64 = 0,
        osVersionString: String = "macOS",
        fanCount: Int = 0,
        isAppleSilicon: Bool = true
    ) {
        self.modelIdentifier = modelIdentifier
        self.chipName = chipName
        self.shortChipName = shortChipName
        self.performanceCoreCount = performanceCoreCount
        self.efficiencyCoreCount = efficiencyCoreCount
        self.totalCoreCount = totalCoreCount
        self.gpuName = gpuName
        self.gpuCoreCount = gpuCoreCount
        self.totalMemoryBytes = totalMemoryBytes
        self.osVersionString = osVersionString
        self.fanCount = fanCount
        self.isAppleSilicon = isAppleSilicon
    }
}

// MARK: - CPU

public enum ThermalPressureLevel: Int, Sendable, Equatable, Hashable {
    case nominal = 0
    case fair = 1
    case serious = 2
    case critical = 3

    public var label: String {
        switch self {
        case .nominal: return "Nominal"
        case .fair: return "Fair"
        case .serious: return "Serious"
        case .critical: return "Critical"
        }
    }
}

public struct CPUSnapshot: Sendable, Equatable {
    public var totalUsagePercent: Double
    public var userPercent: Double
    public var systemPercent: Double
    public var idlePercent: Double
    public var nicePercent: Double
    public var loadAverage1m: Double
    public var loadAverage5m: Double
    public var loadAverage15m: Double
    public var thermalState: ThermalPressureLevel
    public var performanceCoreUsages: [Double]
    public var efficiencyCoreUsages: [Double]
    public var performanceCoreAverage: Double
    public var efficiencyCoreAverage: Double
    public var uptimeSeconds: TimeInterval

    public init(
        totalUsagePercent: Double = 0,
        userPercent: Double = 0,
        systemPercent: Double = 0,
        idlePercent: Double = 100,
        nicePercent: Double = 0,
        loadAverage1m: Double = 0,
        loadAverage5m: Double = 0,
        loadAverage15m: Double = 0,
        thermalState: ThermalPressureLevel = .nominal,
        performanceCoreUsages: [Double] = [],
        efficiencyCoreUsages: [Double] = [],
        performanceCoreAverage: Double = 0,
        efficiencyCoreAverage: Double = 0,
        uptimeSeconds: TimeInterval = 0
    ) {
        self.totalUsagePercent = totalUsagePercent
        self.userPercent = userPercent
        self.systemPercent = systemPercent
        self.idlePercent = idlePercent
        self.nicePercent = nicePercent
        self.loadAverage1m = loadAverage1m
        self.loadAverage5m = loadAverage5m
        self.loadAverage15m = loadAverage15m
        self.thermalState = thermalState
        self.performanceCoreUsages = performanceCoreUsages
        self.efficiencyCoreUsages = efficiencyCoreUsages
        self.performanceCoreAverage = performanceCoreAverage
        self.efficiencyCoreAverage = efficiencyCoreAverage
        self.uptimeSeconds = uptimeSeconds
    }

    public static let empty = CPUSnapshot()
}

// MARK: - GPU

public struct GPUSnapshot: Sendable, Equatable {
    public var isAvailable: Bool
    public var deviceUtilizationPercent: Double
    public var rendererUtilizationPercent: Double
    public var tilerUtilizationPercent: Double
    public var allocatedMemoryBytes: UInt64
    public var inUseMemoryBytes: UInt64
    public var gpuName: String
    public var gpuCoreCount: Int

    public init(
        isAvailable: Bool = false,
        deviceUtilizationPercent: Double = 0,
        rendererUtilizationPercent: Double = 0,
        tilerUtilizationPercent: Double = 0,
        allocatedMemoryBytes: UInt64 = 0,
        inUseMemoryBytes: UInt64 = 0,
        gpuName: String = "Apple GPU",
        gpuCoreCount: Int = 0
    ) {
        self.isAvailable = isAvailable
        self.deviceUtilizationPercent = deviceUtilizationPercent
        self.rendererUtilizationPercent = rendererUtilizationPercent
        self.tilerUtilizationPercent = tilerUtilizationPercent
        self.allocatedMemoryBytes = allocatedMemoryBytes
        self.inUseMemoryBytes = inUseMemoryBytes
        self.gpuName = gpuName
        self.gpuCoreCount = gpuCoreCount
    }

    public static let empty = GPUSnapshot()
}

// MARK: - Memory

public enum MemoryPressureLevel: Int, Sendable, Equatable, Hashable {
    case normal = 0
    case warning = 1
    case critical = 2

    public var label: String {
        switch self {
        case .normal: return "Normal"
        case .warning: return "Warn"
        case .critical: return "Critical"
        }
    }
}

public struct MemorySnapshot: Sendable, Equatable {
    public var totalBytes: UInt64
    public var usedBytes: UInt64
    public var appBytes: UInt64
    public var wiredBytes: UInt64
    public var compressedBytes: UInt64
    public var cachedBytes: UInt64
    public var freeBytes: UInt64
    public var swapUsedBytes: UInt64
    public var swapTotalBytes: UInt64
    public var pressureLevel: MemoryPressureLevel

    public var usedPercent: Double {
        guard totalBytes > 0 else { return 0 }
        return min(100.0, max(0.0, Double(usedBytes) / Double(totalBytes) * 100.0))
    }

    public var usedGB: Double {
        Double(usedBytes) / 1_073_741_824.0
    }

    public var totalGB: Double {
        Double(totalBytes) / 1_073_741_824.0
    }

    public init(
        totalBytes: UInt64 = 0,
        usedBytes: UInt64 = 0,
        appBytes: UInt64 = 0,
        wiredBytes: UInt64 = 0,
        compressedBytes: UInt64 = 0,
        cachedBytes: UInt64 = 0,
        freeBytes: UInt64 = 0,
        swapUsedBytes: UInt64 = 0,
        swapTotalBytes: UInt64 = 0,
        pressureLevel: MemoryPressureLevel = .normal
    ) {
        self.totalBytes = totalBytes
        self.usedBytes = usedBytes
        self.appBytes = appBytes
        self.wiredBytes = wiredBytes
        self.compressedBytes = compressedBytes
        self.cachedBytes = cachedBytes
        self.freeBytes = freeBytes
        self.swapUsedBytes = swapUsedBytes
        self.swapTotalBytes = swapTotalBytes
        self.pressureLevel = pressureLevel
    }

    public static let empty = MemorySnapshot()
}

// MARK: - Disk

public struct DiskSnapshot: Sendable, Equatable {
    public var mountPoint: String
    public var volumeName: String
    public var totalBytes: UInt64
    public var usedBytes: UInt64
    public var purgeableBytes: UInt64
    public var availableBytes: UInt64
    public var freeBytes: UInt64
    public var readBytesPerSecond: Double
    public var writeBytesPerSecond: Double
    public var readIOPS: Double
    public var writeIOPS: Double
    public var ssdTemperatureCelsius: Double?

    public var usedPercent: Double {
        guard totalBytes > 0 else { return 0 }
        return min(100.0, max(0.0, Double(usedBytes) / Double(totalBytes) * 100.0))
    }

    public init(
        mountPoint: String = "/",
        volumeName: String = "Macintosh HD",
        totalBytes: UInt64 = 0,
        usedBytes: UInt64 = 0,
        purgeableBytes: UInt64 = 0,
        availableBytes: UInt64 = 0,
        freeBytes: UInt64 = 0,
        readBytesPerSecond: Double = 0,
        writeBytesPerSecond: Double = 0,
        readIOPS: Double = 0,
        writeIOPS: Double = 0,
        ssdTemperatureCelsius: Double? = nil
    ) {
        self.mountPoint = mountPoint
        self.volumeName = volumeName
        self.totalBytes = totalBytes
        self.usedBytes = usedBytes
        self.purgeableBytes = purgeableBytes
        self.availableBytes = availableBytes
        self.freeBytes = freeBytes
        self.readBytesPerSecond = readBytesPerSecond
        self.writeBytesPerSecond = writeBytesPerSecond
        self.readIOPS = readIOPS
        self.writeIOPS = writeIOPS
        self.ssdTemperatureCelsius = ssdTemperatureCelsius
    }

    public static let empty = DiskSnapshot()
}

// MARK: - Network

public enum NetworkInterfaceKind: String, Sendable, Equatable, Hashable {
    case wifi
    case ethernet
    case cellular
    case bridge
    case other

    public var label: String {
        switch self {
        case .wifi: return "Wi-Fi"
        case .ethernet: return "Ethernet"
        case .cellular: return "Cellular"
        case .bridge: return "Bridge"
        case .other: return "Network"
        }
    }
}

public struct NetworkSnapshot: Sendable, Equatable {
    public var primaryInterface: String
    public var interfaceKind: NetworkInterfaceKind
    public var isConnected: Bool
    public var localIPAddress: String?
    public var activeVPNInterface: String?
    public var downloadBytesPerSecond: Double
    public var uploadBytesPerSecond: Double
    public var sessionDownloadBytes: UInt64
    public var sessionUploadBytes: UInt64
    public var wifiSSID: String?
    public var wifiRSSI: Int?
    public var wifiNoise: Int?
    public var wifiLinkSpeedMbps: Double?

    public var isVPNActive: Bool {
        activeVPNInterface != nil
    }

    public var interfaceDisplayName: String {
        guard !primaryInterface.isEmpty else { return "Disconnected" }
        return "\(primaryInterface) · \(interfaceKind.label)"
    }

    public init(
        primaryInterface: String = "",
        interfaceKind: NetworkInterfaceKind = .other,
        isConnected: Bool = false,
        localIPAddress: String? = nil,
        activeVPNInterface: String? = nil,
        downloadBytesPerSecond: Double = 0,
        uploadBytesPerSecond: Double = 0,
        sessionDownloadBytes: UInt64 = 0,
        sessionUploadBytes: UInt64 = 0,
        wifiSSID: String? = nil,
        wifiRSSI: Int? = nil,
        wifiNoise: Int? = nil,
        wifiLinkSpeedMbps: Double? = nil
    ) {
        self.primaryInterface = primaryInterface
        self.interfaceKind = interfaceKind
        self.isConnected = isConnected
        self.localIPAddress = localIPAddress
        self.activeVPNInterface = activeVPNInterface
        self.downloadBytesPerSecond = downloadBytesPerSecond
        self.uploadBytesPerSecond = uploadBytesPerSecond
        self.sessionDownloadBytes = sessionDownloadBytes
        self.sessionUploadBytes = sessionUploadBytes
        self.wifiSSID = wifiSSID
        self.wifiRSSI = wifiRSSI
        self.wifiNoise = wifiNoise
        self.wifiLinkSpeedMbps = wifiLinkSpeedMbps
    }

    public static let empty = NetworkSnapshot()
}

// MARK: - Fans & Thermals

public struct FanReading: Sendable, Equatable, Hashable {
    public var index: Int
    public var name: String
    public var currentRPM: Double
    public var minRPM: Double
    public var maxRPM: Double
    public var targetRPM: Double

    public var utilizationPercent: Double {
        guard maxRPM > 0 else { return 0 }
        let ratio: Double
        if maxRPM > minRPM && currentRPM >= minRPM {
            ratio = (currentRPM - minRPM) / (maxRPM - minRPM)
        } else {
            ratio = currentRPM / maxRPM
        }
        return min(100.0, max(0.0, ratio * 100.0))
    }

    public init(
        index: Int,
        name: String,
        currentRPM: Double,
        minRPM: Double,
        maxRPM: Double,
        targetRPM: Double
    ) {
        self.index = index
        self.name = name
        self.currentRPM = currentRPM
        self.minRPM = minRPM
        self.maxRPM = maxRPM
        self.targetRPM = targetRPM
    }
}

public enum ThermalCategory: Int, CaseIterable, Sendable, Equatable, Hashable {
    case cpu = 0
    case gpu = 1
    case soc = 2
    case storage = 3
    case battery = 4
    case other = 5

    public var title: String {
        switch self {
        case .cpu: return "CPU"
        case .gpu: return "GPU"
        case .soc: return "SoC & PMU"
        case .storage: return "Storage"
        case .battery: return "Power & Battery"
        case .other: return "Other"
        }
    }

    public var sortOrder: Int { rawValue }
}

public struct ThermalSensorReading: Sendable, Equatable, Hashable {
    public var id: String
    public var name: String
    public var category: ThermalCategory
    public var temperatureCelsius: Double

    public init(
        id: String,
        name: String,
        category: ThermalCategory,
        temperatureCelsius: Double
    ) {
        self.id = id
        self.name = name
        self.category = category
        self.temperatureCelsius = temperatureCelsius
    }
}

public struct ThermalSnapshot: Sendable, Equatable {
    public var fans: [FanReading]
    public var sensors: [ThermalSensorReading]
    public var cpuTemperatureCelsius: Double?
    public var cpuPeakTemperatureCelsius: Double?
    public var gpuTemperatureCelsius: Double?
    public var socTemperatureCelsius: Double?
    public var ssdTemperatureCelsius: Double?
    public var batteryTemperatureCelsius: Double?
    public var hottestTemperatureCelsius: Double?

    public var primaryTemperatureCelsius: Double? {
        cpuTemperatureCelsius ?? socTemperatureCelsius ?? gpuTemperatureCelsius ?? hottestTemperatureCelsius
    }

    public var maxFanRPM: Double? {
        fans.map(\.currentRPM).max()
    }

    public var isFanless: Bool {
        fans.isEmpty
    }

    public init(
        fans: [FanReading] = [],
        sensors: [ThermalSensorReading] = [],
        cpuTemperatureCelsius: Double? = nil,
        cpuPeakTemperatureCelsius: Double? = nil,
        gpuTemperatureCelsius: Double? = nil,
        socTemperatureCelsius: Double? = nil,
        ssdTemperatureCelsius: Double? = nil,
        batteryTemperatureCelsius: Double? = nil,
        hottestTemperatureCelsius: Double? = nil
    ) {
        self.fans = fans
        self.sensors = sensors
        self.cpuTemperatureCelsius = cpuTemperatureCelsius
        self.cpuPeakTemperatureCelsius = cpuPeakTemperatureCelsius
        self.gpuTemperatureCelsius = gpuTemperatureCelsius
        self.socTemperatureCelsius = socTemperatureCelsius
        self.ssdTemperatureCelsius = ssdTemperatureCelsius
        self.batteryTemperatureCelsius = batteryTemperatureCelsius
        self.hottestTemperatureCelsius = hottestTemperatureCelsius
    }

    public static let empty = ThermalSnapshot()
}

// MARK: - Battery & Power

public enum BatteryChargingState: Int, Sendable, Equatable, Hashable {
    case charging = 0
    case discharging = 1
    case charged = 2
    case onHold80 = 3
    case acAttachedNotCharging = 4
    case unknown = 5

    public var label: String {
        switch self {
        case .charging: return "Charging"
        case .discharging: return "On Battery"
        case .charged: return "Charged"
        case .onHold80: return "80% Hold"
        case .acAttachedNotCharging: return "AC Power"
        case .unknown: return "Unknown"
        }
    }
}

public struct BatterySnapshot: Sendable, Equatable {
    public var isPresent: Bool
    public var chargePercent: Double
    public var isExternalPowerConnected: Bool
    public var isCharging: Bool
    public var chargingState: BatteryChargingState
    public var isOptimizedChargingHold: Bool
    public var notChargingReason: Int
    public var systemPowerWatts: Double?
    public var batteryPowerWatts: Double?
    public var adapterWatts: Int?
    public var healthPercent: Double
    public var cycleCount: Int
    public var temperatureCelsius: Double?
    public var timeRemainingMinutes: Int?
    public var currentCapacityMAh: Int
    public var maxCapacityMAh: Int
    public var designCapacityMAh: Int
    public var voltageVolts: Double
    public var amperageAmps: Double

    public init(
        isPresent: Bool = false,
        chargePercent: Double = 0,
        isExternalPowerConnected: Bool = false,
        isCharging: Bool = false,
        chargingState: BatteryChargingState = .unknown,
        isOptimizedChargingHold: Bool = false,
        notChargingReason: Int = 0,
        systemPowerWatts: Double? = nil,
        batteryPowerWatts: Double? = nil,
        adapterWatts: Int? = nil,
        healthPercent: Double = 0,
        cycleCount: Int = 0,
        temperatureCelsius: Double? = nil,
        timeRemainingMinutes: Int? = nil,
        currentCapacityMAh: Int = 0,
        maxCapacityMAh: Int = 0,
        designCapacityMAh: Int = 0,
        voltageVolts: Double = 0,
        amperageAmps: Double = 0
    ) {
        self.isPresent = isPresent
        self.chargePercent = chargePercent
        self.isExternalPowerConnected = isExternalPowerConnected
        self.isCharging = isCharging
        self.chargingState = chargingState
        self.isOptimizedChargingHold = isOptimizedChargingHold
        self.notChargingReason = notChargingReason
        self.systemPowerWatts = systemPowerWatts
        self.batteryPowerWatts = batteryPowerWatts
        self.adapterWatts = adapterWatts
        self.healthPercent = healthPercent
        self.cycleCount = cycleCount
        self.temperatureCelsius = temperatureCelsius
        self.timeRemainingMinutes = timeRemainingMinutes
        self.currentCapacityMAh = currentCapacityMAh
        self.maxCapacityMAh = maxCapacityMAh
        self.designCapacityMAh = designCapacityMAh
        self.voltageVolts = voltageVolts
        self.amperageAmps = amperageAmps
    }

    public static let empty = BatterySnapshot()
}

// MARK: - Bluetooth Peripherals

public enum BluetoothDeviceCategory: Int, Sendable, Equatable, Hashable {
    case keyboard = 0
    case mouse = 1
    case trackpad = 2
    case headphones = 3
    case gamepad = 4
    case stylus = 5
    case other = 6

    public var sfSymbolName: String {
        switch self {
        case .keyboard: return "keyboard"
        case .mouse: return "computermouse"
        case .trackpad: return "rectangle.and.hand.point.up.left"
        case .headphones: return "airpodspro"
        case .gamepad: return "gamecontroller"
        case .stylus: return "applepencil"
        case .other: return "dot.radiowaves.left.and.right"
        }
    }
}

public struct BluetoothDeviceReading: Sendable, Equatable, Hashable {
    public var id: String
    public var name: String
    public var category: BluetoothDeviceCategory
    public var batteryPercent: Int?
    public var leftBatteryPercent: Int?
    public var rightBatteryPercent: Int?
    public var caseBatteryPercent: Int?
    public var isConnected: Bool

    public init(
        id: String,
        name: String,
        category: BluetoothDeviceCategory = .other,
        batteryPercent: Int? = nil,
        leftBatteryPercent: Int? = nil,
        rightBatteryPercent: Int? = nil,
        caseBatteryPercent: Int? = nil,
        isConnected: Bool = true
    ) {
        self.id = id
        self.name = name
        self.category = category
        self.batteryPercent = batteryPercent
        self.leftBatteryPercent = leftBatteryPercent
        self.rightBatteryPercent = rightBatteryPercent
        self.caseBatteryPercent = caseBatteryPercent
        self.isConnected = isConnected
    }
}

// MARK: - Processes

public enum ProcessSortKey: Int, CaseIterable, Sendable, Equatable, Hashable {
    case cpu = 0
    case memory = 1
    case cpuTime = 2

    public var title: String {
        switch self {
        case .cpu: return "CPU %"
        case .memory: return "Memory"
        case .cpuTime: return "CPU Time"
        }
    }
}

public struct ProcessSample: Sendable, Equatable, Hashable {
    public var pid: pid_t
    public var name: String
    public var executablePath: String
    public var uid: uid_t
    public var cpuPercent: Double
    public var memoryBytes: UInt64
    public var cumulativeCPUTimeSeconds: Double
    public var threadCount: Int32
    public var canTerminate: Bool

    public init(
        pid: pid_t,
        name: String,
        executablePath: String = "",
        uid: uid_t = 0,
        cpuPercent: Double = 0,
        memoryBytes: UInt64 = 0,
        cumulativeCPUTimeSeconds: Double = 0,
        threadCount: Int32 = 0,
        canTerminate: Bool = false
    ) {
        self.pid = pid
        self.name = name
        self.executablePath = executablePath
        self.uid = uid
        self.cpuPercent = cpuPercent
        self.memoryBytes = memoryBytes
        self.cumulativeCPUTimeSeconds = cumulativeCPUTimeSeconds
        self.threadCount = threadCount
        self.canTerminate = canTerminate
    }
}

public enum ProcessTerminationError: Error, LocalizedError, Sendable, Equatable {
    case protectedProcess(pid: pid_t)
    case permissionDenied(pid: pid_t, ownerUID: uid_t, currentUID: uid_t)
    case processNotFound(pid: pid_t)
    case systemError(errno: Int32)

    public var errorDescription: String? {
        switch self {
        case .protectedProcess(let pid):
            return "Process \(pid) is protected and cannot be terminated by Vane."
        case .permissionDenied(let pid, let ownerUID, let currentUID):
            return "Cannot terminate process \(pid) owned by UID \(ownerUID) (current UID \(currentUID))."
        case .processNotFound(let pid):
            return "Process \(pid) no longer exists."
        case .systemError(let code):
            return "Failed to signal process (errno \(code))."
        }
    }
}

// MARK: - Combined Telemetry Snapshot & History

public struct TelemetrySnapshot: Sendable, Equatable {
    public var timestamp: TimeInterval
    public var sampledMask: MetricMask
    public var cpu: CPUSnapshot
    public var gpu: GPUSnapshot
    public var memory: MemorySnapshot
    public var disk: DiskSnapshot
    public var network: NetworkSnapshot
    public var thermals: ThermalSnapshot
    public var battery: BatterySnapshot
    public var bluetooth: [BluetoothDeviceReading]

    public init(
        timestamp: TimeInterval = 0,
        sampledMask: MetricMask = [],
        cpu: CPUSnapshot = .empty,
        gpu: GPUSnapshot = .empty,
        memory: MemorySnapshot = .empty,
        disk: DiskSnapshot = .empty,
        network: NetworkSnapshot = .empty,
        thermals: ThermalSnapshot = .empty,
        battery: BatterySnapshot = .empty,
        bluetooth: [BluetoothDeviceReading] = []
    ) {
        self.timestamp = timestamp
        self.sampledMask = sampledMask
        self.cpu = cpu
        self.gpu = gpu
        self.memory = memory
        self.disk = disk
        self.network = network
        self.thermals = thermals
        self.battery = battery
        self.bluetooth = bluetooth
    }

    public static let empty = TelemetrySnapshot()
}

public struct TelemetryHistory: Sendable, Equatable {
    public static let defaultCapacity = 60

    public let capacity: Int
    public var cpuUsage: RingBuffer<Float>
    public var gpuUsage: RingBuffer<Float>
    public var memoryUsage: RingBuffer<Float>
    public var networkDownBytesPerSec: RingBuffer<Float>
    public var networkUpBytesPerSec: RingBuffer<Float>
    public var diskReadBytesPerSec: RingBuffer<Float>
    public var diskWriteBytesPerSec: RingBuffer<Float>

    public init(capacity: Int = TelemetryHistory.defaultCapacity) {
        self.capacity = capacity
        self.cpuUsage = RingBuffer<Float>(capacity: capacity)
        self.gpuUsage = RingBuffer<Float>(capacity: capacity)
        self.memoryUsage = RingBuffer<Float>(capacity: capacity)
        self.networkDownBytesPerSec = RingBuffer<Float>(capacity: capacity)
        self.networkUpBytesPerSec = RingBuffer<Float>(capacity: capacity)
        self.diskReadBytesPerSec = RingBuffer<Float>(capacity: capacity)
        self.diskWriteBytesPerSec = RingBuffer<Float>(capacity: capacity)
    }

    public mutating func reset() {
        cpuUsage.reset()
        gpuUsage.reset()
        memoryUsage.reset()
        networkDownBytesPerSec.reset()
        networkUpBytesPerSec.reset()
        diskReadBytesPerSec.reset()
        diskWriteBytesPerSec.reset()
    }
}
