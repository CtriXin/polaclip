import Foundation

// Host-side (macOS) tests for the pure iOS Shared logic: PolaClipPairing (canonical cross-platform vectors shared
// with Android) and PolaClipSecurity (masking, confirm wording, echo-only dedup, instance / 401 rules).
// Run: ios/tests/run-tests.sh

var failures = 0
var count = 0
func check(_ ok: Bool, _ name: String) {
    count += 1
    print((ok ? "PASS  " : "FAIL  ") + name)
    if !ok { failures += 1 }
}

// ---- pairing vectors (android/tests/pairing_vectors.tsv)
let vectorsPath = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "../android/tests/pairing_vectors.tsv"
guard let tsv = try? String(contentsOfFile: vectorsPath, encoding: .utf8) else {
    print("FAIL  cannot read \(vectorsPath)"); exit(1)
}
for line in tsv.split(separator: "\n", omittingEmptySubsequences: true) where !line.hasPrefix("#") {
    let f = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
    guard f.count == 4 else { check(false, "malformed vector line"); continue }
    let input = f[1].replacingOccurrences(of: "\\n", with: "\n")
    let got = PolaClipPairing.parse(input)
    let ok: Bool
    switch f[2] {
    case "NULL": ok = got == nil && !PolaClipPairing.isE2EEInvite(input)
    case "E2EE": ok = got == nil && PolaClipPairing.isE2EEInvite(input)
    default: ok = got?.hub == f[2] && got?.token == f[3] && !PolaClipPairing.isE2EEInvite(input)
    }
    check(ok, "vector: \(f[0])" + (ok ? "" : "  got=\(got.map { "\($0.hub) | \($0.token)" } ?? "nil")"))
}

// ---- A1 confirmation wording
let m = PolaClipSecurity.confirmMessage(hubs: "http://192.168.1.20:8765,https://h.example", currentHubs: "http://old:1", currentlyPaired: true)
check(m.contains("http://192.168.1.20:8765") && m.contains("https://h.example"), "confirm shows every full hub URL")
check(m.contains("明文 HTTP"), "confirm warns about plaintext http://")
check(m.contains("将替换现有配对") && m.contains("http://old:1"), "confirm says it replaces the current pairing")
let m2 = PolaClipSecurity.confirmMessage(hubs: "https://h.example", currentHubs: "", currentlyPaired: false)
check(!m2.contains("明文 HTTP") && !m2.contains("将替换现有配对"), "https + first pairing: no false warnings")

// ---- A5 / A6 secrets + fixed masking
let secrets = ["sk-abcdEFGH1234567890abcd", "password: hunter2!x", "ghp_" + String(repeating: "a1", count: 18),
               "AKIAABCDEFGHIJKLMNOP", "eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiIxMjM0NTY3ODkwIn0.abcdefghijkl", "Zx9Kq2Lm8Np4Rt6Vw1Yb3"]
for sec in secrets { check(PolaClipSecurity.looksSecret(sec) && PolaClipSecurity.displayText(sec) == PolaClipSecurity.fullMask, "secret masked: \(sec.prefix(6))…") }
check(PolaClipSecurity.fullMask == "CONFIDENTIAL · ••••••••", "mask is CONFIDENTIAL · ••••••••")
check(!PolaClipSecurity.looksSecret("hello world this is text") && !PolaClipSecurity.looksSecret("https://example.com/a1b2c3d4e5f6g7h8i9"),
      "plain text / links are not secrets")
check(PolaClipSecurity.displayText("hello") == "hello", "non-secret unchanged")

// ---- A10 echo-only dedup
var g = PolaClipSecurity.EchoGuard()
let t0 = Date(timeIntervalSince1970: 1_000_000)
check(g.acceptInbound("A", at: t0) && g.acceptInbound("B", at: t0 + 1) && g.acceptInbound("A", at: t0 + 2), "A → B → A within 15 s: second A shown")
check(!g.acceptInbound("A", at: t0 + 3), "immediate replay of A dropped")
check(g.acceptInbound("A", at: t0 + 3 + PolaClipSecurity.EchoGuard.window + 1), "same A after the window accepted")
g.noteOwn("MINE", at: t0 + 30)
check(!g.acceptInbound("MINE", at: t0 + 31), "our own send echoed back is dropped")
check(g.acceptInbound(nil, at: t0 + 32) && g.acceptInbound("", at: t0 + 32), "frames without hash are never dropped")

// ---- A11 / A12
check(PolaClipSecurity.instanceChanged(known: "i1", received: "i2"), "instance change detected")
check(!PolaClipSecurity.instanceChanged(known: "i1", received: "i1") && !PolaClipSecurity.instanceChanged(known: nil, received: "i1")
      && !PolaClipSecurity.instanceChanged(known: "i1", received: nil), "first / same / missing instance is not a change")
check(PolaClipSecurity.isAuthFailure(status: 401) && !PolaClipSecurity.isAuthFailure(status: 503), "401 stops, 503 retries")
check(PolaClipSecurity.isPlainHTTP("https://a, http://b") && !PolaClipSecurity.isPlainHTTP("https://a"), "isPlainHTTP per hub")

// ---- E2EE RelayCrypto (v2.1 wire parity with Android RelayCrypto.java)
let room = PolaClipRelayCrypto.generateRoom()
check(room.isValid, "generated E2EE room is valid")
let parsedRoom = PolaClipRelayCrypto.parsePairingURI(room.pairingURI)
check(parsedRoom == room, "E2EE pairing URI round-trips losslessly")
check(PolaClipRelayCrypto.parsePairingURI("polaclip://e2ee?relay=ftp://x&room=abc&auth=a&key=b") == nil, "reject invalid E2EE URI")

do {
    let inner = PolaClipRelayCrypto.InnerPayload(kind: "text", text: "Hello 拍立贴 E2EE!", mime: nil, dataBase64: nil, ttlSeconds: nil)
    let env = try PolaClipRelayCrypto.makeEnvelope(
        inner: inner,
        roomId: room.roomId,
        keyB64url: room.e2eeKey,
        device: "iPhone",
        deviceId: "dev-1",
        targetId: nil,
        targetName: nil
    )
    let opened = try PolaClipRelayCrypto.decryptInner(nonceB64: env.nonce, ciphertextB64: env.ciphertext, keyB64url: room.e2eeKey)
    check(opened.kind == "text" && opened.text == "Hello 拍立贴 E2EE!", "E2EE envelope AES-256-GCM round-trip")

    let otherRoom = PolaClipRelayCrypto.generateRoom()
    var wrongKeyFailed = false
    do {
        _ = try PolaClipRelayCrypto.decryptInner(nonceB64: env.nonce, ciphertextB64: env.ciphertext, keyB64url: otherRoom.e2eeKey)
    } catch {
        wrongKeyFailed = true
    }
    check(wrongKeyFailed, "E2EE rejects wrong key")
} catch {
    check(false, "E2EE envelope threw unexpected error: \(error)")
}

// ---- MarkdownStripper (parity with Android MarkdownStripper.java)
check(PolaClipMarkdownStripper.strip("### 标题\n**加粗** 与 `code_var` 和 [链接](https://example.com)") == "标题\n加粗 与 code_var 和 链接",
      "MarkdownStripper strips headings, bold, links while keeping inline code")
check(PolaClipMarkdownStripper.strip("snake_case_name and 2 * 3 * 4") == "snake_case_name and 2 * 3 * 4",
      "MarkdownStripper leaves snake_case and math untouched")
check(!PolaClipMarkdownStripper.containsMarkdown("plain text without markdown"),
      "containsMarkdown false for plain text")
check(PolaClipMarkdownStripper.containsMarkdown("**bold** text"),
      "containsMarkdown true for markdown text")

print(failures == 0 ? "ALL PASS (\(count))" : "\(failures) FAILED of \(count)")
exit(failures == 0 ? 0 : 1)
