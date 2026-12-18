import CVaneTelemetry
import Darwin
import Foundation

internal enum HardwareTopologyDetector {
    struct DetectedHardware {
        let topology: HardwareTopology
        /// Per-logical-core boolean array matching `host_processor_info` index order:
        /// `true` = Performance core, `false` = Efficiency core.
        let coreIsPerformance: [Bool]
    }

    static func detect(gpuContext: OpaquePointer?, smcContext: OpaquePointer?) -> DetectedHardware {
        let model = sysctlString("hw.model") ?? "Mac"
        let brand = sysctlString("machdep.cpu.brand_string") ?? "Apple Silicon"
        let totalCores = max(1, Int(sysctlInt32("hw.ncpu") ?? Int32(ProcessInfo.processInfo.processorCount)))
        let memBytes = sysctlUInt64("hw.memsize") ?? ProcessInfo.processInfo.physicalMemory

        let perfLevel0 = Int(sysctlInt32("hw.perflevel0.physicalcpu") ?? 0)
        let perfLevel1 = Int(sysctlInt32("hw.perflevel1.physicalcpu") ?? 0)

        let pCount: Int
        let eCount: Int
        if perfLevel0 > 0 && perfLevel0 + perfLevel1 == totalCores {
            pCount = perfLevel0
            eCount = perfLevel1
        } else if perfLevel0 > 0 {
            pCount = perfLevel0
            eCount = max(0, totalCores - perfLevel0)
        } else {
            pCount = totalCores
            eCount = 0
        }

        // Dynamically map each logical CPU index to P or E cluster via IOPlatformDevice ("cluster-type").
        var clusterBuf = [UInt8](repeating: 0, count: max(totalCores, 64))
        let discoveredClusters = Int(vane_read_cpu_cluster_map(&clusterBuf, Int32(clusterBuf.count)))
        let coreIsPerformance: [Bool]
        if discoveredClusters == totalCores {
            coreIsPerformance = (0..<totalCores).map { clusterBuf[$0] != 0 }
        } else if eCount > 0 && pCount > 0 {
            // Standard Apple Silicon fallback ordering: E-cores first (0..<eCount), P-cores after.
            coreIsPerformance = (0..<totalCores).map { $0 >= eCount }
        } else {
            coreIsPerformance = Array(repeating: true, count: totalCores)
        }

        // GPU model & core count from cached IOAccelerator context
        var gpuName = brand
        var gpuCores = 0
        if let gpuCtx = gpuContext {
            var sample = VaneGPUSample()
            if vane_gpu_read(gpuCtx, &sample) {
                let parsedName = cStringFromTuple(sample.model_name)
                if !parsedName.isEmpty {
                    gpuName = parsedName
                }
                if sample.core_count > 0 {
                    gpuCores = Int(sample.core_count)
                }
            }
        }

        // Fan count from cached AppleSMC context
        let fanCount: Int
        if let smcCtx = smcContext {
            fanCount = max(0, Int(vane_smc_fan_count(smcCtx)))
        } else {
            fanCount = 0
        }

        let shortChip = deriveShortChipName(from: brand)
        let ver = ProcessInfo.processInfo.operatingSystemVersion
        let osVersion = "macOS \(ver.majorVersion).\(ver.minorVersion).\(ver.patchVersion)"

        #if arch(arm64)
        let isAppleSilicon = true
        #else
        let isAppleSilicon = false
        #endif

        let topology = HardwareTopology(
            modelIdentifier: model,
            chipName: brand,
            shortChipName: shortChip,
            performanceCoreCount: pCount,
            efficiencyCoreCount: eCount,
            totalCoreCount: totalCores,
            gpuName: gpuName,
            gpuCoreCount: gpuCores,
            totalMemoryBytes: memBytes,
            osVersionString: osVersion,
            fanCount: fanCount,
            isAppleSilicon: isAppleSilicon
        )

        return DetectedHardware(topology: topology, coreIsPerformance: coreIsPerformance)
    }

    private static func deriveShortChipName(from brand: String) -> String {
        if brand.hasPrefix("Apple ") {
            return String(brand.dropFirst(6))
        }
        return brand
    }

    private static func sysctlString(_ name: String) -> String? {
        var size: Int = 0
        guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 1 else { return nil }
        var buf = [CChar](repeating: 0, count: size)
        guard sysctlbyname(name, &buf, &size, nil, 0) == 0 else { return nil }
        let utf8 = buf.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }
        return String(decoding: utf8, as: UTF8.self)
    }

    private static func sysctlInt32(_ name: String) -> Int32? {
        var value: Int32 = 0
        var size = MemoryLayout<Int32>.size
        guard sysctlbyname(name, &value, &size, nil, 0) == 0 else { return nil }
        return value
    }

    private static func sysctlUInt64(_ name: String) -> UInt64? {
        var value: UInt64 = 0
        var size = MemoryLayout<UInt64>.size
        guard sysctlbyname(name, &value, &size, nil, 0) == 0 else { return nil }
        return value
    }
}

/// Fast safe extraction of a NUL-terminated UTF-8 string from a fixed-size C char array tuple.
@inline(__always)
internal func cStringFromTuple<T>(_ tuple: T) -> String {
    withUnsafeBytes(of: tuple) { raw in
        guard let base = raw.baseAddress else { return "" }
        let bytes = raw.bindMemory(to: UInt8.self)
        var length = 0
        while length < bytes.count && bytes[length] != 0 {
            length &+= 1
        }
        if length == 0 { return "" }
        let ptr = base.assumingMemoryBound(to: UInt8.self)
        return String(decoding: UnsafeBufferPointer(start: ptr, count: length), as: UTF8.self)
    }
}
