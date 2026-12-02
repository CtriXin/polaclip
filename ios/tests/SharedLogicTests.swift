import CryptoKit
import Foundation

/// Pure iOS Shared logic: privacy masking, Markdown stripper, the §8 intake
/// (every v2 / v2.1 pairing vector is rejected), §8.2 confirmation copy.
struct SharedLogicTests {
    let s = Suite("SharedLogicTests")
    let legacyVectorsPath: String

    func run() -> Suite {
        tempCrypto()
        // ---- secrets + fixed masking
        let secrets = ["sk-abcdEFGH1234567890abcd", "password: hunter2!x", "ghp_" + String(repeating: "a1", count: 18),
                       "AKIAABCDEFGHIJKLMNOP", "eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiIxMjM0NTY3ODkwIn0.abcdefghijkl", "Zx9Kq2Lm8Np4Rt6Vw1Yb3",
                       "Ab1!cd2@", "P@ssw0rd99", "Xk9#mP2$vL4&nQ8!", "M7_kQ2!zP9#wR4@x"]
        for sec in secrets { s.check(PolaClipSecurity.looksSecret(sec) && PolaClipSecurity.displayText(sec) == PolaClipSecurity.fullMask, "secret masked: \(sec.prefix(6))…") }
        s.eq(PolaClipSecurity.fullMask, "CONFIDENTIAL · ••••••••", "mask text")
        let nonSecrets = [
            "hello world this is text",
            "https://example.com/a1b2c3d4e5f6g7h8i9",
            "https://example.com/Ab1!cd2@",
            "https://example.com/auth?token=abc123456789",
            "https://example.com/reset?password=mysecret123",
            "https://example.com/item/sk-abcdEFGH1234567890abcd",
            "www.Example1-Test.com/Ab1!",
            "/Users/xin/Foo1!bar",
            "C:\\Users\\Admin\\Pass1!word",
            "src/App_v1!Test.swift",
            "AppIcon_v2-1024.png",
            "PolaClip_v1-RC2.swift",
            "Release_2026-11.json",
            "v1.2.3-RC1",
            "V2.0.1+build.6",
            "1.0.0-Beta.1",
            "Ab1!c2", // 6 chars (< 8)
            "Abcd1234", // missing symbol
            "abcd1234!", // missing uppercase
            "ABCD1234!", // missing lowercase
            "Abcd!@#$", // missing digit
        ]
        for plain in nonSecrets {
            s.check(!PolaClipSecurity.looksSecret(plain), "non-secret not falsely masked: \(plain)")
        }

        // ---- MarkdownStripper (parity with Android MarkdownStripper.java)
        s.eq(PolaClipMarkdownStripper.strip("### 标题\n**加粗** 与 `code_var` 和 [链接](https://example.com)"), "标题\n加粗 与 code_var 和 链接", "strip markdown")
        s.eq(PolaClipMarkdownStripper.strip("snake_case_name and 2 * 3 * 4"), "snake_case_name and 2 * 3 * 4", "snake_case / math untouched")
        s.check(!PolaClipMarkdownStripper.containsMarkdown("plain text without markdown") && PolaClipMarkdownStripper.containsMarkdown("**bold** text"),
                "containsMarkdown")

        // ---- §8.1 / §15: every v2 / v2.1 pairing vector is refused by the v3 intake
        let tsv = (try? String(contentsOfFile: legacyVectorsPath, encoding: .utf8)) ?? Self.embeddedLegacyVectorsTSV
        var n = 0
        for line in tsv.split(separator: "\n") where !line.hasPrefix("#") {
            let f = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            guard f.count == 4 else { continue }
            let input = f[1].replacingOccurrences(of: "\\n", with: "\n")
            let r = PairingIntake.evaluate(input)
            let refused: Bool
            if case .pending = r { refused = false } else { refused = true }
            s.check(refused && V3.PairURI.parse(input) == nil, "legacy vector refused: \(f[0])")
            if f[2] != "NULL" { s.check(r == .notice(PairingIntake.legacyNotice), "legacy vector gets 「来自旧版本」: \(f[0])") }
            n += 1
        }
        s.check(n >= 20, "checked \(n) legacy pairing vectors")
        s.eq(PairingIntake.evaluate("polaclip://open"), .ignore, "polaclip://open triggers nothing (§8.2-4)")
        s.eq(PairingIntake.evaluate("clipsync://eyJodWIiOiJodHRwOi8vMTAuMC4wLjE6ODc2NSIsInRva2VuIjoieCJ9"), .notice(PairingIntake.legacyNotice), "clipsync:// refused")

        // ---- §8.2 confirmation (relay https / lan http), expiry
        let now: Int64 = 1_764_057_600
        let relay = V3.PairURI(via: .relay, relay: RelayConfig.exampleRelayURL, room: "00112233445566778899aabbccddeeff", sid: V3.random(16),
                               inviteToken: V3.random(32), exp: now + 90, name: "Owner Mac")
        guard case .pending(let p) = PairingIntake.evaluate(relay.string, now: now), case .invite(let u) = p.payload else {
            s.check(false, "relay invite accepted"); return s
        }
        let m = PolaClipSecurity.confirmMessage(invite: u, now: now, currentlyPaired: true)
        s.check(m.contains("https://relay.example.com") && m.contains("Owner Mac（由链接提供，未验证）") && m.contains("剩余有效时间：90 秒")
                && m.contains(PolaClipSecurity.replaceWarning) && !m.contains("明文 HTTP"), "relay confirmation copy")
        let lan = V3.PairURI(via: .lan, hub: "http://192.168.1.20:8766", sid: V3.random(16), inviteToken: V3.random(32), exp: now + 30, name: "Mac")
        let lm = PolaClipSecurity.confirmMessage(invite: lan, now: now, currentlyPaired: false)
        s.check(lm.contains("http://192.168.1.20:8766") && lm.contains("明文 HTTP") && !lm.contains("将替换"), "lan confirmation copy")
        s.eq(PairingIntake.evaluate(lan.string, now: now + 31), .notice(V3SyncEngine.expiredInvite), "expired invite refused")
        let hm = PolaClipSecurity.confirmMessage(lanHost: "Studio", base: "http://10.0.0.5:8766", currentlyPaired: false)
        s.check(hm.contains("由局域网广播提供，未验证") && hm.contains("http://10.0.0.5:8766"), "LAN host confirmation copy")
        s.eq(V3SyncEngine.quotaMessage("max_image_bytes", limits: nil), "图片超过中继大小上限，请在同一 Wi-Fi 下发送或自建中继", "§11.1 429 copy")
        s.eq(V3SyncEngine.quotaMessage("whatever", limits: nil), "中继拒绝了本次发送（超出使用限制）", "unknown quota limit copy")

        // ---- Share Extension handoff stays outside the keyboard's recent-text store
        let outboxSuite = "polaclip.share-outbox.\(UUID().uuidString)"
        let outboxDefaults = UserDefaults(suiteName: outboxSuite)!
        let outboxContainer = FileManager.default.temporaryDirectory.appendingPathComponent(outboxSuite, isDirectory: true)
        defer {
            outboxDefaults.removePersistentDomain(forName: outboxSuite)
            try? FileManager.default.removeItem(at: outboxContainer)
        }
        let image = Data([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a, 0x01])
        PolaClipSharedStore.enqueueShareOutboxText("share text", kind: "text", device: "iPhone", defaults: outboxDefaults)
        PolaClipSharedStore.enqueueShareOutboxText("password: PolaClip", kind: "text", device: "iPhone", defaults: outboxDefaults)
        PolaClipSharedStore.enqueueShareOutboxImage(image, mime: "image/png", device: "iPhone",
                                                    defaults: outboxDefaults, containerURL: outboxContainer)
        let drained = PolaClipSharedStore.drainShareOutbox(defaults: outboxDefaults, containerURL: outboxContainer)
        s.check(drained.count == 2 && drained.contains { $0.item.kind == "text" && $0.item.text == "share text" }
                && drained.contains { $0.item.kind == "image" && $0.imageData == image },
                "share outbox text/image round-trip and secret rejection")
        s.check(drained.first(where: { $0.item.kind == "image" })?.item.hash == V3.b64u(V3.sha256(image)),
                "share outbox hash matches Clip SHA-256 encoding")
        if let imageItem = drained.first(where: { $0.item.kind == "image" }),
           let fileName = imageItem.item.imageFileName {
            s.check(!FileManager.default.fileExists(atPath: outboxContainer.appendingPathComponent("ShareOutbox").appendingPathComponent(fileName).path),
                    "share outbox drains and deletes temporary image file")
        } else {
            s.check(false, "share outbox image item carries a temporary file name")
        }
        s.check(PolaClipSharedStore.drainShareOutbox(defaults: outboxDefaults, containerURL: outboxContainer).isEmpty,
                "share outbox clears queued records immediately")

        var recent: [String] = []
        PolaClipDedup.promote("A", in: &recent, hash: "hash-a", hashOf: { value in
            value == "A" ? "hash-a" : "hash-b"
        }, limit: 80)
        PolaClipDedup.promote("B", in: &recent, hash: "hash-b", hashOf: { value in
            value == "A" ? "hash-a" : "hash-b"
        }, limit: 80)
        PolaClipDedup.promote("A", in: &recent, hash: "hash-a", hashOf: { value in
            value == "A" ? "hash-a" : "hash-b"
        }, limit: 80)
        s.check(recent == ["A", "B"], "recent clips: A -> B -> A promotes A without duplicates")
        s.eq(PolaClipDedup.normalizedText("  A\r\nB\rC  "), "A\nB\nC",
             "recent clips: text hash normalization preserves raw display text")
        return s
    }

    private func tempCrypto() {
        let sessionID = "0123456789abcdef0123456789abcdef"
        let memberID = "member-123"
        let roomKey = bytes(0x11, 32)
        let host = P256.KeyAgreement.PrivateKey()
        let joiner = P256.KeyAgreement.PrivateKey()
        var hostShared: Data?
        var joinerShared: Data?
        hostShared = nil
        joinerShared = nil
        do {
            hostShared = try V3.ecdh(host, peer: joiner.publicKey.x963Representation).dh
            joinerShared = try V3.ecdh(joiner, peer: host.publicKey.x963Representation).dh
        } catch {
        }
        s.check(hostShared != nil && hostShared == joinerShared, "temporary ECDH shared secret matches")

        if let shared = hostShared,
           let grant = try? TempCrypto.sealRoomKey(roomKey: roomKey, sharedSecret: shared,
                                                   sessionID: sessionID, targetMemberID: memberID),
           let opened = try? TempCrypto.openRoomKey(nonce: grant.nonce, sealed: grant.sealed,
                                                    sharedSecret: joinerShared!, sessionID: sessionID,
                                                    targetMemberID: memberID) {
            s.eq(opened, roomKey, "temporary room-key wrap/open round-trip")
            s.check((try? TempCrypto.openRoomKey(nonce: grant.nonce, sealed: grant.sealed,
                                                  sharedSecret: joinerShared!, sessionID: sessionID,
                                                  targetMemberID: "wrong-member")) == nil,
                    "temporary room-key wrong AAD rejected")
        } else {
            s.check(false, "temporary room-key wrap/open round-trip")
            s.check(false, "temporary room-key wrong AAD rejected")
        }

        let plaintext = Data("temporary clip".utf8)
        if let sealed = try? TempCrypto.sealClip(innerJSON: plaintext, roomKey: roomKey,
                                                 sessionID: sessionID, senderID: memberID, metaKind: "text"),
           let opened = try? TempCrypto.openClip(nonce: sealed.nonce, ciphertext: sealed.ciphertext,
                                                 roomKey: roomKey, sessionID: sessionID,
                                                 senderID: memberID, metaKind: "text") {
            s.eq(opened, plaintext, "temporary clip seal/open round-trip")
            s.check((try? TempCrypto.openClip(nonce: sealed.nonce, ciphertext: sealed.ciphertext,
                                               roomKey: roomKey, sessionID: sessionID,
                                               senderID: memberID, metaKind: "image")) == nil,
                    "temporary clip wrong AAD rejected")
        } else {
            s.check(false, "temporary clip seal/open round-trip")
            s.check(false, "temporary clip wrong AAD rejected")
        }

        let invite = TempCrypto.buildInviteLink(
            relay: "https://relay.example.com/",
            sessionID: sessionID,
            roomKey: roomKey
        )
        let parsed = TempCrypto.parseInviteLink(invite)
        s.eq(parsed?.relay, "https://relay.example.com", "temporary invite link relay normalization")
        s.eq(parsed?.sessionID, sessionID, "temporary invite link session id")
        s.eq(parsed?.roomKey, roomKey, "temporary invite link room key")
        s.eq(TempCrypto.normalizeCode(" ab-c_2 "), "ABC2", "temporary code normalization")
        s.eq(TempCrypto.formatCode("abc123"), "ABC-123", "temporary code formatting")
    }

    private static let embeddedLegacyVectorsTSV = """
    macos-qr polaclip://pair?hub&token (unencoded)\tpolaclip://pair?hub=http://192.168.1.20:8765&token=9f8e7d6c5b4a39281706f5e4d3c2b1a0\thttp://192.168.1.20:8765\t9f8e7d6c5b4a39281706f5e4d3c2b1a0
    pair?hub percent-encoded\tpolaclip://pair?hub=http%3A%2F%2F192.168.1.20%3A8765&token=9f8e7d6c5b4a39281706f5e4d3c2b1a0\thttp://192.168.1.20:8765\t9f8e7d6c5b4a39281706f5e4d3c2b1a0
    pair?hub https trailing slash\tpolaclip://pair?hub=https://hub.example.com/&token=9f8e7d6c5b4a39281706f5e4d3c2b1a0\thttps://hub.example.com\t9f8e7d6c5b4a39281706f5e4d3c2b1a0
    pair?hub multi comma\tpolaclip://pair?hub=http://100.64.1.2:8765,http://192.168.1.20:8765&token=9f8e7d6c5b4a39281706f5e4d3c2b1a0\thttp://100.64.1.2:8765,http://192.168.1.20:8765\t9f8e7d6c5b4a39281706f5e4d3c2b1a0
    token with literal plus\tpolaclip://pair?hub=http://10.0.0.2:8765&token=ab+cd\thttp://10.0.0.2:8765\tab+cd
    POLACLIP upper-case scheme\tPOLACLIP://pair?hub=http://192.168.1.20:8765&token=9f8e7d6c5b4a39281706f5e4d3c2b1a0\thttp://192.168.1.20:8765\t9f8e7d6c5b4a39281706f5e4d3c2b1a0
    pair?data=base64 json\tpolaclip://pair?data=eyJodWIiOiJodHRwOi8vMTkyLjE2OC4xLjIwOjg3NjUiLCJ0b2tlbiI6IjlmOGU3ZDZjNWI0YTM5MjgxNzA2ZjVlNGQzYzJiMWEwIn0\thttp://192.168.1.20:8765\t9f8e7d6c5b4a39281706f5e4d3c2b1a0
    polaclip://base64 json\tpolaclip://eyJodWIiOiJodHRwOi8vMTkyLjE2OC4xLjIwOjg3NjUiLCJ0b2tlbiI6IjlmOGU3ZDZjNWI0YTM5MjgxNzA2ZjVlNGQzYzJiMWEwIn0=\thttp://192.168.1.20:8765\t9f8e7d6c5b4a39281706f5e4d3c2b1a0
    polaclip://base64url no padding\tpolaclip://eyJodWIiOiJodHRwczovL2EuZXhhbXBsZS94IiwidG9rZW4iOiI5ZjhlN2Q2YzViNGEzOTI4MTcwNmY1ZTRkM2MyYjFhMCJ9\thttps://a.example/x\t9f8e7d6c5b4a39281706f5e4d3c2b1a0
    clipsync://base64 json\tclipsync://eyJodWIiOiJodHRwOi8vMTkyLjE2OC4xLjIwOjg3NjUiLCJ0b2tlbiI6IjlmOGU3ZDZjNWI0YTM5MjgxNzA2ZjVlNGQzYzJiMWEwIn0=\thttp://192.168.1.20:8765\t9f8e7d6c5b4a39281706f5e4d3c2b1a0
    hash fragment /#pair=\thttp://192.168.1.20:8765/#pair=9f8e7d6c5b4a39281706f5e4d3c2b1a0\thttp://192.168.1.20:8765\t9f8e7d6c5b4a39281706f5e4d3c2b1a0
    hash fragment percent-encoded\thttp://192.168.1.20:8765/#pair=tok%2B1\thttp://192.168.1.20:8765\ttok+1
    legacy ?pair= query with path\thttps://hub.example.com/sync/?pair=legacy1\thttps://hub.example.com/sync\tlegacy1
    raw JSON\t{"hub": "http://192.168.1.20:8765", "token": "9f8e7d6c5b4a39281706f5e4d3c2b1a0"}\thttp://192.168.1.20:8765\t9f8e7d6c5b4a39281706f5e4d3c2b1a0
    raw JSON escaped slashes\t{"hub":"http:\\/\\/192.168.1.20:8765\\/","token":"9f8e7d6c5b4a39281706f5e4d3c2b1a0"}\thttp://192.168.1.20:8765\t9f8e7d6c5b4a39281706f5e4d3c2b1a0
    bare url + token (space)\thttp://192.168.1.20:8765 9f8e7d6c5b4a39281706f5e4d3c2b1a0\thttp://192.168.1.20:8765\t9f8e7d6c5b4a39281706f5e4d3c2b1a0
    bare url + token (newline)\thttp://192.168.1.20:8765\\n9f8e7d6c5b4a39281706f5e4d3c2b1a0\thttp://192.168.1.20:8765\t9f8e7d6c5b4a39281706f5e4d3c2b1a0
    quoted with surrounding whitespace\t  "polaclip://pair?hub=http://192.168.1.20:8765&token=9f8e7d6c5b4a39281706f5e4d3c2b1a0"  \thttp://192.168.1.20:8765\t9f8e7d6c5b4a39281706f5e4d3c2b1a0
    e2ee invite recognised, not hub pairing\tpolaclip://e2ee?relay=https%3A%2F%2Frelay.example&room=0123456789abcdef0123456789abcdef&auth=AAAA&key=BBBB\tE2EE\t
    reject javascript hub\tpolaclip://pair?hub=javascript:alert(1)&token=t\tNULL\t
    reject userinfo hub\tpolaclip://pair?hub=http://u:p@evil.example&token=t\tNULL\t
    reject missing token\tpolaclip://pair?hub=http://192.168.1.20:8765\tNULL\t
    reject empty fragment token\thttp://x.example/#pair=\tNULL\t
    reject token with space\tpolaclip://pair?hub=http://a.example&token=has%20space\tNULL\t
    reject ftp\tftp://a.example/#pair=x\tNULL\t
    reject garbage base64\tpolaclip://!!!not-base64\tNULL\t
    reject plain text\thello world\tNULL\t
    reject bare url without token\thttp://192.168.1.20:8765\tNULL\t
    """
}
