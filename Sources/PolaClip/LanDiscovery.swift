import Darwin
import Foundation

/// Bonjour service type for PolaClip hosts on the local network.
enum LanBonjour {
    static let serviceType = "_polaclip._tcp."
    static let domain = "local."

    /// §9.6 TXT: `v=3`, `rt` (daily group tag, unlinkable for outsiders);
    /// while the pairing window is open also `pair=1` and `n=<host name>`.
    /// The name is display-only; security comes from the §7 SAS.
    static func txtRecord(rt: String, pairOpen: Bool, name: String) -> [String: Data] {
        var d: [String: Data] = ["v": Data("3".utf8), "rt": Data(rt.utf8)]
        if pairOpen { d["pair"] = Data("1".utf8); d["n"] = Data(String(name.prefix(64)).utf8) }
        return d
    }

    static func parseTXT(_ data: Data?) -> (name: String?, rt: String?, pairOpen: Bool, v3: Bool) {
        guard let data else { return (nil, nil, false, false) }
        let dict = NetService.dictionary(fromTXTRecord: data)
        let str = { (k: String) in dict[k].flatMap { String(data: $0, encoding: .utf8) } }
        return (str("n"), str("rt"), str("pair") == "1", str("v") == "3")
    }
}

/// A PolaClip host found on the LAN.
struct LanHost: Identifiable, Equatable, Hashable {
    let id: String          // Bonjour service name, unique on the network
    var name: String
    var rt: String?
    var pairOpen = false
    var hostName: String?   // e.g. "Xins-MacBook-Pro.local."
    var port: Int
    var ipv4: [String]

    var label: String { L10n.fmt("%@ · 局域网直连", String(describing: name)) }

    /// Where to reach it: IPv4 addresses first, then the `.local` name.
    var baseURLs: [String] {
        guard port > 0 else { return [] }
        var out = ipv4.map { "http://\($0):\(port)" }
        if let h = hostName?.trimmingCharacters(in: CharacterSet(charactersIn: ".")), !h.isEmpty {
            out.append("http://\(h):\(port)")
        }
        return out
    }
}

/// Publishes this Mac's embedded hub as `_polaclip._tcp.` while host mode runs.
final class LanAdvertiser: NSObject, NetServiceDelegate {
    private let service: NetService

    private let name: String

    init(name: String, rt: String, pairOpen: Bool, port: Int) {
        self.name = name
        service = NetService(domain: LanBonjour.domain, type: LanBonjour.serviceType, name: name, port: Int32(clamping: port))
        super.init()
        service.setTXTRecord(NetService.data(fromTXTRecord: LanBonjour.txtRecord(rt: rt, pairOpen: pairOpen, name: name)))
        service.delegate = self
    }

    func update(rt: String, pairOpen: Bool) {
        service.setTXTRecord(NetService.data(fromTXTRecord: LanBonjour.txtRecord(rt: rt, pairOpen: pairOpen, name: name)))
    }

    func start() {
        service.schedule(in: .main, forMode: .common)
        service.publish()
    }

    func stop() {
        service.stop()
        service.remove(from: .main, forMode: .common)
    }

    func netService(_ sender: NetService, didNotPublish errorDict: [String: NSNumber]) {
        log.error("Bonjour publish failed: \(errorDict.description, privacy: .public)")
    }
}

/// Browses `_polaclip._tcp.` and resolves each host to IPv4 + `.local` name.
/// Everything runs on the main run loop.
final class LanDiscovery: NSObject, ObservableObject, NetServiceBrowserDelegate, NetServiceDelegate {
    @Published private(set) var hosts: [LanHost] = []
    @Published private(set) var isBrowsing = false
    /// This Mac's own mDNS tag, so it never lists itself.
    var ownTag: String = ""

    private var browser: NetServiceBrowser?
    private var pending: [String: NetService] = [:]
    private var found: [String: LanHost] = [:]

    func start() {
        guard browser == nil else { return }
        let b = NetServiceBrowser()
        b.delegate = self
        b.schedule(in: .main, forMode: .common)
        b.searchForServices(ofType: LanBonjour.serviceType, inDomain: LanBonjour.domain)
        browser = b
        isBrowsing = true
    }

    func stop() {
        browser?.stop()
        browser = nil
        for s in pending.values { s.stop() }
        pending.removeAll()
        found.removeAll()
        hosts = []
        isBrowsing = false
    }

    private func publish() {
        hosts = found.values
            .filter { ownTag.isEmpty || $0.rt != ownTag }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    // MARK: NetServiceBrowserDelegate

    func netServiceBrowser(_ browser: NetServiceBrowser, didFind service: NetService, moreComing: Bool) {
        pending[service.name] = service
        service.delegate = self
        service.schedule(in: .main, forMode: .common)
        service.resolve(withTimeout: 5)
    }

    func netServiceBrowser(_ browser: NetServiceBrowser, didRemove service: NetService, moreComing: Bool) {
        pending.removeValue(forKey: service.name)?.stop()
        found.removeValue(forKey: service.name)
        if !moreComing { publish() }
    }

    func netServiceBrowserDidStopSearch(_ browser: NetServiceBrowser) {
        isBrowsing = false
    }

    func netServiceBrowser(_ browser: NetServiceBrowser, didNotSearch errorDict: [String: NSNumber]) {
        log.error("Bonjour browse failed: \(errorDict.description, privacy: .public)")
        isBrowsing = false
    }

    // MARK: NetServiceDelegate

    func netServiceDidResolveAddress(_ sender: NetService) {
        let txt = LanBonjour.parseTXT(sender.txtRecordData())
        guard txt.v3 else { return }   // v1/v2 hosts are not shown (§15)
        let host = LanHost(id: sender.name, name: txt.name ?? sender.name, rt: txt.rt, pairOpen: txt.pairOpen,
                           hostName: sender.hostName, port: sender.port,
                           ipv4: Self.ipv4Strings(sender.addresses ?? []))
        found[sender.name] = host
        publish()
    }

    func netService(_ sender: NetService, didNotResolve errorDict: [String: NSNumber]) {
        pending.removeValue(forKey: sender.name)
    }

    func netService(_ sender: NetService, didUpdateTXTRecord data: Data) {
        guard var host = found[sender.name] else { return }
        let txt = LanBonjour.parseTXT(data)
        if let n = txt.name { host.name = n }
        host.rt = txt.rt
        host.pairOpen = txt.pairOpen
        found[sender.name] = host
        publish()
    }

    /// IPv4 strings out of `sockaddr` blobs (IPv6 is skipped: the `.local`
    /// name covers it without scope-id headaches).
    static func ipv4Strings(_ addresses: [Data]) -> [String] {
        var out: [String] = []
        for data in addresses {
            data.withUnsafeBytes { raw in
                guard let base = raw.baseAddress, raw.count >= MemoryLayout<sockaddr_in>.size else { return }
                let sa = base.assumingMemoryBound(to: sockaddr.self)
                guard sa.pointee.sa_family == sa_family_t(AF_INET) else { return }
                var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                if getnameinfo(sa, socklen_t(data.count), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 {
                    let ip = String(cString: host)
                    if !out.contains(ip) { out.append(ip) }
                }
            }
        }
        return out
    }
}
