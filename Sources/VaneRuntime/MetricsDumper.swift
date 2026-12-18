import Foundation
import VaneCore

/// Lightweight CLI diagnostic helper for `--dump-metrics`.
/// Takes two brief live samples (150ms apart for accurate CPU/IO/Network deltas),
/// prints a structured JSON telemetry summary to stdout, and exits cleanly.
public enum MetricsDumper {
    public static func dump(engine: TelemetryEngine = TelemetryEngine()) -> String {
        // Warm delta baseline
        _ = engine.sample(mask: .overviewDashboard)
        _ = engine.sampleProcesses(sortBy: .cpu, limit: 15, filter: "")
        Thread.sleep(forTimeInterval: 0.25)

        _ = engine.sample(mask: .overviewDashboard)
        let snapshot = engine.sample(mask: .sensorsTab)
        let bluetooth = engine.sampleBluetooth()
        let processes = engine.sampleProcesses(sortBy: .cpu, limit: 10, filter: "")
        let topo = engine.hardwareTopology

        let payload: [String: Any] = [
            "hardware": [
                "model": topo.modelIdentifier,
                "chip": topo.chipName,
                "pCores": topo.performanceCoreCount,
                "eCores": topo.efficiencyCoreCount,
                "totalCores": topo.totalCoreCount,
                "gpu": topo.gpuName,
                "gpuCores": topo.gpuCoreCount,
                "memoryGB": round1(topo.totalMemoryGB),
                "os": topo.osVersionString,
                "fans": topo.fanCount
            ],
            "cpu": [
                "totalPercent": round1(snapshot.cpu.totalUsagePercent),
                "userPercent": round1(snapshot.cpu.userPercent),
                "systemPercent": round1(snapshot.cpu.systemPercent),
                "loadAvg": [
                    round2(snapshot.cpu.loadAverage1m),
                    round2(snapshot.cpu.loadAverage5m),
                    round2(snapshot.cpu.loadAverage15m)
                ],
                "thermalState": snapshot.cpu.thermalState.label,
                "pCoreCount": snapshot.cpu.performanceCoreUsages.count,
                "eCoreCount": snapshot.cpu.efficiencyCoreUsages.count
            ],
            "gpu": [
                "available": snapshot.gpu.isAvailable,
                "devicePercent": round1(snapshot.gpu.deviceUtilizationPercent),
                "rendererPercent": round1(snapshot.gpu.rendererUtilizationPercent),
                "tilerPercent": round1(snapshot.gpu.tilerUtilizationPercent),
                "inUseMB": Int(snapshot.gpu.inUseMemoryBytes / 1_048_576),
                "allocatedMB": Int(snapshot.gpu.allocatedMemoryBytes / 1_048_576)
            ],
            "memory": [
                "usedGB": round2(snapshot.memory.usedGB),
                "totalGB": round2(snapshot.memory.totalGB),
                "usedPercent": round1(snapshot.memory.usedPercent),
                "pressure": snapshot.memory.pressureLevel.label,
                "swapUsedMB": Int(snapshot.memory.swapUsedBytes / 1_048_576)
            ],
            "disk": [
                "volume": snapshot.disk.volumeName,
                "usedGB": round1(Double(snapshot.disk.usedBytes) / 1_073_741_824.0),
                "totalGB": round1(Double(snapshot.disk.totalBytes) / 1_073_741_824.0),
                "readMBs": round2(snapshot.disk.readBytesPerSecond / 1_048_576.0),
                "writeMBs": round2(snapshot.disk.writeBytesPerSecond / 1_048_576.0),
                "ssdTempC": snapshot.disk.ssdTemperatureCelsius.map(round1) as Any
            ],
            "network": [
                "interface": snapshot.network.interfaceDisplayName,
                "connected": snapshot.network.isConnected,
                "localIP": snapshot.network.localIPAddress as Any,
                "vpn": snapshot.network.activeVPNInterface as Any,
                "downKBps": round1(snapshot.network.downloadBytesPerSecond / 1024.0),
                "upKBps": round1(snapshot.network.uploadBytesPerSecond / 1024.0)
            ],
            "thermals": [
                "cpuTempC": snapshot.thermals.cpuTemperatureCelsius.map(round1) as Any,
                "gpuTempC": snapshot.thermals.gpuTemperatureCelsius.map(round1) as Any,
                "socTempC": snapshot.thermals.socTemperatureCelsius.map(round1) as Any,
                "sensorCount": snapshot.thermals.sensors.count,
                "fans": snapshot.thermals.fans.map { [
                    "name": $0.name,
                    "rpm": Int($0.currentRPM.rounded()),
                    "min": Int($0.minRPM.rounded()),
                    "max": Int($0.maxRPM.rounded())
                ] }
            ],
            "battery": [
                "present": snapshot.battery.isPresent,
                "percent": round1(snapshot.battery.chargePercent),
                "state": snapshot.battery.chargingState.label,
                "systemPowerW": snapshot.battery.systemPowerWatts.map(round1) as Any,
                "adapterW": snapshot.battery.adapterWatts as Any,
                "healthPercent": round1(snapshot.battery.healthPercent),
                "cycles": snapshot.battery.cycleCount
            ],
            "bluetoothCount": bluetooth.count,
            "topProcesses": processes.prefix(5).map { [
                "pid": Int($0.pid),
                "name": $0.name,
                "cpuPercent": round1($0.cpuPercent),
                "memoryMB": round1(Double($0.memoryBytes) / 1_048_576.0)
            ] }
        ]

        if JSONSerialization.isValidJSONObject(payload),
           let data = try? JSONSerialization.data(withJSONObject: payload, options: [.prettyPrinted, .sortedKeys]),
           let json = String(data: data, encoding: .utf8) {
            return json
        }
        return "{}"
    }

    private static func round1(_ value: Double) -> Double {
        (value * 10.0).rounded() / 10.0
    }

    private static func round2(_ value: Double) -> Double {
        (value * 100.0).rounded() / 100.0
    }
}
