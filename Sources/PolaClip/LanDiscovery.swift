import Darwin
import Foundation

/// Bonjour service type for PolaClip hosts on the local network.
enum LanBonjour {
    static let serviceType = "_polaclip._tcp."
    static let domain = "local."

    /// TXT record for a host: display name, host device id and protocol.
    /// The sync token is never in here; pairing goes through the 6-digit PIN.
    static func txtRecord(name: String, hostID: String) -> [String: Data] {
        ["name": Data(name.utf8), "id": Data(hostID.utf8), "v": Data("1".utf8), "proto": Data("3".utf8)]
    }

    static func parseTXT(_ data: Data?) -> (name: String?, hostID: String?) {
        guard let data else { return (nil, nil) }
        let dict = NetService.dictionary(fromTXTRecord: data)
        let name = dict["name"].flatMap { String(data: $0, encoding: .utf8) }
        let id = dict["id"].flatMap { String(data: $0, encoding: .utf8) }
        return (name, id)
    }
}

/// A PolaClip host found on the LAN.
struct LanHost: Identifiable, Equatable, Hashable {
    let id: String          // Bonjour service name, unique on the network
    var name: String
    var hostID: String?
    var hostName: String?   // e.g. "Xins-MacBook-Pro.local."
    var port: Int
    var ipv4: [String]

    var label: String { "\(name) · 局域网直连" }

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

    init(name: String, hostID: String, port: Int) {
        service = NetService(domain: LanBonjour.domain, type: LanBonjour.serviceType, name: name, port: Int32(clamping: port))
        super.init()
        service.setTXTRecord(NetService.data(fromTXTRecord: LanBonjour.txtRecord(name: name, hostID: hostID)))
        service.delegate = self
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
    /// This Mac's device id, so it never lists itself.
    var ownDeviceID: String = ""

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
            .filter { $0.hostID == nil || $0.hostID != ownDeviceID }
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
        let host = LanHost(id: sender.name, name: txt.name ?? sender.name, hostID: txt.hostID,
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
        host.hostID = txt.hostID ?? host.hostID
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
