import Foundation
import Combine
import UIKit

/// PolaClip iOS sync client — Protocol v2 / v2.1 over SSE + REST.
///
/// - `GET /api/events?device=&device_id=&platform=ios&meta=1[&since=<lastClipID>]` (Bearer token)
///   emits `ready`, `devices` and `clip` events. With `meta=1` image clips arrive without
///   `data_base64`; the bytes are fetched lazily with `GET /api/history/{id}/raw`.
/// - `POST /api/clip` sends text / link / image, optionally with `target_device_id` / `target_device`.
/// - `kind == "otp"` (or `ephemeral: true` / `ttl_seconds`) is a one-time code: it goes to the
///   pasteboard with an expiry, is shown in a banner for ≤ 60 s and is never put into history.
@MainActor
final class PolaClipSyncClient: ObservableObject {
    struct Device: Codable, Identifiable, Hashable {
        let id: String?
        let name: String
        let platform: String
        let connected_at: String?

        var identity: String { (id?.isEmpty == false ? id! : name) }
        var icon: String { ["macos": "💻", "windows": "🖥", "android": "🤖", "ios": "📱"][platform.lowercased()] ?? "⚡" }
    }

    struct Clip: Codable, Identifiable, Hashable {
        let id: Int64
        let kind: String
        let text: String?
        let mime: String?
        let data_base64: String?
        let hash: String?
        let device: String
        let device_id: String?
        let platform: String?
        let target_device: String?
        let target_device_id: String?
        let ttl_seconds: Double?
        let ephemeral: Bool?

        var isOneTime: Bool { kind.lowercased() == "otp" || ttl_seconds != nil || ephemeral == true }
        var isImage: Bool { kind == "image" }
    }

    private struct ReadyPayload: Codable {
        let clients: Int?
        let devices: [Device]?
        let latest_id: Int64?
    }

    typealias Pairing = PolaClipPairing

    static let deviceName = "iPhone"
    static let otpDefaultTTL: TimeInterval = 60

    @Published private(set) var devices: [Device] = []
    @Published private(set) var clips: [Clip] = []
    @Published private(set) var connected = false
    /// Active one-time code, auto-burned after `ttl_seconds` (default 60 s). Never persisted.
    @Published private(set) var lastOTP: String?
    @Published private(set) var otpExpiry: Date?

    private let defaults = PolaClipSharedStore.defaults
    private var streamTask: Task<Void, Never>?
    private var otpBurnTask: Task<Void, Never>?
    private var recentHashes: [String: Date] = [:]
    private var activeHub: String?
    private let imageCache = NSCache<NSNumber, NSData>()

    var isPaired: Bool { !hubCandidates.isEmpty && !token.isEmpty }
    var hubCandidates: [String] { (defaults.string(forKey: "hubURL") ?? "").split(separator: ",").map(String.init) }
    var hubURL: URL? { URL(string: activeHub ?? hubCandidates.first ?? "") }
    var token: String { defaults.string(forKey: "token") ?? "" }
    var deviceID: String {
        if let v = defaults.string(forKey: "deviceID") { return v }
        let v = UUID().uuidString.lowercased()
        defaults.set(v, forKey: "deviceID")
        return v
    }
    private var lastClipID: Int64 {
        get { Int64(defaults.integer(forKey: "lastClipID")) }
        set { defaults.set(Int(newValue), forKey: "lastClipID") }
    }

    // MARK: Pairing

    @discardableResult
    func configure(hub: String, token: String) -> Bool {
        guard let p = PolaClipPairing.make(hub: hub, token: token) else { return false }
        defaults.set(p.hub, forKey: "hubURL")
        defaults.set(p.token, forKey: "token")
        defaults.removeObject(forKey: "lastClipID")
        activeHub = nil
        return true
    }

    @discardableResult
    func pair(from raw: String) -> Bool {
        guard let p = PolaClipPairing.parse(raw), configure(hub: p.hub, token: p.token) else { return false }
        if streamTask != nil { start() }
        return true
    }

    static func parsePairing(_ raw: String) -> Pairing? { PolaClipPairing.parse(raw) }

    // MARK: Stream lifecycle

    func start() {
        streamTask?.cancel()
        streamTask = Task { [weak self] in await self?.runLoop() }
    }

    func stop() {
        streamTask?.cancel()
        streamTask = nil
        connected = false
    }

    private func runLoop() async {
        var idx = 0
        var backoff: Double = 1
        while !Task.isCancelled {
            let candidates = hubCandidates
            guard !candidates.isEmpty, !token.isEmpty else {
                connected = false
                try? await Task.sleep(for: .seconds(2))
                continue
            }
            let base = candidates[idx % candidates.count]
            idx += 1
            if await streamOnce(base: base) { backoff = 1 }
            connected = false
            if Task.isCancelled { break }
            try? await Task.sleep(for: .seconds(candidates.count > 1 && idx % candidates.count != 0 ? 0.5 : backoff))
            if idx % candidates.count == 0 { backoff = min(backoff * 2, 15) }
        }
    }

    /// Returns `true` when the stream was established (so the caller resets its backoff).
    private func streamOnce(base: String) async -> Bool {
        guard var c = URLComponents(string: base + "/api/events") else { return false }
        var items = [
            URLQueryItem(name: "device", value: Self.deviceName),
            URLQueryItem(name: "device_id", value: deviceID),
            URLQueryItem(name: "platform", value: "ios"),
            URLQueryItem(name: "meta", value: "1"),
        ]
        if lastClipID > 0 { items.append(URLQueryItem(name: "since", value: String(lastClipID))) }
        c.queryItems = items
        guard let url = c.url else { return false }
        var req = URLRequest(url: url)
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        req.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        req.timeoutInterval = 3600
        do {
            let (bytes, response) = try await URLSession.shared.bytes(for: req)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { return false }
            activeHub = base
            connected = true
            var event = ""
            for try await line in bytes.lines {
                if line.hasPrefix("event:") {
                    event = line.dropFirst(6).trimmingCharacters(in: .whitespaces)
                } else if line.hasPrefix("data:") {
                    handle(event, line.dropFirst(5).trimmingCharacters(in: .whitespaces))
                } else if line.isEmpty {
                    event = ""
                }
            }
            return true
        } catch {
            return false
        }
    }

    // MARK: Inbound routing

    private func handle(_ event: String, _ json: String) {
        guard let data = json.data(using: .utf8) else { return }
        switch event {
        case "ready":
            if let r = try? JSONDecoder().decode(ReadyPayload.self, from: data) {
                if let d = r.devices { devices = d }
                if let id = r.latest_id, id > lastClipID { lastClipID = id }
            }
        case "devices":
            if let d = try? JSONDecoder().decode([Device].self, from: data) { devices = d }
        case "clip":
            if let clip = try? JSONDecoder().decode(Clip.self, from: data) { route(clip) }
        default:
            break
        }
    }

    private func route(_ clip: Clip) {
        if clip.id > lastClipID { lastClipID = clip.id }
        if clip.device_id == deviceID { return }                       // our own send
        if let tid = clip.target_device_id, !tid.isEmpty {              // targeted at someone else
            if tid != deviceID { return }
        } else if let tn = clip.target_device, !tn.isEmpty, tn.caseInsensitiveCompare(Self.deviceName) != .orderedSame {
            return
        }
        if clip.isOneTime {                                             // OTP: pasteboard + banner, never history
            receiveOTP(clip)
            return
        }
        if let h = clip.hash {
            let now = Date()
            recentHashes = recentHashes.filter { now.timeIntervalSince($0.value) < 20 }
            if let seen = recentHashes[h], now.timeIntervalSince(seen) < 15 { return }
            recentHashes[h] = now
        }
        clips.insert(clip, at: 0)
        clips = Array(clips.prefix(80))
        if let text = clip.text { PolaClipSharedStore.remember(.init(id: clip.id, kind: clip.kind, text: text, device: clip.device)) }
    }

    private func receiveOTP(_ clip: Clip) {
        let raw = (clip.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard let code = Self.extractCode(from: raw) ?? (!raw.isEmpty && raw.count <= 12 ? raw : nil) else { return }
        let ttl = min(max(clip.ttl_seconds ?? Self.otpDefaultTTL, 5), Self.otpDefaultTTL)
        lastOTP = code
        otpExpiry = Date().addingTimeInterval(ttl)
        UIPasteboard.general.setItems([["public.utf8-plain-text": code]],
                                      options: [.expirationDate: Date().addingTimeInterval(ttl), .localOnly: true])
        otpBurnTask?.cancel()
        otpBurnTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(ttl))
            guard !Task.isCancelled, let self, self.lastOTP == code else { return }
            self.burnOTP()
        }
    }

    func burnOTP() {
        otpBurnTask?.cancel()
        lastOTP = nil
        otpExpiry = nil
    }

    static func extractCode(from text: String) -> String? {
        text.range(of: #"(?<!\d)\d{4,8}(?!\d)"#, options: .regularExpression).map { String(text[$0]) }
    }

    // MARK: Outbound

    func send(text: String, kind: String = "text", targetDevice: Device? = nil, data: Data? = nil) async throws {
        guard let base = hubURL else { throw URLError(.badURL) }
        var body: [String: Any] = ["kind": kind, "device": Self.deviceName, "device_id": deviceID, "platform": "ios"]
        if kind == "image" {
            guard let data else { throw URLError(.zeroByteResource) }
            body["mime"] = "image/png"
            body["data_base64"] = data.base64EncodedString()
        } else {
            body["text"] = text
        }
        if let targetDevice {
            body["target_device"] = targetDevice.name
            if let id = targetDevice.id, !id.isEmpty { body["target_device_id"] = id }
        }
        var req = URLRequest(url: base.appendingPathComponent("api/clip"))
        req.httpMethod = "POST"
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (_, response) = try await URLSession.shared.data(for: req)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) { throw URLError(.badServerResponse) }
    }

    // MARK: Images (lazy) & pasteboard

    /// Inline `data_base64` if present, otherwise `GET /api/history/{id}/raw`, cached in memory.
    func imageData(for clip: Clip) async -> Data? {
        if let raw = clip.data_base64, let d = Data(base64Encoded: raw) { return d }
        let key = NSNumber(value: clip.id)
        if let cached = imageCache.object(forKey: key) { return cached as Data }
        guard let base = hubURL else { return nil }
        var req = URLRequest(url: base.appendingPathComponent("api/history/\(clip.id)/raw"))
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        guard let (data, response) = try? await URLSession.shared.data(for: req),
              (response as? HTTPURLResponse)?.statusCode == 200, !data.isEmpty else { return nil }
        imageCache.setObject(data as NSData, forKey: key)
        return data
    }

    func copyToPasteboard(_ clip: Clip) async {
        if let text = clip.text {
            UIPasteboard.general.string = text
        } else if clip.isImage, let data = await imageData(for: clip) {
            UIPasteboard.general.setData(data, forPasteboardType: clip.mime ?? "public.png")
        }
    }
}
