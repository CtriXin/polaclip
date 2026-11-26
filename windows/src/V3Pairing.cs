using System;
using System.Collections.Generic;
using System.Linq;
using System.Threading;

namespace PolaClip
{
    /// Host side of the §7 pairing window: 120 s, separate 3-commit quotas for
    /// lan and invite (N2), slot-token check for invite, 30 s reveal deadline,
    /// one SAS input with up to 3 attempts against a single-mode candidate set
    /// (N3). Pure state machine (not thread-safe; V3PairBox serializes access).
    /// Bound: 3 × 3 / 10⁶ = 9 × 10⁻⁶ per window.
    sealed class V3PairWindow
    {
        public enum Decision { Pending, Approved, Denied }

        public sealed class Session
        {
            public string Id;               // b64u(session_id)
            public string Mode;
            public byte[] Commit;
            public string Name, Platform;
            public byte[] Sid;
            public V3EcdhKey EH;
            public byte[] NH;
            public DateTime CreatedAt;
            public bool Verified;
            public string Sas = "";
            /// §7.3 + Fable #11: the 6 digits matched, but the host's explicit
            /// allow/deny confirmation is still outstanding.
            public bool SasMatched;
            public byte[] Th, KSeal, ProofH;
            public Decision Decision = Decision.Pending;
        }

        public readonly byte[] InviteToken;
        public readonly byte[] SlotToken;
        public readonly DateTime ExpiresAt;
        public bool IsOpen { get; private set; }
        public bool LanEnabled = true;
        public int SasFailures { get; private set; }
        readonly Dictionary<string, int> commits = new Dictionary<string, int> { { "lan", 0 }, { "invite", 0 } };
        readonly Dictionary<string, Session> sessions = new Dictionary<string, Session>(StringComparer.Ordinal);
        readonly Dictionary<string, byte[]> grants = new Dictionary<string, byte[]>(StringComparer.Ordinal);

        public V3PairWindow(byte[] inviteToken, DateTime opensAtUtc)
        {
            InviteToken = inviteToken;
            SlotToken = inviteToken != null ? V3.SlotToken(inviteToken) : null;
            ExpiresAt = opensAtUtc.AddSeconds(V3.PairWindowSeconds);
            IsOpen = true;
        }

        public int Commits(string mode) { int n; return commits.TryGetValue(mode, out n) ? n : 0; }
        public int RemainingSasAttempts { get { return Math.Max(0, V3.SasAttempts - SasFailures); } }
        public Session Find(string id) { Session s; return sessions.TryGetValue(id ?? "", out s) ? s : null; }

        public bool AwaitingSasConfirmation
        {
            get { return sessions.Values.Any(s => s.SasMatched && s.Decision == Decision.Pending); }
        }

        public void Tick(DateTime now) { if (now >= ExpiresAt) Close(); }

        public void Close()
        {
            IsOpen = false;
            foreach (var s in sessions.Values) if (s.Decision == Decision.Pending) s.Decision = Decision.Denied;
        }

        public static byte[] Err(string code) { return V3.Utf8("{\"error\":\"" + code + "\"}"); }

        /// Admission for one commit (§7.1). 200 = accepted and quota charged.
        public int AdmitCommit(string mode, byte[] slotToken, DateTime now)
        {
            Tick(now);
            if (!IsOpen) return 404;
            if (mode == "invite")
            {
                if (SlotToken == null || slotToken == null || !V3.Equal(SlotToken, slotToken)) return 404;
            }
            else if (mode == "lan")
            {
                if (!LanEnabled) return 404;
                if (slotToken != null) return 400;
            }
            else return 400;
            if (Commits(mode) >= V3.CommitQuotaPerMode) return 429;
            commits[mode] = Commits(mode) + 1;
            return 200;
        }

        /// POST …/commit → (status, response JSON).
        public int Commit(byte[] body, string routeMode, byte[] slotToken, DateTime now, out byte[] resp)
        {
            var o = V3.ParseObject(body);
            if (o == null) { resp = Err("bad_request"); return 400; }
            if (!V3.OnlyKeys(o, "v", "commit", "name", "platform", "mode")) { resp = Err("unknown_field"); return 400; }
            byte[] c = V3.B64uDecode(V3.StrOf(o, "commit"), 32);
            string name = V3.StrOf(o, "name"), platform = V3.StrOf(o, "platform"), mode = V3.StrOf(o, "mode");
            if (V3.Int(V3.Get(o, "v")) != 3 || c == null || string.IsNullOrEmpty(name) || V3.Utf8(name).Length > V3.MaxPairName ||
                !V3.Contains(V3.Platforms, platform) || mode != routeMode)
            {
                int st0 = IsOpen ? 400 : 404;
                resp = Err(st0 == 404 ? "not_found" : "bad_request");
                return st0;
            }
            int st = AdmitCommit(mode, slotToken, now);
            if (st == 429) { resp = Err("pair_quota"); return 429; }
            if (st == 404) { resp = Err("not_found"); return 404; }
            if (st != 200) { resp = Err("bad_request"); return st; }
            byte[] sid = V3.Random(16);
            var s = new Session
            {
                Id = V3.B64u(sid), Mode = mode, Commit = c, Name = name, Platform = platform, Sid = sid,
                EH = V3EcdhKey.Create(), NH = V3.Random(16), CreatedAt = now
            };
            sessions[s.Id] = s;
            resp = V3.Utf8("{\"session_id\":\"" + s.Id + "\",\"EH\":\"" + V3.B64u(s.EH.PublicKey) + "\",\"nH\":\"" + V3.B64u(s.NH) + "\",\"expires_in\":30}");
            return 200;
        }

        /// POST …/reveal.
        public int Reveal(byte[] body, string routeMode, DateTime now, out byte[] resp)
        {
            Tick(now);
            if (!IsOpen) { resp = Err("not_found"); return 404; }
            var o = V3.ParseObject(body);
            if (o == null) { resp = Err("bad_request"); return 400; }
            if (!V3.OnlyKeys(o, "session_id", "EJ", "nJ", "proof_J")) { resp = Err("unknown_field"); return 400; }
            var s = Find(V3.StrOf(o, "session_id"));
            byte[] ej = V3.B64uDecode(V3.StrOf(o, "EJ"), 65), nj = V3.B64uDecode(V3.StrOf(o, "nJ"), 16), pj = V3.B64uDecode(V3.StrOf(o, "proof_J"), 32);
            if (s == null || s.Mode != routeMode || ej == null || nj == null || pj == null) { resp = Err("bad_request"); return 400; }
            if (s.Verified || s.Decision != Decision.Pending || (now - s.CreatedAt).TotalSeconds > 30)
            {
                s.Decision = Decision.Denied;
                resp = Err("expired");
                return 410;
            }
            byte[] dh;
            try
            {
                if (!V3.Equal(V3.PairCommit(ej, nj), s.Commit)) throw new V3Exception("auth");
                dh = s.EH.DeriveDh(ej);
            }
            catch (V3Exception) { s.Decision = Decision.Denied; resp = Err("auth"); return 401; }
            byte[] eh = s.EH.PublicKey;
            byte[] th = V3.Transcript(s.Sid, eh, s.NH, ej, nj, s.Name, s.Platform, s.Mode);
            byte[] S = s.Mode == "invite" ? (InviteToken ?? new byte[0]) : new byte[0];
            byte[] kSeal, kConfirm;
            V3.PairKeys(th, dh, S, out kSeal, out kConfirm);
            if (!V3.Equal(V3.ProofJ(kConfirm, th), pj)) { s.Decision = Decision.Denied; resp = Err("auth"); return 401; }
            s.Verified = true;
            s.Th = th;
            s.KSeal = kSeal;
            s.Sas = V3.Sas(th, dh);
            s.ProofH = V3.ProofH(kConfirm, th);
            resp = V3.Utf8("{\"status\":\"awaiting_confirmation\",\"proof_H\":\"" + V3.B64u(s.ProofH) + "\"}");
            return 202;
        }

        public sealed class SasResult { public string Matched; public string MatchedName; public string MatchedPlatform; public bool Closed; public int Remaining; }

        /// Host enters the 6 digits shown on the new device (§7.3, N3). A unique
        /// match does NOT enroll the device: it only parks the session in the
        /// SasMatched state until ConfirmSas() applies the host's explicit
        /// allow/deny decision (Fable #11).
        public SasResult EnterSas(string input, DateTime now)
        {
            Tick(now);
            string sas = V3.NormalizeSas(input);
            if (!IsOpen || sas == null) return new SasResult { Closed = !IsOpen, Remaining = RemainingSasAttempts };
            var live = sessions.Values.Where(x => x.Verified && x.Decision == Decision.Pending && !x.SasMatched).ToList();
            var invites = live.Where(x => x.Mode == "invite").ToList();
            var candidates = invites.Count > 0 ? invites : live.Where(x => x.Mode == "lan").ToList();
            byte[] want = V3.Utf8(sas);
            var matches = candidates.Where(x => V3.Equal(V3.Utf8(x.Sas), want)).ToList();
            if (matches.Count == 1)
            {
                var m = matches[0];
                m.SasMatched = true;
                IsOpen = false;   // the window stops admitting new sessions while the host confirms
                return new SasResult { Matched = m.Id, MatchedName = m.Name, MatchedPlatform = m.Platform, Closed = true, Remaining = RemainingSasAttempts };
            }
            if (matches.Count >= 2)
            {
                Close();
                return new SasResult { Closed = true, Remaining = 0 };
            }
            SasFailures++;
            if (SasFailures >= V3.SasAttempts) Close();
            return new SasResult { Closed = !IsOpen, Remaining = RemainingSasAttempts };
        }

        /// §7.3 host confirmation (Fable #11): allow → the session is approved
        /// and may be enrolled; deny → the joiner's wait ends with "denied".
        /// Returns false when the session is not awaiting confirmation.
        public bool ConfirmSas(string sessionId, bool allow)
        {
            var s = Find(sessionId);
            if (s == null || !s.SasMatched || s.Decision != Decision.Pending) return false;
            if (allow)
            {
                s.Decision = Decision.Approved;
                foreach (var x in sessions.Values) if (x != s && x.Decision == Decision.Pending) x.Decision = Decision.Denied;
            }
            else s.Decision = Decision.Denied;
            return true;
        }

        /// Stores the sealed grant for an approved session (served by wait).
        public bool AttachGrant(string sessionId, V3.Grant grant)
        {
            var s = Find(sessionId);
            if (s == null || s.Decision != Decision.Approved) return false;
            byte[] nonce = V3.Random(12);
            byte[] sealedGrant = V3.SealGrant(s.KSeal, s.Th, nonce, grant.Json());
            grants[sessionId] = V3.Utf8("{\"nonce\":\"" + V3.B64u(nonce) + "\",\"sealed\":\"" + V3.B64u(sealedGrant) + "\"}");
            return true;
        }

        public void Deny(string sessionId) { var s = Find(sessionId); if (s != null) s.Decision = Decision.Denied; }

        /// GET …/wait answer now, or 0 while still pending.
        public int WaitAnswer(string sessionId, DateTime now, out byte[] resp)
        {
            resp = null;
            var s = Find(sessionId);
            if (s == null) { resp = Err("not_found"); return 404; }
            switch (s.Decision)
            {
                case Decision.Approved:
                    byte[] g;
                    if (grants.TryGetValue(sessionId, out g)) { resp = g; return 200; }
                    return 0;
                case Decision.Denied:
                    resp = Err("denied");
                    return 403;
                default:
                    if (now >= ExpiresAt) { resp = Err("expired"); return 410; }
                    // #11: a SAS-matched session stays parked while the host's
                    // allow/deny confirmation is outstanding.
                    if (IsOpen || s.SasMatched) return 0;
                    resp = Err("denied");
                    return 403;
            }
        }

        /// Verified sessions awaiting the host's SAS (UI list).
        public List<string> PendingNames
        {
            get
            {
                return sessions.Values.Where(x => x.Verified && x.Decision == Decision.Pending).OrderBy(x => x.CreatedAt)
                    .Select(x => x.Name + " (" + x.Platform + ")").ToList();
            }
        }

        /// Test hook mirroring cases.pair_window sessions.
        public string TestInsertSession(string mode, string sas, bool verified)
        {
            byte[] sid = V3.Random(16);
            var s = new Session { Id = V3.B64u(sid), Mode = mode, Commit = new byte[0], Name = "t", Platform = "windows", Sid = sid, NH = new byte[0], CreatedAt = DateTime.UtcNow, Verified = verified, Sas = sas };
            sessions[s.Id] = s;
            return s.Id;
        }
    }

    /// Thread-safe holder of the current pairing window, shared by the LAN hub
    /// threads and the relay pair event handler.
    sealed class V3PairBox
    {
        readonly object gate = new object();
        V3PairWindow window;
        string inviteSid = "";
        public Action OnChange;

        public string InviteSid { get { lock (gate) return inviteSid; } }

        public void Open(V3PairWindow w, string sid)
        {
            lock (gate) { window = w; inviteSid = sid ?? ""; }
            Fire();
        }

        public void Close()
        {
            lock (gate) { if (window != null) window.Close(); }
            Fire();
        }

        public T With<T>(Func<V3PairWindow, T> f)
        {
            T r;
            lock (gate) r = f(window);
            Fire();
            return r;
        }

        public T Read<T>(Func<V3PairWindow, T> f) { lock (gate) return f(window); }

        void Fire()
        {
            var h = OnChange;
            if (h != null) try { h(); } catch (Exception) { }
        }
    }

    /// Joiner side of §7.3 over any transport (relay invite slot, LAN hub lan
    /// endpoints, LAN hub invite endpoints).
    sealed class V3Joiner : IDisposable
    {
        public enum Outcome { Ok, Granted, Denied, Expired, Quota, NotFound, Failed }

        public sealed class Transport
        {
            /// e.g. https://relay.example.com/r/{room}/api/pair/{sid} or http://192.168.1.20:8766/api/pair
            public string PairBase;
            public byte[] SlotToken;
        }

        public readonly string Name, Platform, Mode;
        readonly byte[] secret;
        readonly V3EcdhKey eJ = V3EcdhKey.Create();
        readonly byte[] nJ = V3.Random(16);
        Transport t;
        string sessionId;
        byte[] th, kSeal;
        public string FailureDetail = "";

        public V3Joiner(string name, string platform, string mode, byte[] inviteToken)
        {
            Name = V3Names.Clean(name, "Windows");
            Platform = platform;
            Mode = mode;
            secret = mode == "invite" ? (inviteToken ?? new byte[0]) : new byte[0];
        }

        V3Response Request(string method, string suffix, byte[] body, int timeoutMs)
        {
            var h = new Dictionary<string, string>();
            if (t.SlotToken != null) h["X-Pola-Slot-Token"] = V3.B64u(t.SlotToken);
            return V3Http.Send(method, t.PairBase + suffix, h, body, timeoutMs);
        }

        /// commit → reveal. On Ok, sas holds the 6 digits to display.
        public Outcome Begin(Transport transport, out string sas)
        {
            sas = null;
            t = transport;
            try
            {
                byte[] ej = eJ.PublicKey;
                byte[] commit = V3.PairCommit(ej, nJ);
                byte[] cbody = V3.Utf8("{\"v\":3,\"commit\":\"" + V3.B64u(commit) + "\",\"name\":" + V3.JsonString(Name) + ",\"platform\":\"" + Platform + "\",\"mode\":\"" + Mode + "\"}");
                var r = Request("POST", "/commit", cbody, 15000);
                if (r.Status == 429) return Outcome.Quota;
                if (r.Status == 404) return Outcome.NotFound;
                var o = r.Json;
                string sidS = V3.StrOf(o, "session_id");
                byte[] sid = V3.B64uDecode(sidS, 16), eh = V3.B64uDecode(V3.StrOf(o, "EH"), 65), nh = V3.B64uDecode(V3.StrOf(o, "nH"), 16);
                if (r.Status != 200 || sid == null || eh == null || nh == null) { FailureDetail = "commit HTTP " + r.Status; return Outcome.Failed; }
                byte[] dh = eJ.DeriveDh(eh);
                th = V3.Transcript(sid, eh, nh, ej, nJ, Name, Platform, Mode);
                byte[] kc;
                V3.PairKeys(th, dh, secret, out kSeal, out kc);
                byte[] pj = V3.ProofJ(kc, th);
                byte[] rbody = V3.Utf8("{\"session_id\":\"" + sidS + "\",\"EJ\":\"" + V3.B64u(ej) + "\",\"nJ\":\"" + V3.B64u(nJ) + "\",\"proof_J\":\"" + V3.B64u(pj) + "\"}");
                var rr = Request("POST", "/reveal", rbody, 15000);
                if (rr.Status == 404) return Outcome.NotFound;
                byte[] ph = V3.B64uDecode(V3.StrOf(rr.Json, "proof_H"), 32);
                if (rr.Status != 202 || ph == null || !V3.Equal(ph, V3.ProofH(kc, th))) { FailureDetail = "reveal HTTP " + rr.Status; return Outcome.Failed; }
                sessionId = sidS;
                sas = V3.Sas(th, dh);
                return Outcome.Ok;
            }
            catch (Exception e) { FailureDetail = e.Message; return Outcome.Failed; }
        }

        /// Long-polls wait until the host decides (or the window ends).
        public Outcome Wait(Func<bool> cancelled, out V3.Grant grant)
        {
            grant = null;
            DateTime deadline = DateTime.UtcNow.AddSeconds(V3.PairWindowSeconds + 10);
            while (DateTime.UtcNow < deadline && !cancelled())
            {
                V3Response r;
                try { r = Request("GET", "/wait?session_id=" + sessionId, null, 40000); }
                catch (Exception) { Thread.Sleep(500); continue; }
                switch (r.Status)
                {
                    case 200:
                        var o = r.Json;
                        byte[] n = V3.B64uDecode(V3.StrOf(o, "nonce"), 12), sealedGrant = V3.B64uDecode(V3.StrOf(o, "sealed"));
                        if (n == null || sealedGrant == null) { FailureDetail = "grant rejected"; return Outcome.Failed; }
                        try { grant = V3.Grant.Parse(V3.OpenGrant(kSeal, th, n, sealedGrant)); }
                        catch (V3Exception) { grant = null; }
                        if (grant == null) { FailureDetail = "grant rejected"; return Outcome.Failed; }
                        return Outcome.Granted;
                    case 403: return Outcome.Denied;
                    case 410: return Outcome.Expired;
                    case 404: return Outcome.NotFound;
                    case 504: case 503: case 202: continue;   // relay long-poll timeout / owner busy: re-poll
                    default: Thread.Sleep(500); break;
                }
            }
            return Outcome.Expired;
        }

        public void Dispose() { eJ.Dispose(); }
    }

    static class V3Names
    {
        /// ≤ 64 UTF-8 bytes, trimmed; fallback when empty.
        public static string Clean(string name, string fallback)
        {
            string t = (name ?? "").Trim();
            var sb = new System.Text.StringBuilder();
            int bytes = 0;
            var e = System.Globalization.StringInfo.GetTextElementEnumerator(t);
            while (e.MoveNext())
            {
                string el = e.GetTextElement();
                int n = V3.Utf8(el).Length;
                if (bytes + n > V3.MaxPairName) break;
                sb.Append(el);
                bytes += n;
            }
            return sb.Length == 0 ? fallback : sb.ToString();
        }
    }
}
