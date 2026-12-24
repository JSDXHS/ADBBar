import Darwin
import Foundation

public struct NetworkInterfaceIPv4: Equatable, Sendable {
    public let name: String
    public let address: String

    public init(name: String, address: String) {
        self.name = name
        self.address = address
    }
}

public enum LocalNetworkService {
    public static func detectBestHostIPv4(preferredDeviceIP: String? = nil) -> String? {
        selectBestHostIPv4(
            interfaces: listLocalIPv4Interfaces(),
            preferredDeviceIP: preferredDeviceIP
        )
    }

    public static func listLocalIPv4Interfaces() -> [NetworkInterfaceIPv4] {
        var ifaddrPointer: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddrPointer) == 0, let first = ifaddrPointer else {
            return []
        }
        defer { freeifaddrs(first) }

        var results: [NetworkInterfaceIPv4] = []
        var cursor: UnsafeMutablePointer<ifaddrs>? = first
        while let interface = cursor?.pointee {
            cursor = interface.ifa_next

            let flags = Int32(interface.ifa_flags)
            guard (flags & IFF_UP) != 0, (flags & IFF_LOOPBACK) == 0 else { continue }
            guard let addr = interface.ifa_addr, addr.pointee.sa_family == UInt8(AF_INET) else { continue }

            let name = String(cString: interface.ifa_name)
            var hostname = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            let status = getnameinfo(
                addr,
                socklen_t(addr.pointee.sa_len),
                &hostname,
                socklen_t(hostname.count),
                nil,
                0,
                NI_NUMERICHOST
            )
            if status == 0 {
                let ip = String(cString: hostname)
                results.append(NetworkInterfaceIPv4(name: name, address: ip))
            }
        }
        return results
    }

    public static func selectBestHostIPv4(
        interfaces: [NetworkInterfaceIPv4],
        preferredDeviceIP: String? = nil
    ) -> String? {
        let ignoredPrefixes = ["lo", "utun", "awdl", "llw", "bridge", "anpi"]
        let candidates = interfaces.filter { iface in
            if ignoredPrefixes.contains(where: { iface.name.hasPrefix($0) }) {
                return false
            }
            if iface.address.hasPrefix("127.") || iface.address.hasPrefix("169.254.") {
                return false
            }
            return isValidIPv4(iface.address)
        }
        guard !candidates.isEmpty else { return nil }

        let targetSubnet = subnet24Prefix(preferredDeviceIP)

        return candidates.min { lhs, rhs in
            let lScore = scoreInterface(lhs, targetSubnet: targetSubnet)
            let rScore = scoreInterface(rhs, targetSubnet: targetSubnet)
            if lScore != rScore {
                return lScore > rScore
            }
            return lhs.name < rhs.name
        }?.address
    }

    public static func isSameSubnet24(_ lhsIP: String?, _ rhsIP: String?) -> Bool {
        guard let l = subnet24Prefix(lhsIP), let r = subnet24Prefix(rhsIP) else {
            return false
        }
        return l == r
    }

    private static func scoreInterface(_ iface: NetworkInterfaceIPv4, targetSubnet: String?) -> Int {
        var score = 0
        if let targetSubnet, subnet24Prefix(iface.address) == targetSubnet {
            score += 100
        }
        if isPrivateLANIPv4(iface.address) {
            score += 30
        }
        if iface.name == "en0" {
            score += 20
        } else if iface.name == "en1" {
            score += 15
        } else if iface.name.hasPrefix("en") {
            score += 10
        }
        return score
    }

    private static func isValidIPv4(_ ip: String) -> Bool {
        let parts = ip.split(separator: ".")
        guard parts.count == 4 else { return false }
        return parts.allSatisfy { part in
            guard let num = Int(part) else { return false }
            return (0...255).contains(num)
        }
    }

    private static func subnet24Prefix(_ ip: String?) -> String? {
        guard let ip = ip?.trimmingCharacters(in: .whitespacesAndNewlines), isValidIPv4(ip) else {
            return nil
        }
        let parts = ip.split(separator: ".")
        return parts.prefix(3).joined(separator: ".")
    }

    private static func isPrivateLANIPv4(_ ip: String) -> Bool {
        let parts = ip.split(separator: ".").compactMap { Int($0) }
        guard parts.count == 4 else { return false }
        if parts[0] == 10 { return true }
        if parts[0] == 192 && parts[1] == 168 { return true }
        if parts[0] == 172 && (16...31).contains(parts[1]) { return true }
        return false
    }
}
