using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Linq;
using System.Net;
using System.Net.Sockets;
using System.Text;
using System.Threading;
using PolaClip;

/// Gate 2: the production Windows engine (CrossSync + V3Crypto, C# 5) against
/// the real Go relay/cmd/polaclip-relay (v3.0-rc3), spawned on free loopback
/// ports: -profile private (admin token, -rooms=token) and -profile public.
/// Covers room/init + admin sig, invite pairing via pair/slots + SSE pair/respond
/// (ECDH commit/reveal, SAS miss then match, sealed grant), E2EE text / binary
/// image / ephemeral OTP / targeted clip, third device + roster mailbox, atomic
/// kick + epoch rotation + rekey mailbox, revoked 403, owner-kick 409, withdrawn
/// routes 404, stale_epoch 409, offline survivor mailbox catch-up, public
/// pre-check + 429 quota without retry, protocol != 3 refusal.
static class V3RelayInteropTests
{
    static int failures;
    static void Check(bool ok, string name) { Console.WriteLine((ok ? "PASS  " : "FAIL  ") + "[gate2] " + name); if (!ok) failures++; }

    sealed class Relay : IDisposable
    {
        public Process P;
        public string Base;
        public string Dir;
        public string AdminB64u;
        public void Dispose()
        {
            try { if (P != null && !P.HasExited) { P.Kill(); P.WaitForExit(3000); } } catch (Exception) { }
            V3TestKit.Cleanup(Dir);
        }
    }

    static int FreePort()
    {
        var l = new TcpListener(IPAddress.Loopback, 0);
        l.Start();
        int p = ((IPEndPoint)l.LocalEndpoint).Port;
        l.Stop();
        return p;
    }

    static Relay Spawn(string bin, string profile, bool admin)
    {
        // external relay (e.g. real Windows run: Go relay on the Mac, SSH-tunnelled to loopback)
        string ext = Environment.GetEnvironmentVariable(profile == "private" ? "POLACLIP_RELAY_PRIVATE" : "POLACLIP_RELAY_PUBLIC");
        if (!string.IsNullOrEmpty(ext))
        {
            string[] parts = ext.Split('|');
            return new Relay { Base = parts[0], AdminB64u = parts.Length > 1 ? parts[1] : null, Dir = V3TestKit.TempDir("relay-ext") };
        }
        var r = new Relay { Dir = V3TestKit.TempDir("relay-" + profile) };
        int port = FreePort();
        r.Base = "http://127.0.0.1:" + port;
        string args = "-listen 127.0.0.1:" + port + " -profile " + profile + " -state-file " + Path.Combine(r.Dir, "state.json");
        if (admin)
        {
            r.AdminB64u = V3.B64u(V3.Random(32));
            string tf = Path.Combine(r.Dir, "admin.token");
            File.WriteAllText(tf, r.AdminB64u);
#if NET8_0_OR_GREATER
            if (!OperatingSystem.IsWindows()) File.SetUnixFileMode(tf, UnixFileMode.UserRead | UnixFileMode.UserWrite);
#endif
            args += " -admin-token-file " + tf;
        }
        var psi = new ProcessStartInfo(bin, args) { UseShellExecute = false, RedirectStandardError = true, RedirectStandardOutput = true, CreateNoWindow = true };
        r.P = Process.Start(psi);
        r.P.ErrorDataReceived += (s, e) => { if (e.Data != null && Environment.GetEnvironmentVariable("POLACLIP_RELAY_LOG") == "1") Console.WriteLine("  relay| " + e.Data); };
        r.P.BeginErrorReadLine();
        r.P.BeginOutputReadLine();
        V3TestKit.WaitUntil(() => { try { return V3Http.Health(r.Base, null, 500) != null; } catch (Exception) { return false; } }, 8000);
        return r;
    }

    sealed class Peer
    {
        public CrossSync E;
        public string Dir;
        public readonly List<RemoteClip> Got = new List<RemoteClip>();
        public readonly List<string> Notices = new List<string>();
        public bool Has(Func<RemoteClip, bool> f) { lock (Got) return Got.Any(f); }
        public int Count(Func<RemoteClip, bool> f) { lock (Got) return Got.Count(f); }
    }

    static Peer NewPeer(string tag, string name)
    {
        var p = new Peer { Dir = V3TestKit.TempDir("gate2-" + tag) };
        p.E = V3TestKit.Engine(p.Dir, name);
        p.E.LanDirectEnabled = false;   // isolate the relay path (LAN fast path tested separately)
        p.E.OnRemote = c => { lock (p.Got) p.Got.Add(c); };
        p.E.OnNotice = m => { lock (p.Notices) p.Notices.Add(m); };
        return p;
    }

    static void Dispose(params Peer[] ps)
    {
        foreach (var p in ps) if (p != null) { try { p.E.Stop(); } catch (Exception) { } V3TestKit.Cleanup(p.Dir); }
    }

    /// Owner opens the window; joiner pairs via the relay invite link; owner types a
    /// wrong SAS once (window survives) and then the right one.
    static bool Pair(Peer owner, Peer joiner, bool missFirst, string label, bool waitForTimer = false)
    {
        if (!owner.E.OpenPairingWindow()) { Check(false, label + ": open window (" + owner.E.PairingWindow.Message + ")"); return false; }
        string uri = owner.E.PairingWindow.InviteUri;
        V3.PairUri u;
        bool linkOk = CrossSync.CheckPairingLink(uri, out u) == "v3" && u.Via == "relay";
        bool done = false, ok = false;
        string msg = "";
        joiner.E.JoinUri(u, (o, m) => { ok = o; msg = m; done = true; });
        bool sasShown = V3TestKit.WaitUntil(() => joiner.E.JoinerSas != null || done, 15000) && joiner.E.JoinerSas != null;
        string sas = joiner.E.JoinerSas;
        bool missKept = true;
        if (missFirst && sas != null)
        {
            missKept = !owner.E.EnterSas(sas == "000000" ? "111111" : "000000") && owner.E.PairingWindow.Open && owner.E.PairingWindow.RemainingAttempts == 2;
        }
        bool entered = sas != null && owner.E.EnterSas(sas);
        if (entered && waitForTimer)
        {
            var pending = owner.E.PendingSasConfirm;
            // The timer fires every second. A grant received after this delay
            // also proves the real relay slot still accepted the joiner's wait.
            Thread.Sleep(2200);
            Check(pending != null && ReferenceEquals(pending, owner.E.PendingSasConfirm) &&
                  owner.E.PairingWindow.Open && owner.E.PairingWindow.InviteUri == uri && !done,
                label + ": real timer ticks preserve pending SAS and the open relay pairing window");
        }
        if (entered)
        {
            using (var confirmed = new ManualResetEvent(false))
            {
                owner.E.ConfirmSas(true, allowed => { if (!allowed) entered = false; confirmed.Set(); });
                if (!confirmed.WaitOne(8000)) entered = false;
            }
        }
        V3TestKit.WaitUntil(() => done, 15000);
        Check(linkOk && sasShown && missKept && entered && ok, label + ": relay invite pairing (slot + SSE pair/respond, ECDH, SAS " + (sas ?? "-") + (missFirst ? ", 1 miss kept window" : "") + ") → " + msg);
        return ok;
    }

    static bool TestWindowsPairTimerPreservesPendingSasUntilConfirmed(Peer owner, Peer joiner)
    {
        return Pair(owner, joiner, true, "TestWindowsPairTimerPreservesPendingSasUntilConfirmed", true);
    }

    public static int Run()
    {
        failures = 0;
        string bin = Environment.GetEnvironmentVariable("POLACLIP_RELAY_BIN");
        bool external = !string.IsNullOrEmpty(Environment.GetEnvironmentVariable("POLACLIP_RELAY_PRIVATE"));
        if (!external && (string.IsNullOrEmpty(bin) || !File.Exists(bin)))
        {
            Check(false, "POLACLIP_RELAY_BIN not set (tools/run-tests.sh builds relay/cmd/polaclip-relay)");
            return failures;
        }
        Console.WriteLine("== Gate 2: Windows C# engine (" + V3.CryptoBackend + ") ↔ Go polaclip-relay (" + (external ? "external" : bin) + ")");
        PrivateProfile(bin);
        PublicProfile(bin);
        ProtocolMismatch();
        return failures;
    }

    // ------------------------------------------------------------------ -profile private (default) + admin token

    static void PrivateProfile(string bin)
    {
        using (var relay = Spawn(bin, "private", true))
        {
            Peer A = NewPeer("owner", "Owner PC"), B = NewPeer("member", "Pixel 9"), C = NewPeer("third", "Office PC"), D = NewPeer("fourth", "iPad");
            try
            {
                var h = V3Http.Health(relay.Base, null, 3000);
                Check(V3.Int(V3.Get(h, "protocol")) == 3 && V3.StrOf(h, "profile") == "private" && V3.StrOf(h, "rooms") == "token", "relay health: protocol 3, profile private, rooms token (default)");

                Check(A.E.CreateGroup(relay.Base, null) == CreateResult.AdminRequired, "room/init without X-Pola-Admin-Sig → 403 admin_required");
                Check(A.E.CreateGroup(relay.Base, relay.AdminB64u) == CreateResult.Ok && A.E.IsOwner && A.E.Group.Relay == relay.Base, "room/init with admin sig → 201; Windows is the single owner");
                Check(V3TestKit.WaitUntil(() => A.E.State == SyncState.Connected, 8000), "owner SSE connected (signed GET /r/{room}/api/events)");
                Check(A.E.Limits != null && A.E.Limits.Profile == "private" && A.E.Limits.MaxText == V3.MaxRawBytes, "owner cached /api/health limits (private = MAX_RAW_BYTES)");

                if (!TestWindowsPairTimerPreservesPendingSasUntilConfirmed(A, B)) return;
                Check(B.E.Group.Relay == relay.Base && B.E.Group.Roster.Count == 2 && B.E.Group.Epoch == 1, "member grant: relay from grant, roster 2, epoch 1");
                Check(V3TestKit.WaitUntil(() => B.E.State == SyncState.Connected && A.E.OnlineDevices.Any(d => d.Id == B.E.DeviceId), 10000), "member SSE connected; owner sees member online (names from roster only)");

                A.E.PushText("hello from Windows owner 拍立贴");
                Check(V3TestKit.WaitUntil(() => B.Has(c => c.Kind == "text" && c.Text == "hello from Windows owner 拍立贴" && c.Device == "Owner PC"), 8000), "verified E2EE text owner → member via relay");
                byte[] png = new byte[70000];
                new System.Random(7).NextBytes(png);
                png[0] = 0x89; png[1] = 0x50; png[2] = 0x4e; png[3] = 0x47;
                Check(B.E.Send("image", "image/png", png, null, 0, false) == SendResult.Sent, "member → owner binary image POST /clip → 200");
                Check(V3TestKit.WaitUntil(() => A.Has(c => c.Kind == "image" && c.Png != null && V3.Equal(c.Png, png)), 8000), "E2EE binary image (no inner base64) arrives byte-exact");
                Check(A.E.Send("otp", null, V3.Utf8("482916"), null, 60, false) == SendResult.Sent &&
                      V3TestKit.WaitUntil(() => B.Has(c => c.Kind == "otp" && c.Text == "482916" && c.Ephemeral && c.TtlSeconds == 60), 8000), "ephemeral OTP (meta_kind text + ephemeral, inner kind otp, ttl 60)");
                A.E.PushText("hello from Windows owner 拍立贴");
                Thread.Sleep(600);
                Check(B.Count(c => c.Text == "hello from Windows owner 拍立贴") == 1, "same content again is not stored twice (sender echo + receiver (kind, sha256) dedup)");

                if (!Pair(A, C, false, "third device C")) return;
                Check(V3TestKit.WaitUntil(() => B.E.Group.Roster.Count == 3 && B.E.Group.RosterRev == 3, 10000), "member B applied roster mailbox (roster_rev 3, third device, §6.3-4)");
                Check(V3TestKit.WaitUntil(() => C.E.State == SyncState.Connected, 8000), "third device C connected");
                Check(A.E.Send("text", null, V3.Utf8("only for Pixel"), B.E.DeviceId, 0, false) == SendResult.Sent &&
                      V3TestKit.WaitUntil(() => B.Has(c => c.Text == "only for Pixel"), 8000), "targeted clip delivered to its target");
                Thread.Sleep(500);
                Check(!C.Has(c => c.Text == "only for Pixel"), "targeted clip never reaches a non-target member");

                // owner cannot be kicked; withdrawn routes 404 (N1)
                var g = A.E.Group;
                var ownerEp = new V3Endpoint { Base = relay.Base, Prefix = "/r/" + g.RoomId, DeviceId = g.DeviceId, DevKey = g.DeviceKeys().RelayAuth, OwnerKey = g.OwnerKeys().AuthRelay, Clock = new V3Clock() };
                var selfKick = ownerEp.Call("POST", "devices/kick", V3.Utf8("{\"device_id\":\"" + g.DeviceId + "\",\"next_epoch\":2,\"mailbox\":[]}"), true);
                Check(selfKick.Status == 409 && selfKick.Error == "owner_cannot_be_kicked", "relay: kick owner → 409 owner_cannot_be_kicked");
                Check(!A.E.Kick(A.E.DeviceId), "engine refuses to kick the owner");
                Check(ownerEp.Call("POST", "devices/role", V3.Utf8("{}"), true).Status == 404 && ownerEp.Call("GET", "registry", null, true).Status == 404, "relay: /devices/role, /registry → 404 (single owner)");
                var bareKick = ownerEp.Call("POST", "devices/kick", V3.Utf8("{\"device_id\":\"" + C.E.DeviceId + "\",\"next_epoch\":2,\"mailbox\":[]}"), true);
                Check(bareKick.Status == 409, "relay: kick without a complete rekey batch → 409 (D4)");

                // atomic kick + epoch rotation; survivor applies rekey; kicked device wiped
                string kickedId = C.E.DeviceId;
                var cGroup = C.E.Group;
                Check(A.E.Kick(kickedId) && A.E.Group.Epoch == 2, "owner kick C: revoke + next_epoch 2 + rekey mailbox (atomic, 200)");
                Check(V3TestKit.WaitUntil(() => B.E.Group != null && B.E.Group.Epoch == 2 && B.E.Group.Roster.Count == 2, 10000), "member B fetched rekey mailbox → epoch 2 (old epoch keys dropped)");
                Check(V3TestKit.WaitUntil(() => !C.E.IsPaired, 10000), "kicked C got SSE revoked → wiped group secrets");
                var cEp = new V3Endpoint { Base = relay.Base, Prefix = "/r/" + cGroup.RoomId, DeviceId = cGroup.DeviceId, DevKey = cGroup.DeviceKeys().RelayAuth, Clock = new V3Clock() };
                var rv = cEp.Call("GET", "mailbox", null, false);
                Check(rv.Status == 403 && rv.Error == "revoked", "kicked credentials → 403 revoked (permanent)");
                var oldEnv = new V3.Envelope { RoomId = cGroup.RoomId, KeyEpoch = 1, SenderDeviceId = B.E.DeviceId, InstanceId = V3.B64u(V3.Random(8)), Seq = 1, Ts = V3Clock.UnixNow(), MetaKind = "text" };
                oldEnv.Seal(cGroup.GroupKeys().Content, V3.Random(12), V3.BuildInner("text", null, V3.Utf8("forged"), 0));
                var bg = B.E.Group;
                var bEp = new V3Endpoint { Base = relay.Base, Prefix = "/r/" + bg.RoomId, DeviceId = bg.DeviceId, DevKey = bg.DeviceKeys().RelayAuth, Clock = new V3Clock() };
                var st = bEp.Call("POST", "clip", "", oldEnv.Marshal(), false, false, 10000);
                Check(st.Status == 409 && st.Error == "stale_epoch", "old-epoch envelope → 409 stale_epoch");
                A.E.PushText("after kick epoch 2");
                Check(V3TestKit.WaitUntil(() => B.Has(c => c.Text == "after kick epoch 2"), 8000), "post-kick content (epoch 2) reaches the survivor");

                // offline survivor catch-up: B offline while D joins and is kicked (epoch 3)
                if (!Pair(A, D, false, "fourth device D")) return;
                V3TestKit.WaitUntil(() => B.E.Group.Roster.Count == 3, 8000);
                B.E.Stop();
                Thread.Sleep(300);
                Check(A.E.Kick(D.E.DeviceId) && A.E.Group.Epoch == 3, "owner kicks D while B is offline → epoch 3");
                B.E.Restart();
                Check(V3TestKit.WaitUntil(() => B.E.Group.Epoch == 3 && B.E.State == SyncState.Connected, 10000), "offline survivor: ready.epoch > local → GET /mailbox first → epoch 3 (§4.6-2)");
                A.E.PushText("catch-up epoch 3");
                Check(V3TestKit.WaitUntil(() => B.Has(c => c.Text == "catch-up epoch 3"), 8000), "survivor receives epoch-3 content after catch-up");

                // A real member leave sends the authenticated control before wiping.
                uint before = A.E.Group.Epoch;
                string departedId = B.E.DeviceId;
                Check(V3TestKit.WaitUntil(() => A.E.OnlineDevices.Any(d => d.Id == departedId), 8000),
                    "member leave: owner sees member online before departure");
                B.E.LeaveGroup();
                Check(!B.E.IsPaired, "member leave: local secrets wiped");
                Check(V3TestKit.WaitUntil(() => A.E.OnlineDevices.All(d => d.Id != departedId), 8000),
                    "member leave: owner received relay presence update");
                Check(V3TestKit.WaitUntil(() => A.E.Group.Epoch == before + 1 && A.E.Group.Entry(departedId) == null, 8000),
                    "member leave: authenticated leave over the real relay removes the member and rotates exactly once");
                D.E.Stop();
                TestWindowsRelayOnlyLeftCanBeRemovedAndUnaddressedHttpRevokedIsIgnored(A, D, relay.Base);
            }
            finally { Dispose(A, B, C, D); }
        }
    }

    static void TestWindowsRelayOnlyLeftCanBeRemovedAndUnaddressedHttpRevokedIsIgnored(Peer owner, Peer member, string relay)
    {
        const string test = "TestWindowsRelayOnlyLeftCanBeRemovedAndUnaddressedHttpRevokedIsIgnored";
        if (!Pair(owner, member, false, test)) return;
        bool connected = V3TestKit.WaitUntil(() => member.E.State == SyncState.Connected, 8000);
        member.E.Stop();
        var group = member.E.Group;
        var ep = new V3Endpoint { Base = relay, Prefix = "/r/" + group.RoomId, DeviceId = group.DeviceId,
            DevKey = group.DeviceKeys().RelayAuth, Clock = new V3Clock() };
        uint epoch = owner.E.Group.Epoch;
        var left = ep.Call("POST", "devices/leave", V3.Utf8("{}"), false);
        Check(connected && left.Status == 200 &&
            V3TestKit.WaitUntil(() => owner.E.RelayReportedLeft.Contains(group.DeviceId), 8000) &&
            owner.E.Group.Epoch == epoch && owner.E.Group.Entry(group.DeviceId) != null,
            test + ": real relay left-only hint preserves owner membership and epoch");

        var mailbox = ep.Call("GET", "mailbox", null, false);
        member.E.FetchMailbox(ep);
        var clip = member.E.Send("text", null, V3.Utf8("revoked test payload"), null, 0, false);
        Check(mailbox.Status == 403 && mailbox.Error == "revoked" && mailbox.Header("X-Pola-Device-Id") == null &&
            clip == SendResult.Failed && member.E.IsPaired,
            test + ": unaddressed 403 revoked on mailbox and clip preserves the local group");

        Check(owner.E.Kick(group.DeviceId) && owner.E.Group.Epoch == epoch + 1 &&
            owner.E.Group.Entry(group.DeviceId) == null && !owner.E.RelayReportedLeft.Contains(group.DeviceId),
            test + ": explicit removal rekeys after the relay already revoked the member");
    }

    // ------------------------------------------------------------------ -profile public: pre-check + 429 quota without retry

    static void PublicProfile(string bin)
    {
        using (var relay = Spawn(bin, "public", false))
        {
            Peer A = NewPeer("pub-owner", "Owner PC"), B = NewPeer("pub-member", "Pixel 9");
            try
            {
                var h = V3Http.Health(relay.Base, null, 3000);
                var lim = V3.Get(h, "limits") as Dictionary<string, object>;
                Check(V3.StrOf(h, "profile") == "public" && V3.StrOf(h, "rooms") == "open" && V3.Int(V3.Get(lim, "max_image_bytes")) == 5242880 && V3.Int(V3.Get(lim, "max_text_bytes")) == 262144 && V3.Int(V3.Get(lim, "max_devices_per_room")) == 6,
                    "public relay: /api/health limits = §10.5.1 (5 MiB image, 256 KiB text, 6 devices)");
                Check(A.E.CreateGroup(relay.Base, null) == CreateResult.Ok, "public relay: open room/init (no admin) → 201");
                V3TestKit.WaitUntil(() => A.E.State == SyncState.Connected, 8000);
                if (!Pair(A, B, false, "public member")) return;
                V3TestKit.WaitUntil(() => B.E.State == SyncState.Connected, 8000);
                byte[] big = new byte[6 * 1024 * 1024];
                Check(A.E.Send("image", "image/png", big, null, 0, false) == SendResult.TooLarge && (A.E.LastActionMessage ?? "").Contains("请在同一 Wi-Fi 下发送或自建中继"),
                    "pre-check: 6 MB image blocked before encryption / network (「请在同一 Wi-Fi 下发送或自建中继」)");
                A.E.TestClearRelayLimits();   // expired cache → only the relay's 429 can stop it
                var r = A.E.Send("image", "image/png", big, null, 0, false);
                Check(r == SendResult.Quota && (A.E.LastActionMessage ?? "").Contains("图片超过中继大小上限"), "relay 429 {\"error\":\"quota\",\"limit\":\"max_image_bytes\"} → quota copy, not retried");
                Thread.Sleep(800);
                Check(!B.Has(c => c.Kind == "image"), "429 quota clip was never delivered or re-sent");
                Check(V3TestKit.WaitUntil(() => A.E.Limits != null, 5000), "limits cache refreshed after 429 (§4.7)");
                A.E.PushText("small text still fine");
                Check(V3TestKit.WaitUntil(() => B.Has(c => c.Text == "small text still fine"), 8000), "public relay: in-limit text delivered");
            }
            finally { Dispose(A, B); }
        }
    }

    // ------------------------------------------------------------------ §15.3: refuse health.protocol != 3

    static void ProtocolMismatch()
    {
        var l = new TcpListener(IPAddress.Loopback, 0);
        l.Start();
        int port = ((IPEndPoint)l.LocalEndpoint).Port;
        var t = new Thread(() =>
        {
            try
            {
                while (true)
                {
                    if (!l.Server.Poll(200000, SelectMode.SelectRead)) continue;
                    using (var c = l.AcceptTcpClient())
                    {
                        var s = c.GetStream();
                        var buf = new byte[4096];
                        s.Read(buf, 0, buf.Length);
                        byte[] body = V3.Utf8("{\"ok\":true,\"service\":\"polaclip-relay\",\"protocol\":\"v2.1\",\"ts\":" + V3Clock.UnixNow() + "}");
                        byte[] head = V3.Utf8("HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: " + body.Length + "\r\nConnection: close\r\n\r\n");
                        s.Write(head, 0, head.Length);
                        s.Write(body, 0, body.Length);
                    }
                }
            }
            catch (Exception) { }
        }) { IsBackground = true };
        t.Start();
        var p = NewPeer("v2relay", "Owner PC");
        try
        {
            Check(p.E.CreateGroup("http://127.0.0.1:" + port, null) == CreateResult.ProtocolMismatch && !p.E.IsPaired, "v2.1 relay (health.protocol != 3) refused: 「中继版本过旧（需要 Protocol v3）」");
        }
        finally
        {
            l.Stop();
            Dispose(p);
        }
    }
}
