using System;
using System.Collections.Generic;
using System.IO;
using System.Net.Sockets;
using System.Text;
using System.Threading;
using PolaClip;

/// Falbe re-review security & robustness unit tests:
/// - v3 LAN hub DNS rebinding Host validation (live hub tests: V3EngineTests)
/// - A -> B -> A deduplication
/// - Sticky target offline staging (never silent broadcast)
/// - Clipboard 3 Windows exclusion formats
/// - Settings read failure never overwrites original file on disk
static class SecurityAuditTests
{
    static int failures;
    static void Check(bool ok, string name) { Console.WriteLine((ok ? "PASS  " : "FAIL  ") + name); if (!ok) failures++; }

    public static int Run()
    {
        failures = 0;
        HubAuthAndHostTests();
        AbaDedupTests();
        StickyOfflineTests();
        ClipboardPrivacyTests();
        SettingsReadFailureTests();
        return failures;
    }

    static void HubAuthAndHostTests()
    {
        // v3 LAN hub: no static token credential exists any more (?token= / X-Token / Bearer removed, §15.4);
        // request auth is HMAC (V3EngineTests). DNS-rebinding Host guard (§7.1):
        Check(LocalWindowsHub.IsAllowedHost("127.0.0.1:8766"), "host guard: loopback IPv4 allowed");
        Check(LocalWindowsHub.IsAllowedHost("192.168.1.20:8766"), "host guard: LAN IPv4 allowed");
        Check(LocalWindowsHub.IsAllowedHost("100.79.136.65:8766"), "host guard: Tailscale IPv4 literal allowed");
        Check(LocalWindowsHub.IsAllowedHost("[::1]:8766"), "host guard: loopback IPv6 allowed");
        Check(LocalWindowsHub.IsAllowedHost("localhost:8766"), "host guard: localhost allowed");
        Check(LocalWindowsHub.IsAllowedHost("xin-pc.local:8766"), "host guard: .local allowed");
        Check(!LocalWindowsHub.IsAllowedHost("evil.example:8766"), "host guard: public domain rejected (DNS rebinding)");
        Check(!LocalWindowsHub.IsAllowedHost("attacker.com"), "host guard: bare public domain rejected");
        Check(!LocalWindowsHub.IsAllowedHost(""), "host guard: empty Host rejected");
        Check(!LocalWindowsHub.IsAllowedHost("localhost:99999"), "host guard: invalid port rejected");
    }

    static void AbaDedupTests()
    {
        DateTime clock = new DateTime(2026, 11, 25, 12, 0, 0, DateTimeKind.Utc);
        var d = new SyncDedup { Now = () => clock };

        // 1) Local A -> B -> A MUST re-send A!
        Check(d.ShouldPushOutbound("hash_A"), "A->B->A: first copy A pushes");
        clock = clock.AddMilliseconds(500);
        Check(!d.ShouldPushOutbound("hash_A"), "A->B->A: immediate duplicate OS event A within 2s suppressed");
        clock = clock.AddMilliseconds(500);
        Check(d.ShouldPushOutbound("hash_B"), "A->B->A: copy B pushes");
        clock = clock.AddMilliseconds(500);
        Check(d.ShouldPushOutbound("hash_A"), "A->B->A: second copy A after B MUST re-send");

        // 2) Remote echo suppression: receiving remote R suppresses immediate echo push of R
        var d2 = new SyncDedup { Now = () => clock };
        Check(d2.TryAcceptInbound("hash_R"), "echo: remote R accepted");
        Check(!d2.TryAcceptInbound("hash_R"), "echo: duplicate remote R within 15s dropped");
        Check(!d2.ShouldPushOutbound("hash_R"), "echo: immediate outbound echo of just-received R suppressed");
        // After echo suppression is consumed, copying B then R (or deliberate re-copy) works again
        Check(d2.ShouldPushOutbound("hash_B"), "echo: copying B after R pushes");
        Check(d2.ShouldPushOutbound("hash_R"), "echo: re-copying R after B pushes");
    }

    static void StickyOfflineTests()
    {
        var devs = new List<RemoteDevice>
        {
            new RemoteDevice { Id = "mac-1", Name = "MacBook", Platform = "macos" }
        };
        Check(SyncProtocol.ResolveStickyState("", "", devs) == StickyResolution.Broadcast, "sticky: empty -> Broadcast");
        Check(SyncProtocol.ResolveStickyState("mac-1", "MacBook", devs) == StickyResolution.TargetOnline, "sticky: online device -> TargetOnline");
        Check(SyncProtocol.ResolveStickyState("phone-2", "Pixel", devs) == StickyResolution.TargetOffline, "sticky: offline device -> TargetOffline (must stage, NOT broadcast)");
        Check(SyncProtocol.ResolveStickyState("mac-1", "MacBook", new List<RemoteDevice>()) == StickyResolution.TargetOffline, "sticky: empty online list -> TargetOffline");
    }

    static void ClipboardPrivacyTests()
    {
        var fmts = ClipboardPrivacy.ExclusionFormats();
        Check(fmts.Count == 3, "clipboard: exactly 3 Windows privacy exclusion formats");
        Check(fmts.ContainsKey("ExcludeClipboardContentFromMonitorProcessing") && fmts["ExcludeClipboardContentFromMonitorProcessing"][0] == 1,
            "clipboard: ExcludeClipboardContentFromMonitorProcessing = 1");
        Check(fmts.ContainsKey("CanIncludeInClipboardHistory") && fmts["CanIncludeInClipboardHistory"][0] == 0,
            "clipboard: CanIncludeInClipboardHistory = 0");
        Check(fmts.ContainsKey("CanUploadToCloudClipboard") && fmts["CanUploadToCloudClipboard"][0] == 0,
            "clipboard: CanUploadToCloudClipboard = 0");

        Check(ClipboardPrivacy.ShouldConceal(false, false), "clipboard: remote text concealed");
        Check(ClipboardPrivacy.ShouldConceal(true, true), "clipboard: local secret concealed");
        Check(ClipboardPrivacy.ShouldConceal(false, true), "clipboard: remote secret concealed");
        Check(!ClipboardPrivacy.ShouldConceal(true, false), "clipboard: normal local non-secret not forced concealed");
    }

    static void SettingsReadFailureTests()
    {
        string dir = Path.Combine(Path.GetTempPath(), "polaclip-settings-test-" + Guid.NewGuid().ToString("N"));
        Directory.CreateDirectory(dir);
        string file = Path.Combine(dir, "settings.ini");
        try
        {
            const string original = "sync.token=dpapi:KEEP_ME_SAFE\nsync.deviceName=xin-pc\n";
            File.WriteAllText(file, original);

            var store = new SettingsFileStore(file);
            store.FileReader = p => { throw new IOException("simulated read failure / antivirus lock"); };
            Check(store.LoadFailed, "settings: read failure flagged");
            store.SetString("sync.deviceName", "overwritten");

            string onDisk = File.ReadAllText(file);
            Check(onDisk == original, "settings: failed initial read NEVER overwrites original settings.ini on disk");
        }
        finally
        {
            try { File.Delete(file); File.Delete(file + ".tmp"); Directory.Delete(dir); } catch (Exception) { }
        }
    }

}
