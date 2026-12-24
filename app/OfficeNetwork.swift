// Is this Mac at the office, where Check Point must not be logged in to?
//
// A Mac that belongs to a company domain can find out by itself: at the office the
// network's own DNS servers know the company's login servers (domain controllers), at
// home they do not. The question goes to the servers of Wi-Fi and cable only, never to
// a VPN's. When no server answers, the user is asked, once per network. The user's
// choice for a network always wins. No location permission; nothing leaves the Mac but
// that DNS question. tests/run-tests.sh compiles this file on its own.

import Foundation
import SystemConfiguration
import dnssd

enum Place: String { case office, outside, unsure }

enum OfficeNetwork {
    enum Answer { case yes, no, silent }

    private static let offKey = "checkPointOffNetworks", onKey = "checkPointOnNetworks"

    // MARK: rules

    static func decide(_ networks: [String], off: [String], on: [String], company: Bool, answers: [Answer]) -> Place {
        if networks.contains(where: off.contains) { return .office }
        if networks.contains(where: on.contains) { return .outside }
        guard company, !networks.isEmpty else { return .outside }   // nothing to go by: log in, as the user set up
        if answers.contains(.yes) { return .office }
        return answers.contains(.no) ? .outside : .unsure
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

    // the server name in an SRV record (after priority, weight and port); a provider that
    // answers every unknown name with its own server must not look like the office
    static func isCompanyServer(_ srv: [UInt8], domain: String) -> Bool {
        var labels: [String] = [], i = 6
        while i < srv.count, srv[i] > 0 {
            let end = i + 1 + Int(srv[i])
            guard end <= srv.count else { return false }
            labels.append(String(decoding: srv[(i + 1)..<end], as: UTF8.self).lowercased())
            i = end
        }
        return labels.joined(separator: ".").hasSuffix("." + domain.lowercased())
    }

    // MARK: this Mac

    private static let store = SCDynamicStoreCreate(nil, "VPN Auto Login" as CFString, nil, nil)

    // Wi-Fi and cable can be on at the same time. VPN tunnels are not "en" interfaces.
    static func current() -> (ids: [String], interfaces: [String]) {
        guard let store = store,
              let keys = SCDynamicStoreCopyKeyList(store, "State:/Network/Service/[^/]+/IPv4" as CFString) as? [String] else { return ([], []) }
        var ids: [String] = [], interfaces: [String] = []
        for k in keys.sorted() {
            guard let v4 = SCDynamicStoreCopyValue(store, k as CFString) as? [String: Any],
                  let name = v4["InterfaceName"] as? String else { continue }
            let dns = SCDynamicStoreCopyValue(store, (k.dropLast(4) + "DNS") as CFString) as? [String: Any]
            guard let id = id(interface: name, domain: dns?["DomainName"] as? String,
                              routerMAC: v4["ARPResolvedHardwareAddress"] as? String) else { continue }
            if !ids.contains(id) { ids.append(id) }
            if !interfaces.contains(name) { interfaces.append(name) }
        }
        return (ids, interfaces)
    }

    // the company domain this Mac was joined to, if any
    static var companyDomain: String? {
        guard let store = store, let ad = SCDynamicStoreCopyValue(store, "com.apple.opendirectoryd.ActiveDirectory" as CFString) as? [String: Any],
              let d = ad["DomainNameDns"] as? String, d.contains(".") else { return nil }
        return d
    }

    private final class Reply { var answer: Answer?; let domain: String; init(_ d: String) { domain = d } }

    // asks one interface's DNS servers for the company's domain controllers; blocks up to `wait`
    static func ask(_ domain: String, on interface: String, wait: TimeInterval = 8) -> Answer {
        let index = if_nametoindex(interface)
        guard index != 0 else { return .silent }
        let reply = Reply(domain)
        var ref: DNSServiceRef?
        let error = DNSServiceQueryRecord(&ref, DNSServiceFlags(kDNSServiceFlagsReturnIntermediates), index,
                                          "_ldap._tcp.dc._msdcs.\(domain).", UInt16(kDNSServiceType_SRV), UInt16(kDNSServiceClass_IN),
                                          { _, _, _, error, _, _, _, length, data, _, context in
            let reply = Unmanaged<Reply>.fromOpaque(context!).takeUnretainedValue()
            if error == kDNSServiceErr_NoError, let data = data {
                let srv = [UInt8](UnsafeRawBufferPointer(start: data, count: Int(length)))
                if OfficeNetwork.isCompanyServer(srv, domain: reply.domain) { reply.answer = .yes }
                else if reply.answer == nil { reply.answer = .no }
            } else if error == kDNSServiceErr_NoSuchRecord || error == kDNSServiceErr_NoSuchName, reply.answer == nil {
                reply.answer = .no
            }
        }, Unmanaged.passUnretained(reply).toOpaque())
        guard error == kDNSServiceErr_NoError, let service = ref else { return .silent }
        defer { DNSServiceRefDeallocate(service) }
        let end = Date().addingTimeInterval(wait)
        while reply.answer == nil, end.timeIntervalSinceNow > 0 {
            var p = pollfd(fd: DNSServiceRefSockFD(service), events: Int16(POLLIN), revents: 0)
            let n = poll(&p, 1, Int32(max(1, end.timeIntervalSinceNow * 1000)))
            if n < 0 && errno == EINTR { continue }
            guard n > 0, DNSServiceProcessResult(service) == kDNSServiceErr_NoError else { break }
        }
        return reply.answer ?? .silent
    }

    // MARK: the answer for the network in use (main thread only)

    private static var last: (ids: [String], place: Place, at: Date)?
    private static var asking = false
    private static var silentSince: Date?

    // for the menu: the last answer for this network, however old; nil = not known yet
    static var place: Place? {
        let ids = current().ids
        return last?.ids == ids ? last?.place : nil
    }

    // for a login: nil while the answer is being fetched
    static var freshPlace: Place? {
        guard let l = last, l.ids == current().ids, abs(l.at.timeIntervalSinceNow) < 60 else { check(); return nil }
        // just after joining a network its DNS may not answer yet; that is no reason to ask the user
        if l.place == .unsure, let s = silentSince, abs(s.timeIntervalSinceNow) < 20 { check(); return nil }
        return l.place
    }

    static func check(_ done: ((Place) -> Void)? = nil) {
        guard !asking else { return }
        asking = true
        let (ids, interfaces) = current()
        let off = saved(offKey), on = saved(onKey), domain = companyDomain
        let marked = ids.contains { off.contains($0) || on.contains($0) }
        DispatchQueue.global(qos: .userInitiated).async {
            var answers = [Answer](repeating: .silent, count: interfaces.count)
            if let domain = domain, !marked {
                let lock = NSLock()
                DispatchQueue.concurrentPerform(iterations: interfaces.count) { i in
                    let a = ask(domain, on: interfaces[i])
                    lock.lock(); answers[i] = a; lock.unlock()
                }
            }
            var place = decide(ids, off: off, on: on, company: domain != nil, answers: answers)
            DispatchQueue.main.async {
                asking = false
                // silence does not undo what the same network answered before
                if place == .unsure, let l = last, l.ids == ids { place = l.place }
                if place != .unsure { silentSince = nil } else if silentSince == nil || last?.ids != ids { silentSince = Date() }
                last = (ids, place, Date())
                done?(place)
            }
        }
    }

    // The user's word for this network; false when there is no network to recognize
    static func mark(_ office: Bool) -> Bool {
        let ids = current().ids
        guard !ids.isEmpty else { return false }
        for (key, add) in [(offKey, office), (onKey, !office)] {
            let rest = saved(key).filter { !ids.contains($0) }
            UserDefaults.standard.set(add ? rest + ids : rest, forKey: key)
        }
        last = (ids, office ? .office : .outside, Date())
        return true
    }

    private static func saved(_ key: String) -> [String] { UserDefaults.standard.stringArray(forKey: key) ?? [] }
}
