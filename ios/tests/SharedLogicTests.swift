import Foundation

/// Pure iOS Shared logic: privacy masking, Markdown stripper, the §8 intake
/// (every v2 / v2.1 pairing vector is rejected), §8.2 confirmation copy.
struct SharedLogicTests {
    let s = Suite("SharedLogicTests")
    let legacyVectorsPath: String

    func run() -> Suite {
        // ---- secrets + fixed masking
        let secrets = ["sk-abcdEFGH1234567890abcd", "password: hunter2!x", "ghp_" + String(repeating: "a1", count: 18),
                       "AKIAABCDEFGHIJKLMNOP", "eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiIxMjM0NTY3ODkwIn0.abcdefghijkl", "Zx9Kq2Lm8Np4Rt6Vw1Yb3"]
        for sec in secrets { s.check(PolaClipSecurity.looksSecret(sec) && PolaClipSecurity.displayText(sec) == PolaClipSecurity.fullMask, "secret masked: \(sec.prefix(6))…") }
        s.eq(PolaClipSecurity.fullMask, "CONFIDENTIAL · ••••••••", "mask text")
        s.check(!PolaClipSecurity.looksSecret("hello world this is text") && !PolaClipSecurity.looksSecret("https://example.com/a1b2c3d4e5f6g7h8i9"),
                "plain text / links are not secrets")

        // ---- MarkdownStripper (parity with Android MarkdownStripper.java)
        s.eq(PolaClipMarkdownStripper.strip("### 标题\n**加粗** 与 `code_var` 和 [链接](https://example.com)"), "标题\n加粗 与 code_var 和 链接", "strip markdown")
        s.eq(PolaClipMarkdownStripper.strip("snake_case_name and 2 * 3 * 4"), "snake_case_name and 2 * 3 * 4", "snake_case / math untouched")
        s.check(!PolaClipMarkdownStripper.containsMarkdown("plain text without markdown") && PolaClipMarkdownStripper.containsMarkdown("**bold** text"),
                "containsMarkdown")

        // ---- §8.1 / §15: every v2 / v2.1 pairing vector is refused by the v3 intake
        if let tsv = try? String(contentsOfFile: legacyVectorsPath, encoding: .utf8) {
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
            s.check(n >= 20, "read \(n) legacy pairing vectors")
        } else {
            s.check(false, "cannot read \(legacyVectorsPath)")
        }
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
        return s
    }
}
