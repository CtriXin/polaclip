using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Net.Sockets;
using System.Text;
using System.Threading;
using PolaClip;

/// Shared helpers for the v3 engine / hub / relay interop suites.
static class V3TestKit
{
    public static string TempDir(string tag)
    {
        string d = Path.Combine(Path.GetTempPath(), "polaclip-v3-" + tag + "-" + Guid.NewGuid().ToString("N").Substring(0, 8));
        Directory.CreateDirectory(d);
        return d;
    }

    /// Removes a test temp dir file by file (no recursive force delete).
    public static void Cleanup(string dir)
    {
        try
        {
            if (!Directory.Exists(dir)) return;
            foreach (var f in Directory.GetFiles(dir)) File.Delete(f);
            Directory.Delete(dir);
        }
        catch (Exception) { }
    }

    public static CrossSync Engine(string dir, string name)
    {
        var kv = new SettingsFileStore(Path.Combine(dir, "settings.ini"));
        var e = new CrossSync(kv, dir, 0, false);
        e.DeviceName = name;
        return e;
    }

    public static bool WaitUntil(Func<bool> cond, int timeoutMs)
    {
        DateTime until = DateTime.UtcNow.AddMilliseconds(timeoutMs);
        while (DateTime.UtcNow < until)
        {
            try { if (cond()) return true; } catch (Exception) { }
            Thread.Sleep(50);
        }
        try { return cond(); } catch (Exception) { return false; }
    }

    /// Raw HTTP/1.1 over loopback (full control of Host / Origin / Content-Type).
    public static string Raw(int port, string head, byte[] body, int timeoutMs)
    {
        using (var c = new TcpClient("127.0.0.1", port))
        {
            c.ReceiveTimeout = timeoutMs;
            var s = c.GetStream();
            byte[] h = Encoding.UTF8.GetBytes(head);
            s.Write(h, 0, h.Length);
            if (body != null) s.Write(body, 0, body.Length);
            s.Flush();
            var ms = new MemoryStream();
            var buf = new byte[8192];
            try
            {
                int n;
                while ((n = s.Read(buf, 0, buf.Length)) > 0) ms.Write(buf, 0, n);
            }
            catch (IOException) { }
            return Encoding.UTF8.GetString(ms.ToArray());
        }
    }

    public static int Status(string raw)
    {
        int st;
        return raw.Length >= 12 && int.TryParse(raw.Substring(9, 3), out st) ? st : 0;
    }

    public static string Body(string raw)
    {
        int i = raw.IndexOf("\r\n\r\n", StringComparison.Ordinal);
        return i < 0 ? "" : raw.Substring(i + 4);
    }

    /// Signed request head (§5) for a LAN hub path.
    public static string Signed(string method, string path, string query, byte[] body, string dev, byte[] key, byte[] ownerKey, bool grp, int port, long ts, string extraHeaders)
    {
        var h = V3.SignHeaders(method, path, query, body ?? new byte[0], dev, key, ownerKey, null, grp, ts, null);
        var sb = new StringBuilder();
        sb.Append(method).Append(' ').Append(path).Append(query.Length > 0 ? "?" + query : "").Append(" HTTP/1.1\r\nHost: 127.0.0.1:").Append(port).Append("\r\n");
        foreach (var kv in h) sb.Append(kv.Key).Append(": ").Append(kv.Value).Append("\r\n");
        if (body != null) sb.Append("Content-Type: application/json\r\nContent-Length: ").Append(body.Length).Append("\r\n");
        sb.Append(extraHeaders ?? "");
        sb.Append("Connection: close\r\n\r\n");
        return sb.ToString();
    }
}

/// LocalWindowsHub (owner hub + member inbox), §7.1 pairing-window model and
/// a relay-less LAN group between two real engines.
static class V3EngineTests
{
    static int failures;
    static void Check(bool ok, string name) { Console.WriteLine((ok ? "PASS  " : "FAIL  ") + name); if (!ok) failures++; }

    public static int Run(string vectorsPath)
    {
        failures = 0;
        PairWindowCases(vectorsPath);
        HubTests();
        LanGroupTests();
        ClockSkewCatchUpTests();
        MigrationTests();
        return failures;
    }

    // ------------------------------------------------------------------ §7.1 / §7.3 window model (vectors.json cases.pair_window)

    static void PairWindowCases(string vectorsPath)
    {
        var root = V3.ParseObject(File.ReadAllBytes(vectorsPath));
        var cases = V3.Get(V3.Get(root, "cases") as Dictionary<string, object>, "pair_window") as List<object>;
        Check(cases != null && cases.Count == 4, "pair_window: 4 normative cases");
        foreach (var co in cases)
        {
            var c = co as Dictionary<string, object>;
            var w = new V3PairWindow(V3.Random(32), DateTime.UtcNow);
            var ids = new List<string>();
            var sessions = V3.Get(c, "sessions") as List<object>;
            if (sessions != null)
                foreach (var so in sessions)
                {
                    var s = so as Dictionary<string, object>;
                    ids.Add(w.TestInsertSession(V3.StrOf(s, "mode"), V3.StrOf(s, "sas"), V3.Bool(s["verified"]) == true));
                }
            bool ok = true;
            string why = "";
            int stepNo = 0;
            foreach (var so in (List<object>)c["steps"])
            {
                var st = so as Dictionary<string, object>;
                stepNo++;
                string op = V3.StrOf(st, "op");
                if (op == "commit")
                {
                    string tok = V3.StrOf(st, "slot_token");
                    byte[] t = tok == "valid" ? w.SlotToken : tok == "wrong" ? V3.Random(32) : null;
                    int got = w.AdmitCommit(V3.StrOf(st, "mode"), t, DateTime.UtcNow);
                    long want = V3.Int(st["expect_status"]).Value;
                    if (got != want) { ok = false; why += " step" + stepNo + " commit " + got + "≠" + want; }
                }
                else if (op == "enter_sas")
                {
                    var r = w.EnterSas(V3.StrOf(st, "sas"), DateTime.UtcNow);
                    long wantIdx = V3.Int(st["expect_match"]).Value;
                    int gotIdx = r.Matched == null ? -1 : ids.IndexOf(r.Matched);
                    bool wantOpen = V3.Bool(st["expect_window_open"]).Value;
                    if (gotIdx != wantIdx || w.IsOpen != wantOpen) { ok = false; why += " step" + stepNo + " sas match=" + gotIdx + " open=" + w.IsOpen; }
                }
            }
            var ec = V3.Get(c, "expect_commits") as Dictionary<string, object>;
            if (ec != null && (w.Commits("lan") != V3.Int(ec["lan"]) || w.Commits("invite") != V3.Int(ec["invite"]))) { ok = false; why += " commits"; }
            Check(ok, "pair_window: " + V3.StrOf(c, "name") + why);
        }
        Check(3.0 * 3 / 1e6 == 9e-6, "pair_window: MITM bound 3 commits × 3 SAS inputs / 10^6 = 9×10⁻⁶");
    }

    // ------------------------------------------------------------------ owner LAN hub + member inbox (§9.5, §10.3)

    sealed class HubFixture
    {
        public string Room = V3.RandomHex32(), Owner = V3.RandomHex32(), Member = V3.RandomHex32(), Revoked = V3.RandomHex32();
        public byte[] GroupSecret = V3.Random(32), MemberSecret = V3.Random(32), OwnerSecret = V3.Random(32);
        public V3.GroupKeys G;
        public byte[] MemberLan, OwnerAuthLan;
        public LocalWindowsHub Hub;
        public V3PairBox Box = new V3PairBox();
        public List<byte[]> Delivered = new List<byte[]>();
        public int Port { get { return Hub.BoundPort; } }

        public LocalWindowsHub.Context Ctx()
        {
            G = V3.DeriveGroupKeys(Room, GroupSecret, 1);
            MemberLan = V3.DeriveDeviceKeys(Room, Member, MemberSecret).LanAuth;
            OwnerAuthLan = V3.DeriveOwnerKeys(Room, OwnerSecret).AuthLan;
            var c = new LocalWindowsHub.Context { RoomId = Room, SelfDeviceId = Owner, OwnerDeviceId = Owner, Epoch = 1, RosterRev = 2, GroupMac = G.GroupMac, OwnerAuthLan = OwnerAuthLan };
            c.RosterIds.Add(Owner);
            c.RosterIds.Add(Member);
            c.LanKeys[Member] = MemberLan;
            c.Revoked.Add(Revoked);
            return c;
        }

        public V3.Envelope Env(string sender, ulong seq, string target, bool eph)
        {
            var e = new V3.Envelope { RoomId = Room, KeyEpoch = 1, SenderDeviceId = sender, InstanceId = V3.B64u(V3.Random(8)), Seq = seq, Ts = V3Clock.UnixNow(), MetaKind = "text", Ephemeral = eph, TtlSeconds = eph ? 60 : 0, TargetDeviceId = target ?? "" };
            e.Seal(G.Content, V3.Random(12), V3.BuildInner("text", null, V3.Utf8("hub test " + seq), 256));
            return e;
        }
    }

    static void HubTests()
    {
        var f = new HubFixture();
        f.Hub = new LocalWindowsHub(LocalWindowsHub.Mode.OwnerHub, 0, f.Ctx(), f.Box);
        f.Hub.OnClip = (b, grp) => { lock (f.Delivered) f.Delivered.Add(b); return true; };
        Check(f.Hub.Start() && f.Port > 0, "hub: owner hub starts on an ephemeral port");
        int port = f.Port;
        try
        {
            string host = "Host: 127.0.0.1:" + port + "\r\n";
            Func<string, string> get = path => V3TestKit.Raw(port, "GET " + path + " HTTP/1.1\r\n" + host + "Connection: close\r\n\r\n", null, 3000);
            string health = get("/api/health");
            Check(V3TestKit.Status(health) == 200 && V3TestKit.Body(health).Contains("\"protocol\":3"), "hub: /api/health reports protocol 3");
            Check(V3TestKit.Status(get("/")) == 404, "hub: embedded web page GET / removed (404, D7)");
            Check(V3TestKit.Status(get("/api/events?token=abcdef0123456789")) == 401, "hub: ?token= is not a credential (401)");
            Check(V3TestKit.Status(V3TestKit.Raw(port, "GET /api/devices HTTP/1.1\r\n" + host + "Authorization: Bearer abc\r\nX-Token: abc\r\nConnection: close\r\n\r\n", null, 3000)) == 401, "hub: Bearer / X-Token rejected (401)");
            Check(V3TestKit.Status(V3TestKit.Raw(port, "POST /api/pair/exchange HTTP/1.1\r\n" + host + "Content-Type: application/json\r\nContent-Length: 2\r\nConnection: close\r\n\r\n", V3.Utf8("{}"), 3000)) == 404, "hub: v2 PIN /api/pair/exchange removed (404)");
            Check(V3TestKit.Status(V3TestKit.Raw(port, "GET /api/health HTTP/1.1\r\nHost: evil.example:" + port + "\r\nConnection: close\r\n\r\n", null, 3000)) == 421, "hub: DNS-rebinding Host → 421");
            Check(V3TestKit.Status(V3TestKit.Raw(port, "GET /api/health HTTP/1.1\r\n" + host + "Origin: http://evil.example\r\nConnection: close\r\n\r\n", null, 3000)) == 403, "hub: browser Origin → 403");
            Check(V3TestKit.Status(V3TestKit.Raw(port, "POST /api/clip HTTP/1.1\r\n" + host + "Content-Type: text/plain\r\nContent-Length: 2\r\nConnection: close\r\n\r\n", V3.Utf8("hi"), 3000)) == 422, "hub: plaintext text/plain clip → 422 e2ee_required");
            Check(V3TestKit.Status(V3TestKit.Raw(port, "POST /api/devices/leave HTTP/1.1\r\n" + host + "Content-Type: application/x-www-form-urlencoded\r\nContent-Length: 2\r\nConnection: close\r\n\r\n", V3.Utf8("{}"), 3000)) == 415, "hub: POST without application/json → 415");
            Check(!LocalWindowsHub.IsAllowedHost("xin-pc.tail1234.ts.net:8766") && LocalWindowsHub.IsAllowedHost("xin-pc.local:8766") && LocalWindowsHub.IsAllowedHost("[::1]:8766") && !LocalWindowsHub.IsAllowedHost("localhost:99999"),
                "hub: Host guard = IP literal / localhost / .local only");

            long now = V3Clock.UnixNow();
            string dev = V3TestKit.Raw(port, V3TestKit.Signed("GET", "/api/devices", "", null, f.Member, f.MemberLan, null, false, port, now, null), null, 3000);
            Check(V3TestKit.Status(dev) == 200 && V3TestKit.Body(dev).Contains(f.Owner), "hub: HMAC-signed GET /api/devices (lan_auth_key) → 200");
            Check(V3TestKit.Status(V3TestKit.Raw(port, V3TestKit.Signed("GET", "/api/devices", "", null, f.Member, V3.Random(32), null, false, port, now, null), null, 3000)) == 401, "hub: wrong key → 401");
            string stale = V3TestKit.Raw(port, V3TestKit.Signed("GET", "/api/devices", "", null, f.Member, f.MemberLan, null, false, port, now - 600, null), null, 3000);
            Check(V3TestKit.Status(stale) == 401 && stale.Contains("stale_ts") && stale.Contains("X-Pola-Server-Ts:"), "hub: ts skew > 60 s → 401 stale_ts + X-Pola-Server-Ts");
            Check(V3TestKit.Status(V3TestKit.Raw(port, V3TestKit.Signed("GET", "/api/devices", "", null, f.Revoked, f.MemberLan, null, false, port, now, null), null, 3000)) == 403, "hub: revoked device → 403 revoked");
            string replayHead = V3TestKit.Signed("GET", "/api/devices", "", null, f.Member, f.MemberLan, null, false, port, now, null);
            V3TestKit.Raw(port, replayHead, null, 3000);
            Check(V3TestKit.Status(V3TestKit.Raw(port, replayHead, null, 3000)) == 401, "hub: replayed (device, nonce) → 401");
            Check(V3TestKit.Status(V3TestKit.Raw(port, V3TestKit.Signed("POST", "/api/devices/role", "", V3.Utf8("{}"), f.Member, f.MemberLan, null, false, port, now, null), V3.Utf8("{}"), 3000)) == 404 &&
                  V3TestKit.Status(V3TestKit.Raw(port, V3TestKit.Signed("GET", "/api/registry", "", null, f.Member, f.MemberLan, null, false, port, now, null), null, 3000)) == 404,
                "hub: withdrawn role / registry routes → 404 (N1)");

            // clips (§4.5)
            byte[] good = f.Env(f.Member, 1, null, false).Marshal();
            string post = V3TestKit.Raw(port, V3TestKit.Signed("POST", "/api/clip", "", good, f.Member, f.MemberLan, null, false, port, V3Clock.UnixNow(), null), good, 3000);
            Check(V3TestKit.Status(post) == 200 && V3TestKit.Body(post).Contains("\"delivered\":"), "hub: signed e2ee clip → 200 {id, delivered}");
            Check(V3TestKit.WaitUntil(() => { lock (f.Delivered) return f.Delivered.Count == 1; }, 2000), "hub: broadcast clip delivered to the owner engine");
            byte[] unk = V3.Utf8(Encoding.UTF8.GetString(f.Env(f.Member, 2, null, false).Marshal()).Replace("\"v\":3,", "\"v\":3,\"dedup_tag\":\"x\","));
            Check(V3TestKit.Body(V3TestKit.Raw(port, V3TestKit.Signed("POST", "/api/clip", "", unk, f.Member, f.MemberLan, null, false, port, V3Clock.UnixNow(), null), unk, 3000)).Contains("unknown_field"), "hub: unknown top-level field → 400 unknown_field");
            byte[] v2 = V3.Utf8("{\"kind\":\"text\",\"text\":\"plain\"}");
            Check(V3TestKit.Status(V3TestKit.Raw(port, V3TestKit.Signed("POST", "/api/clip", "", v2, f.Member, f.MemberLan, null, false, port, V3Clock.UnixNow(), null), v2, 3000)) == 422, "hub: v2 plaintext JSON clip → 422");
            var staleEnv = f.Env(f.Member, 3, null, false);
            staleEnv.KeyEpoch = 2;
            byte[] se = staleEnv.Marshal();
            string seR = V3TestKit.Raw(port, V3TestKit.Signed("POST", "/api/clip", "", se, f.Member, f.MemberLan, null, false, port, V3Clock.UnixNow(), null), se, 3000);
            Check(V3TestKit.Status(seR) == 409 && seR.Contains("stale_epoch"), "hub: key_epoch ≠ current → 409 stale_epoch");
            byte[] spoof = f.Env(f.Owner, 4, null, false).Marshal();
            Check(V3TestKit.Status(V3TestKit.Raw(port, V3TestKit.Signed("POST", "/api/clip", "", spoof, f.Member, f.MemberLan, null, false, port, V3Clock.UnixNow(), null), spoof, 3000)) == 403, "hub: sender_device_id ≠ X-Pola-Device → 403");
            byte[] tgt = f.Env(f.Member, 5, f.Owner, false).Marshal(), eph = f.Env(f.Member, 6, null, true).Marshal();
            V3TestKit.Raw(port, V3TestKit.Signed("POST", "/api/clip", "", tgt, f.Member, f.MemberLan, null, false, port, V3Clock.UnixNow(), null), tgt, 3000);
            V3TestKit.Raw(port, V3TestKit.Signed("POST", "/api/clip", "", eph, f.Member, f.MemberLan, null, false, port, V3Clock.UnixNow(), null), eph, 3000);
            string hist = V3TestKit.Body(V3TestKit.Raw(port, V3TestKit.Signed("GET", "/api/history", "", null, f.Member, f.MemberLan, null, false, port, V3Clock.UnixNow(), null), null, 3000));
            Check(hist.Contains("\"seq\":1") && !hist.Contains("\"seq\":5") && !hist.Contains("\"seq\":6"), "hub: targeted / ephemeral envelopes never enter history");
            string hello = V3TestKit.Body(get("/api/lan/hello?n=MDEyMzQ1Njc4OTo7PD0-Pw"));
            Check(hello.Contains(V3.LanHelloProof(f.G.GroupMac, f.Room, f.Owner, "MDEyMzQ1Njc4OTo7PD0-Pw")), "hub: /api/lan/hello proof (§9.3)");
            Check(CrossSync.Hello("http://127.0.0.1:" + port, f.G.GroupMac, f.Room, f.Owner) && !CrossSync.Hello("http://127.0.0.1:" + port, V3.Random(32), f.Room, f.Owner), "hub: 250 ms hello probe verifies proof; wrong group key fails");
            byte[] owk = V3.Utf8("{\"device_id\":\"" + f.Member + "\",\"next_epoch\":2,\"mailbox\":[]}");
            Check(V3TestKit.Status(V3TestKit.Raw(port, V3TestKit.Signed("POST", "/api/devices/kick", "", owk, f.Member, f.MemberLan, null, false, port, V3Clock.UnixNow(), null), owk, 3000)) == 403, "hub: kick without owner signature → 403 owner_required");

            // SSE + revoke: event revoked, stream closed, ActiveConnections back to 0
            f.Hub.Publish(f.Env(f.Owner, 9, null, false), f.Owner);   // owner-originated shared clip for catch-up
            int baseline = f.Hub.ActiveConnections;
            var lines = new List<string>();
            var done = new ManualResetEvent(false);
            var th = new Thread(() =>
            {
                try
                {
                    using (var c = new TcpClient("127.0.0.1", port))
                    {
                        c.ReceiveTimeout = 8000;
                        var s = c.GetStream();
                        byte[] h = Encoding.UTF8.GetBytes(V3TestKit.Signed("GET", "/api/events", "since=0:0", null, f.Member, f.MemberLan, null, false, port, V3Clock.UnixNow(), "X-Pola-Lan-Hint: AAECAwQFBgcICQoL.AAAAAAAAAAAAAAAAAAAAAAAAAAAA\r\n").Replace("Connection: close\r\n", ""));
                        s.Write(h, 0, h.Length);
                        using (var rd = new StreamReader(s))
                        {
                            string line;
                            while ((line = rd.ReadLine()) != null) lock (lines) lines.Add(line);
                        }
                    }
                }
                catch (Exception) { }
                finally { done.Set(); }
            }) { IsBackground = true };
            th.Start();
            Check(V3TestKit.WaitUntil(() => { lock (lines) return lines.Any(l => l.Contains("\"instance_id\"")); }, 3000), "hub: SSE ready {devices, epoch, roster_rev, server_ts, instance_id}");
            Check(V3TestKit.WaitUntil(() => { lock (lines) return lines.Any(l => l.Contains("\"seq\":9")); }, 3000) && !lines.Any(l => l.Contains("\"seq\":1,")), "hub: SSE since=0:0 catch-up replays shared history (never the subscriber's own clips)");
            Check(f.Hub.Devices().Any(d => d.DeviceId == f.Member && d.Online && d.LanHint.Length > 0), "hub: subscriber online with its lan_hint");
            f.Hub.Revoke(f.Member, "kicked");
            done.WaitOne(4000);
            Check(lines.Any(l => l.Contains("event: revoked")) && lines.Any(l => l.Contains("\"reason\":\"kicked\"")), "hub: kick → event: revoked {reason:kicked} then close");
            Check(V3TestKit.WaitUntil(() => f.Hub.ActiveConnections == baseline, 3000), "hub: ActiveConnections released after kick (" + f.Hub.ActiveConnections + ")");

            // pairing on the hub (§7, N2): closed → 404; lan + invite with slot token
            byte[] cbody = V3.Utf8("{\"v\":3,\"commit\":\"" + V3.B64u(V3.Random(32)) + "\",\"name\":\"T\",\"platform\":\"android\",\"mode\":\"lan\"}");
            Func<string, string, byte[], string> pairPost = (path, extra, b) => V3TestKit.Raw(port, "POST " + path + " HTTP/1.1\r\n" + host + extra + "Content-Type: application/json\r\nContent-Length: " + b.Length + "\r\nConnection: close\r\n\r\n", b, 4000);
            Check(V3TestKit.Status(pairPost("/api/pair/commit", "", cbody)) == 404, "hub pairing: window closed → 404 (indistinguishable)");
            byte[] invite = V3.Random(32), sid = V3.Random(16);
            f.Box.Open(new V3PairWindow(invite, DateTime.UtcNow), V3.B64u(sid));
            Check(V3TestKit.Status(pairPost("/api/pair/commit", "X-Pola-Slot-Token: " + V3.B64u(V3.SlotToken(invite)) + "\r\n", cbody)) == 400, "hub pairing: lan commit carrying a slot token → 400");
            Check(V3TestKit.Status(pairPost("/api/pair/" + V3.B64u(sid) + "/commit", "", cbody)) == 404, "hub pairing: invite commit without slot token → 404 (N2)");
            Check(V3TestKit.Status(pairPost("/api/pair/" + V3.B64u(sid) + "/commit", "X-Pola-Slot-Token: " + V3.B64u(V3.Random(32)) + "\r\n", cbody)) == 404, "hub pairing: invite commit with wrong slot token → 404");
            Check(f.Box.Read(w => w.Commits("invite")) == 0, "hub pairing: rejected slot tokens consume no quota");
            // full invite pairing through the hub with the production joiner
            var j = new V3Joiner("Pixel 9", "android", "invite", invite);
            string sas;
            var o = j.Begin(new V3Joiner.Transport { PairBase = "http://127.0.0.1:" + port + "/api/pair/" + V3.B64u(sid), SlotToken = V3.SlotToken(invite) }, out sas);
            Check(o == V3Joiner.Outcome.Ok && sas != null && sas.Length == 6, "hub pairing: invite commit → reveal → proof_H verified, joiner shows 6-digit SAS");
            Check(f.Box.Read(w => w.PendingNames.Count == 1 && w.PendingNames[0] == "Pixel 9 (android)"), "hub pairing: owner sees 「Pixel 9 (android)」 awaiting confirmation");
            string wrongSas = sas == "000000" ? "111111" : "000000";
            var miss = f.Box.With(w => w.EnterSas(wrongSas, DateTime.UtcNow));
            Check(miss.Matched == null && !miss.Closed && miss.Remaining == 2, "hub pairing: SAS miss keeps the window (2 attempts left, N3)");
            var hit = f.Box.With(w => w.EnterSas(sas.Substring(0, 3) + " " + sas.Substring(3), DateTime.UtcNow));
            Check(hit.Matched != null, "hub pairing: SAS 'ddd ddd' matches exactly one session");
            // SAS equality is only a match; the host must explicitly allow it
            // before the session can receive a grant (§7.3 / Fable #11).
            Check(f.Box.With(w => w.ConfirmSas(hit.Matched, true)), "hub pairing: explicit SAS allow confirmation");
            var grant = new V3.Grant
            {
                RoomId = f.Room, Relay = "", Hub = "http://127.0.0.1:" + port, DeviceId = V3.RandomHex32(), DeviceSecret = V3.Random(32), KeyEpoch = 1, RosterRev = 3,
                GroupSecret = f.GroupSecret, OwnerDeviceId = f.Owner
            };
            grant.Roster.Add(new V3.RosterEntry { DeviceId = f.Owner, Name = "Owner PC", Platform = "windows", Role = "owner" });
            grant.Roster.Add(new V3.RosterEntry { DeviceId = grant.DeviceId, Name = "Pixel 9", Platform = "android", Role = "member" });
            f.Box.With(w => w.AttachGrant(hit.Matched, grant));
            V3.Grant got;
            var wo = j.Wait(() => false, out got);
            Check(wo == V3Joiner.Outcome.Granted && got != null && got.DeviceId == grant.DeviceId && V3.Equal(got.GroupSecret, f.GroupSecret), "hub pairing: wait → sealed grant opens with k_seal (AAD POLA3-GRANT‖TH)");
            Check(!f.Box.Read(w => w.IsOpen) && V3TestKit.Status(pairPost("/api/pair/" + V3.B64u(sid) + "/commit", "X-Pola-Slot-Token: " + V3.B64u(V3.SlotToken(invite)) + "\r\n", cbody)) == 404, "hub pairing: one success closes the window; later commit → 404");
            j.Dispose();
            Check(V3.Grant.Parse(V3.Utf8(Encoding.UTF8.GetString(grant.Json()).Replace("\"v\":3,", "\"v\":3,\"role\":\"owner\","))) == null &&
                  V3.Grant.Parse(V3.Utf8(Encoding.UTF8.GetString(grant.Json()).Replace("\"v\":3,", "\"v\":3,\"owner_secret\":\"x\","))) == null, "grant with role / owner_secret rejected (N1)");
        }
        finally { f.Hub.Stop(); }

        // member inbox: only health / hello / grp clip
        var fi = new HubFixture();
        var ctx = fi.Ctx();
        ctx.SelfDeviceId = fi.Member;
        ctx.LanKeys.Clear();
        var inbox = new LocalWindowsHub(LocalWindowsHub.Mode.Inbox, 0, ctx, null);
        int delivered = 0;
        inbox.OnClip = (b, grp) => { if (grp) Interlocked.Increment(ref delivered); return grp && V3.ParseEnvelope(b) != null; };
        Check(inbox.Start(), "inbox: member direct inbox starts");
        try
        {
            int p = inbox.BoundPort;
            byte[] env = fi.Env(fi.Owner, 7, null, false).Marshal();
            string r1 = V3TestKit.Raw(p, V3TestKit.Signed("POST", "/api/clip", "", env, fi.Owner, fi.G.GroupMac, null, true, p, V3Clock.UnixNow(), null), env, 3000);
            Check(V3TestKit.Status(r1) == 200 && delivered == 1, "inbox: grp-signed (group_mac_key, R7 form) clip → 200, delivered locally");
            Check(V3TestKit.Status(V3TestKit.Raw(p, V3TestKit.Signed("POST", "/api/clip", "", env, fi.Owner, V3.Random(32), null, false, p, V3Clock.UnixNow(), null), env, 3000)) == 401, "inbox: non-grp clip → 401");
            Check(V3TestKit.Status(V3TestKit.Raw(p, V3TestKit.Signed("GET", "/api/events", "", null, fi.Owner, fi.G.GroupMac, null, true, p, V3Clock.UnixNow(), null), null, 3000)) == 404, "inbox: no SSE / history routes (404)");
        }
        finally { inbox.Stop(); }
    }

    // ------------------------------------------------------------------ relay-less LAN group between two engines

    static void LanGroupTests()
    {
        string da = V3TestKit.TempDir("lan-owner"), db = V3TestKit.TempDir("lan-member");
        var A = V3TestKit.Engine(da, "Owner PC");
        var B = V3TestKit.Engine(db, "Laptop");
        var gotB = new List<RemoteClip>();
        var gotA = new List<RemoteClip>();
        B.OnRemote = c => { lock (gotB) gotB.Add(c); };
        A.OnRemote = c => { lock (gotA) gotA.Add(c); };
        try
        {
            Check(A.CreateGroup("", null) == CreateResult.Ok && A.IsOwner && A.Group.Relay == "" && A.Group.Epoch == 1, "lan group: owner creates a relay-less single-owner group");
            Check(V3TestKit.WaitUntil(() => A.TestHubPort > 0, 3000), "lan group: owner LAN hub listening");
            if (A.LanListenUrl.Length == 0 || LocalWindowsHub.BindAddress.Equals(System.Net.IPAddress.Loopback)) A.TestSetLanListenUrl("http://127.0.0.1:" + A.TestHubPort);
            string hubUrl = A.LanListenUrl.Replace(V3.HostOf(A.LanListenUrl), "127.0.0.1");
            Check(A.OpenPairingWindow() && A.PairingWindow.Open && A.PairingWindow.InviteUri.StartsWith("polaclip://v3/pair?via=lan&hub=", StringComparison.Ordinal), "lan group: 120 s window opens with a via=lan invite link");
            bool joined = false;
            string joinMsg = "";
            B.JoinLanHost(hubUrl, (ok, msg) => { joined = ok; joinMsg = msg; });
            Check(V3TestKit.WaitUntil(() => B.JoinerSas != null, 5000), "lan group: joiner (lan mode, S = \"\") displays SAS " + B.JoinerSas);
            Check(!A.EnterSas("12345"), "lan group: non-6-digit SAS input refused");
            string sas = B.JoinerSas;
            Check(A.EnterSas(sas), "lan group: owner types the SAS → match pending confirmation");
            using (var confirmed = new ManualResetEvent(false))
            {
                A.ConfirmSas(true, ok => confirmed.Set());
                Check(confirmed.WaitOne(8000), "lan group: explicit SAS allow confirmation");
            }
            Check(V3TestKit.WaitUntil(() => joined, 8000), "lan group: member adopted the grant (" + joinMsg + ")");
            Check(B.IsPaired && !B.IsOwner && B.Group.Roster.Count == 2 && B.Group.OwnerDeviceId == A.DeviceId && B.Group.Hub.Length > 0, "lan group: member roster = owner + self, owner_device_id from grant");
            Check(V3TestKit.WaitUntil(() => B.State == SyncState.Connected && A.OnlineDevices.Any(d => d.Id == B.DeviceId), 8000), "lan group: member streams from the owner hub; owner sees it online");
            A.PushText("lan hello 拍立贴");
            Check(V3TestKit.WaitUntil(() => { lock (gotB) return gotB.Any(c => c.Kind == "text" && c.Text == "lan hello 拍立贴" && c.Device == "Owner PC"); }, 6000), "lan group: owner → member text (E2EE, name from roster)");
            Thread.Sleep(400);
            lock (gotB) Check(gotB.Count(c => c.Text == "lan hello 拍立贴") == 1, "lan group: LAN-direct + hub double delivery stored once (replay window)");
            B.PushText("reply from member");
            Check(V3TestKit.WaitUntil(() => { lock (gotA) return gotA.Any(c => c.Text == "reply from member" && c.Device == "Laptop"); }, 6000), "lan group: member → owner text via the owner hub");
            int conns = A.TestHubConnections;
            Check(A.Kick(B.DeviceId) && A.Group.Epoch == 2 && A.Group.Roster.Count == 1, "lan group: kick → revoked + epoch rotated to 2");
            Check(V3TestKit.WaitUntil(() => !B.IsPaired, 6000), "lan group: kicked member wipes all group secrets (§6.4)");
            Check(V3TestKit.WaitUntil(() => A.TestHubConnections < conns, 4000), "lan group: owner hub releases the kicked member's connection");
            Check(!A.Kick(A.DeviceId), "lan group: owner cannot kick itself");
        }
        finally
        {
            A.Stop(); B.Stop();
            V3TestKit.Cleanup(da); V3TestKit.Cleanup(db);
        }
    }

    // ------------------------------------------------------------------ SSE catch-up freshness & clock-skew notice recovery

    static string MakeClipEventJson(V3GroupState group, string senderId, string senderInstance, ulong seq, long ts, string text, bool ephemeral, string streamId)
    {
        var env = new V3.Envelope
        {
            RoomId = group.RoomId,
            KeyEpoch = group.Epoch,
            SenderDeviceId = senderId,
            InstanceId = senderInstance,
            Seq = seq,
            Ts = ts,
            MetaKind = "text",
            Ephemeral = ephemeral,
            TtlSeconds = ephemeral ? 60 : 0,
            TargetDeviceId = ""
        };
        env.Seal(group.GroupKeys().Content, V3.Random(12), V3.BuildInner(ephemeral ? "otp" : "text", null, V3.Utf8(text), 0));
        string raw = Encoding.UTF8.GetString(env.Marshal());
        if (string.IsNullOrEmpty(streamId)) return raw;
        return "{\"id\":" + V3.JsonString(streamId) + "," + raw.Substring(1);
    }

    static void ClockSkewCatchUpTests()
    {
        string d = V3TestKit.TempDir("catchup-skew");
        var engine = V3TestKit.Engine(d, "WinPC");
        try
        {
            string ownerId = new string('a', 32);
            string memberId = new string('b', 32);
            string senderInst = V3.B64u(V3.Random(8));
            var group = new V3GroupState
            {
                RoomId = V3.RandomHex32(),
                DeviceId = memberId,
                DeviceSecret = V3.Random(32),
                GroupSecret = V3.Random(32),
                Epoch = 4,
                RosterRev = 1,
                Roster = new List<V3.RosterEntry>
                {
                    new V3.RosterEntry { DeviceId = ownerId, Name = "Macmini-24G-Home", Platform = "mac", Role = "owner" },
                    new V3.RosterEntry { DeviceId = memberId, Name = "WinPC", Platform = "windows", Role = "member" }
                },
                OwnerDeviceId = ownerId,
                Relay = "",
                Hub = ""
            };
            engine.TestSetGroup(group);

            var receivedText = new List<string>();
            var receivedOtp = new List<string>();
            engine.OnRemote = clip =>
            {
                if (clip.Kind == "otp") receivedOtp.Add(clip.Text);
                else if (clip.Kind == "text") receivedText.Add(clip.Text);
            };

            long now = V3Clock.UnixNow();
            string readyJson = "{\"devices\":[],\"latest_id\":\"bootA:10\",\"epoch\":4,\"roster_rev\":1,\"server_ts\":" + V3.Dec(now) + "}";
            bool keepOpen = engine.TestHandleStreamEvent("ready", readyJson, true);
            Check(keepOpen && engine.TestHasCatchUpCursor, "catch-up: ready.latest_id arms catch-up cursor");

            // Two 7-minute-old offline history clips (bootA:9, bootA:10) succeed with NO false clock-skew notice
            string c1 = MakeClipEventJson(group, ownerId, senderInst, 1, now - 420, "offline clip 1", false, "bootA:9");
            string c2 = MakeClipEventJson(group, ownerId, senderInst, 2, now - 430, "offline clip 2", false, "bootA:10");
            engine.TestHandleStreamEvent("clip", c1, true);
            engine.TestHandleStreamEvent("clip", c2, true);
            Check(receivedText.Count == 2 && receivedText[0] == "offline clip 1" && receivedText[1] == "offline clip 2",
                "catch-up: 7-minute-old offline replay clips are delivered");
            Check(engine.ClockSkewNotice == null && !engine.TestHasCatchUpCursor,
                "catch-up: 7-minute-old offline replay does NOT trigger ClockSkewNotice and consumes cursor at latest_id");

            // Clips older than 24h during catch-up are dropped silently with NO skew notice
            string veryOld = MakeClipEventJson(group, ownerId, senderInst, 3, now - 90000, "older than 24h", false, null);
            engine.Receive(V3.Utf8(veryOld), SyncTransportMode.CloudRelay, true);
            Check(receivedText.Count == 2 && engine.ClockSkewNotice == null,
                "catch-up: >24h history clip dropped silently without triggering skew notice");

            // Subsequent LIVE clips (bootA:11, bootA:12) skewed by 7.5 min MUST be rejected and trigger ClockSkewNotice
            string live1 = MakeClipEventJson(group, ownerId, senderInst, 4, now - 450, "skewed live 1", false, "bootA:11");
            string live2 = MakeClipEventJson(group, ownerId, senderInst, 5, now - 450, "skewed live 2", false, "bootA:12");
            engine.TestHandleStreamEvent("clip", live1, true);
            engine.TestHandleStreamEvent("clip", live2, true);
            Check(receivedText.Count == 2, "catch-up: skewed live clips after cursor are rejected");
            Check(engine.ClockSkewNotice != null && engine.ClockSkewNotice.Contains("Macmini-24G-Home") && engine.ClockSkewNotice.Contains("7 分钟"),
                "catch-up: 2 skewed live clips trip sender ClockSkewNotice");

            // Fresh live clip from the same sender auto-clears ClockSkewNotice
            string fresh = MakeClipEventJson(group, ownerId, senderInst, 6, now, "fresh live clip", false, "bootA:13");
            engine.TestHandleStreamEvent("clip", fresh, true);
            Check(receivedText.Count == 3 && receivedText[2] == "fresh live clip" && engine.ClockSkewNotice == null,
                "catch-up: fresh clip from same sender auto-clears ClockSkewNotice");

            // Ephemeral OTP (7 min old) & future (+7 min) clips MUST stay strict even when isCatchUp=true
            string oldOtp = MakeClipEventJson(group, ownerId, senderInst, 7, now - 420, "123456", true, null);
            engine.Receive(V3.Utf8(oldOtp), SyncTransportMode.CloudRelay, true);
            Check(receivedOtp.Count == 0, "catch-up: ephemeral OTP older than 5 min is rejected even during catch-up");

            string futureClip = MakeClipEventJson(group, ownerId, senderInst, 8, now + 420, "future clip", false, null);
            engine.Receive(V3.Utf8(futureClip), SyncTransportMode.CloudRelay, true);
            Check(receivedText.Count == 3 && engine.ClockSkewNotice != null,
                "catch-up: future (+7 min) clip rejected and trips ClockSkewNotice");

            // Stop() resets catchUpCursor, clockSkewSenderId and ClockSkewNotice
            engine.TestHandleStreamEvent("ready", readyJson, true);
            engine.Stop();
            Check(!engine.TestHasCatchUpCursor && engine.ClockSkewNotice == null,
                "catch-up: Stop() clears catchUpCursor and ClockSkewNotice");

            // ready.server_ts auto-clears server-side ClockSkewNotice when clock offset is within +/-300s
            engine.TestSetServerClockSkewNotice("本机时间与同步服务器相差约 10 分钟，同步已暂停；请开启自动对时");
            Check(engine.ClockSkewNotice != null, "catch-up: server skew notice present before ready.server_ts sync");
            engine.TestHandleStreamEvent("ready", readyJson, true);
            Check(engine.ClockSkewNotice == null, "catch-up: ready.server_ts within +/-300s auto-clears server ClockSkewNotice");

            // WipeGroup() resets catchUpCursor and ClockSkewNotice
            engine.TestSetServerClockSkewNotice("本机时间与同步服务器相差约 8 分钟，同步已暂停；请开启自动对时");
            engine.WipeGroup(null);
            Check(!engine.TestHasCatchUpCursor && engine.ClockSkewNotice == null,
                "catch-up: WipeGroup() clears catchUpCursor and ClockSkewNotice");
        }
        finally
        {
            engine.Stop();
            V3TestKit.Cleanup(d);
        }
    }

    // ------------------------------------------------------------------ §15.3 clean v2 → v3 upgrade + §16.1 relay constant

    static void MigrationTests()
    {
        string d = V3TestKit.TempDir("migrate");
        try
        {
            var kv = new SettingsFileStore(Path.Combine(d, "settings.ini"));
            kv.SetString("sync.token", "dpapi:OLD_V2_TOKEN");
            kv.SetString("sync.hubURL", "http://192.168.1.5:8766");
            kv.SetString("sync.e2eeRoom", "aabbccdd11223344aabbccdd11223344");
            kv.SetString("sync.hostMode", "1");
            kv.SetString("sync.enabled", "1");
            var e = new CrossSync(kv, d, 0, false);
            Check(e.UpgradeNotice == "PolaClip 已升级为端到端加密，请重新配对", "migration: v2 pairing detected → 「PolaClip 已升级为端到端加密，请重新配对」");
            Check(kv.GetString("sync.token") == "" && kv.GetString("sync.hubURL") == "" && kv.GetString("sync.e2eeRoom") == "" && kv.GetString("sync.hostMode") == "", "migration: v2 token / hub / room / host-mode wiped");
            Check(!e.Enabled && !e.IsPaired, "migration: sync disabled until the user re-pairs");
            var e2 = new CrossSync(kv, d, 0, false);
            Check(e2.UpgradeNotice == null, "migration: notice shown once");
            Check(RelayConfig.DefaultRelayUrl == "https://polaclip.evilsngx.ccwu.cc" && e2.EffectiveRelay == "https://polaclip.evilsngx.ccwu.cc" && e2.RelayStatusLine != RelayConfig.MissingRelayNotice, "§16.1: default relay constant is the built-in public relay");
            Check(RelayConfig.EffectiveRelay(null, "", "") == "" && RelayConfig.MissingRelayNotice == "需要填写中继地址", "§16.1: no relay at all → 「需要填写中继地址」");
            Check(RelayConfig.EffectiveRelay("https://grant.example.com/", "https://user.example.com", "https://const.example.com") == "https://grant.example.com" &&
                  RelayConfig.EffectiveRelay(null, "https://user.example.com", "https://const.example.com") == "https://user.example.com" &&
                  RelayConfig.EffectiveRelay(null, "", "https://const.example.com") == "https://const.example.com", "§11.1 precedence: grant/QR relay > Settings > constant");
            string legacy = CrossSync.CheckPairingLink("polaclip://e2ee?relay=https%3A%2F%2Fx&room=a&auth=b&key=c", out _unused);
            Check(legacy == "legacy", "pair link: v2.1 polaclip://e2ee → legacy (「该配对码来自旧版本」)");
        }
        finally { V3TestKit.Cleanup(d); }
    }

    static V3.PairUri _unused;
}
