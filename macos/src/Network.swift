import Foundation
import SystemConfiguration

struct Nic {
    var mac: String, name: String, ip: String, wired: Bool, up: Bool

    var json: [String: Any] { ["mac": mac, "name": name, "ip": ip, "wired": wired, "up": up] }
}

func networkAdapters() -> [Nic] {
    var addresses: [String: String] = [:], running = Set<String>()
    var list: UnsafeMutablePointer<ifaddrs>?
    if getifaddrs(&list) == 0 {
        defer { freeifaddrs(list) }
        var next = list
        while let i = next {
            defer { next = i.pointee.ifa_next }
            let name = String(cString: i.pointee.ifa_name)
            if i.pointee.ifa_flags & UInt32(IFF_RUNNING) != 0 { running.insert(name) }
            guard let a = i.pointee.ifa_addr, a.pointee.sa_family == sa_family_t(AF_INET), addresses[name] == nil else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            if getnameinfo(a, socklen_t(a.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 { addresses[name] = String(cString: host) }
        }
    }
    let global = SCDynamicStoreCopyValue(nil, "State:/Network/Global/IPv4" as CFString) as? [String: Any]
    let primary = global?["PrimaryInterface"] as? String

    var found: [(nic: Nic, rank: Int)] = []
    for i in (SCNetworkInterfaceCopyAll() as? [SCNetworkInterface]) ?? [] {
        guard let bsd = SCNetworkInterfaceGetBSDName(i) as String?, let mac = SCNetworkInterfaceGetHardwareAddressString(i) as String?,
              let type = SCNetworkInterfaceGetInterfaceType(i) else { continue }
        let wifi = CFEqual(type, kSCNetworkInterfaceTypeIEEE80211)
        guard wifi || CFEqual(type, kSCNetworkInterfaceTypeEthernet) else { continue }
        let ip = addresses[bsd] ?? ""
        let name = (SCNetworkInterfaceGetLocalizedDisplayName(i) as String?) ?? bsd
        let nic = Nic(mac: mac.uppercased(), name: name, ip: ip, wired: !wifi, up: !ip.isEmpty && running.contains(bsd))
        found.append((nic, (bsd == primary ? 4 : 0) + (nic.wired ? 2 : 0) + (ip.isEmpty ? 0 : 3)))
    }
    return found.enumerated().sorted { ($0.element.rank, -$0.offset) > ($1.element.rank, -$1.offset) }.map { $0.element.nic }
}
