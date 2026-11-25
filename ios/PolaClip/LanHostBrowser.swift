import Foundation
import Network

/// Browses `_polaclip._tcp` (PROTOCOL_V3 §9.6) for owner hosts whose pairing
/// window is open (`v=3`, `pair=1`). The TXT name is display-only — security
/// comes entirely from the §7 SAS the host types.
@MainActor
final class LanHostBrowser: ObservableObject {
    struct Host: Identifiable, Equatable {
        let id: String       // Bonjour service name
        let name: String
        let base: String     // http://<private IP>:<port>
    }

    static let serviceType = "_polaclip._tcp"

    @Published private(set) var hosts: [Host] = []
    @Published private(set) var browsing = false
    private var browser: NWBrowser?
    private var resolving: [String: NWConnection] = [:]

    func start() {
        guard browser == nil else { return }
        let params = NWParameters.tcp
        params.includePeerToPeer = false
        let b = NWBrowser(for: .bonjourWithTXTRecord(type: Self.serviceType, domain: nil), using: params)
        b.browseResultsChangedHandler = { [weak self] results, _ in
            Task { @MainActor in self?.update(results) }
        }
        b.stateUpdateHandler = { [weak self] st in
            Task { @MainActor in
                switch st {
                case .ready: self?.browsing = true
                case .failed, .cancelled: self?.browsing = false
                default: break
                }
            }
        }
        b.start(queue: .main)
        browser = b
    }

    func stop() {
        browser?.cancel()
        browser = nil
        browsing = false
        for c in resolving.values { c.cancel() }
        resolving.removeAll()
    }

    private func update(_ results: Set<NWBrowser.Result>) {
        var open: [String: (String, NWEndpoint)] = [:]
        for r in results {
            guard case .service(let name, _, _, _) = r.endpoint, case .bonjour(let txt) = r.metadata,
                  txt["v"] == "3", txt["pair"] == "1" else { continue }
            open[name] = (String((txt["n"] ?? name).prefix(64)), r.endpoint)
        }
        hosts.removeAll { open[$0.id] == nil }
        for (id, (label, endpoint)) in open where !hosts.contains(where: { $0.id == id }) && resolving[id] == nil {
            resolve(id: id, label: label, endpoint: endpoint)
        }
    }

    /// Resolves the service to a private `http://IP:port` base (§9.2 address rules).
    private func resolve(id: String, label: String, endpoint: NWEndpoint) {
        let params = NWParameters.tcp
        if let ip = params.defaultProtocolStack.internetProtocol as? NWProtocolIP.Options { ip.version = .v4 }
        let c = NWConnection(to: endpoint, using: params)
        resolving[id] = c
        c.stateUpdateHandler = { [weak self, weak c] st in
            Task { @MainActor in
                guard let self, let c else { return }
                switch st {
                case .ready:
                    if case .hostPort(let host, let port) = c.currentPath?.remoteEndpoint,
                       let base = Self.base(host: host, port: port.rawValue), !self.hosts.contains(where: { $0.id == id }) {
                        self.hosts.append(Host(id: id, name: label, base: base))
                    }
                    c.cancel()
                    self.resolving[id] = nil
                case .failed, .cancelled:
                    self.resolving[id] = nil
                default: break
                }
            }
        }
        c.start(queue: .main)
    }

    nonisolated static func base(host: NWEndpoint.Host, port: UInt16) -> String? {
        let h: String
        switch host {
        case .ipv4(let a): h = "\(a)"
        case .name(let n, _): h = n
        default: return nil
        }
        let clean = String(h.split(separator: "%").first ?? "")
        guard V3.lanHostOK(clean.lowercased()) else { return nil }
        return V3.sanitizeLanURL("http://\(clean):\(port)")
    }
}
