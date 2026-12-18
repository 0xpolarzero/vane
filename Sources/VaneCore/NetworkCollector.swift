import CoreWLAN
import CVaneTelemetry
import Darwin
import Foundation
import SystemConfiguration

/// Zero-leak network telemetry collector using `getifaddrs` + cached `SCDynamicStore`
/// and lazy panel-only `CoreWLAN` queries.
internal final class NetworkCollector {
    private struct InterfaceCounters {
        var prevInBytes: UInt32
        var prevOutBytes: UInt32
    }

    private var dynamicStore: SCDynamicStore?
    private var interfaceKindCache: [String: NetworkInterfaceKind] = [:]
    private var hasBuiltInterfaceKindCache = false

    // Lazy CoreWLAN client — NEVER initialized unless `.networkDetails` is requested!
    // Throttled to ~5s to avoid blocking synchronous `airportd` XPC on every 1 Hz tick.
    private static let wifiDetailsThrottleNs: UInt64 = 4_800_000_000
    private var wifiClient: CWWiFiClient?
    private var cachedWiFiInterfaceName: String?
    private var cachedWiFiInterface: CWInterface?
    private var lastWiFiDetailsSampleNs: UInt64 = 0
    private var lastWiFiDetailsInterface: String = ""

    private var prevCounters: [String: InterfaceCounters] = [:]
    private var prevTimestampNs: UInt64 = 0
    private var sessionDownloadBytes: UInt64 = 0
    private var sessionUploadBytes: UInt64 = 0
    private var hasBaseline = false

    func resetDeltas() {
        prevCounters.removeAll(keepingCapacity: true)
        prevTimestampNs = 0
        hasBaseline = false
        lastWiFiDetailsSampleNs = 0
    }

    func sample(includeDetails: Bool, previousSnapshot: NetworkSnapshot) -> NetworkSnapshot {
        ensureSystemConfigurationCaches()

        let nowNs = vane_monotonic_time_ns()
        let primaryFromSC = readPrimaryInterfaceFromSC()

        var ifaddrsPtr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddrsPtr) == 0, let firstAddr = ifaddrsPtr else {
            return previousSnapshot
        }
        defer { freeifaddrs(ifaddrsPtr) }

        var ipv4ByInterface: [String: String] = [:]
        var activeVPN: String?
        var fallbackPrimary: String?
        var currentLinkCounters: [String: (ibytes: UInt32, obytes: UInt32)] = [:]

        var cursor: UnsafeMutablePointer<ifaddrs>? = firstAddr
        while let ifa = cursor?.pointee {
            defer { cursor = ifa.ifa_next }

            let flags = Int32(ifa.ifa_flags)
            let isUp = (flags & IFF_UP) != 0
            let isRunning = (flags & IFF_RUNNING) != 0
            let isLoopback = (flags & IFF_LOOPBACK) != 0
            guard isUp && isRunning && !isLoopback else { continue }
            guard let namePtr = ifa.ifa_name else { continue }

            let name = String(cString: namePtr)
            guard let addr = ifa.ifa_addr else { continue }
            let family = Int32(addr.pointee.sa_family)

            if family == AF_INET {
                var hostBuf = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                let res = getnameinfo(
                    addr,
                    socklen_t(addr.pointee.sa_len),
                    &hostBuf,
                    socklen_t(hostBuf.count),
                    nil,
                    0,
                    NI_NUMERICHOST
                )
                if res == 0 {
                    let ip = hostBuf.withUnsafeBufferPointer { buf -> String in
                        let utf8 = buf.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }
                        return String(decoding: utf8, as: UTF8.self)
                    }
                    // Ignore link-local 169.254.x.x addresses
                    if !ip.isEmpty && !ip.hasPrefix("169.254.") && !ip.hasPrefix("127.") {
                        ipv4ByInterface[name] = ip
                        if name.hasPrefix("utun") || name.hasPrefix("ipsec") || name.hasPrefix("ppp") {
                            if activeVPN == nil {
                                activeVPN = name
                            }
                        } else if name.hasPrefix("en") && fallbackPrimary == nil {
                            fallbackPrimary = name
                        }
                    }
                }
            } else if family == AF_LINK, let dataPtr = ifa.ifa_data {
                // Count physical interfaces (`en*`) so VPN tunnels layered over `en0` are not double-counted.
                if name.hasPrefix("en") {
                    let data = dataPtr.assumingMemoryBound(to: if_data.self).pointee
                    currentLinkCounters[name] = (ibytes: data.ifi_ibytes, obytes: data.ifi_obytes)
                }
            }
        }

        let primary = primaryFromSC ?? fallbackPrimary ?? ""
        let localIP = primary.isEmpty ? nil : ipv4ByInterface[primary]
        let isConnected = !primary.isEmpty && localIP != nil
        let kind = resolveInterfaceKind(primary)

        // Compute wrap-safe byte deltas (struct if_data uses 32-bit ifi_ibytes/ifi_obytes on macOS).
        var deltaIn: UInt64 = 0
        var deltaOut: UInt64 = 0
        var downBps: Double = 0
        var upBps: Double = 0

        if hasBaseline && nowNs > prevTimestampNs {
            let dtSec = Double(nowNs - prevTimestampNs) / 1_000_000_000.0
            if dtSec > 0.05 {
                for (ifName, curr) in currentLinkCounters {
                    if let prev = prevCounters[ifName] {
                        deltaIn &+= wrapSafeDelta32(current: curr.ibytes, previous: prev.prevInBytes)
                        deltaOut &+= wrapSafeDelta32(current: curr.obytes, previous: prev.prevOutBytes)
                    }
                }
                downBps = Double(deltaIn) / dtSec
                upBps = Double(deltaOut) / dtSec
                sessionDownloadBytes &+= deltaIn
                sessionUploadBytes &+= deltaOut
            }
        }

        // Update baseline counters in place.
        for (ifName, curr) in currentLinkCounters {
            prevCounters[ifName] = InterfaceCounters(prevInBytes: curr.ibytes, prevOutBytes: curr.obytes)
        }
        prevTimestampNs = nowNs
        hasBaseline = true

        // Optional Wi-Fi radio details ONLY when `.networkDetails` is requested (throttled to ~5s).
        var wifiSSID = previousSnapshot.wifiSSID
        var wifiRSSI = previousSnapshot.wifiRSSI
        var wifiNoise = previousSnapshot.wifiNoise
        var wifiLinkSpeed = previousSnapshot.wifiLinkSpeedMbps

        if includeDetails {
            if kind == .wifi && !primary.isEmpty {
                let interfaceChanged = (primary != lastWiFiDetailsInterface)
                let dueForRefresh = lastWiFiDetailsSampleNs == 0 ||
                    interfaceChanged ||
                    (nowNs > lastWiFiDetailsSampleNs && (nowNs - lastWiFiDetailsSampleNs) >= Self.wifiDetailsThrottleNs)
                if dueForRefresh {
                    let details = readWiFiDetails(interfaceName: primary)
                    wifiSSID = details.ssid
                    wifiRSSI = details.rssi
                    wifiNoise = details.noise
                    wifiLinkSpeed = details.linkSpeedMbps
                    lastWiFiDetailsSampleNs = nowNs
                    lastWiFiDetailsInterface = primary
                }
            } else {
                wifiSSID = nil
                wifiRSSI = nil
                wifiNoise = nil
                wifiLinkSpeed = nil
                lastWiFiDetailsSampleNs = 0
                lastWiFiDetailsInterface = ""
            }
        }

        return NetworkSnapshot(
            primaryInterface: primary,
            interfaceKind: kind,
            isConnected: isConnected,
            localIPAddress: localIP,
            activeVPNInterface: activeVPN,
            downloadBytesPerSecond: downBps,
            uploadBytesPerSecond: upBps,
            sessionDownloadBytes: sessionDownloadBytes,
            sessionUploadBytes: sessionUploadBytes,
            wifiSSID: wifiSSID,
            wifiRSSI: wifiRSSI,
            wifiNoise: wifiNoise,
            wifiLinkSpeedMbps: wifiLinkSpeed
        )
    }

    private func wrapSafeDelta32(current: UInt32, previous: UInt32) -> UInt64 {
        if current >= previous {
            return UInt64(current - previous)
        }
        return (UInt64(UInt32.max) - UInt64(previous)) &+ UInt64(current) &+ 1
    }

    private func ensureSystemConfigurationCaches() {
        if dynamicStore == nil {
            dynamicStore = SCDynamicStoreCreate(nil, "com.vane.monitor.network" as CFString, nil, nil)
        }
        if !hasBuiltInterfaceKindCache {
            rebuildInterfaceKindCache()
            hasBuiltInterfaceKindCache = true
        }
    }

    private func rebuildInterfaceKindCache() {
        guard let interfaces = SCNetworkInterfaceCopyAll() as? [SCNetworkInterface] else { return }
        for iface in interfaces {
            guard let bsdName = SCNetworkInterfaceGetBSDName(iface) as String? else { continue }
            let type = SCNetworkInterfaceGetInterfaceType(iface)
            if type == kSCNetworkInterfaceTypeIEEE80211 {
                interfaceKindCache[bsdName] = .wifi
            } else if type == kSCNetworkInterfaceTypeEthernet {
                interfaceKindCache[bsdName] = .ethernet
            } else if bsdName.hasPrefix("bridge") {
                interfaceKindCache[bsdName] = .bridge
            } else {
                interfaceKindCache[bsdName] = .other
            }
        }
    }

    private func resolveInterfaceKind(_ bsdName: String) -> NetworkInterfaceKind {
        guard !bsdName.isEmpty else { return .other }
        if let cached = interfaceKindCache[bsdName] {
            return cached
        }
        rebuildInterfaceKindCache()
        if let cached = interfaceKindCache[bsdName] {
            return cached
        }
        if bsdName.hasPrefix("bridge") { return .bridge }
        if bsdName.hasPrefix("pdp_ip") { return .cellular }
        return .other
    }

    private func readPrimaryInterfaceFromSC() -> String? {
        guard let store = dynamicStore else { return nil }
        if let dict = SCDynamicStoreCopyValue(store, "State:/Network/Global/IPv4" as CFString) as? [String: Any],
           let primary = dict["PrimaryInterface"] as? String,
           !primary.isEmpty {
            return primary
        }
        if let dict = SCDynamicStoreCopyValue(store, "State:/Network/Global/IPv6" as CFString) as? [String: Any],
           let primary = dict["PrimaryInterface"] as? String,
           !primary.isEmpty {
            return primary
        }
        return nil
    }

    private struct WiFiDetails {
        let ssid: String?
        let rssi: Int?
        let noise: Int?
        let linkSpeedMbps: Double?
    }

    private func readWiFiDetails(interfaceName: String) -> WiFiDetails {
        if wifiClient == nil {
            wifiClient = CWWiFiClient.shared()
        }
        if cachedWiFiInterfaceName != interfaceName || cachedWiFiInterface == nil {
            cachedWiFiInterface = wifiClient?.interface(withName: interfaceName) ?? wifiClient?.interface()
            cachedWiFiInterfaceName = interfaceName
        }
        guard let iface = cachedWiFiInterface else {
            return WiFiDetails(ssid: nil, rssi: nil, noise: nil, linkSpeedMbps: nil)
        }

        let rssiRaw = iface.rssiValue()
        let noiseRaw = iface.noiseMeasurement()
        let txRate = iface.transmitRate()
        let ssid = iface.ssid()

        return WiFiDetails(
            ssid: ssid,
            rssi: rssiRaw != 0 ? rssiRaw : nil,
            noise: noiseRaw != 0 ? noiseRaw : nil,
            linkSpeedMbps: txRate > 0 ? txRate : nil
        )
    }
}
