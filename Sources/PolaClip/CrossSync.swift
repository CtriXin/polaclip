import AppKit
import CoreImage
import CryptoKit
import Darwin
import Foundation
import Network
import Security

/// Cross-device clipboard sync (SSE + REST, no dependencies), ported from
/// Clipline and evolved for PolaClip:
/// - its own preferences, device id and keychain token (`io.github.ctrixin.polaclip`);
/// - host mode on port 8766 by default, so it never collides with Clipline's 8765;
/// - optional `target_device` / `target_device_id` for sending to one device;
/// - one-time codes (`kind == "otp"` or a `ttl_seconds` field) that go straight
///   to the clipboard and never into history.
/// It still talks the same protocol, so it can share a `clip-hub` with Clipline.
@MainActor
final class CrossSync: ObservableObject {
    static let shared = CrossSync()

    enum ConnectionState: Equatable {
        case disabled, connecting, connected
        case error(String)

        var label: String {
            switch self {
            case .disabled: return "未开启"
            case .connecting: return "连接中…"
            case .connected: return "已连接"
            case .error(let msg): return msg
            }
        }
    }

    struct RemoteDevice: Codable, Equatable, Identifiable, Hashable {
        let deviceID: String?
        let name: String
        let platform: String
        let connected_at: String?
        var id: String { (deviceID?.isEmpty == false ? deviceID! : name) }

        enum CodingKeys: String, CodingKey {
            case deviceID = "id"
            case name, platform, connected_at
        }

        var sourcePlatform: SourcePlatform { SourcePlatform(platform: platform, deviceName: name) }
    }

    struct ClipEvent: Codable {
        let id: Int64
        let kind: String
        let text: String?
        let mime: String?
        let data_base64: String?
        let hash: String
        let device: String
        let device_id: String?
        let platform: String?
        let target_device: String?
        let target_device_id: String?
        let ttl_seconds: Double?
        let ephemeral: Bool?
    }

    private struct ReadyPayload: Codable {
        let clients: Int?
        let devices: [RemoteDevice]?
        let latest_id: Int64?
    }

    struct PushPayload: Codable {
        let kind: String
        let text: String?
        let mime: String?
        let data_base64: String?
        let device: String
        let device_id: String
        let platform: String
        let target_device: String?
        let target_device_id: String?
    }

    private struct PairPayload: Codable {
        let hub: String
        let token: String
    }

    struct Outbound {
        let kind: String
        let raw: Data
        let target: RemoteDevice?
    }

    // MARK: Persisted settings

    private enum Keys {
        static let enabled = "sync.enabled"
        static let hostMode = "sync.hostMode"
        static let hostPort = "sync.hostPort"
        static let hubURL = "sync.hubURL"
        static let deviceName = "sync.deviceName"
        static let deviceId = "sync.deviceId"
        static let lastWorkingHub = "sync.lastWorkingHub"
        static let syncImages = "sync.syncImages"
    }

    private let ud = AppIdentity.defaults

    @Published var isEnabled: Bool {
        didSet {
            ud.set(isEnabled, forKey: Keys.enabled)
            guard !suppressAutoRestart else { return }
            if isEnabled { restart() } else { stop() }
        }
    }

    @Published var hostMode: Bool {
        didSet {
            ud.set(hostMode, forKey: Keys.hostMode)
            if hostMode && token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                token = Self.randomToken()
            }
            if isEnabled && !suppressAutoRestart { restart() }
        }
    }

    @Published var hostPort: Int {
        didSet { ud.set(hostPort, forKey: Keys.hostPort) }
    }

    /// Comma-separated fallbacks, e.g. "http://100.x.y.z:8765,https://example.com/clipsync".
    @Published var hubURL: String {
        didSet { ud.set(hubURL, forKey: Keys.hubURL) }
    }

    @Published var token: String {
        didSet { TokenStore.save(token) }
    }

    @Published var deviceName: String {
        didSet { ud.set(deviceName, forKey: Keys.deviceName) }
    }

    @Published var syncImages: Bool {
        didSet { ud.set(syncImages, forKey: Keys.syncImages) }
    }

    @Published private(set) var state: ConnectionState = .disabled
    @Published private(set) var onlineDevices: [RemoteDevice] = []
    @Published private(set) var activeHubURL: String = ""
    /// Whether the connected hub forwards `target_device_id` itself. Older
    /// hubs broadcast every clip; receivers still drop what is not for them.
    @Published private(set) var hubSupportsTargets = false

    /// A remote text or image that passed routing; the app puts it in the drawer.
    var onRemoteText: ((String, ClipSender) -> Void)?
    var onRemoteImage: ((Data, ClipSender) -> Void)?
    /// A one-time code: clipboard + toast, never history.
    var onOTP: ((String, TimeInterval, ClipSender) -> Void)?
    var blockedDeviceIDs: () -> Set<String> = { [] }

    private var sseTask: Task<Void, Never>?
    private var localHub: LocalSyncHub?
    private var wakeObserver: Any?
    private var pathMonitor: NWPathMonitor?
    private var lastPathSignature: String?
    private var networkDebounceWork: DispatchWorkItem?
    private var suppressAutoRestart = false
    private let maxBytes = 10 * 1024 * 1024
    private var recentHashes: [String: Date] = [:]
    let deviceID: String
    private var lastWorkingHub: String = ""
    private var lastClipID: Int64 = 0
    private var pendingOutbound: [Outbound] = []
    private var diagLogs: [String] = []

    private init() {
        let defaultName = Host.current().localizedName ?? ProcessInfo.processInfo.hostName
        let savedID = ud.string(forKey: Keys.deviceId) ?? ""
        if savedID.isEmpty {
            let newID = UUID().uuidString.lowercased()
            ud.set(newID, forKey: Keys.deviceId)
            deviceID = newID
        } else {
            deviceID = savedID
        }
        lastWorkingHub = ud.string(forKey: Keys.lastWorkingHub) ?? ""
        let savedPort = ud.integer(forKey: Keys.hostPort)
        let savedDevice = ud.string(forKey: Keys.deviceName) ?? ""

        isEnabled = ud.bool(forKey: Keys.enabled)
        hostMode = ud.bool(forKey: Keys.hostMode)
        hostPort = savedPort > 0 ? savedPort : AppIdentity.defaultHostPort
        hubURL = ud.string(forKey: Keys.hubURL) ?? ""
        token = TokenStore.load()
        deviceName = savedDevice.isEmpty ? defaultName : savedDevice
        syncImages = ud.object(forKey: Keys.syncImages) == nil ? true : ud.bool(forKey: Keys.syncImages)

        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.isEnabled else { return }
                self.logDiag("system wake -> reconnect")
                self.restart()
            }
        }

        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self] path in
            let sig = "\(path.status)-\(path.availableInterfaces.map { $0.name }.joined(separator: ","))"
            DispatchQueue.main.async {
                guard let self else { return }
                let prev = self.lastPathSignature
                self.lastPathSignature = sig
                guard prev != nil, prev != sig, self.isEnabled, path.status == .satisfied else { return }
                self.networkDebounceWork?.cancel()
                let work = DispatchWorkItem { [weak self] in
                    guard let self, self.isEnabled else { return }
                    self.logDiag("network path changed (\(sig)) -> reconnect")
                    self.restart()
                }
                self.networkDebounceWork = work
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.8, execute: work)
            }
        }
        monitor.start(queue: DispatchQueue(label: "io.github.ctrixin.polaclip.netmon"))
        pathMonitor = monitor
    }

    func logDiag(_ message: String) {
        let ts = ISO8601DateFormatter().string(from: Date())
        diagLogs.append("[\(ts)] \(message)")
        if diagLogs.count > 40 { diagLogs.removeFirst(diagLogs.count - 40) }
    }

    func diagnosticReport() -> String {
        let header = [
            "PolaClip macOS \(AppIdentity.version)",
            "device=\(deviceName) id=\(deviceID.prefix(8))",
            "enabled=\(isEnabled) hostMode=\(hostMode) port=\(hostPort) state=\(state.label)",
            "activeHub=\(activeHubURL.isEmpty ? "-" : activeHubURL) targets=\(hubSupportsTargets)",
            "candidates=\(candidateURLs().joined(separator: ","))",
            "online=\(onlineDevices.map { "\($0.name)(\($0.platform))" }.joined(separator: ", "))",
            "lastClipID=\(lastClipID) pendingOutbound=\(pendingOutbound.count)",
            "--- recent logs ---"
        ]
        return (header + diagLogs).joined(separator: "\n")
    }

    /// Devices other than this Mac, for the drawer's ports bar.
    var otherDevices: [RemoteDevice] {
        onlineDevices.filter { dev in
            if let id = dev.deviceID, !id.isEmpty { return id != deviceID }
            return dev.name != deviceName
        }
    }

    // MARK: Lifecycle

    func startIfEnabled() {
        guard isEnabled else { state = .disabled; return }
        restart()
    }

    func restart() {
        stop()
        guard isEnabled else { state = .disabled; return }

        var tok = token.trimmingCharacters(in: .whitespacesAndNewlines)
        if hostMode {
            if tok.isEmpty {
                tok = Self.randomToken()
                token = tok
            }
            let hub = LocalSyncHub(port: UInt16(clamping: hostPort), token: tok)
            hub.onListenerFailed = { [weak self] msg in
                DispatchQueue.main.async {
                    guard let self, self.localHub === hub else { return }
                    self.logDiag("local hub listener failed: \(msg)")
                    self.state = .error("端口 \(self.hostPort) 启动失败")
                }
            }
            if hub.start() {
                localHub = hub
            } else {
                state = .error("端口 \(hostPort) 启动失败")
                return
            }
        }

        let candidates = hostMode ? ["http://127.0.0.1:\(hostPort)"] : orderedCandidates()
        guard !candidates.isEmpty, !tok.isEmpty else {
            state = .error("请粘贴配对码或开启主机")
            return
        }
        state = .connecting
        let dev = deviceName.trimmingCharacters(in: .whitespacesAndNewlines)
        let finalDev = dev.isEmpty ? "mac" : dev
        let devID = deviceID
        logDiag("restart candidates=\(candidates.joined(separator: ","))")

        sseTask = Task { [weak self] in
            if self?.hostMode == true { try? await Task.sleep(nanoseconds: 250_000_000) }
            await self?.runSSELoop(candidates: candidates, token: tok, device: finalDev, deviceID: devID)
        }
    }

    func stop() {
        sseTask?.cancel()
        sseTask = nil
        localHub?.stop()
        localHub = nil
        onlineDevices = []
        activeHubURL = ""
        hubSupportsTargets = false
        if !isEnabled { state = .disabled }
    }

    private func candidateURLs() -> [String] {
        hubURL.split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "/")) }
            .filter { !$0.isEmpty }
    }

    private func orderedCandidates() -> [String] {
        var list = candidateURLs()
        if !lastWorkingHub.isEmpty, let idx = list.firstIndex(of: lastWorkingHub), idx > 0 {
            list.remove(at: idx)
            list.insert(lastWorkingHub, at: 0)
        }
        return list
    }

    // MARK: Pairing

    var shareableHubURL: String {
        if hostMode {
            let ip = Self.detectTailscaleIP() ?? Self.detectLANIP() ?? "127.0.0.1"
            return "http://\(ip):\(hostPort)"
        }
        if let https = candidateURLs().first(where: { $0.lowercased().hasPrefix("https://") }) { return https }
        let base = (activeHubURL.isEmpty ? candidateURLs().first : activeHubURL) ?? "http://127.0.0.1:\(hostPort)"
        guard var comps = URLComponents(string: base), let host = comps.host?.lowercased(),
              host == "127.0.0.1" || host == "localhost" else { return base }
        if let ip = Self.detectTailscaleIP() ?? Self.detectLANIP() {
            comps.host = ip
            return comps.string ?? base
        }
        return base
    }

    /// `polaclip://pair?hub=…&token=…`, what the PolaClip apps scan.
    var pairingCode: String {
        let tok = token.trimmingCharacters(in: .whitespacesAndNewlines)
        var comps = URLComponents()
        comps.scheme = AppIdentity.urlScheme
        comps.host = "pair"
        comps.queryItems = [URLQueryItem(name: "hub", value: shareableHubURL), URLQueryItem(name: "token", value: tok)]
        return comps.string ?? ""
    }

    /// The legacy `clipsync://` code, for Clipline-era clients.
    var legacyPairingCode: String {
        let payload = PairPayload(hub: shareableHubURL, token: token.trimmingCharacters(in: .whitespacesAndNewlines))
        guard let data = try? JSONEncoder().encode(payload) else { return "" }
        return "clipsync://" + data.base64EncodedString()
    }

    /// Opens the hub's mini web page with the token in the fragment.
    var pairingWebURL: String {
        let tok = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !tok.isEmpty else { return shareableHubURL }
        let encoded = tok.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? tok
        return "\(shareableHubURL)/#pair=\(encoded)"
    }

    static func parsePairing(_ raw: String) -> (hub: String, token: String)? {
        let s = raw.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\"'<>`")))
        guard !s.isEmpty else { return nil }
        func decodeBase64Pair(_ b64Raw: String) -> (hub: String, token: String)? {
            var b64 = b64Raw
                .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "/")))
                .replacingOccurrences(of: "-", with: "+")
                .replacingOccurrences(of: "_", with: "/")
            let rem = b64.count % 4
            if rem != 0 { b64 += String(repeating: "=", count: 4 - rem) }
            guard let data = Data(base64Encoded: b64, options: .ignoreUnknownCharacters),
                  let pair = try? JSONDecoder().decode(PairPayload.self, from: data),
                  !pair.hub.isEmpty, !pair.token.isEmpty else { return nil }
            return (pair.hub.trimmingCharacters(in: CharacterSet(charactersIn: "/")), pair.token)
        }
        let lower = s.lowercased()
        if lower.hasPrefix("\(AppIdentity.urlScheme)://") {
            if let comps = URLComponents(string: s) {
                let items = comps.queryItems ?? []
                if let hub = items.first(where: { $0.name == "hub" })?.value,
                   let tok = items.first(where: { $0.name == "token" })?.value, !hub.isEmpty, !tok.isEmpty {
                    return (hub.trimmingCharacters(in: CharacterSet(charactersIn: "/")), tok)
                }
            }
            let b64 = String(s.dropFirst("\(AppIdentity.urlScheme)://".count))
            return decodeBase64Pair(b64)
        }
        if lower.hasPrefix("clipsync://") {
            let b64 = String(s.dropFirst("clipsync://".count))
            return decodeBase64Pair(b64)
        }
        if s.hasPrefix("{"), let data = s.data(using: .utf8),
           let pair = try? JSONDecoder().decode(PairPayload.self, from: data),
           !pair.hub.isEmpty, !pair.token.isEmpty {
            return (pair.hub.trimmingCharacters(in: CharacterSet(charactersIn: "/")), pair.token)
        }
        if let comps = URLComponents(string: s), let scheme = comps.scheme, let host = comps.host {
            var pairToken: String?
            if let frag = comps.fragment, !frag.isEmpty {
                pairToken = URLComponents(string: "http://local?\(frag)")?.queryItems?.first(where: { $0.name == "pair" })?.value
            }
            if (pairToken ?? "").isEmpty {
                pairToken = comps.queryItems?.first(where: { $0.name == "pair" })?.value
            }
            if let tok = pairToken?.trimmingCharacters(in: .whitespacesAndNewlines), !tok.isEmpty {
                let portPart = comps.port.map { ":\($0)" } ?? ""
                let pathPart = comps.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                let hub = pathPart.isEmpty ? "\(scheme)://\(host)\(portPart)" : "\(scheme)://\(host)\(portPart)/\(pathPart)"
                return (hub, tok)
            }
        }
        return nil
    }

    @discardableResult
    func importPairing(_ raw: String) -> Bool {
        guard let parsed = Self.parsePairing(raw) else { return false }
        suppressAutoRestart = true
        hostMode = false
        hubURL = parsed.hub
        token = parsed.token
        isEnabled = true
        suppressAutoRestart = false
        restart()
        return true
    }

    static func makeQRCode(for string: String, size: CGFloat = 180) -> NSImage? {
        guard let data = string.data(using: .utf8), let filter = CIFilter(name: "CIQRCodeGenerator") else { return nil }
        filter.setValue(data, forKey: "inputMessage")
        filter.setValue("M", forKey: "inputCorrectionLevel")
        guard let ci = filter.outputImage else { return nil }
        let scale = size / max(ci.extent.width, 1)
        let scaled = ci.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        let rep = NSCIImageRep(ciImage: scaled)
        let img = NSImage(size: rep.size)
        img.addRepresentation(rep)
        return img
    }

    static func randomToken() -> String {
        var bytes = [UInt8](repeating: 0, count: 16)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        return bytes.map { String(format: "%02x", $0) }.joined()
    }

    // MARK: Outbound

    /// Sends a text to every device, or only to `target`.
    @discardableResult
    func pushText(_ text: String, target: RemoteDevice? = nil, completion: ((Bool) -> Void)? = nil) -> Bool {
        guard isEnabled, !text.isEmpty else { return false }
        let data = Data(text.utf8)
        guard data.count <= maxBytes else { return false }
        let hash = Self.computeHash(kind: "text", raw: data)
        if target == nil {
            guard !seenRecently(hash) else { return false }
            markHash(hash)
        }
        sendAsync(Outbound(kind: "text", raw: data, target: target), completion: completion)
        return true
    }

    @discardableResult
    func pushImage(_ pngData: Data, target: RemoteDevice? = nil, completion: ((Bool) -> Void)? = nil) -> Bool {
        guard isEnabled, syncImages, !pngData.isEmpty, pngData.count <= maxBytes else { return false }
        let hash = Self.computeHash(kind: "image", raw: pngData)
        if target == nil {
            guard !seenRecently(hash) else { return false }
            markHash(hash)
        }
        sendAsync(Outbound(kind: "image", raw: pngData, target: target), completion: completion)
        return true
    }

    nonisolated static func makePayload(_ item: Outbound, device: String, deviceID: String) -> PushPayload {
        PushPayload(
            kind: item.kind,
            text: item.kind == "text" ? String(data: item.raw, encoding: .utf8) : nil,
            mime: item.kind == "image" ? "image/png" : nil,
            data_base64: item.kind == "image" ? item.raw.base64EncodedString() : nil,
            device: device, device_id: deviceID, platform: "macos",
            target_device: item.target?.name,
            target_device_id: item.target?.deviceID)
    }

    private func sendAsync(_ item: Outbound, enqueueOnFail: Bool = true, completion: ((Bool) -> Void)? = nil) {
        let targets: [String]
        if hostMode {
            targets = ["http://127.0.0.1:\(hostPort)"]
        } else {
            var list: [String] = []
            if !activeHubURL.isEmpty { list.append(activeHubURL) }
            for c in orderedCandidates() where !list.contains(c) { list.append(c) }
            targets = list
        }
        let tok = token.trimmingCharacters(in: .whitespacesAndNewlines)
        let dev = deviceName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !targets.isEmpty, !tok.isEmpty else { completion?(false); return }
        let payload = Self.makePayload(item, device: dev.isEmpty ? "mac" : dev, deviceID: deviceID)
        guard let body = try? JSONEncoder().encode(payload) else { completion?(false); return }
        let devID = deviceID

        Task { [weak self] in
            var ok = false
            for base in targets {
                guard let url = URL(string: "\(base)/api/clip") else { continue }
                var req = URLRequest(url: url)
                req.httpMethod = "POST"
                req.assumesHTTP3Capable = false
                req.setValue("Bearer \(tok)", forHTTPHeaderField: "Authorization")
                req.setValue("application/json", forHTTPHeaderField: "Content-Type")
                req.setValue(payload.device, forHTTPHeaderField: "X-Device")
                req.setValue(devID, forHTTPHeaderField: "X-Device-Id")
                req.setValue("macos", forHTTPHeaderField: "X-Platform")
                if let tid = item.target?.deviceID { req.setValue(tid, forHTTPHeaderField: "X-Target-Device-Id") }
                req.httpBody = body
                do {
                    let (_, resp) = try await Self.makeSession(for: base, sse: false).data(for: req)
                    if let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode) {
                        ok = true
                        self?.rememberWorkingHub(base)
                        break
                    }
                } catch {
                    self?.logDiag("push \(item.kind) to \(base) failed: \(error.localizedDescription)")
                }
            }
            if !ok && enqueueOnFail, let self {
                self.pendingOutbound.append(item)
                if self.pendingOutbound.count > 3 { self.pendingOutbound.removeFirst(self.pendingOutbound.count - 3) }
                self.logDiag("queued outbound \(item.kind) (\(item.raw.count)B) for retry")
            }
            completion?(ok)
        }
    }

    private func flushPendingOutbound() {
        guard !pendingOutbound.isEmpty else { return }
        let items = pendingOutbound
        pendingOutbound.removeAll()
        for item in items { sendAsync(item, enqueueOnFail: false) }
    }

    private func rememberWorkingHub(_ base: String) {
        guard !hostMode, !base.isEmpty, lastWorkingHub != base else { return }
        lastWorkingHub = base
        ud.set(base, forKey: Keys.lastWorkingHub)
    }

    private func probeFeatures(base: String, token: String) {
        guard let url = URL(string: "\(base)/api/health") else { return }
        Task { [weak self] in
            do {
                let (data, _) = try await Self.makeSession(for: base, sse: false).data(from: url)
                let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
                let features = obj?["features"] as? [String] ?? []
                self?.hubSupportsTargets = features.contains("target_device")
            } catch {
                self?.hubSupportsTargets = false
            }
        }
    }

    // MARK: Inbound SSE

    private func runSSELoop(candidates: [String], token: String, device: String, deviceID: String) async {
        var idx = 0
        var backoffSec: Double = 1.0
        while !Task.isCancelled {
            let base = candidates[idx % candidates.count]
            idx += 1
            var comps = URLComponents(string: "\(base)/api/events")
            var items = [
                URLQueryItem(name: "device", value: device),
                URLQueryItem(name: "device_id", value: deviceID),
                URLQueryItem(name: "platform", value: "macos"),
                URLQueryItem(name: "meta", value: "1"),
            ]
            if lastClipID > 0 { items.append(URLQueryItem(name: "since", value: String(lastClipID))) }
            comps?.queryItems = items
            guard let url = comps?.url else {
                state = .error("地址格式有误")
                try? await Task.sleep(nanoseconds: 5_000_000_000)
                continue
            }
            do {
                var req = URLRequest(url: url)
                req.assumesHTTP3Capable = false
                req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
                let (bytes, resp) = try await Self.makeSession(for: base, sse: true).bytes(for: req)
                if let http = resp as? HTTPURLResponse, http.statusCode != 200 {
                    logDiag("SSE \(base) HTTP \(http.statusCode)")
                    state = .error(http.statusCode == 401 ? "Token 无效" : "HTTP \(http.statusCode)")
                    try? await Task.sleep(nanoseconds: 4_000_000_000)
                    continue
                }
                backoffSec = 1.0
                activeHubURL = base
                rememberWorkingHub(base)
                state = .connected
                logDiag("SSE connected to \(base)")
                probeFeatures(base: base, token: token)
                flushPendingOutbound()
                var eventType = ""
                for try await line in bytes.lines {
                    if Task.isCancelled { break }
                    if line.hasPrefix("event:") {
                        eventType = line.dropFirst(6).trimmingCharacters(in: .whitespaces)
                    } else if line.hasPrefix("data:") {
                        let json = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
                        handleSSEEvent(type: eventType, jsonString: json, localDevice: device, localDeviceID: deviceID,
                                       activeBase: base, authToken: token)
                    } else if line.isEmpty {
                        eventType = ""
                    }
                }
                logDiag("SSE stream ended from \(base)")
            } catch {
                if !Task.isCancelled {
                    logDiag("SSE error (\(base)): \(error.localizedDescription)")
                    state = .connecting
                }
            }
            if !Task.isCancelled {
                let wait = candidates.count > 1 && idx % candidates.count != 0 ? 0.5 : backoffSec
                try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000))
                if idx % candidates.count == 0 { backoffSec = min(backoffSec * 2.0, 15.0) }
            }
        }
    }

    private func handleSSEEvent(type: String, jsonString: String, localDevice: String, localDeviceID: String,
                                activeBase: String, authToken: String) {
        guard let data = jsonString.data(using: .utf8) else { return }
        switch type {
        case "ready":
            if let ready = try? JSONDecoder().decode(ReadyPayload.self, from: data) {
                if let devs = ready.devices { onlineDevices = devs }
                if let lid = ready.latest_id, lid > lastClipID { lastClipID = lid }
            }
        case "devices":
            if let devs = try? JSONDecoder().decode([RemoteDevice].self, from: data) { onlineDevices = devs }
        case "clip":
            guard let ev = try? JSONDecoder().decode(ClipEvent.self, from: data) else { return }
            if ev.id > lastClipID { lastClipID = ev.id }
            let fields = IncomingClipFields(kind: ev.kind, text: ev.text, hasImage: ev.kind == "image",
                                            device: ev.device, deviceID: ev.device_id, platform: ev.platform,
                                            targetDevice: ev.target_device, targetDeviceID: ev.target_device_id,
                                            ttlSeconds: ev.ttl_seconds, ephemeral: ev.ephemeral == true)
            let decision = IncomingRouter.route(fields, localDeviceID: localDeviceID, localDeviceName: localDevice,
                                                blockedDeviceIDs: blockedDeviceIDs())
            let sender = ClipSender(name: ev.device, id: ev.device_id, platform: ev.platform)
            switch decision {
            case .otp(let code, let ttl):
                // Codes repeat legitimately, so they skip the hash dedup.
                onOTP?(code, ttl, sender)
            case .text(let text):
                guard !seenRecently(ev.hash) else { return }
                markHash(ev.hash)
                onRemoteText?(text, sender)
            case .image:
                guard syncImages, !seenRecently(ev.hash) else { return }
                markHash(ev.hash)
                if let b64 = ev.data_base64, let img = Data(base64Encoded: b64), !img.isEmpty {
                    onRemoteImage?(img, sender)
                } else {
                    fetchRemoteImage(clipID: ev.id, base: activeBase, token: authToken, sender: sender)
                }
            case .ignoreSelf, .ignoreNotForMe, .ignoreBlocked, .ignoreEmpty:
                break
            }
        default:
            break
        }
    }

    private func fetchRemoteImage(clipID: Int64, base: String, token: String, sender: ClipSender) {
        guard let url = URL(string: "\(base)/api/history/\(clipID)/raw") else { return }
        Task { [weak self] in
            var req = URLRequest(url: url)
            req.assumesHTTP3Capable = false
            req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            do {
                let (data, resp) = try await Self.makeSession(for: base, sse: false).data(for: req)
                if let http = resp as? HTTPURLResponse, http.statusCode == 200, !data.isEmpty {
                    self?.onRemoteImage?(data, sender)
                }
            } catch {
                self?.logDiag("fetch image #\(clipID) failed: \(error.localizedDescription)")
            }
        }
    }

    // MARK: Dedup & network helpers

    private func markHash(_ hash: String) {
        let now = Date()
        recentHashes[hash] = now
        recentHashes = recentHashes.filter { now.timeIntervalSince($0.value) <= 20.0 }
    }

    private func seenRecently(_ hash: String) -> Bool {
        guard let ts = recentHashes[hash] else { return false }
        return Date().timeIntervalSince(ts) <= 15.0
    }

    nonisolated static func computeHash(kind: String, raw: Data) -> String {
        var hasher = SHA256()
        hasher.update(data: Data(kind.utf8))
        hasher.update(data: Data([0]))
        hasher.update(data: raw)
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    nonisolated private static func isDirectLANOrTailscale(_ urlStr: String) -> Bool {
        guard let host = URL(string: urlStr)?.host?.lowercased() else { return false }
        if host == "localhost" || host == "127.0.0.1" || host == "::1" || host.hasSuffix(".local") || host.hasSuffix(".ts.net") {
            return true
        }
        let parts = host.split(separator: ".").compactMap { Int($0) }
        if parts.count == 4 {
            if parts[0] == 10 || parts[0] == 127 { return true }
            if parts[0] == 192 && parts[1] == 168 { return true }
            if parts[0] == 172 && parts[1] >= 16 && parts[1] <= 31 { return true }
            if parts[0] == 100 && parts[1] >= 64 && parts[1] <= 127 { return true }
        }
        return false
    }

    private nonisolated static func session(proxy: Bool, sse: Bool) -> URLSession {
        let cfg = URLSessionConfiguration.default
        if !proxy { cfg.connectionProxyDictionary = [:] }
        cfg.timeoutIntervalForRequest = sse ? 45 : 15
        if sse { cfg.timeoutIntervalForResource = 0 }
        return URLSession(configuration: cfg)
    }

    private nonisolated static let directSSESession = session(proxy: false, sse: true)
    private nonisolated static let proxySSESession = session(proxy: true, sse: true)
    private nonisolated static let directRestSession = session(proxy: false, sse: false)
    private nonisolated static let proxyRestSession = session(proxy: true, sse: false)

    nonisolated private static func makeSession(for hubURL: String, sse: Bool) -> URLSession {
        let direct = isDirectLANOrTailscale(hubURL)
        if sse { return direct ? directSSESession : proxySSESession }
        return direct ? directRestSession : proxyRestSession
    }

    static func detectTailscaleIP() -> String? {
        localIPv4Addresses().first { ip in
            let p = ip.split(separator: ".").compactMap { Int($0) }
            return p.count == 4 && p[0] == 100 && p[1] >= 64 && p[1] <= 127
        }
    }

    static func detectLANIP() -> String? {
        localIPv4Addresses().first { $0.hasPrefix("192.168.") || $0.hasPrefix("10.") || $0.hasPrefix("172.") }
    }

    private static func localIPv4Addresses() -> [String] {
        var result: [String] = []
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let first = ifaddr else { return result }
        defer { freeifaddrs(ifaddr) }
        var ptr: UnsafeMutablePointer<ifaddrs>? = first
        while let cur = ptr {
            if let addr = cur.pointee.ifa_addr, addr.pointee.sa_family == UInt8(AF_INET) {
                var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                if getnameinfo(addr, socklen_t(addr.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 {
                    let ip = String(cString: host)
                    if ip != "127.0.0.1" { result.append(ip) }
                }
            }
            ptr = cur.pointee.ifa_next
        }
        return result
    }
}

// MARK: - Token storage

/// The sync token lives in `~/Library/Application Support/PolaClip/token`
/// with POSIX 0600 permissions (folder 0700), never in preferences, so
/// `defaults read` and plist exports cannot leak it. It deliberately avoids
/// the keychain: every rebuild / re-sign changes the code signature, and the
/// keychain then answers with a `SecurityAgent` password dialog.
/// A token saved by older builds (keychain item, or the `sync-token`
/// fallback file) is migrated once into the new file and removed.
enum TokenStore {
    private static let account = "sync-token"

    static var defaultDirectory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
        return base.appendingPathComponent("PolaClip", isDirectory: true)
    }

    static func tokenURL(in dir: URL) -> URL { dir.appendingPathComponent("token") }
    private static func legacyFileURL(in dir: URL) -> URL { dir.appendingPathComponent("sync-token") }

    private static var keychainQuery: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: AppIdentity.keychainService,
         kSecAttrAccount as String: account]
    }

    private static func readTrimmed(_ url: URL) -> String? {
        guard let s = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty ? nil : t
    }

    /// - `migrateKeychain`: tests pass false so they never touch the real keychain.
    static func load(directory dir: URL = defaultDirectory, migrateKeychain: Bool = true) -> String {
        let file = tokenURL(in: dir)
        if let t = readTrimmed(file) {
            ensurePermissions(file: file, dir: dir)
            return t
        }
        // One-time migration from older builds.
        if let t = readTrimmed(legacyFileURL(in: dir)) {
            if write(t, directory: dir) { try? FileManager.default.removeItem(at: legacyFileURL(in: dir)) }
            return t
        }
        guard migrateKeychain else { return "" }
        var q = keychainQuery
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: CFTypeRef?
        if SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let data = out as? Data,
           let s = String(data: data, encoding: .utf8) {
            let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
            if !t.isEmpty, write(t, directory: dir) { SecItemDelete(keychainQuery as CFDictionary) }
            return t
        }
        return ""
    }

    static func save(_ value: String, directory dir: URL = defaultDirectory) {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            try? FileManager.default.removeItem(at: tokenURL(in: dir))
            return
        }
        if readTrimmed(tokenURL(in: dir)) == trimmed { return }
        _ = write(trimmed, directory: dir)
    }

    /// Writes through a 0600 temp file and an atomic rename, so the token is
    /// never readable by others, not even for a moment.
    @discardableResult
    private static func write(_ token: String, directory dir: URL) -> Bool {
        let fm = FileManager.default
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        chmod(dir.path, 0o700)
        let file = tokenURL(in: dir)
        let tmp = dir.appendingPathComponent(".token.\(UUID().uuidString.prefix(8))")
        let fd = open(tmp.path, O_WRONLY | O_CREAT | O_EXCL | O_TRUNC, 0o600)
        guard fd >= 0 else { return false }
        let bytes = Array(token.utf8)
        let written = bytes.withUnsafeBytes { Darwin.write(fd, $0.baseAddress, $0.count) }
        fchmod(fd, 0o600)
        fsync(fd)
        close(fd)
        guard written == bytes.count, rename(tmp.path, file.path) == 0 else {
            unlink(tmp.path)
            return false
        }
        return true
    }

    private static func ensurePermissions(file: URL, dir: URL) {
        let attrs = try? FileManager.default.attributesOfItem(atPath: file.path)
        if let perms = attrs?[.posixPermissions] as? Int, perms & 0o077 != 0 { chmod(file.path, 0o600) }
        chmod(dir.path, 0o700)
    }
}
