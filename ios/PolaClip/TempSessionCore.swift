import Combine
import CryptoKit
import Foundation

struct TempInvite: Equatable {
    let relay: String
    let sessionID: String
    let roomKey: Data
}

struct TempMember: Identifiable, Equatable {
    let id: String
    let name: String
    let platform: String
    let pub: String
    let isHost: Bool
    let online: Bool
}

enum TempCrypto {
    static func deriveWrapKey(sharedSecret: Data, sessionID: String) -> SymmetricKey {
        let prk = V3.hkdfExtract(salt: Data(sessionID.utf8), ikm: sharedSecret)
        return SymmetricKey(data: V3.hkdfExpand(prk: prk, info: Data("polaclip-temp-v1-wrap".utf8), length: 32))
    }

    static func deriveClipKey(roomKey: Data, sessionID: String) -> SymmetricKey {
        let prk = V3.hkdfExtract(salt: Data(sessionID.utf8), ikm: roomKey)
        return SymmetricKey(data: V3.hkdfExpand(prk: prk, info: Data("polaclip-temp-v1-clip".utf8), length: 32))
    }

    static func sealRoomKey(roomKey: Data, sharedSecret: Data, sessionID: String,
                            targetMemberID: String) throws -> (nonce: String, sealed: String) {
        guard roomKey.count == 32, sharedSecret.count == 32 else { throw V3.Failure.format }
        let nonce = V3.random(12)
        let aad = Data("grant|\(sessionID)|\(targetMemberID)".utf8)
        let sealed = try AES.GCM.seal(
            roomKey,
            using: deriveWrapKey(sharedSecret: sharedSecret, sessionID: sessionID),
            nonce: AES.GCM.Nonce(data: nonce),
            authenticating: aad
        )
        return (V3.b64u(nonce), V3.b64u(sealed.ciphertext + sealed.tag))
    }

    static func openRoomKey(nonce: String, sealed: String, sharedSecret: Data, sessionID: String,
                            targetMemberID: String) throws -> Data {
        guard let nonceData = V3.b64uDecode(nonce, length: 12),
              let sealedData = V3.b64uDecode(sealed),
              sealedData.count >= 16,
              sharedSecret.count == 32 else {
            throw V3.Failure.format
        }
        let aad = Data("grant|\(sessionID)|\(targetMemberID)".utf8)
        return try V3.gcmOpen(
            key: deriveWrapKey(sharedSecret: sharedSecret, sessionID: sessionID).withUnsafeBytes { Data($0) },
            nonce: nonceData,
            sealed: sealedData,
            aad: aad
        )
    }

    static func sealClip(innerJSON: Data, roomKey: Data, sessionID: String, senderID: String,
                         metaKind: String) throws -> (nonce: String, ciphertext: String) {
        guard roomKey.count == 32 else { throw V3.Failure.format }
        let nonce = V3.random(12)
        let aad = Data("clip|\(sessionID)|\(senderID)|\(metaKind)".utf8)
        let sealed = try AES.GCM.seal(
            innerJSON,
            using: deriveClipKey(roomKey: roomKey, sessionID: sessionID),
            nonce: AES.GCM.Nonce(data: nonce),
            authenticating: aad
        )
        return (V3.b64u(nonce), V3.b64u(sealed.ciphertext + sealed.tag))
    }

    static func openClip(nonce: String, ciphertext: String, roomKey: Data, sessionID: String,
                         senderID: String, metaKind: String) throws -> Data {
        guard let nonceData = V3.b64uDecode(nonce, length: 12),
              let ciphertextData = V3.b64uDecode(ciphertext),
              ciphertextData.count >= 16,
              roomKey.count == 32 else {
            throw V3.Failure.format
        }
        let aad = Data("clip|\(sessionID)|\(senderID)|\(metaKind)".utf8)
        return try V3.gcmOpen(
            key: deriveClipKey(roomKey: roomKey, sessionID: sessionID).withUnsafeBytes { Data($0) },
            nonce: nonceData,
            sealed: ciphertextData,
            aad: aad
        )
    }

    static func parseInviteLink(_ raw: String) -> TempInvite? {
        guard let components = URLComponents(string: raw.trimmingCharacters(in: .whitespacesAndNewlines)),
              components.scheme?.lowercased() == "polaclip",
              components.host?.lowercased() == "temp",
              let queryItems = components.queryItems else {
            return nil
        }
        let values = Dictionary(uniqueKeysWithValues: queryItems.compactMap { item in
            item.value.map { (item.name, $0) }
        })
        guard let relay = values["r"],
              let sessionID = values["s"],
              let encodedKey = values["k"],
              V3.isHex32(sessionID),
              let roomKey = V3.b64uDecode(encodedKey, length: 32),
              let normalizedRelay = V3.normalizeBase(relay) else {
            return nil
        }
        return TempInvite(relay: normalizedRelay, sessionID: sessionID, roomKey: roomKey)
    }

    static func buildInviteLink(relay: String, sessionID: String, roomKey: Data) -> String {
        guard let base = V3.normalizeBase(relay), V3.isHex32(sessionID), roomKey.count == 32 else {
            return ""
        }
        var components = URLComponents()
        components.scheme = "polaclip"
        components.host = "temp"
        components.queryItems = [
            URLQueryItem(name: "r", value: base),
            URLQueryItem(name: "s", value: sessionID),
            URLQueryItem(name: "k", value: V3.b64u(roomKey))
        ]
        return components.string ?? ""
    }

    static func normalizeCode(_ raw: String) -> String {
        raw.uppercased().filter { $0 != "-" && $0 != " " && $0 != "_" }
    }

    static func formatCode(_ raw: String) -> String {
        let normalized = normalizeCode(raw)
        guard normalized.count == 6 else { return normalized }
        return "\(normalized.prefix(3))-\(normalized.suffix(3))"
    }
}

@MainActor
final class TempSessionManager: ObservableObject {
    @Published private(set) var isActive = false
    @Published private(set) var isHost = false
    @Published private(set) var isConnecting = false
    @Published private(set) var sessionID = ""
    @Published private(set) var code = ""
    @Published private(set) var inviteLink = ""
    @Published private(set) var expiresAt: Date?
    @Published private(set) var members: [TempMember] = []
    @Published var autoBidirectional = false
    @Published private(set) var hasRoomKey = false
    @Published private(set) var statusMessage = ""
    @Published private(set) var lastError: String?

    var onIncomingText: ((String, String, String) -> Void)?
    var onIncomingImage: ((Data, String, String, String) -> Void)?

    private var relayProvider: () -> String
    private var deviceNameProvider: () -> String
    private var relay = ""
    private var memberID = ""
    private var token = ""
    private var hostID = ""
    private var hostPub = ""
    private var roomKey: Data?
    private var privateKey: P256.KeyAgreement.PrivateKey?
    private var eventTask: Task<Void, Never>?
    private var seenClipIDs = Set<String>()

    init(relayProvider: @escaping () -> String = { RelayConfig.defaultRelayURL },
         deviceNameProvider: @escaping () -> String = { "iPhone" }) {
        self.relayProvider = relayProvider
        self.deviceNameProvider = deviceNameProvider
    }

    func configure(relayProvider: @escaping () -> String, deviceNameProvider: @escaping () -> String) {
        self.relayProvider = relayProvider
        self.deviceNameProvider = deviceNameProvider
    }

    func createSession(ttlSeconds: Int) {
        let ttl = ttlSeconds == 7200 ? 7200 : 1800
        Task { await createSessionAsync(ttlSeconds: ttl) }
    }

    func joinByCode(_ raw: String) {
        Task { await joinByCodeAsync(raw) }
    }

    func joinByLink(_ link: String) {
        Task { await joinByLinkAsync(link) }
    }

    func sendText(_ text: String, manual: Bool) {
        guard manual || autoBidirectional else { return }
        guard manual || !PolaClipSecurity.looksSecret(text) else {
            statusMessage = "检测到敏感内容，自动互传已拦截"
            return
        }
        let inner: [String: Any] = [
            "kind": "text",
            "text": text,
            "mime": "",
            "data_b64": "",
            "sha256": sha256(Data(text.utf8))
        ]
        Task { await sendClipAsync(kind: "text", inner: inner) }
    }

    func sendImage(_ data: Data, mime: String, manual: Bool) {
        guard manual || autoBidirectional else { return }
        let inner: [String: Any] = [
            "kind": "image",
            "text": "",
            "mime": mime,
            "data_b64": V3.b64u(data),
            "sha256": sha256(data)
        ]
        Task { await sendClipAsync(kind: "image", inner: inner) }
    }

    func leaveOrClose() async {
        guard isActive, !sessionID.isEmpty else {
            clearState()
            return
        }
        let path = isHost ? "close" : "leave"
        _ = try? await request("POST", "/api/temp/\(sessionID)/\(path)", body: Data("{}".utf8))
        clearState()
    }

    private func preferredRelay() -> String {
        let configured = relayProvider().trimmingCharacters(in: .whitespacesAndNewlines)
        return configured.isEmpty ? RelayConfig.defaultRelayURL : (V3.normalizeBase(configured) ?? RelayConfig.defaultRelayURL)
    }

    private func createSessionAsync(ttlSeconds: Int) async {
        guard !isActive else { return }
        isConnecting = true
        lastError = nil
        relay = preferredRelay()
        let key = P256.KeyAgreement.PrivateKey()
        privateKey = key
        roomKey = V3.random(32)
        do {
            let body = try json([
                "ttl_seconds": ttlSeconds,
                "host_name": deviceNameProvider(),
                "host_platform": "ios",
                "host_pub": V3.b64u(key.publicKey.x963Representation)
            ])
            let response = try await request("POST", "/api/temp/create", body: body)
            guard response.status == 200, let object = response.json else { throw V3.Failure.format }
            applySession(object, roomKey: roomKey, host: true)
            statusMessage = "临时房间已创建"
            isConnecting = false
            startEvents()
        } catch {
            isConnecting = false
            lastError = "创建临时房间失败"
            clearState()
        }
    }

    private func joinByCodeAsync(_ raw: String) async {
        guard !isActive else { return }
        let normalized = TempCrypto.normalizeCode(raw)
        guard normalized.count == 6 else {
            lastError = "请输入 6 位临时互联代码"
            return
        }
        isConnecting = true
        lastError = nil
        relay = preferredRelay()
        let key = P256.KeyAgreement.PrivateKey()
        privateKey = key
        do {
            let body = try json([
                "name": deviceNameProvider(),
                "platform": "ios",
                "pub": V3.b64u(key.publicKey.x963Representation)
            ])
            let response = try await request("POST", "/api/temp/code/\(normalized)/join", body: body)
            guard response.status == 200, let object = response.json else { throw V3.Failure.format }
            applySession(object, roomKey: nil, host: false)
            statusMessage = "已加入，等待房主发送密钥"
            isConnecting = false
            startEvents()
        } catch {
            isConnecting = false
            lastError = "加入临时房间失败"
            clearState()
        }
    }

    private func joinByLinkAsync(_ link: String) async {
        guard !isActive, let invite = TempCrypto.parseInviteLink(link) else {
            lastError = "临时互联链接无效"
            return
        }
        isConnecting = true
        lastError = nil
        relay = invite.relay
        roomKey = invite.roomKey
        do {
            let body = try json(["name": deviceNameProvider(), "platform": "ios"])
            let response = try await request("POST", "/api/temp/\(invite.sessionID)/join", body: body)
            guard response.status == 200, let object = response.json else { throw V3.Failure.format }
            applySession(object, roomKey: invite.roomKey, host: false)
            isConnecting = false
            startEvents()
        } catch {
            isConnecting = false
            lastError = "加入临时链接失败"
            clearState()
        }
    }

    private func applySession(_ object: V3.JSONObject, roomKey: Data?, host: Bool) {
        sessionID = object["session_id"] as? String ?? ""
        code = TempCrypto.normalizeCode(object["code"] as? String ?? "")
        memberID = object["member_id"] as? String ?? ""
        token = object["token"] as? String ?? ""
        hostID = object["host_id"] as? String ?? ""
        hostPub = object["host_pub"] as? String ?? ""
        if let expiry = V3.int(object["expires_at"]) {
            expiresAt = Date(timeIntervalSince1970: TimeInterval(expiry))
        }
        self.roomKey = roomKey
        isHost = host
        hasRoomKey = roomKey != nil
        isActive = !sessionID.isEmpty && !memberID.isEmpty && !token.isEmpty
        members = parseMembers(object["members"])
        inviteLink = roomKey.map { TempCrypto.buildInviteLink(relay: relay, sessionID: sessionID, roomKey: $0) } ?? ""
    }

    private func startEvents() {
        eventTask?.cancel()
        eventTask = Task { [weak self] in
            var backoff: Double = 1.5
            while let self, !Task.isCancelled, self.isActive {
                do {
                    var request = try self.makeRequest("GET", "/api/temp/\(self.sessionID)/events", body: nil, timeout: 45)
                    request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
                    let (bytes, response) = try await V3HTTP.session(for: self.relay, sse: true).bytes(for: request)
                    let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                    if status == 404 || status == 401 || status == 403 {
                        self.clearState()
                        self.statusMessage = "临时房间已结束或失效"
                        return
                    }
                    guard status == 200 else { throw V3.Failure.format }
                    backoff = 1.5
                    try await V3HTTP.readEvents(bytes) { [weak self] event in
                        guard let self, self.isActive else { return false }
                        await self.handleEvent(event.type, data: event.data)
                        return self.isActive
                    }
                } catch {
                    if Task.isCancelled || !self.isActive { return }
                    self.statusMessage = "临时互联重连中…"
                }
                if Task.isCancelled || !self.isActive { return }
                try? await Task.sleep(nanoseconds: UInt64(backoff * 1_000_000_000))
                backoff = min(backoff * 2, 15)
            }
        }
    }

    private func handleEvent(_ event: String, data: Data) async {
        guard let object = V3.parseObject(data) else { return }
        switch event {
        case "ready":
            members = parseMembers(object["members"])
            if let grant = object["pending_key_grant"] as? V3.JSONObject {
                openGrant(grant)
            }
            if isHost, let pending = object["pending_joiners"] as? [Any] {
                for item in pending {
                    if let joiner = item as? V3.JSONObject {
                        await grantKey(to: joiner)
                    }
                }
            }
        case "members":
            members = parseMembers(object["members"])
        case "member_joined":
            if isHost, let pub = object["pub"] as? String, let target = object["member_id"] as? String {
                await grantKey(targetMemberID: target, pub: pub)
            }
        case "key_grant":
            openGrant(object)
        case "clip":
            openClip(object)
        case "closed":
            clearState()
        default:
            break
        }
    }

    private func grantKey(to object: V3.JSONObject) async {
        guard let id = object["member_id"] as? String, let pub = object["pub"] as? String else { return }
        await grantKey(targetMemberID: id, pub: pub)
    }

    private func grantKey(targetMemberID: String, pub: String) async {
        guard let privateKey,
              let roomKey,
              let peer = V3.b64uDecode(pub, length: 65),
              let (_, shared) = try? V3.ecdh(privateKey, peer: peer),
              let grant = try? TempCrypto.sealRoomKey(roomKey: roomKey, sharedSecret: shared,
                                                       sessionID: sessionID, targetMemberID: targetMemberID),
              let body = try? json([
                "target_member_id": targetMemberID,
                "nonce": grant.nonce,
                "sealed_key": grant.sealed
              ]) else {
            return
        }
        _ = try? await request("POST", "/api/temp/\(sessionID)/key-grant", body: body)
    }

    private func openGrant(_ object: V3.JSONObject) {
        let peerPub = members.first(where: { $0.isHost })?.pub.isEmpty == false
            ? (members.first(where: { $0.isHost })?.pub ?? "")
            : hostPub
        guard let privateKey,
              let nonce = object["nonce"] as? String,
              let sealed = object["sealed_key"] as? String,
              let target = object["target_member_id"] as? String,
              target == memberID,
              let peer = V3.b64uDecode(peerPub, length: 65),
              let (_, shared) = try? V3.ecdh(privateKey, peer: peer),
              let roomKey = try? TempCrypto.openRoomKey(nonce: nonce, sealed: sealed, sharedSecret: shared,
                                                        sessionID: sessionID, targetMemberID: memberID) else {
            return
        }
        self.roomKey = roomKey
        hasRoomKey = true
        inviteLink = TempCrypto.buildInviteLink(relay: relay, sessionID: sessionID, roomKey: roomKey)
        statusMessage = "临时房间密钥已就绪"
    }

    private func sendClipAsync(kind: String, inner: [String: Any]) async {
        guard isActive, let roomKey else { return }
        guard let body = try? JSONSerialization.data(withJSONObject: inner, options: []),
              let sealed = try? TempCrypto.sealClip(innerJSON: body, roomKey: roomKey, sessionID: sessionID,
                                                     senderID: memberID, metaKind: kind),
              let requestBody = try? json([
                "v": 1,
                "meta_kind": kind,
                "nonce": sealed.nonce,
                "ciphertext": sealed.ciphertext
              ]) else {
            return
        }
        _ = try? await request("POST", "/api/temp/\(sessionID)/clip", body: requestBody)
    }

    private func openClip(_ object: V3.JSONObject) {
        guard let id = object["id"] as? String,
              seenClipIDs.insert(id).inserted,
              let senderID = object["sender_id"] as? String,
              senderID != memberID,
              let metaKind = object["meta_kind"] as? String,
              let nonce = object["nonce"] as? String,
              let ciphertext = object["ciphertext"] as? String,
              let roomKey,
              let inner = try? TempCrypto.openClip(nonce: nonce, ciphertext: ciphertext, roomKey: roomKey,
                                                    sessionID: sessionID, senderID: senderID, metaKind: metaKind),
              let payload = try? JSONSerialization.jsonObject(with: inner) as? [String: Any],
              let hash = payload["sha256"] as? String else {
            return
        }
        let senderName = object["sender_name"] as? String ?? "临时设备"
        let platform = object["sender_platform"] as? String ?? ""
        if metaKind == "text",
           let text = payload["text"] as? String,
           sha256(Data(text.utf8)) == hash {
            onIncomingText?(text, senderName, platform)
        } else if metaKind == "image",
                  let encoded = payload["data_b64"] as? String,
                  let image = V3.b64uDecode(encoded),
                  sha256(image) == hash {
            onIncomingImage?(image, senderName, platform, payload["mime"] as? String ?? "image/png")
        }
    }

    private func request(_ method: String, _ path: String, body: Data?) async throws -> V3Response {
        let request = try makeRequest(method, path, body: body)
        let (data, response) = try await V3HTTP.readBody(
            request,
            using: V3HTTP.session(for: relay, sse: false),
            limit: 18 * 1024 * 1024
        )
        let http = response as? HTTPURLResponse
        var headers: [String: String] = [:]
        for (key, value) in http?.allHeaderFields ?? [:] {
            headers[String(describing: key).lowercased()] = String(describing: value)
        }
        return V3Response(status: http?.statusCode ?? 0, body: data, headers: headers)
    }

    private func makeRequest(_ method: String, _ path: String, body: Data?, timeout: TimeInterval = 20) throws -> URLRequest {
        guard let url = URL(string: relay + path) else { throw V3.Failure.format }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.timeoutInterval = timeout
        request.assumesHTTP3Capable = false
        if let body {
            request.httpBody = body
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        if isActive {
            request.setValue(memberID, forHTTPHeaderField: "X-Pola-Temp-Member")
            request.setValue(token, forHTTPHeaderField: "X-Pola-Temp-Token")
        }
        return request
    }

    private func json(_ object: [String: Any]) throws -> Data {
        try JSONSerialization.data(withJSONObject: object, options: [])
    }

    private func parseMembers(_ raw: Any?) -> [TempMember] {
        guard let list = raw as? [Any] else { return [] }
        return list.compactMap { item in
            guard let object = item as? V3.JSONObject,
                  let id = object["member_id"] as? String,
                  let name = object["name"] as? String,
                  let platform = object["platform"] as? String else {
                return nil
            }
            return TempMember(
                id: id,
                name: name,
                platform: platform,
                pub: object["pub"] as? String ?? "",
                isHost: object["is_host"] as? Bool ?? false,
                online: object["online"] as? Bool ?? false
            )
        }
    }

    private func sha256(_ data: Data) -> String {
        V3.hex(V3.sha256(data))
    }

    private func clearState() {
        eventTask?.cancel()
        eventTask = nil
        isConnecting = false
        roomKey?.withUnsafeMutableBytes { bytes in
            for index in 0..<bytes.count {
                bytes[index] = 0
            }
        }
        roomKey = nil
        privateKey = nil
        relay = ""
        memberID = ""
        token = ""
        hostID = ""
        hostPub = ""
        sessionID = ""
        code = ""
        inviteLink = ""
        expiresAt = nil
        members = []
        seenClipIDs.removeAll()
        isActive = false
        isHost = false
        hasRoomKey = false
        autoBidirectional = false
    }
}
