using System;
using System.Collections.Generic;
using System.IO;
using System.Net.Sockets;
using System.Text;
using System.Threading;
using PolaClip;

/// Falbe re-review security & robustness unit tests:
/// - Hub auth & DNS rebinding Host validation (+ live LocalWindowsHub loopback test on .NET 4.8)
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
#if !NET8_0_OR_GREATER && WITH_HUB_TESTS
        LiveLocalHubTests();
#endif
        return failures;
    }

    static void HubAuthAndHostTests()
    {
        var hdr = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
        var qry = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);

        Check(!SyncProtocol.IsHubRequestAuthorized(hdr, qry, "secret_tok"), "hub auth: missing token rejected");
        hdr["Authorization"] = "Bearer wrong_tok";
        Check(!SyncProtocol.IsHubRequestAuthorized(hdr, qry, "secret_tok"), "hub auth: wrong Bearer rejected");
        hdr["Authorization"] = "Bearer secret_tok";
        Check(SyncProtocol.IsHubRequestAuthorized(hdr, qry, "secret_tok"), "hub auth: valid Bearer accepted");
        hdr.Clear();
        hdr["X-Token"] = "secret_tok";
        Check(SyncProtocol.IsHubRequestAuthorized(hdr, qry, "secret_tok"), "hub auth: X-Token accepted");
        hdr.Clear();
        qry["token"] = "secret_tok";
        Check(SyncProtocol.IsHubRequestAuthorized(hdr, qry, "secret_tok"), "hub auth: ?token= accepted");

        // DNS rebinding Host validation
        Check(SyncProtocol.IsAllowedLocalHostHeader("127.0.0.1:8766"), "host guard: loopback IPv4 allowed");
        Check(SyncProtocol.IsAllowedLocalHostHeader("192.168.1.20:8766"), "host guard: LAN IPv4 allowed");
        Check(SyncProtocol.IsAllowedLocalHostHeader("100.79.136.65:8766"), "host guard: Tailscale IPv4 allowed");
        Check(SyncProtocol.IsAllowedLocalHostHeader("[::1]:8766"), "host guard: loopback IPv6 allowed");
        Check(SyncProtocol.IsAllowedLocalHostHeader("localhost:8766"), "host guard: localhost allowed");
        Check(SyncProtocol.IsAllowedLocalHostHeader("xin-mac.local:8766"), "host guard: .local allowed");
        Check(SyncProtocol.IsAllowedLocalHostHeader("xin-pc.tail1234.ts.net:8766"), "host guard: .ts.net allowed");
        Check(!SyncProtocol.IsAllowedLocalHostHeader("evil.example:8766"), "host guard: public domain rejected (DNS rebinding)");
        Check(!SyncProtocol.IsAllowedLocalHostHeader("attacker.com"), "host guard: bare public domain rejected");
        Check(!SyncProtocol.IsAllowedLocalHostHeader(""), "host guard: empty Host rejected");
        Check(!SyncProtocol.IsAllowedLocalHostHeader("localhost:99999"), "host guard: invalid port rejected");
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
            try { Directory.Delete(dir, true); } catch (Exception) { }
        }
    }

#if !NET8_0_OR_GREATER && WITH_HUB_TESTS
    static string RawHttp(int port, string req)
    {
        using (var c = new TcpClient("127.0.0.1", port))
        {
            c.ReceiveTimeout = 3000;
            c.SendTimeout = 3000;
            var s = c.GetStream();
            byte[] b = Encoding.UTF8.GetBytes(req);
            s.Write(b, 0, b.Length);
            s.Flush();
            using (var rd = new StreamReader(s, Encoding.UTF8))
                return rd.ReadToEnd();
        }
    }

    static void LiveLocalHubTests()
    {
        const string tok = "hub_test_token_12345678";
        var hub = new LocalWindowsHub(0, tok) { OwnerDeviceId = "owner-win" };
        Check(hub.Start() && hub.BoundPort > 0, "live hub: starts on ephemeral port " + hub.BoundPort);
        int port = hub.BoundPort;
        try
        {
            // 1) DNS rebinding Host rejected with 403
            string rRebind = RawHttp(port, "GET /api/health HTTP/1.1\r\nHost: evil.example:" + port + "\r\nConnection: close\r\n\r\n");
            Check(rRebind.StartsWith("HTTP/1.1 403", StringComparison.Ordinal), "live hub: Host: evil.example rejected with 403");

            // 2) Missing token rejected with 401
            string rUnauth = RawHttp(port, "GET /api/history HTTP/1.1\r\nHost: 127.0.0.1:" + port + "\r\nConnection: close\r\n\r\n");
            Check(rUnauth.StartsWith("HTTP/1.1 401", StringComparison.Ordinal), "live hub: unauthenticated /api/history -> 401");

            // 3) Valid Bearer accepted with 200
            string rAuth = RawHttp(port, "GET /api/history HTTP/1.1\r\nHost: 127.0.0.1:" + port + "\r\nAuthorization: Bearer " + tok + "\r\nConnection: close\r\n\r\n");
            Check(rAuth.StartsWith("HTTP/1.1 200", StringComparison.Ordinal), "live hub: valid Bearer /api/history -> 200");

            // 4) Targeted clip NEVER stored in /api/history
            string tBody = "{\"kind\":\"text\",\"text\":\"secret-dm\",\"target_device_id\":\"dev-x\",\"device\":\"win\"}";
            string rPost = RawHttp(port, "POST /api/clip HTTP/1.1\r\nHost: 127.0.0.1:" + port + "\r\nAuthorization: Bearer " + tok + "\r\nContent-Type: application/json\r\nContent-Length: " + Encoding.UTF8.GetByteCount(tBody) + "\r\nConnection: close\r\n\r\n" + tBody);
            string rHist = RawHttp(port, "GET /api/history HTTP/1.1\r\nHost: 127.0.0.1:" + port + "\r\nAuthorization: Bearer " + tok + "\r\nConnection: close\r\n\r\n");
            Check(rPost.StartsWith("HTTP/1.1 200", StringComparison.Ordinal) && !rHist.Contains("secret-dm"), "live hub: targeted clip never written to /api/history");

            // 5) /api/pair/exchange rejects non-JSON Content-Type with 415
            string r415 = RawHttp(port, "POST /api/pair/exchange HTTP/1.1\r\nHost: 127.0.0.1:" + port + "\r\nContent-Type: text/plain\r\nContent-Length: 2\r\nConnection: close\r\n\r\n{}");
            Check(r415.StartsWith("HTTP/1.1 415", StringComparison.Ordinal), "live hub: /api/pair/exchange non-JSON -> 415");

            // 6) SSE ready has instance_id AND Kick decrements ActiveConnections back to 0 (no leak!)
            string readyLine = "";
            bool sawRevoked = false;
            var sseDone = new ManualResetEventSlim(false);
            var sseThread = new Thread((ThreadStart)delegate
            {
                try
                {
                    using (var c = new TcpClient("127.0.0.1", port))
                    {
                        c.ReceiveTimeout = 4000;
                        var s = c.GetStream();
                        byte[] req = Encoding.UTF8.GetBytes("GET /api/events?device=Pixel&device_id=dev-kick&platform=android HTTP/1.1\r\nHost: 127.0.0.1:" + port + "\r\nAuthorization: Bearer " + tok + "\r\n\r\n");
                        s.Write(req, 0, req.Length);
                        s.Flush();
                        using (var rd = new StreamReader(s, Encoding.UTF8))
                        {
                            string line;
                            while ((line = rd.ReadLine()) != null)
                            {
                                if (line.Contains("\"instance_id\"")) readyLine = line;
                                if (line.Contains("event: revoked")) sawRevoked = true;
                            }
                        }
                    }
                }
                catch (Exception) { }
                finally { sseDone.Set(); }
            });
            sseThread.IsBackground = true;
            sseThread.Start();

            // Wait briefly for SSE subscriber to register
            for (int w = 0; w < 30 && readyLine.Length == 0; w++) Thread.Sleep(50);
            Check(readyLine.Contains("\"instance_id\":\"" + hub.InstanceId + "\""), "live hub: SSE ready includes random instance_id");

            int kicked = hub.Kick("dev-kick");
            sseDone.Wait(3000);
            Thread.Sleep(150);
            Check(kicked == 1 && sawRevoked, "live hub: Kick sends event: revoked and closes stream");
            Check(hub.ActiveConnections == 0, "live hub: ActiveConnections returns to 0 after Kick (no leak, got " + hub.ActiveConnections + ")");
        }
        finally
        {
            hub.Stop();
        }
    }
#endif
}
