// Networks where Check Point must not be logged in to (the office). The user marks
// the network they are on; it is recognized by the company domain the network hands
// out, or by its router's hardware address. No location permission, nothing leaves
// the Mac. tests/run-tests.sh compiles this file on its own.

import Foundation
import SystemConfiguration

enum OfficeNetwork {
    private static let key = "checkPointOffNetworks"

    // One id per connected network (Wi-Fi and cable can be on at the same time).
    // VPN tunnels are not "en" interfaces, so a connected VPN changes nothing here.
    static func current() -> [String] {
        guard let store = SCDynamicStoreCreate(nil, "VPN Auto Login" as CFString, nil, nil),
              let keys = SCDynamicStoreCopyKeyList(store, "State:/Network/Service/[^/]+/IPv4" as CFString) as? [String] else { return [] }
        var ids: [String] = []
        for k in keys.sorted() {
            guard let v4 = SCDynamicStoreCopyValue(store, k as CFString) as? [String: Any] else { continue }
            let dns = SCDynamicStoreCopyValue(store, (k.dropLast(4) + "DNS") as CFString) as? [String: Any]
            if let id = id(interface: v4["InterfaceName"] as? String ?? "", domain: dns?["DomainName"] as? String,
                           routerMAC: v4["ARPResolvedHardwareAddress"] as? String), !ids.contains(id) { ids.append(id) }
        }
        return ids
    }

    // A company domain covers every floor and access point. A bare "home" or "lan" is
    // what many home routers hand out, so it identifies nothing; then the router does.
    static func id(interface: String, domain: String?, routerMAC: String?) -> String? {
        guard interface.hasPrefix("en") else { return nil }
        let d = (domain ?? "").lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        let generic = ["home.arpa", "lan.local", "home.local", "fritz.box"]
        if d.contains("."), !generic.contains(d) { return "domain:" + d }
        guard let mac = routerMAC?.lowercased(), !mac.isEmpty, mac != "00:00:00:00:00:00" else { return nil }
        return "router:" + mac
    }

    static func isOff(_ networks: [String], marked: [String]) -> Bool { networks.contains { marked.contains($0) } }

    static var marked: [String] { UserDefaults.standard.stringArray(forKey: key) ?? [] }
    static var here: Bool { isOff(current(), marked: marked) }

    // false when the Mac is on no network that can be recognized
    static func mark(_ off: Bool) -> Bool {
        let now = current()
        guard !now.isEmpty else { return false }
        let rest = marked.filter { !now.contains($0) }
        UserDefaults.standard.set(off ? rest + now : rest, forKey: key)
        return true
    }
}
