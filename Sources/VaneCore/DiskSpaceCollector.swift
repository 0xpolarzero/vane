import CVaneTelemetry
import Darwin
import Foundation

/// Collects root volume capacity, used, purgeable, and available space via `statfs("/")`
/// and APFS `URLResourceValues`, throttled to avoid redundant space-manager queries at 1 Hz.
internal final class DiskSpaceCollector {
    private static let throttleIntervalNs: UInt64 = 30_000_000_000 // 30 seconds (avoids frequent CacheDelete XPC)

    private var lastSampledNs: UInt64 = 0
    private var cachedVolumeName: String = "Macintosh HD"
    private var cachedTotalBytes: UInt64 = 0
    private var cachedUsedBytes: UInt64 = 0
    private var cachedPurgeableBytes: UInt64 = 0
    private var cachedAvailableBytes: UInt64 = 0
    private var cachedFreeBytes: UInt64 = 0

    func sample(force: Bool = false) -> (
        volumeName: String,
        totalBytes: UInt64,
        usedBytes: UInt64,
        purgeableBytes: UInt64,
        availableBytes: UInt64,
        freeBytes: UInt64
    ) {
        let nowNs = vane_monotonic_time_ns()
        if !force && cachedTotalBytes > 0 && nowNs > lastSampledNs &&
            (nowNs - lastSampledNs) < Self.throttleIntervalNs {
            return (
                cachedVolumeName,
                cachedTotalBytes,
                cachedUsedBytes,
                cachedPurgeableBytes,
                cachedAvailableBytes,
                cachedFreeBytes
            )
        }

        var fs = statfs()
        let hasStatFS = statfs("/", &fs) == 0

        let rootURL = URL(fileURLWithPath: "/")
        let keys: Set<URLResourceKey> = [
            .volumeNameKey,
            .volumeTotalCapacityKey,
            .volumeAvailableCapacityForImportantUsageKey,
            .volumeAvailableCapacityKey
        ]
        let values = try? rootURL.resourceValues(forKeys: keys)

        let totalBytes: UInt64
        if let cap = values?.volumeTotalCapacity, cap > 0 {
            totalBytes = UInt64(cap)
        } else if hasStatFS {
            totalBytes = UInt64(fs.f_blocks) * UInt64(fs.f_bsize)
        } else {
            totalBytes = cachedTotalBytes
        }

        let strictlyFreeBytes: UInt64
        if let avail = values?.volumeAvailableCapacity, avail >= 0 {
            strictlyFreeBytes = UInt64(avail)
        } else if hasStatFS {
            strictlyFreeBytes = UInt64(fs.f_bavail) * UInt64(fs.f_bsize)
        } else {
            strictlyFreeBytes = 0
        }

        let importantAvailBytes: UInt64
        if let imp = values?.volumeAvailableCapacityForImportantUsage, imp >= 0 {
            importantAvailBytes = UInt64(imp)
        } else {
            importantAvailBytes = strictlyFreeBytes
        }

        let effectiveAvail = min(totalBytes, max(importantAvailBytes, strictlyFreeBytes))
        let freeBytes = min(effectiveAvail, strictlyFreeBytes)
        let purgeableBytes = effectiveAvail > freeBytes ? (effectiveAvail - freeBytes) : 0
        let usedBytes = totalBytes > effectiveAvail ? (totalBytes - effectiveAvail) : 0

        cachedVolumeName = values?.volumeName ?? "Macintosh HD"
        cachedTotalBytes = totalBytes
        cachedUsedBytes = usedBytes
        cachedPurgeableBytes = purgeableBytes
        cachedAvailableBytes = effectiveAvail
        cachedFreeBytes = freeBytes
        lastSampledNs = nowNs

        return (
            cachedVolumeName,
            cachedTotalBytes,
            cachedUsedBytes,
            cachedPurgeableBytes,
            cachedAvailableBytes,
            cachedFreeBytes
        )
    }
}
