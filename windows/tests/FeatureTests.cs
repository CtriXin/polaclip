using System;
using System.Collections.Generic;
using System.Security.Cryptography;
using System.Text;
using PolaClip;

/// Unit tests for RelayCrypto (AES-256-GCM + E2EE envelopes), MarkdownStripper, PinboardStore,
/// and E2EE/MIME additions to SyncProtocol. Run from ZipperTest.Main (tools/run-tests.sh).
static class FeatureTests
{
    static int failures;
    static void Check(bool ok, string name) { Console.WriteLine((ok ? "PASS  " : "FAIL  ") + name); if (!ok) failures++; }

    sealed class MemVault : IPinboardVault
    {
        public byte[] Data;
        public byte[] LoadBytes() { return Data; }
        public void SaveBytes(byte[] plainUtf8) { Data = (byte[])plainUtf8.Clone(); }
    }

    public static int Run()
    {
        failures = 0;
        CryptoTests();
        MarkdownTests();
        PinboardTests();
        ProtocolAdditions();
        return failures;
    }

    static void CryptoTests()
    {
        string detail;
        Check(RelayCrypto.RunSelfTest(out detail), "RelayCrypto: built-in NIST + tamper + round-trip self-test (" + detail + ")");

        // Base64url round-trip without '=' padding
        byte[] raw = RelayCrypto.RandomBytes(32);
        string b64u = RelayCrypto.EncodeBase64Url(raw);
        Check(!b64u.Contains("=") && !b64u.Contains("+") && !b64u.Contains("/"), "RelayCrypto: base64url has no padding or + /");
        byte[] back = RelayCrypto.DecodeBase64Url(b64u);
        Check(back != null && back.Length == 32 && back[0] == raw[0] && back[31] == raw[31], "RelayCrypto: base64url round-trips 32-byte key");

        // Room creation + URI parse round-trip
        var room = RelayCrypto.CreateNewRoom(null);
        Check(room.IsValid && room.RoomId.Length == 32 && room.RelayBase == E2eeRoomConfig.DefaultRelayBase, "RelayCrypto: CreateNewRoom produces valid Sydney room");
        string uri = room.ToPairingUri();
        Check(uri.StartsWith("polaclip://e2ee?relay=", StringComparison.Ordinal), "RelayCrypto: pairing URI starts with polaclip://e2ee");
        var parsed = SyncProtocol.ParsePairing(uri);
        Check(parsed != null && parsed.IsE2ee && parsed.E2eeRoom != null
            && parsed.E2eeRoom.RoomId == room.RoomId
            && parsed.E2eeRoom.RoomAuth == room.RoomAuth
            && parsed.E2eeRoom.KeyBase64Url == room.KeyBase64Url
            && parsed.Hub == room.RoomApiBase, "SyncProtocol: parses polaclip://e2ee URI completely");

        // Wrong key must fail decryption
        byte[] keyA = RelayCrypto.DecodeBase64Url(room.KeyBase64Url);
        byte[] keyB = RelayCrypto.RandomBytes(32);
        var env = RelayCrypto.SealPayload(room.RoomId, keyA, new E2eeInnerPayload { Kind = "otp", Text = "849201", TtlSeconds = 45 });
        string ptHash;
        var okOpen = RelayCrypto.OpenPayload(room.RoomId, keyA, env.NonceBase64, env.CiphertextBase64, out ptHash);
        Check(okOpen.Kind == "otp" && okOpen.Text == "849201" && okOpen.TtlSeconds == 45 && ptHash == env.Hash, "RelayCrypto: OTP inner payload round-trips with matching plaintext hash");

        bool wrongKeyFailed = false;
        try { RelayCrypto.OpenPayload(room.RoomId, keyB, env.NonceBase64, env.CiphertextBase64, out ptHash); }
        catch (CryptographicException) { wrongKeyFailed = true; }
        Check(wrongKeyFailed, "RelayCrypto: wrong key rejected with CryptographicException");

        // Image inner payload round-trip
        var imgEnv = RelayCrypto.SealPayload(room.RoomId, keyA, new E2eeInnerPayload { Kind = "image", Mime = "image/png", DataBase64 = Convert.ToBase64String(new byte[] { 137, 80, 78, 71 }) });
        var imgOut = RelayCrypto.OpenPayload(room.RoomId, keyA, imgEnv.NonceBase64, imgEnv.CiphertextBase64, out ptHash);
        Check(imgOut.Kind == "image" && imgOut.Mime == "image/png" && imgOut.DataBase64 == "iVBORw==", "RelayCrypto: image inner payload round-trips");
    }

    static void MarkdownTests()
    {
        Check(MarkdownStripper.LooksLikeMarkdown("# Title\n**bold**"), "Markdown: detects headings & bold");
        Check(!MarkdownStripper.LooksLikeMarkdown("plain text with snake_case_var"), "Markdown: ignores plain prose & snake_case");

        string src = "# Heading ##\n\n> Quoted **bold** and *italic* and ~~gone~~\n- [x] Done task\n- [ ] Open task\n- Bullet [PolaClip](https://example.com) with `code_val`\n\n```csharp\nint x = 1;\n```\n\n| A | B |\n|---|---|\n| 1 | 2 |\n\nEscaped \\*star\\*";
        string clean = MarkdownStripper.Strip(src);
        Check(clean.Contains("Heading") && !clean.Contains("# Heading"), "Markdown: strips ATX heading hashes");
        Check(clean.Contains("Quoted bold and italic and gone") && !clean.Contains("**") && !clean.Contains("~~"), "Markdown: strips quote prefix and emphasis");
        Check(clean.Contains("☑ Done task") && clean.Contains("☐ Open task"), "Markdown: converts task checkboxes");
        Check(clean.Contains("• Bullet PolaClip with code_val") && !clean.Contains("https://example.com"), "Markdown: converts bullets, links, and inline code");
        Check(clean.Contains("int x = 1;") && !clean.Contains("```"), "Markdown: unwraps code fences keeping code body");
        Check(clean.Contains("A  B") && clean.Contains("1  2") && !clean.Contains("|---|"), "Markdown: simplifies tables and drops separator row");
        Check(clean.Contains("Escaped *star*"), "Markdown: restores backslash-escaped punctuation");
    }

    static void PinboardTests()
    {
        var vault = new MemVault();
        var pb = new PinboardStore(vault);
        Check(pb.Groups.Count == 2 && pb.Groups[0].Name == "常用" && pb.Groups[1].Name == "密钥", "Pinboard: initializes built-in 常用 & 密钥 groups");

        var custom = pb.AddGroup("工作", "#2BB673");
        Check(custom != null && pb.Groups.Count == 3, "Pinboard: adds custom group");
        Check(pb.AddGroup("最近", "#3D8FFF") == null && pb.AddGroup("工作", "#3D8FFF") == null, "Pinboard: rejects duplicate or reserved '最近' group");

        var p1 = pb.Pin("hello world\nsecond line", "", "工作", "Notepad", false);
        Check(p1 != null && p1.Title == "hello world" && pb.CountIn("工作") == 1, "Pinboard: pins item with suggested first-line title");

        // Falbe audit #4: secret default title MUST NOT contain characters from secret body
        var sec = pb.Pin("sk-proj-SUPERSECRET9876543210", "", "密钥", "Browser", true);
        Check(sec != null && !sec.Title.Contains("sk-") && !sec.Title.Contains("SUPER") && !sec.Title.Contains("9876"), "Pinboard: secret default title never leaks secret characters");

        // Reload from persisted vault
        var pb2 = new PinboardStore(vault);
        Check(pb2.Groups.Count == 3 && pb2.CountIn("工作") == 1 && pb2.CountIn("密钥") == 1, "Pinboard: persists and reloads groups + items cleanly");

        // Rename & move & delete custom group (items fall back to 常用)
        Check(pb2.RenameItem(p1.Id, "新标题") && pb2.FindItem(p1.Id).Title == "新标题", "Pinboard: renames item");
        Check(pb2.DeleteGroup(custom.Id) && pb2.CountIn("常用") == 1, "Pinboard: deleting custom group moves its items to 常用");
        Check(!pb2.DeleteGroup(pb2.Groups[0].Id), "Pinboard: refuses to delete built-in group");
    }

    static void ProtocolAdditions()
    {
        Check(SyncProtocol.SanitizeImageMime("image/png; charset=binary") == "image/png", "Protocol: image/png allowed");
        Check(SyncProtocol.SanitizeImageMime("image/webp") == "image/webp", "Protocol: image/webp allowed");
        Check(SyncProtocol.SanitizeImageMime("text/html") == "image/png", "Protocol: non-image MIME normalized to image/png");
        Check(SyncProtocol.SanitizeImageMime("image/svg+xml") == "image/png", "Protocol: image/svg+xml rejected to image/png");
        Check(SyncProtocol.RevokedStatusFor("unauthorized") == SyncProtocol.AuthFailedStatus, "Protocol: 401 unauthorized maps to AuthFailedStatus");
    }
}
