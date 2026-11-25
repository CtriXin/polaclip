import CryptoKit
import XCTest
@testable import PolaClip

/// Gate 1: every PROTOCOL_V3 §14 vector in `spec/v3/vectors.json` (87/87)
/// plus the negative / tamper cases (T1–T11, mailbox, lan_hint, pairing),
/// the §7.1 pairing-window model (N2/N3) and the §10.5 size checks.
final class V3VectorsTests: XCTestCase {
    static let vectorsURL = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("spec/v3/vectors.json")

    private var doc: [String: Any] = [:]
    private var inputs: [String: Any] { doc["inputs"] as! [String: Any] }
    private var cases: [String: Any] { doc["cases"] as! [String: Any] }

    override func setUpWithError() throws {
        let data = try Data(contentsOf: Self.vectorsURL)
        doc = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    private func bytes(_ start: UInt8, _ count: Int) -> Data { Data((0..<count).map { start &+ UInt8($0) }) }
    private func hx(_ s: String) -> Data { V3.hexDecode(s)! }
    private func input(_ k: String) -> String { inputs[k] as! String }

    /// Computes every §14 vector from the inputs.
    private func computeAll() throws -> [String: String] {
        var v: [String: String] = [:]
        let room = input("room_id"), member = input("device_id"), owner = input("owner_device_id")
        let third = input("third_device_id")
        let ts: Int64 = 1_764_057_600
        let g1 = try V3.groupKeys(roomID: room, groupSecret: hx(input("group_secret_1_hex")), epoch: 1)
        let ok = try V3.ownerKeys(roomID: room, ownerSecret: hx(input("owner_secret_hex")))
        let dk = try V3.deviceKeys(roomID: room, deviceID: member, deviceSecret: hx(input("device_secret_hex")))
        let g2 = try V3.groupKeys(roomID: room, groupSecret: hx(input("group_secret_2_hex")), epoch: 2)
        v["K1"] = V3.hex(g1.prk); v["K2"] = V3.hex(g1.content); v["K3"] = V3.hex(g1.groupMac)
        v["K4"] = V3.hex(ok.prk); v["K5"] = V3.hex(ok.authRelay); v["K6"] = V3.hex(ok.authLan)
        v["K8"] = V3.hex(dk.prk); v["K9"] = V3.hex(dk.relayAuth); v["K10"] = V3.hex(dk.lanAuth); v["K11"] = V3.hex(dk.wrap)
        v["K12"] = V3.deviceSecretHash(hx(input("device_secret_hex"))); v["K13"] = V3.hex(g2.content)

        // E: envelopes
        let inst = V3.b64u(hx(input("instance_id_hex")))
        v["E1"] = inst
        func env(_ seq: UInt64, _ mk: String, _ eph: Bool, _ ttl: Int, _ target: String) -> V3.Envelope {
            V3.Envelope(roomID: room, keyEpoch: 1, senderDeviceID: member, instanceID: inst, seq: seq, ts: ts,
                        metaKind: mk, ephemeral: eph, ttlSeconds: ttl, targetDeviceID: target)
        }
        var text = env(42, "text", false, 0, "")
        let textRaw = Data("hello polaclip".utf8)
        let textInner = try V3.buildInner(kind: "text", mime: nil, raw: textRaw)
        try text.seal(contentKey: g1.content, nonce: bytes(0x00, 12), inner: textInner)
        v["E2"] = String(data: text.aad, encoding: .utf8); v["E3"] = V3.hex(V3.sha256(text.aad))
        v["E4"] = String(data: V3.innerHeaderJSON(kind: "text", mime: nil, raw: textRaw), encoding: .utf8)
        v["E5"] = V3.hex(textInner); v["E6"] = text.nonce; v["E7"] = text.ciphertext
        let e8 = text.marshal()
        v["E8"] = String(data: e8, encoding: .utf8)

        var otp = env(43, "text", true, 60, "")
        let otpRaw = Data("482916".utf8)
        try otp.seal(contentKey: g1.content, nonce: bytes(0x40, 12), inner: try V3.buildInner(kind: "otp", mime: nil, raw: otpRaw))
        v["E9"] = String(data: otp.aad, encoding: .utf8)
        v["E10"] = String(data: V3.innerHeaderJSON(kind: "otp", mime: nil, raw: otpRaw), encoding: .utf8)
        v["E11"] = otp.nonce; v["E12"] = otp.ciphertext

        var img = env(44, "image", false, 0, owner)
        let png = hx("89504e470d0a1a0a0000000d49484452")
        let imgInner = try V3.buildInner(kind: "image", mime: "image/png", raw: png)
        try img.seal(contentKey: g1.content, nonce: bytes(0x50, 12), inner: imgInner)
        v["E13"] = String(data: img.aad, encoding: .utf8)
        v["E14"] = String(data: V3.innerHeaderJSON(kind: "image", mime: "image/png", raw: png), encoding: .utf8)
        v["E15"] = V3.hex(imgInner); v["E16"] = img.nonce; v["E17"] = img.ciphertext

        // L: size limits (L2 = longest field renderings: "image", "false", ttl 3600 — a pure length bound)
        let ctBytes = 4 + V3.maxHeader + V3.maxRawBytes + 16
        let ctChars = (ctBytes * 4 + 2) / 3
        var worst = V3.Envelope(roomID: room, keyEpoch: UInt32.max, senderDeviceID: member, instanceID: inst,
                                seq: V3.maxSeq, ts: 9_999_999_999, metaKind: "image", ephemeral: false, ttlSeconds: 3600,
                                targetDeviceID: owner)
        worst.nonce = V3.b64u(bytes(0, 12))
        worst.ciphertext = String(repeating: "A", count: ctChars)
        v["L1"] = String(V3.maxRawBytes); v["L2"] = String(worst.marshal().count); v["L3"] = String(ctChars)
        v["L4"] = String(V3.envelopeOverhead); v["L5"] = String(5_242_880 + V3.envelopeOverhead)
        v["L6"] = String(262_144 + V3.envelopeOverhead)
        v["L7"] = "{\"error\":\"quota\",\"limit\":\"max_image_bytes\"}"

        // R: request signing
        let nonce = V3.b64u(hx(input("request_nonce_hex")))
        let clipPath = "/r/\(room)/api/clip"
        v["R1"] = V3.hex(V3.sha256(e8))
        let r2 = V3.canonical(.req, method: "POST", path: clipPath, rawQuery: "", deviceID: member, ts: ts, nonce: nonce, body: e8)
        v["R2"] = String(data: r2, encoding: .utf8)
        v["R3"] = V3.sign(key: dk.relayAuth, r2)
        v["R4"] = V3.sign(key: ok.authRelay, V3.canonical(.owner, method: "POST", path: clipPath, rawQuery: "", deviceID: member, ts: ts, nonce: nonce, body: e8))
        let r5 = V3.canonical(.req, method: "GET", path: "/r/\(room)/api/events", rawQuery: "meta=1&since=AAECAwQF:7", deviceID: member, ts: ts, nonce: nonce, body: Data())
        v["R5"] = String(data: r5, encoding: .utf8); v["R6"] = V3.sign(key: dk.relayAuth, r5)
        v["R7"] = V3.sign(key: g1.groupMac, V3.canonical(.req, method: "POST", path: "/api/clip", rawQuery: "", deviceID: member, ts: ts, nonce: nonce, body: e8))
        let base = input("relay_base_url")
        v["R8"] = base + clipPath
        v["R9"] = V3.signedPath(base: base, fullURL: base + clipPath)
        let r10 = Data("{\"owner_auth\":\"\(V3.b64u(ok.authRelay))\",\"device\":{\"device_id\":\"\(member)\",\"relay_auth_key\":\"\(V3.b64u(dk.relayAuth))\"},\"epoch\":1}".utf8)
        v["R10"] = String(data: r10, encoding: .utf8)
        let initPath = "/r/\(room)/api/room/init"
        v["R11"] = V3.sign(key: dk.relayAuth, V3.canonical(.req, method: "POST", path: initPath, rawQuery: "", deviceID: member, ts: ts, nonce: nonce, body: r10))
        let admin = hx(input("admin_token_hex"))
        v["R12"] = V3.b64u(admin)
        v["R13"] = V3.sign(key: admin, V3.canonical(.admin, method: "POST", path: initPath, rawQuery: "", deviceID: member, ts: ts, nonce: nonce, body: r10))

        // X: mailbox + LAN
        let roster2 = [V3.RosterEntry(deviceID: owner, name: "Owner Mac", platform: "macos", role: "owner"),
                       V3.RosterEntry(deviceID: member, name: "Test Pixel", platform: "android", role: "member")]
        var rekey = V3.MailboxMsg(kind: "rekey", roomID: room, deviceID: member, keyEpoch: 2, rosterRev: 2)
        let x2 = V3.mailboxPlaintext(kind: "rekey", epoch: 2, rev: 2, groupSecret: hx(input("group_secret_2_hex")),
                                     roster: roster2, issuedBy: owner, ts: ts)
        try rekey.seal(wrapKey: dk.wrap, nonce: bytes(0x10, 12), plaintext: x2)
        v["X1"] = String(data: rekey.aad, encoding: .utf8); v["X2"] = String(data: x2, encoding: .utf8); v["X3"] = rekey.ciphertext
        var rost = V3.MailboxMsg(kind: "roster", roomID: room, deviceID: member, keyEpoch: 1, rosterRev: 3)
        let x5 = V3.mailboxPlaintext(kind: "roster", epoch: 1, rev: 3, groupSecret: nil,
                                     roster: roster2 + [V3.RosterEntry(deviceID: third, name: "Office PC", platform: "windows", role: "member")],
                                     issuedBy: owner, ts: ts)
        try rost.seal(wrapKey: dk.wrap, nonce: bytes(0x18, 12), plaintext: x5)
        v["X4"] = String(data: rost.aad, encoding: .utf8); v["X5"] = String(data: x5, encoding: .utf8); v["X6"] = rost.ciphertext
        v["X7"] = String(ts / 86400); v["X8"] = V3.mdnsTag(groupMac: g1.groupMac, roomID: room, unix: ts)
        let n = V3.b64u(hx(input("lan_hello_n_hex")))
        v["X9"] = n; v["X10"] = V3.lanHelloProof(groupMac: g1.groupMac, roomID: room, deviceID: member, n: n)
        v["X11"] = try V3.sealLanHint(contentKey: g1.content, roomID: room, epoch: 1, deviceID: member,
                                      lanURL: input("lan_url"), nonce: bytes(0x20, 12))

        // P: pairing
        let ejScalar = V3.sha256(Data("polaclip-v3-test-eJ".utf8)), ehScalar = V3.sha256(Data("polaclip-v3-test-eH".utf8))
        let eJ = try P256.KeyAgreement.PrivateKey(rawRepresentation: ejScalar)
        let eH = try P256.KeyAgreement.PrivateKey(rawRepresentation: ehScalar)
        let EJ = eJ.publicKey.x963Representation, EH = eH.publicKey.x963Representation
        let (z, dh) = try V3.ecdh(eJ, peer: EH)
        let (_, dh2) = try V3.ecdh(eH, peer: EJ)
        XCTAssertEqual(dh, dh2)
        let nJ = bytes(0x70, 16), nH = bytes(0x80, 16), sid = bytes(0x90, 16)
        v["P1"] = V3.hex(ejScalar); v["P2"] = V3.hex(ehScalar); v["P3"] = V3.b64u(EJ); v["P4"] = V3.b64u(EH)
        v["P5"] = V3.hex(z); v["P6"] = V3.hex(dh); v["P7"] = V3.b64u(nJ); v["P8"] = V3.b64u(nH); v["P9"] = V3.b64u(sid)
        v["P10"] = V3.b64u(V3.pairCommit(EJ: EJ, nJ: nJ))
        let name = input("pair_name"), plat = input("pair_platform")
        let thL = V3.transcript(sid: sid, EH: EH, nH: nH, EJ: EJ, nJ: nJ, name: name, platform: plat, mode: "lan")
        let kL = V3.pairKeys(th: thL, dh: dh, s: Data())
        v["P11"] = V3.hex(thL); v["P12"] = V3.hex(kL.seal); v["P13"] = V3.hex(kL.confirm)
        v["P14"] = V3.b64u(V3.proofJ(kConfirm: kL.confirm, th: thL)); v["P15"] = V3.b64u(V3.proofH(kConfirm: kL.confirm, th: thL))
        v["P16"] = V3.sas(th: thL, dh: dh)
        v["P17"] = V3.b64u(try V3.sealGrant(kSeal: kL.seal, th: thL, nonce: bytes(0xa0, 12),
                                            grant: Data("{\"v\":3,\"room_id\":\"\(room)\"}".utf8)))
        let it = hx(input("invite_token_hex"))
        let thI = V3.transcript(sid: sid, EH: EH, nH: nH, EJ: EJ, nJ: nJ, name: name, platform: plat, mode: "invite")
        let kI = V3.pairKeys(th: thI, dh: dh, s: it)
        v["P18"] = V3.b64u(it); v["P19"] = V3.hex(thI); v["P20"] = V3.hex(kI.seal); v["P21"] = V3.hex(kI.confirm)
        v["P22"] = V3.b64u(V3.proofJ(kConfirm: kI.confirm, th: thI)); v["P23"] = V3.b64u(V3.proofH(kConfirm: kI.confirm, th: thI))
        v["P24"] = V3.sas(th: thI, dh: dh)
        var wrong = it; wrong[wrong.count - 1] ^= 0x01
        v["P25"] = V3.b64u(V3.proofJ(kConfirm: V3.pairKeys(th: thI, dh: dh, s: wrong).confirm, th: thI))
        let slot = V3.slotToken(inviteToken: it)
        v["P26"] = V3.b64u(slot); v["P27"] = V3.slotTokenHash(slot)
        return v
    }

    func testAll87Vectors() throws {
        let vectors = try XCTUnwrap(doc["vectors"] as? [[String: Any]])
        XCTAssertEqual(doc["vector_count"] as? Int, 87)
        XCTAssertEqual(vectors.count, 87)
        let computed = try computeAll()
        var passed = 0
        for vec in vectors {
            let id = vec["id"] as! String
            let want = vec["value"] as! String
            guard let got = computed[id] else { XCTFail("vector \(id) not computed"); continue }
            if got == want { passed += 1 } else { XCTFail("\(id) \(vec["name"] ?? ""): got \(got) want \(want)") }
        }
        XCTAssertNil(computed["K7"], "K7 registry_key is withdrawn (N1)")
        XCTAssertEqual(passed, 87, "V3 vectors passed \(passed)/87")
        print("V3VectorsTests: \(passed)/87 vectors passed")
    }

    func testNegativeTamperCases() throws {
        let neg = try XCTUnwrap(cases["negative"] as? [[String: Any]])
        XCTAssertEqual(neg.count, 20)
        var checked = Set<String>()
        for c in neg {
            let id = c["id"] as! String
            switch c["op"] as! String {
            case "gcm_open":
                let key = hx(c["key_hex"] as! String)
                let nonce = V3.b64uDecode(c["nonce"] as! String, length: 12)!
                let ct = V3.b64uDecode(c["ciphertext"] as! String)!
                let aad = hx(c["aad_hex"] as! String)
                XCTAssertThrowsError(try V3.gcmOpen(key: key, nonce: nonce, sealed: ct, aad: aad), id)
            case "parse_inner":
                let inner = hx(c["inner_hex"] as! String)
                let r = try? V3.parseInner(inner, metaKind: c["meta_kind"] as! String, ephemeral: c["ephemeral"] as! Bool)
                if c["expect"] as! String == "accept" {
                    XCTAssertEqual(r.map { V3.hex($0.1) }, c["expect_raw_hex"] as? String, id)
                } else {
                    XCTAssertNil(r, id)
                }
            case "proof":
                XCTAssertNotEqual(c["value"] as? String, try computeAll()["P22"], id)
                XCTAssertEqual(c["value"] as? String, try computeAll()["P25"], id)
            default:
                XCTFail("unknown op for \(id)")
            }
            checked.insert(id)
        }
        for t in 1...11 { XCTAssertTrue(checked.contains("T\(t)"), "T\(t) missing") }
    }

    /// Positive round trips of the case inputs (envelopes, mailbox, lan_hint, grant).
    func testCaseRoundTrips() throws {
        for e in try XCTUnwrap(cases["envelopes"] as? [[String: Any]]) {
            let envJSON = Data((e["envelope_json"] as! String).utf8)
            guard case .ok(let env) = V3.parseEnvelopeStrict(envJSON) else { return XCTFail("strict parse \(e["name"]!)") }
            XCTAssertEqual(env.marshal(), envJSON)
            let inner = try env.open(contentKey: hx(e["content_key_hex"] as! String))
            let (h, raw) = try V3.parseInner(inner, metaKind: env.metaKind, ephemeral: env.ephemeral)
            XCTAssertEqual(h.kind, e["inner_kind"] as? String)
            XCTAssertEqual(V3.hex(raw), e["raw_hex"] as? String)
            // Strict schema (S11): unknown top-level field / non-e2ee / bad meta_kind.
            var o = try XCTUnwrap(V3.parseObject(envJSON)); o["dedup_tag"] = "x"
            XCTAssertEqual(V3.parseEnvelopeStrict(try JSONSerialization.data(withJSONObject: o)), .unknownField)
            o = try XCTUnwrap(V3.parseObject(envJSON)); o["kind"] = "text"
            XCTAssertEqual(V3.parseEnvelopeStrict(try JSONSerialization.data(withJSONObject: o)), .e2eeRequired)
            o = try XCTUnwrap(V3.parseObject(envJSON)); o["meta_kind"] = "otp"
            XCTAssertEqual(V3.parseEnvelopeStrict(try JSONSerialization.data(withJSONObject: o)), .badRequest)
        }
        let room = input("room_id"), member = input("device_id"), owner = input("owner_device_id")
        for m in try XCTUnwrap(cases["mailbox"] as? [[String: Any]]) {
            let msg = try XCTUnwrap(V3.MailboxMsg.from(m["message"]))
            let pt = try msg.open(wrapKey: hx(m["wrap_key_hex"] as! String))
            XCTAssertEqual(String(data: pt, encoding: .utf8), m["plaintext"] as? String)
            let plain = try XCTUnwrap(V3.checkMailboxPlain(msg, plaintext: pt, ownerID: owner, selfID: member))
            XCTAssertEqual(plain.kind, msg.kind)
            XCTAssertNil(V3.checkMailboxPlain(msg, plaintext: pt, ownerID: member, selfID: member), "issued_by must be the owner")
        }
        let k2 = try V3.groupKeys(roomID: room, groupSecret: hx(input("group_secret_1_hex")), epoch: 1)
        let hint = ((cases["lan"] as! [String: Any])["lan_hint"] as! [String: Any])["value"] as! String
        XCTAssertEqual(try V3.openLanHint(contentKey: k2.content, roomID: room, epoch: 1, deviceID: member, hint: hint), "http://192.168.1.20:8766")
        XCTAssertThrowsError(try V3.openLanHint(contentKey: k2.content, roomID: room, epoch: 1, deviceID: owner, hint: hint))
        // grant AAD binds TH
        let g = (cases["pairing"] as! [String: Any])["grant"] as! [String: Any]
        let pt = try V3.gcmOpen(key: hx("c9823ce3ea530b80d8b219bbb8762ccfc67a3c518b78b8f921ef6935d6bb5578"),
                                nonce: V3.b64uDecode(g["nonce"] as! String)!, sealed: V3.b64uDecode(g["ciphertext"] as! String)!,
                                aad: hx(g["aad_hex"] as! String))
        XCTAssertEqual(String(data: pt, encoding: .utf8), g["plaintext"] as? String)
    }

    func testRequestCasesAndBasePath() throws {
        for r in try XCTUnwrap(cases["requests"] as? [[String: Any]]) {
            let label = V3.Label(rawValue: r["label"] as! String)!
            let body = Data((r["body"] as! String).utf8)
            let c = V3.canonical(label, method: r["method"] as! String, path: r["path"] as! String, rawQuery: r["raw_query"] as! String,
                                 deviceID: r["device_id"] as! String, ts: Int64(r["ts"] as! Int), nonce: r["nonce"] as! String, body: body)
            XCTAssertEqual(String(data: c, encoding: .utf8), r["canonical"] as? String, r["id"] as! String)
            XCTAssertEqual(V3.sign(key: hx(r["key_hex"] as! String), c), r["signature"] as? String, r["id"] as! String)
        }
        let bp = cases["base_path"] as! [String: Any]
        XCTAssertEqual(V3.signedPath(base: bp["base"] as! String, fullURL: bp["full_url"] as! String), bp["signed_path"] as? String)
    }

    func testLimitsAndSizeChecks() throws {
        let l = cases["limits"] as! [String: Any]
        let c = l["constants"] as! [String: Int]
        XCTAssertEqual(c["MAX_RAW_BYTES"], V3.maxRawBytes); XCTAssertEqual(c["MAX_BODY"], V3.maxBody)
        XCTAssertEqual(c["MAX_HEADER"], V3.maxHeader); XCTAssertEqual(c["ENVELOPE_OVERHEAD"], V3.envelopeOverhead)
        XCTAssertEqual(c["COMMIT_QUOTA_PER_MODE"], V3.commitQuotaPerMode); XCTAssertEqual(c["SAS_ATTEMPTS"], V3.sasAttempts)
        XCTAssertEqual(c["PAIR_WINDOW_SECONDS"], V3.pairWindowSeconds)
        for s in l["size_checks"] as! [[String: Any]] {
            let ct = (s["header_len"] as! Int) + 4 + (s["raw_len"] as! Int) + 16
            XCTAssertEqual(ct, s["ciphertext_decoded_len"] as? Int)
            XCTAssertEqual(ct <= (s["relay_limit"] as! Int) ? "accept" : "quota", s["expect"] as? String)
        }
        // Padding is capped under a public relay's text limit (§4.7).
        XCTAssertEqual(V3.paddedLength(for: 300, relayTextCap: nil), 1024)
        XCTAssertLessThanOrEqual(V3.paddedLength(for: 262_000, relayTextCap: 262_144) + 16, 262_144 + V3.envelopeOverhead)
    }

    /// §7.1 / §7.3 pairing-window model (N2 / N3) driven by `cases.pair_window`.
    func testPairWindowModel() throws {
        let invite = V3.b64uDecode("wMHCw8TFxsfIycrLzM3Oz9DR0tPU1dbX2Nna29zd3t8")!
        for scenario in try XCTUnwrap(cases["pair_window"] as? [[String: Any]]) {
            let name = scenario["name"] as! String
            var w = V3PairWindow(inviteToken: invite, opensAt: Date(), now: Date())
            var ids: [String] = []
            for s in scenario["sessions"] as? [[String: Any]] ?? [] {
                ids.append(w.testInsertSession(mode: s["mode"] as! String, sas: s["sas"] as! String, verified: s["verified"] as! Bool))
            }
            for step in scenario["steps"] as! [[String: Any]] {
                switch step["op"] as! String {
                case "commit":
                    let slot: Data? = switch step["slot_token"] as! String {
                    case "valid": V3.slotToken(inviteToken: invite)
                    case "wrong": V3.random(32)
                    default: nil
                    }
                    let st = w.admitCommit(mode: step["mode"] as! String, slotToken: slot, now: Date())
                    XCTAssertEqual(st, step["expect_status"] as? Int, name)
                case "enter_sas":
                    let r = w.enterSAS(step["sas"] as! String, now: Date())
                    let want = step["expect_match"] as! Int
                    if want >= 0 { XCTAssertEqual(r.matched, ids[want], name) } else { XCTAssertNil(r.matched, name) }
                    XCTAssertEqual(w.isOpen, step["expect_window_open"] as? Bool, name)
                default: XCTFail("op")
                }
            }
            if let ec = scenario["expect_commits"] as? [String: Int] {
                XCTAssertEqual(w.commits["lan"], ec["lan"]); XCTAssertEqual(w.commits["invite"], ec["invite"])
            }
        }
    }

    func testPairURIAndReplay() throws {
        let u = V3.PairURI(via: .relay, relay: RelayConfig.exampleRelayURL + "/polaclip", room: input("room_id"),
                           sid: V3.random(16), inviteToken: V3.random(32), exp: 1_764_057_720, name: "Owner Mac")
        XCTAssertEqual(V3.PairURI.parse(u.string), u)
        XCTAssertNil(V3.PairURI.parse(u.string + "&x=1"))
        XCTAssertNil(V3.PairURI.parse(u.string.replacingOccurrences(of: "https%3A%2F%2F", with: "https%3A%2F%2Fuser%40")))
        XCTAssertNil(V3.PairURI.parse(u.string.replacingOccurrences(of: "https", with: "http")), "relay must be https")
        XCTAssertNil(V3.PairURI.parse("polaclip://e2ee?relay=x&room=y&auth=z&key=k"))
        XCTAssertTrue(V3.PairURI.isLegacy("polaclip://pair?hub=http://1.2.3.4&token=x"))
        let lan = V3.PairURI(via: .lan, hub: "http://192.168.1.20:8766", sid: V3.random(16), inviteToken: V3.random(32), exp: 9, name: "A B")
        XCTAssertEqual(V3.PairURI.parse(lan.string), lan)
        XCTAssertNil(V3.PairURI.parse(lan.string.replacingOccurrences(of: "192.168.1.20", with: "8.8.8.8")))

        var g = V3ReplayGuard()
        XCTAssertTrue(g.accept(sender: "a", instance: "i", seq: 5))
        XCTAssertFalse(g.accept(sender: "a", instance: "i", seq: 5))
        XCTAssertTrue(g.accept(sender: "a", instance: "i", seq: 3))
        XCTAssertTrue(g.accept(sender: "a", instance: "i", seq: 100))
        XCTAssertFalse(g.accept(sender: "a", instance: "i", seq: 30), "below the 64-wide window")
        XCTAssertTrue(g.accept(sender: "a", instance: "j", seq: 1))
        XCTAssertEqual(V3.sanitizeLanURL("http://192.168.1.20:8766"), "http://192.168.1.20:8766")
        XCTAssertNil(V3.sanitizeLanURL("http://8.8.8.8:80"))
        XCTAssertNil(V3.sanitizeLanURL("http://u@10.0.0.1:1"))
        XCTAssertEqual(RelayConfig.defaultRelayURL, "https://polaclip.evilsngx.ccwu.cc")
        XCTAssertEqual(RelayConfig.effectiveRelay(grant: "", user: "https://relay.example.com/"), "https://relay.example.com")
        XCTAssertEqual(RelayConfig.effectiveRelay(grant: "https://a.example.com", user: "https://relay.example.com"), "https://a.example.com")
        XCTAssertEqual(RelayConfig.effectiveRelay(grant: nil, user: nil), "https://polaclip.evilsngx.ccwu.cc")
        XCTAssertEqual(RelayConfig.effectiveRelay(grant: nil, user: nil, fallback: ""), "")
    }
}
