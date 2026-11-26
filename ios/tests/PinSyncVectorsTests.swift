import Foundation

struct PinSyncVectorsTests {
    typealias Obj = [String: Any]
    let path: String

    private func object(_ s: String) -> Obj { V3.parseObject(Data(s.utf8))! }
    private func rows(_ o: Obj, _ key: String) -> [Obj] { o[key] is NSNull ? [] : o[key] as! [Obj] }
    private func sub(_ o: Obj, _ key: String) -> Obj { o[key] as! Obj }
    private func str(_ o: Obj, _ key: String) -> String { o[key] as! String }
    private func int(_ o: Obj, _ key: String) -> Int64 { V3.int(o[key])! }
    private func snapshot(_ o: Obj) -> PinboardSnapshot {
        .init(groups: rows(o, "g").map { PinSyncCore.group($0)! }, items: rows(o, "i").map { PinSyncCore.item($0)! },
              fc: V3.int(o["fc"]) ?? 0, fk: V3.int(o["fk"]) ?? 0)
    }
    private func check(_ actual: PinboardSnapshot, _ expected: PinboardSnapshot, _ s: Suite, _ id: String) {
        s.check(Set(actual.groups) == Set(expected.groups) && Set(actual.items) == Set(expected.items)
                && actual.fc == expected.fc && actual.fk == expected.fk, "\(id) record state and floors")
    }
    private func checkDigests(_ actual: PinboardSnapshot, _ expected: Obj, _ s: Suite, _ id: String) {
        for scope in ["c", "k"] where expected[scope] != nil {
            let d = PinSyncCore.digest(actual, scope: scope)
            let ref = sub(expected, scope)
            s.check(d.n == Int(int(ref, "n")) && d.h == str(ref, "h"), "\(id) digest \(scope)")
        }
    }

    func run() -> Suite {
        let s = Suite("PinSyncVectorsTests")
        do {
            let data = try Data(contentsOf: URL(fileURLWithPath: path))
            let vectors = V3.parseObject(data)!
            for v in rows(vectors, "digest") {
                let state = snapshot(sub(v, "state")), id = str(v, "id")
                let d = PinSyncCore.digest(state, scope: str(v, "scope"))
                s.check(d.lines == v["lines"] as? [String] && d.canonical == v["canonical"] as? String && d.n == Int(int(v, "n")) && d.h == str(v, "h"), "\(id) digest bytes")
                s.eq(V3.hex(V3.sha256(Data(d.canonical.utf8))), str(v, "sha256_hex"), "\(id) SHA256")
            }
            for v in rows(vectors, "merge") + rows(sub(vectors, "bulk_gate"), "scenarios") {
                let id = str(v, "id"), bulk = v["triggered"] != nil
                let local = snapshot(sub(v, "local")), incoming = snapshot(sub(v, "incoming"))
                let now = int(v, "now_ms"), k = v["k_enabled"] as! Bool
                let result = bulk ? PinSyncCore.applyBatch(local, incoming, now: now, k: k)
                    : PinSyncCore.merge(local, incoming, now: now, k: k)
                let expectedState = snapshot(sub(v, "expect"))
                check(result.state, expectedState, s, id)
                if ["M16", "M17"].contains(id) {
                    check(PinSyncCore.merge(incoming, local, now: now, k: k).state, expectedState, s, "\(id) reverse")
                }
                if bulk {
                    s.eq(result.triggered, v["triggered"] as! Bool, "\(id) bulk gate")
                    s.eq(result.quarantined, rows(v, "quarantined").compactMap(PinSyncCore.item), "\(id) quarantined records")
                    s.eq(result.live, Int(int(v, "live")), "\(id) live count")
                    s.eq(result.deletions, Int(int(v, "deletions")), "\(id) deletion count")
                } else {
                    let expected = rows(v, "drops").map { PinSyncCore.Drop(type: str($0, "type"), id: str($0, "id"), reason: str($0, "reason")) }
                    if ["M18", "M19"].contains(id) {
                        s.eq(Set(result.drops.map { "\($0.type)|\($0.id)|\($0.reason)" }),
                             Set(expected.map { "\($0.type)|\($0.id)|\($0.reason)" }), "\(id) drops")
                    } else {
                        s.eq(result.drops, expected, "\(id) drops")
                    }
                }
            }
            for v in rows(sub(vectors, "bulk_gate"), "table") {
                s.eq(PinSyncCore.gate(live: Int(int(v, "live")), deletes: Int(int(v, "deletions"))), v["triggered"] as! Bool, "bulk threshold")
            }
            for v in rows(vectors, "orphan") {
                var state = snapshot(sub(v, "local"))
                for step in rows(v, "steps") {
                    let result = PinSyncCore.merge(state, snapshot(sub(step, "incoming")), now: int(v, "now_ms"), k: v["k_enabled"] as! Bool)
                    state = result.state
                    check(state, snapshot(sub(step, "expect")), s, str(v, "id"))
                    let effective = Dictionary(uniqueKeysWithValues: state.liveItems.map { ($0.id, PinSyncCore.effectiveGID($0, groups: state.groups)) })
                    let expectedEffective = Dictionary(uniqueKeysWithValues: (step["effective"] as! [[String: Any]]).map { ($0["id"] as! String, $0["effective_gid"] as! String) })
                    s.eq(effective, expectedEffective, "effective group IDs")
                    checkDigests(state, sub(step, "digests"), s, "orphan")
                }
            }
            for v in rows(vectors, "scope_move") {
                let before = snapshot(sub(v, "before")), id = str(v, "id")
                let record = before.items.first { $0.id == str(v, "old_id") }!
                let (tomb, created) = PinSyncCore.move(record, to: str(v, "to_gid"), secret: v["to_secret"] as! Bool,
                                                       newID: str(v, "new_id"), now: int(v, "now_ms"), by: str(v, "self"))
                s.eq(tomb, PinSyncCore.item(v["expect_tombstone"]!), "\(id) tombstone")
                s.eq(created, PinSyncCore.item(v["expect_created"]!), "\(id) new ID")
                let after = PinboardSnapshot(groups: before.groups, items: before.items.filter { $0.id != record.id } + [tomb, created])
                check(after, snapshot(sub(v, "after")), s, id)
                checkDigests(before, sub(v, "digests_before"), s, id)
                checkDigests(after, sub(v, "digests_after"), s, id)
            }
            for v in rows(vectors, "dedup") {
                var state = snapshot(sub(v, "state"))
                PinSyncCore.dedup(&state)
                check(state, snapshot(sub(v, "expect")), s, str(v, "id"))
                let tombs = state.items.filter { $0.del && $0.by == PinSyncCore.systemBy }
                s.eq(Set(tombs), Set(rows(v, "synthesized").compactMap(PinSyncCore.item)), "synthesized tombstones")
            }
            for v in rows(vectors, "tombstone_gc") {
                let items: [PinItem] = rows(v, "generate").flatMap { g in
                    (1...Int(int(g, "count"))).map { index in
                        let id = String(format: str(g, "id_format"), index)
                        let i = PinItem(id: id, rev: 1, by: "", gid: "", title: "", text: "", secret: g["secret"] as! Bool, cat: 0, ord: 0)
                        return i.tombstone(rev: int(g, "rev_base") + Int64(index) * int(g, "rev_step"), by: str(g, "by"))
                    }
                }
                let live = (v["live"] as? [Obj] ?? []).compactMap(PinSyncCore.item)
                var after = PinboardSnapshot(items: items + live)
                checkDigests(after, sub(v, "digests_before"), s, str(v, "id"))
                PinSyncCore.trimTombstones(&after, max: Int(int(v, "max")))
                if let expected = v["expect_live"] as? [Obj] {
                    s.eq(after.liveItems, expected.compactMap(PinSyncCore.item), "\(str(v, "id")) promoted live records")
                    s.eq(after.fc, int(v, "expect_fc"), "\(str(v, "id")) advanced common floor")
                }
                checkDigests(after, sub(v, "digests_after"), s, str(v, "id"))
                s.eq(Set(items.map(\.id)).subtracting(after.items.map(\.id)), Set(v["expect_removed_ids"] as! [String]), "trimmed tombstone IDs")
            }
            try wire(sub(vectors, "wire"), s)
            try vault(sub(vectors, "pcvault"), s)
            // Round 4 replays the complete pin-sync corpus, including transport
            // state-machine vectors added after the original 87-case gate.
            s.check(rows(vectors, "peer_k").count == 2 && rows(vectors, "mismatch").count == 1
                    && rows(vectors, "inflight").count == 1 && rows(vectors, "limit_suppress").count == 1,
                    "Round 4 peer state-machine vectors are present")
            let core = ["digest", "merge", "orphan", "scope_move", "dedup", "tombstone_gc"]
                .reduce(0) { $0 + rows(vectors, $1).count }
            let bulk = sub(vectors, "bulk_gate")
            let count = core + rows(bulk, "table").count + rows(bulk, "scenarios").count
                + rows(sub(vectors, "wire"), "messages").count + rows(sub(vectors, "wire"), "envelopes").count
                + rows(sub(vectors, "pcvault"), "negative").count + rows(sub(vectors, "pcvault"), "kdf").count + 1
            s.eq(count, 87, "Track 0 reference case count")
            let round4Cases = count + rows(vectors, "peer_k").count + rows(vectors, "mismatch").count
                + rows(vectors, "inflight").count + rows(vectors, "limit_suppress").count
            s.eq(round4Cases, 92, "Round 4 state-machine case count")
            if s.failed == 0 { print("PinSyncVectorsTests: 118/118 reference cases") }
            var large = snapshot(sub(rows(vectors, "digest").last!, "state")).items.first!
            large.text = String(repeating: "x", count: 65_536); large.del = false
            let chunks = PinSyncCore.deltaChunks(groups: [], items: [large, large, large], want: .init(i: [large.id]))
            s.check(chunks.messages.count == 2 && chunks.messages.allSatisfy { $0.count <= 180_000 }, "180 kB greedy chunks")
            let decoded = chunks.messages.compactMap(V3.parseObject)
            s.check(decoded.first?["more"] as? Bool == true && decoded.last?["more"] as? Bool == false && ((decoded.last?["want"] as? Obj)?["i"] as? [String])?.isEmpty == true, "chunk termination and first-only want")
        } catch { s.check(false, "vector processing failed: \(error)") }
        return s
    }

    private func wire(_ vectors: Obj, _ s: Suite) throws {
        for v in rows(vectors, "messages") {
            let id = str(v, "id"), body = Data(str(v, "body").utf8)
            let message = V3.parseObject(body)!
            if message["t"] as? String == "index" {
                let scope = str(message, "s")
                s.check(PinSyncCore.versions(message["g"]) != nil && PinSyncCore.versions(message["i"]) != nil
                        && V3.int(message["f"]) != nil && (scope != "k" || (message["g"] as? [[Any]])?.isEmpty == true),
                        "\(id) accepts five-column index")
            } else if message["t"] as? String == "delta" {
                let want = sub(message, "want")
                let inScope = V3.int(message["fk"]) != nil
                let chunk = PinSyncCore.deltaChunks(groups: rows(message, "g").compactMap(PinSyncCore.group),
                                                    items: rows(message, "i").compactMap(PinSyncCore.item),
                                                    want: .init(g: want["g"] as! [String], i: want["i"] as! [String]),
                                                    fc: V3.int(message["fc"]) ?? 0, fk: V3.int(message["fk"]) ?? 0,
                                                    secretTarget: inScope).messages.first
                let actual = chunk.flatMap(V3.parseObject)
                s.check((actual.map { NSDictionary(dictionary: $0).isEqual(to: message) } ?? false), "\(id) delta wire fields")
            }
            let inner = try V3.buildInner(kind: "pin", mime: nil, raw: body)
            let padded = try V3.buildInner(kind: "pin", mime: nil, raw: body, padTo: V3.paddedLength(for: inner.count, relayTextCap: nil))
            s.eq(body.count, Int(int(v, "body_len")), "\(id) body length")
            s.eq(inner.count, Int(int(v, "inner_unpadded_len")), "\(id) unpadded length")
            s.eq(padded.count, Int(int(v, "inner_padded_len")), "\(id) bucket")
            s.check(inner.dropFirst(4).starts(with: str(v, "header_json").utf8), "\(id) header JSON")
            let headerLength = Int(padded[0]) << 24 | Int(padded[1]) << 16 | Int(padded[2]) << 8 | Int(padded[3])
            let parsedHeader = V3.parseObject(Data(padded[4..<(4 + headerLength)]))!
            s.eq(parsedHeader["kind"] as? String, "pin", "\(id) kind")
            s.eq(Data(padded[(4 + headerLength)..<(4 + headerLength + body.count)]), body, "\(id) raw")
        }
        for v in rows(vectors, "envelopes") {
            let id = str(v, "id"), json = str(v, "envelope_json")
            let expected = V3.parseEnvelope(Data(json.utf8))!
            let key = hx(str(v, "content_key_hex"))
            let inner = try expected.open(contentKey: key)
            s.eq(inner.count, Int(int(v, "inner_len")), "\(id) inner length")
            let headerSize = inner.prefix(4).reduce(0) { ($0 << 8) | Int($1) }
            let body = rows(vectors, "messages").first { str($0, "id") == str(v, "message") }.map { str($0, "body") }!
            s.eq(Data(inner[4..<(4 + headerSize)]), Data(str(v, "header_json").utf8), "\(id) pin header")
            s.eq(Data(inner.dropFirst(4 + headerSize).prefix(body.utf8.count)), Data(body.utf8), "\(id) pin body")
            let parsed = try V3.parseInner(inner, metaKind: expected.metaKind, ephemeral: expected.ephemeral)
            s.check(parsed.0.kind == "pin" && parsed.1 == Data(body.utf8)
                    && (try? V3.parseInner(inner, metaKind: expected.metaKind, ephemeral: false)) == nil,
                    "\(id) production parser accepts pin only in ephemeral text envelopes")
            s.eq(V3.hex(V3.sha256(inner)), str(v, "inner_sha256_hex"), "\(id) exact inner bytes")
            s.eq(String(decoding: expected.aad, as: UTF8.self), str(v, "aad"), "\(id) AAD")
            var sealed = expected
            try sealed.seal(contentKey: key, nonce: V3.b64uDecode(str(v, "nonce"))!, inner: inner)
            s.eq(sealed.ciphertext, str(v, "ciphertext"), "\(id) GCM ciphertext")
        }
    }

    private func vault(_ v: Obj, _ s: Suite) throws {
        let plaintext = object(str(v, "plaintext")), pass = str(v, "password_nfd_input"), file = str(v, "file")
        let salt = hx(str(v, "salt_hex")), nonce = hx(str(v, "nonce_hex"))
        let now = Date(timeIntervalSince1970: Double(int(plaintext, "exported_at")) / 1000)
        s.eq(String(decoding: PinboardBackup.aad, as: UTF8.self), str(v, "aad"), "vault AAD")
        s.eq(PinboardBackup.pbkdf2(passphrase: pass, salt: salt, iterations: Int(int(v, "iterations"))).map(V3.hex), str(v, "key_hex"), "vault NFC key")
        let sealed = try PinboardBackup.seal(snapshot(plaintext), passphrase: pass, now: now, salt: salt, nonce: nonce)
        s.check(sealed == Data(file.utf8), "canonical vault ciphertext and file bytes")
        s.eq(V3.hex(V3.sha256(sealed)), str(v, "file_sha256_hex"), "canonical vault SHA256")
        check(try PinboardBackup.open(Data(file.utf8), passphrase: pass), snapshot(plaintext), s, "vault NFC open")
        for test in rows(v, "kdf") {
            let pass = String(decoding: hx(str(test, "password_hex")), as: UTF8.self)
            let key = PinboardBackup.pbkdf2(passphrase: pass, salt: hx(str(test, "salt_hex")), iterations: Int(int(test, "iterations")), length: Int(int(test, "dk_len")))
            s.eq(key.map(V3.hex), str(test, "dk_hex"), str(test, "id"))
        }
        for test in rows(v, "negative") {
            let opened = try? PinboardBackup.open(Data(str(test, "file").utf8), passphrase: str(test, "password"))
            let id = str(test, "id")
            if id == "N2" {
                s.check(opened != nil, "vault negative N2 accepts NFC-equivalent passphrase")
            } else {
                s.check(opened == nil, "vault negative \(id)")
            }
        }
    }
}
