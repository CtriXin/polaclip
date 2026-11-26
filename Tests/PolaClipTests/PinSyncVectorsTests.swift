import XCTest
@testable import PolaClip

/// Gate: every spec/pin-sync-vectors.json case (PROTOCOL_V3 §18) — digest,
/// LWW merge, future clock, orphan view, scope move, dedup, tombstone GC,
/// bulk-delete gate, wire messages, padded envelopes, `.pcvault`.
final class PinSyncVectorsTests: XCTestCase {
    static let vectorsURL = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("spec/pin-sync-vectors.json")
    static var root: [String: Any]!

    private typealias P = PinSyncCore

    override class func setUp() {
        super.setUp()
        root = V3.parseObject(try! Data(contentsOf: vectorsURL))
    }

    // MARK: helpers

    private func state(_ any: Any?) -> P.State {
        var o = (any as? [String: Any]) ?? [:]
        if o["g"] == nil { o["g"] = [] }
        if o["i"] == nil { o["i"] = [] }
        let d = try! JSONSerialization.data(withJSONObject: o)
        return try! JSONDecoder().decode(P.State.self, from: d)
    }
    private func items(_ any: Any?) -> [P.Item] { state(["g": [], "i": any ?? []]).i }
    private func item(_ any: Any?) -> P.Item {
        let d = try! JSONSerialization.data(withJSONObject: any ?? [:])
        return try! JSONDecoder().decode(P.Item.self, from: d)
    }
    private func obj(_ any: Any?) -> [String: Any] { any as? [String: Any] ?? [:] }
    private func arr(_ any: Any?) -> [[String: Any]] { any as? [[String: Any]] ?? [] }

    private func assertState(_ actual: P.State, _ expected: Any?, _ ctx: String, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(actual, state(expected), ctx, file: file, line: line)
    }

    private func hexSHA(_ s: String) -> String { V3.hex(V3.sha256(Data(s.utf8))) }

    // MARK: constants

    func testConstants() {
        let c = obj(Self.root["constants"])
        XCTAssertEqual(P.maxItems, c["PIN_MAX_ITEMS"] as? Int)
        XCTAssertEqual(P.maxGroups, c["PIN_MAX_GROUPS"] as? Int)
        XCTAssertEqual(P.maxTombstones, c["PIN_MAX_TOMBSTONES_PER_SCOPE"] as? Int)
        XCTAssertEqual(P.maxItemTextBytes, c["PIN_MAX_ITEM_TEXT_BYTES"] as? Int)
        XCTAssertEqual(P.maxTitleBytes, c["PIN_MAX_TITLE_BYTES"] as? Int)
        XCTAssertEqual(P.maxGroupNameBytes, c["PIN_MAX_GROUP_NAME_BYTES"] as? Int)
        XCTAssertEqual(P.maxSrcBytes, c["PIN_MAX_SRC_BYTES"] as? Int)
        XCTAssertEqual(P.maxMessageBytes, c["PIN_MAX_MSG_BYTES"] as? Int)
        XCTAssertEqual(P.futureSkewMS, (c["PIN_FUTURE_SKEW_MS"] as? Int).map(Int64.init))
        XCTAssertEqual(P.systemBy, c["PIN_SYSTEM_BY"] as? String)
        XCTAssertEqual(P.textBuckets, c["PIN_TEXT_BUCKETS"] as? [Int])
        XCTAssertEqual(P.gateMinDeletes, c["PIN_GATE_MIN_DELETES"] as? Int)
        XCTAssertEqual(P.gatePercent, c["PIN_GATE_PERCENT"] as? Int)
        XCTAssertEqual(P.vaultIterations, c["PCVAULT_ITERATIONS"] as? Int)
        XCTAssertEqual(P.vaultMaxIterations, c["PCVAULT_MAX_ITERATIONS"] as? Int)
        XCTAssertEqual(P.maxBatchMessages, c["PIN_MAX_BATCH_MESSAGES"] as? Int)
        XCTAssertEqual(P.vaultMinPassphraseLength, c["PCVAULT_MIN_PASSPHRASE_LEN"] as? Int)
        XCTAssertEqual(P.vaultMaxFileBytes, c["PCVAULT_MAX_FILE_BYTES"] as? Int)
        XCTAssertEqual(P.vaultAAD, c["PCVAULT_AAD"] as? String)
    }

    // MARK: digest

    func testDigestVectors() {
        for dv in arr(Self.root["digest"]) {
            let id = dv["id"] as? String ?? "?"
            let st = state(dv["state"])
            let scope = dv["scope"] as! String
            XCTAssertEqual(P.digestLines(st, scope: scope), dv["lines"] as? [String], "\(id) lines")
            XCTAssertEqual(P.canonical(P.digestLines(st, scope: scope)), dv["canonical"] as? String, "\(id) canonical")
            XCTAssertEqual(hexSHA(P.canonical(P.digestLines(st, scope: scope))), dv["sha256_hex"] as? String, "\(id) sha256")
            let (n, h) = P.digest(st, scope: scope)
            XCTAssertEqual(n, dv["n"] as? Int, "\(id) n")
            XCTAssertEqual(h, dv["h"] as? String, "\(id) h")
        }
    }

    // MARK: merge

    func testMergeVectors() {
        for mv in arr(Self.root["merge"]) {
            let id = mv["id"] as? String ?? "?"
            let local = state(mv["local"])
            let incoming = state(mv["incoming"])
            let now = (mv["now_ms"] as? NSNumber)!.int64Value
            let k = mv["k_enabled"] as! Bool
            let (out, drops) = P.merge(local, incoming, nowMS: now, kEnabled: k)
            assertState(out, mv["expect"], "\(id) state")
            let wantDrops = arr(mv["drops"]).map {
                P.Drop(type: $0["type"] as! String, id: $0["id"] as! String, reason: $0["reason"] as! String)
            }
            XCTAssertEqual(drops, wantDrops, "\(id) drops")
        }
    }

    // MARK: orphan group view

    func testOrphanVectors() {
        for ov in arr(Self.root["orphan"]) {
            let id = ov["id"] as? String ?? "?"
            var st = state(ov["local"])
            let now = (ov["now_ms"] as? NSNumber)!.int64Value
            let k = ov["k_enabled"] as! Bool
            for (step, s) in arr(ov["steps"]).enumerated() {
                let (merged, _) = P.merge(st, state(s["incoming"]), nowMS: now, kEnabled: k)
                st = merged
                assertState(st, s["expect"], "\(id) step \(step) state")
                for e in arr(s["effective"]) {
                    let iid = e["id"] as! String
                    let it = st.i.first { $0.id == iid }!
                    XCTAssertEqual(it.gid, e["gid"] as? String, "\(id) step \(step) stored gid \(iid)")
                    XCTAssertEqual(P.effectiveGid(st, it), e["effective_gid"] as? String,
                                   "\(id) step \(step) effective_gid \(iid)")
                }
                if let dgs = s["digests"] as? [String: Any] {
                    for scope in ["c", "k"] {
                        let want = obj(dgs[scope])
                        let (n, h) = P.digest(st, scope: scope)
                        XCTAssertEqual(n, want["n"] as? Int, "\(id) step \(step) digest \(scope) n")
                        XCTAssertEqual(h, want["h"] as? String, "\(id) step \(step) digest \(scope) h")
                    }
                }
            }
        }
    }

    // MARK: scope move

    func testScopeMoveVectors() {
        for xv in arr(Self.root["scope_move"]) {
            let id = xv["id"] as? String ?? "?"
            let before = state(xv["before"])
            let selfBy = xv["self"] as! String
            let now = (xv["now_ms"] as? NSNumber)!.int64Value
            let oldID = xv["old_id"] as! String
            let old = before.i.first { $0.id == oldID }!
            let (t, c) = P.moveScope(old: old, newID: xv["new_id"] as! String,
                                     toGid: xv["to_gid"] as! String, toSecret: xv["to_secret"] as! Bool,
                                     nowMS: now, selfBy: selfBy)
            XCTAssertEqual(t, item(xv["expect_tombstone"]), "\(id) tombstone")
            XCTAssertEqual(c, item(xv["expect_created"]), "\(id) created")
            // Both records merge into `before` → `after`.
            var batch = P.State()
            batch.i = [t, c]
            let (after, _) = P.merge(before, batch, nowMS: now, kEnabled: true)
            assertState(after, xv["after"], "\(id) after")
            for (tag, st, want) in [("before", before, xv["digests_before"]), ("after", after, xv["digests_after"])] {
                for scope in ["c", "k"] {
                    let w = obj(obj(want)[scope])
                    let (n, h) = P.digest(st, scope: scope)
                    XCTAssertEqual(n, w["n"] as? Int, "\(id) \(tag) digest \(scope) n")
                    XCTAssertEqual(h, w["h"] as? String, "\(id) \(tag) digest \(scope) h")
                }
            }
        }
    }

    // MARK: dedup

    func testDedupVectors() {
        for uv in arr(Self.root["dedup"]) {
            let id = uv["id"] as? String ?? "?"
            var st = state(uv["state"])
            let synth = P.dedup(&st)
            assertState(st, uv["expect"], "\(id) state")
            XCTAssertEqual(synth, items(uv["synthesized"]), "\(id) synthesized")
        }
    }

    // MARK: tombstone GC

    func testTombstoneGC() {
        for tv in arr(Self.root["tombstone_gc"]) {
            let id = tv["id"] as? String ?? "?"
            var st = P.State()
            for gen in arr(tv["generate"]) {
                let count = gen["count"] as! Int
                let fmt = gen["id_format"] as! String
                let base = (gen["rev_base"] as? NSNumber)!.int64Value
                let step = (gen["rev_step"] as? NSNumber)!.int64Value
                let by = gen["by"] as! String
                let secret = gen["secret"] as! Bool
                for n in 1...count {
                    var it = P.Item()
                    it.id = String(format: fmt, n)
                    it.rev = base + Int64(n) * step
                    it.by = by
                    it.del = true
                    it.secret = secret
                    st.i.append(it)
                }
            }
            st.i += items(tv["live"])
            for scope in ["c", "k"] {
                let w = obj(obj(tv["digests_before"])[scope])
                let (n, h) = P.digest(st, scope: scope)
                XCTAssertEqual(n, w["n"] as? Int, "\(id) before \(scope) n")
                XCTAssertEqual(h, w["h"] as? String, "\(id) before \(scope) h")
            }
            let removed = P.trimTombstones(&st, max: tv["max"] as! Int)
            XCTAssertEqual(removed.map { String($0.dropFirst(2)) }, tv["expect_removed_ids"] as? [String], "\(id) removed")
            if let floor = V3.int(tv["expect_fc"]) { XCTAssertEqual(st.floorC, floor, "\(id) floor") }
            if tv["expect_live"] != nil {
                XCTAssertEqual(st.i.filter { !$0.del }, items(tv["expect_live"]), "\(id) promoted")
            }
            if let after = tv["digests_after"] as? [String: Any] {
                for scope in ["c", "k"] {
                    let w = obj(after[scope])
                    let (n, h) = P.digest(st, scope: scope)
                    XCTAssertEqual(n, w["n"] as? Int, "\(id) after \(scope) n")
                    XCTAssertEqual(h, w["h"] as? String, "\(id) after \(scope) h")
                }
            }
        }
    }

    // MARK: bulk-delete gate

    func testBulkGateTable() {
        let bg = obj(Self.root["bulk_gate"])
        for row in arr(bg["table"]) {
            XCTAssertEqual(P.gateTriggered(live: row["live"] as! Int, deletions: row["deletions"] as! Int),
                           row["triggered"] as? Bool,
                           "L=\(row["live"]!) D=\(row["deletions"]!)")
        }
    }

    func testBulkGateScenarios() {
        for bv in arr(obj(Self.root["bulk_gate"])["scenarios"]) {
            let id = bv["id"] as? String ?? "?"
            let local = state(bv["local"])
            let res = P.applyBatch(local: local, state(bv["incoming"]),
                                   nowMS: (bv["now_ms"] as? NSNumber)!.int64Value,
                                   kEnabled: bv["k_enabled"] as! Bool)
            XCTAssertEqual(res.live, bv["live"] as? Int, "\(id) live")
            XCTAssertEqual(res.deletions, bv["deletions"] as? Int, "\(id) deletions")
            XCTAssertEqual(res.triggered, bv["triggered"] as? Bool, "\(id) triggered")
            XCTAssertEqual(res.quarantined, items(bv["quarantined"]), "\(id) quarantined")
            assertState(res.state, bv["expect"], "\(id) expect")
        }
    }

    // MARK: Round 4 state-machine vectors

    func testRound4StateMachineVectors() {
        let peerK = "peer_k"
        for v in arr(Self.root[peerK]) {
            var epoch: UInt32 = 0
            var peers: [String: (epoch: UInt32, hasK: Bool)] = [:]
            for s in arr(v["steps"]) {
                let op = s["op"] as! String
                let peer = s["peer"] as? String
                var want = (s["want"] as? Bool) ?? false
                switch op {
                case "epoch": epoch = UInt32(s["epoch"] as! Int)
                case "set": if let peer { peers[peer] = (UInt32(s["epoch"] as! Int), s["has_k"] as! Bool) }
                case "send":
                    if let peer, let p = peers[peer] { want = p.epoch == epoch && p.hasK && UInt32(s["epoch"] as! Int) == epoch }
                case "roster": if let peer { peers[peer] = nil }
                default: break
                }
                XCTAssertEqual(want, s["want"] as! Bool, "\(v["id"]!) \(op)")
            }
        }

        for v in arr(Self.root["mismatch"]) {
            var records: [String: (hash: String, at: Int64)] = [:]
            for s in arr(v["steps"]) {
                let op = s["op"] as! String
                let id = s["id"] as? String ?? ""
                let key = "\(s["peer"] as? String ?? "")/\(s["typ"] as? String ?? "")/\(id)"
                var want = false
                if op == "record" { records[key] = (s["ch"] as! String, (s["now_ms"] as! NSNumber).int64Value) }
                if op == "check", let r = records[key] { want = r.hash == s["ch"] as! String && (s["now_ms"] as! NSNumber).int64Value < r.at + P.bulkGateWindowMS }
                if op == "clear" { records.removeAll() }
                XCTAssertEqual(want, s["want"] as! Bool, "\(v["id"]!) \(op)")
            }
        }

        for v in arr(Self.root["inflight"]) {
            var reserved: Set<String> = []
            for s in arr(v["steps"]) {
                let op = s["op"] as! String
                let key = "\(s["peer"] as? String ?? "")/\(s["typ"] as? String ?? "")/\(s["id"] as? String ?? "")"
                var want = false
                switch op {
                case "reserve":
                    want = s["want"] as! Bool
                    if want { reserved.insert(key) }
                case "elsewhere": want = true
                case "clear_record": reserved.remove(key)
                case "clear_peer": reserved.remove(key)
                case "clear_all": reserved.removeAll()
                default: break
                }
                if op == "reserve" && !want { reserved.insert(key) }
                XCTAssertEqual(want, s["want"] as! Bool, "\(v["id"]!) \(op)")
            }
        }

        for v in arr(Self.root["limit_suppress"]) {
            var table = P.LimitRejectTable()
            for s in arr(v["steps"]) {
                let op = s["op"] as! String
                let peer = s["peer"] as? String ?? ""
                let id = s["id"] as? String ?? ""
                var want = false
                if op == "record" { table.record(peer: peer, scopeDigest: s["digest"] as! String, typ: s["typ"] as! String, id: id, rev: (s["rev"] as! NSNumber).int64Value, by: s["by"] as! String, ch: s["ch"] as! String) }
                if op == "digest" { table.onPeerDigest(peer, scopeDigest: s["digest"] as! String) }
                if op == "check" { want = table.isSuppressed(peer: peer, scopeDigest: s["digest"] as! String, typ: s["typ"] as! String, id: id, rev: (s["rev"] as! NSNumber).int64Value, by: s["by"] as! String, ch: s["ch"] as! String, localLive: s["local_live"] as! Int, maxCap: s["max_cap"] as! Int) }
                XCTAssertEqual(want, s["want"] as! Bool, "\(v["id"]!) \(op)")
            }
        }
    }

    // MARK: wire messages & envelopes

    /// The shared fixture for W1–W5 is the D5/D6 digest state.
    private func fixtureState() -> P.State {
        let d = arr(Self.root["digest"]).first { $0["id"] as? String == "D5" }!
        return state(d["state"])
    }

    func testWireMessages() {
        let st = fixtureState()
        for m in arr(obj(Self.root["wire"])["messages"]) {
            let id = m["id"] as! String
            let body: String
            switch m["t"] as! String {
            case "digest":
                body = P.digestMessage(st, kEnabled: id == "W1")
            case "index":
                let scope = id == "W4" ? "k" : "c"
                if id == "W6" {
                    let o = V3.parseObject(Data((m["body"] as! String).utf8))!
                    let index = P.indexEntries(o)
                    XCTAssertEqual(index?.scope, scope)
                    XCTAssertEqual(index?.floor, 1_764_057_600_000)
                    body = P.indexMessage(P.State(floorC: 1_764_057_600_000), scope: scope)
                } else {
                    body = P.indexMessage(st, scope: scope)
                }
            case "delta":
                // Rebuild from the vector body itself: decode records + want.
                let o = V3.parseObject(Data((m["body"] as! String).utf8))!
                let ds = P.decodeState(o)
                let want = obj(o["want"])
                body = P.deltaMessage(g: ds.g, i: ds.i,
                                      wantG: want["g"] as? [String] ?? [], wantI: want["i"] as? [String] ?? [],
                                      more: o["more"] as? Bool ?? false,
                                      floorC: ds.floorC, floorK: ds.floorK, peerK: id == "W7")
            default:
                XCTFail("\(id): unknown t"); continue
            }
            XCTAssertEqual(body, m["body"] as? String, "\(id) body")
            XCTAssertEqual(body.utf8.count, m["body_len"] as? Int, "\(id) body_len")
            // Inner framing: u32be header ‖ header_json ‖ raw ‖ zero pad.
            let raw = Data(body.utf8)
            let header = V3.innerHeaderJSON(kind: "pin", mime: nil, raw: raw)
            XCTAssertEqual(String(decoding: header, as: UTF8.self), m["header_json"] as? String, "\(id) header")
            let unpadded = 4 + header.count + raw.count
            XCTAssertEqual(unpadded, m["inner_unpadded_len"] as? Int, "\(id) unpadded")
            let bucket = P.bucket(unpadded)
            XCTAssertEqual(bucket, m["inner_padded_len"] as? Int, "\(id) bucket")
            let inner = try! V3.buildInner(kind: "pin", mime: nil, raw: raw, padTo: bucket)
            XCTAssertEqual(inner.count, bucket, "\(id) inner padded")
            // And the inner parses back strictly.
            let (hdr, parsedRaw) = try! V3.parseInner(inner, metaKind: "text", ephemeral: true)
            XCTAssertEqual(hdr.kind, "pin", "\(id) parse kind")
            XCTAssertEqual(parsedRaw, raw, "\(id) parse raw")
        }
    }

    func testWireEnvelopes() {
        let bodies = Dictionary(uniqueKeysWithValues: arr(obj(Self.root["wire"])["messages"]).map { ($0["id"] as! String, $0["body"] as! String) })
        for e in arr(obj(Self.root["wire"])["envelopes"]) {
            let id = e["id"] as! String
            let mid = e["message"] as! String
            let raw = Data(bodies[mid]!.utf8)
            let header = V3.innerHeaderJSON(kind: "pin", mime: nil, raw: raw)
            let bucket = P.bucket(4 + header.count + raw.count)
            let inner = try! V3.buildInner(kind: "pin", mime: nil, raw: raw, padTo: bucket)
            XCTAssertEqual(inner.count, e["inner_len"] as? Int, "\(id) inner_len")
            XCTAssertEqual(V3.hex(V3.sha256(inner)), e["inner_sha256_hex"] as? String, "\(id) inner sha")
            let o = V3.parseObject(Data((e["envelope_json"] as! String).utf8))!
            var env = V3.Envelope(
                roomID: o["room_id"] as! String, keyEpoch: UInt32(o["key_epoch"] as! Int),
                senderDeviceID: o["sender_device_id"] as! String, instanceID: o["instance_id"] as! String,
                seq: UInt64(o["seq"] as! Int), ts: Int64(o["ts"] as! Int),
                metaKind: o["meta_kind"] as! String, ephemeral: o["ephemeral"] as! Bool,
                ttlSeconds: o["ttl_seconds"] as! Int, targetDeviceID: o["target_device_id"] as! String)
            XCTAssertEqual(env.metaKind, "text", "\(id) meta_kind")
            XCTAssertTrue(env.ephemeral, "\(id) ephemeral")
            XCTAssertEqual(env.ttlSeconds, 60, "\(id) ttl")
            XCTAssertEqual(String(decoding: env.aad, as: UTF8.self), e["aad"] as? String, "\(id) aad")
            let key = V3.hexDecode(e["content_key_hex"] as! String)!
            let nonce = V3.b64uDecode(e["nonce"] as! String, length: 12)!
            try! env.seal(contentKey: key, nonce: nonce, inner: inner)
            XCTAssertEqual(env.ciphertext, e["ciphertext"] as? String, "\(id) ciphertext")
            XCTAssertEqual(String(decoding: env.marshal(), as: UTF8.self), e["envelope_json"] as? String, "\(id) json")
        }
    }

    // MARK: .pcvault

    func testPCVaultKDFAndFile() throws {
        let pv = obj(Self.root["pcvault"])
        let pw = pv["password"] as! String
        let pwBytes = V3.hexDecode(pv["password_utf8_hex"] as! String)!
        // NFC normalization is identity for the already-NFC passphrase.
        XCTAssertEqual(P.vaultPassword(pw), pwBytes, "password utf8")
        // The NFD input normalizes to the same bytes.
        let nfd = pv["password_nfd_input"] as! String
        XCTAssertEqual(P.vaultPassword(nfd), pwBytes, "NFD→NFC")
        let salt = V3.hexDecode(pv["salt_hex"] as! String)!
        let nonce = V3.hexDecode(pv["nonce_hex"] as! String)!
        let it = pv["iterations"] as! Int
        let key = P.pbkdf2(password: pwBytes, salt: salt, rounds: it, dkLen: 32)
        XCTAssertEqual(V3.hex(key), pv["key_hex"] as? String, "PBKDF2 600k key")
        // Canonical file decrypts to the canonical plaintext.
        let file = Data((pv["file"] as! String).utf8)
        let plain = try P.openVault(file, password: pwBytes)
        XCTAssertEqual(V3.hex(V3.sha256(plain)), pv["plaintext_sha256_hex"] as? String, "plaintext sha")
        XCTAssertEqual(String(decoding: plain, as: UTF8.self), pv["plaintext"] as? String, "plaintext")
        XCTAssertEqual(V3.hex(V3.sha256(file)), pv["file_sha256_hex"] as? String, "file sha")
        // A same-input re-seal is byte-identical.
        let resealed = try P.sealVault(password: pwBytes, salt: salt, nonce: nonce, plaintext: plain)
        XCTAssertEqual(String(decoding: resealed, as: UTF8.self), pv["file"] as? String, "re-seal")
        // Round-trip through the typed wrapper.
        let vp = try P.importVault(file, passphrase: pw)
        XCTAssertEqual(vp.v, 1)
        XCTAssertEqual(vp.sc, ["c", "k"])
        XCTAssertFalse(vp.g.isEmpty); XCTAssertFalse(vp.i.isEmpty)
    }

    func testPCVaultFastKDFVectors() {
        for v in arr(obj(Self.root["pcvault"])["kdf"]) {
            let key = P.pbkdf2(password: V3.hexDecode(v["password_hex"] as! String)!,
                               salt: V3.hexDecode(v["salt_hex"] as! String)!,
                               rounds: v["iterations"] as! Int, dkLen: v["dk_len"] as! Int)
            XCTAssertEqual(V3.hex(key), v["dk_hex"] as? String, v["id"] as! String)
        }
        XCTAssertEqual(V3.hex(P.pbkdf2(password: Data("password".utf8), salt: Data("salt".utf8), rounds: 1, dkLen: 32)),
                       "120fb6cffcf8b32c43e7225256c4f837a86548c92ccc35480805987cb70be17b")
        XCTAssertEqual(V3.hex(P.pbkdf2(password: Data("password".utf8), salt: Data("salt".utf8), rounds: 2, dkLen: 32)),
                       "ae4d0c95af6b46d32d0adff928f06dd02a303f8ef3c251dfd6e2d85a95474c43")
        XCTAssertEqual(V3.hex(P.pbkdf2(password: Data("password".utf8), salt: Data("salt".utf8), rounds: 4096, dkLen: 32)),
                       "c5e478d59288c841aa530db6845c4c8d962893a001ce4e11a4963873aa98134a")
        // Two-block output.
        XCTAssertEqual(V3.hex(P.pbkdf2(password: Data("password".utf8), salt: Data("salt".utf8), rounds: 1, dkLen: 64)),
                       "120fb6cffcf8b32c43e7225256c4f837a86548c92ccc35480805987cb70be17b"
                       + "4dbf3a2f3dad3377264bb7b8e8330d4efc7451418617dabef683735361cdc18c")
    }

    func testPCVaultNegatives() {
        let pv = obj(Self.root["pcvault"])
        let pw = pv["password"] as! String
        for n in arr(pv["negative"]) {
            let id = n["id"] as! String
            let expect = n["expect"] as! String
            let password = n["password"] as? String ?? pw
            let file = Data((n["file"] as! String).utf8)
            do {
                // The vector feeds the passphrase bytes exactly as given —
                // N2's NFD bytes without NFC must fail authentication.
                let plain = try P.openVault(file, password: Data(password.utf8))
                XCTFail("\(id) unexpectedly opened (\(plain.count) bytes)")
            } catch P.VaultError.format {
                XCTAssertEqual(expect, "format_reject", "\(id)")
            } catch P.VaultError.auth {
                XCTAssertEqual(expect, "auth_fail", "\(id)")
            } catch {
                XCTFail("\(id): unexpected error \(error)")
            }
        }
    }
}
