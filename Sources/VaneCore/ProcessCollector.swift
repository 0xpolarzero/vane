import CVaneTelemetry
import Darwin
import Foundation

/// On-demand process telemetry collector.
///
/// Uses a pre-allocated PID scratch buffer and delta CPU time dictionary that are created
/// lazily ONLY when `sampleProcesses(...)` is invoked and completely freed when
/// `releaseTransientBuffers()` is called on panel close.
internal final class ProcessCollector {
    private struct PreviousSample {
        var cpuTimeNs: UInt64
        var timestampNs: UInt64
    }

    private var pidBuffer: [pid_t] = []
    private var previousTimes: [pid_t: PreviousSample] = [:]
    private let currentUID: uid_t = getuid()
    private let currentPID: pid_t = getpid()

    func resetDeltas() {
        previousTimes.removeAll(keepingCapacity: true)
    }

    func releaseTransientBuffers() {
        previousTimes.removeAll(keepingCapacity: false)
        pidBuffer.removeAll(keepingCapacity: false)
    }

    func sample(sortBy: ProcessSortKey, limit: Int, filter: String) -> [ProcessSample] {
        let nowNs = vane_monotonic_time_ns()

        // Query needed buffer size and reuse our pre-allocated pidBuffer.
        let estimatedBytes = proc_listallpids(nil, 0)
        guard estimatedBytes > 0 else { return [] }
        let estimatedCount = Int(estimatedBytes) / MemoryLayout<pid_t>.size
        let requiredCapacity = max(estimatedCount + 128, 1024)
        if pidBuffer.count < requiredCapacity {
            pidBuffer = [pid_t](repeating: 0, count: requiredCapacity)
        }

        let actualBytes = pidBuffer.withUnsafeMutableBufferPointer { buf -> Int32 in
            proc_listallpids(buf.baseAddress, Int32(buf.count * MemoryLayout<pid_t>.size))
        }
        guard actualBytes > 0 else { return [] }
        let pidCount = min(pidBuffer.count, Int(actualBytes) / MemoryLayout<pid_t>.size)

        let trimmedFilter = filter.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasFilter = !trimmedFilter.isEmpty

        var results: [ProcessSample] = []
        results.reserveCapacity(min(pidCount, 256))

        var nextTimes: [pid_t: PreviousSample] = [:]
        nextTimes.reserveCapacity(pidCount)

        var raw = VaneRawProcessInfo()
        for i in 0..<pidCount {
            let pid = pidBuffer[i]
            if pid <= 0 { continue }

            guard vane_read_process_info(pid, &raw) else { continue }

            var cpuPercent: Double = 0.0
            if let prev = previousTimes[pid], nowNs > prev.timestampNs {
                let dtNs = nowNs - prev.timestampNs
                if dtNs > 10_000_000 && raw.cpu_time_ns >= prev.cpuTimeNs { // > 10ms window
                    let dCpuNs = raw.cpu_time_ns - prev.cpuTimeNs
                    cpuPercent = (Double(dCpuNs) / Double(dtNs)) * 100.0
                }
            }

            nextTimes[pid] = PreviousSample(cpuTimeNs: raw.cpu_time_ns, timestampNs: nowNs)

            let name = cStringFromTuple(raw.name)
            let path = cStringFromTuple(raw.path)

            if hasFilter {
                let matchesName = name.localizedCaseInsensitiveContains(trimmedFilter)
                let matchesPID = String(pid).contains(trimmedFilter)
                if !matchesName && !matchesPID {
                    continue
                }
            }

            let canTerminate = (raw.uid == currentUID) && (pid > 1) && (pid != currentPID)
            results.append(
                ProcessSample(
                    pid: pid,
                    name: name,
                    executablePath: path,
                    uid: raw.uid,
                    cpuPercent: cpuPercent,
                    memoryBytes: raw.phys_footprint_bytes,
                    cumulativeCPUTimeSeconds: Double(raw.cpu_time_ns) / 1_000_000_000.0,
                    threadCount: raw.thread_count,
                    canTerminate: canTerminate
                )
            )
        }

        previousTimes = nextTimes

        switch sortBy {
        case .cpu:
            results.sort {
                if $0.cpuPercent != $1.cpuPercent { return $0.cpuPercent > $1.cpuPercent }
                return $0.memoryBytes > $1.memoryBytes
            }
        case .memory:
            results.sort {
                if $0.memoryBytes != $1.memoryBytes { return $0.memoryBytes > $1.memoryBytes }
                return $0.cpuPercent > $1.cpuPercent
            }
        case .cpuTime:
            results.sort {
                if $0.cumulativeCPUTimeSeconds != $1.cumulativeCPUTimeSeconds {
                    return $0.cumulativeCPUTimeSeconds > $1.cumulativeCPUTimeSeconds
                }
                return $0.cpuPercent > $1.cpuPercent
            }
        }

        if limit > 0 && results.count > limit {
            return Array(results.prefix(limit))
        }
        return results
    }
}
