using System;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Net;
using System.Text;
#if !NET8_0_OR_GREATER
using System.Security.Cryptography;
#endif

namespace PolaClip
{
    /// Minimal key/value preferences (settings.ini in the app, a temp file in tests).
    interface IKeyValueStore
    {
        string GetString(string key);
        void SetString(string key, string value);
    }

    // ====================================================================== HTTP

    sealed class V3Response
    {
        public int Status;
        public byte[] Body = new byte[0];
        public Dictionary<string, string> Headers = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);

        Dictionary<string, object> json;
        bool parsed;
        public Dictionary<string, object> Json
        {
            get
            {
                if (!parsed) { parsed = true; json = V3.ParseObject(Body); }
                return json;
            }
        }
        public string Error { get { return V3.StrOf(Json, "error"); } }
        public bool IsQuota { get { return Status == 429 && Error == "quota"; } }
        public string QuotaLimit { get { return IsQuota ? V3.StrOf(Json, "limit") : null; } }
        public string Header(string k) { string v; return Headers.TryGetValue(k, out v) ? v : null; }
    }

    /// HttpWebRequest transport (works on .NET Framework 4.8 and on the .NET 8 test runner).
    static class V3Http
    {
        static V3Http()
        {
            try
            {
                ServicePointManager.SecurityProtocol = (SecurityProtocolType)3072 | (SecurityProtocolType)12288;
            }
            catch (NotSupportedException) { ServicePointManager.SecurityProtocol = (SecurityProtocolType)3072; }
            ServicePointManager.Expect100Continue = false;
            ServicePointManager.DefaultConnectionLimit = 32;
        }

        /// LAN / loopback endpoints bypass any system proxy.
        public static bool IsDirect(string url)
        {
            string h = V3.HostOf(url);
            return V3.IsLoopbackHost(h) || V3.LanHostOK(h);
        }

        public static HttpWebRequest Make(string method, string url, IDictionary<string, string> headers, int timeoutMs)
        {
            var req = (HttpWebRequest)WebRequest.Create(url);
            req.Method = method;
            req.Timeout = timeoutMs;
            req.ReadWriteTimeout = timeoutMs;
            req.AllowAutoRedirect = false;
            req.KeepAlive = true;
            req.UserAgent = "PolaClip-Windows/3";
            req.ServicePoint.Expect100Continue = false;
            if (IsDirect(url)) req.Proxy = null;
            if (headers != null)
                foreach (var kv in headers)
                {
                    if (string.Equals(kv.Key, "Content-Type", StringComparison.OrdinalIgnoreCase)) req.ContentType = kv.Value;
                    else if (string.Equals(kv.Key, "Accept", StringComparison.OrdinalIgnoreCase)) req.Accept = kv.Value;
                    else req.Headers[kv.Key] = kv.Value;
                }
            return req;
        }

#if NET8_0_OR_GREATER
        // .NET 8 test runner only: HttpWebRequest there buffers bodies and ignores Expect100Continue,
        // so an early 413 / 429 would be lost; HttpClient with ExpectContinue mirrors .NET 4.8 behaviour.
        static readonly System.Net.Http.HttpClient direct = new System.Net.Http.HttpClient(new System.Net.Http.SocketsHttpHandler { UseProxy = false, AllowAutoRedirect = false, Expect100ContinueTimeout = TimeSpan.FromSeconds(2) }) { Timeout = System.Threading.Timeout.InfiniteTimeSpan };

        public static V3Response Send(string method, string url, IDictionary<string, string> headers, byte[] body, int timeoutMs)
        {
            var m = new System.Net.Http.HttpRequestMessage(new System.Net.Http.HttpMethod(method), url);
            if (body != null || method == "POST")
            {
                m.Content = new System.Net.Http.ByteArrayContent(body ?? new byte[0]);
                m.Content.Headers.ContentType = new System.Net.Http.Headers.MediaTypeHeaderValue("application/json");
                if (body != null && body.Length > 1024 * 1024) m.Headers.ExpectContinue = true;
            }
            if (headers != null)
                foreach (var kv in headers)
                {
                    if (string.Equals(kv.Key, "Content-Type", StringComparison.OrdinalIgnoreCase)) continue;
                    m.Headers.TryAddWithoutValidation(kv.Key, kv.Value);
                }
            using (var cts = new System.Threading.CancellationTokenSource(timeoutMs))
            {
                System.Net.Http.HttpResponseMessage resp;
                try { resp = direct.SendAsync(m, cts.Token).GetAwaiter().GetResult(); }
                catch (OperationCanceledException) { throw new WebException("timeout", WebExceptionStatus.Timeout); }
                catch (System.Net.Http.HttpRequestException e) { throw new WebException(e.Message, WebExceptionStatus.ConnectFailure); }
                using (resp)
                {
                    var r = new V3Response { Status = (int)resp.StatusCode };
                    foreach (var h in resp.Headers) r.Headers[h.Key] = string.Join(",", h.Value);
                    foreach (var h in resp.Content.Headers) r.Headers[h.Key] = string.Join(",", h.Value);
                    // capped read: a misbehaving endpoint cannot grow memory past MaxBody + slack
                    using (var s = resp.Content.ReadAsStreamAsync().GetAwaiter().GetResult())
                    using (var ms = new MemoryStream())
                    {
                        var buf = new byte[16384];
                        int n;
                        while ((n = s.Read(buf, 0, buf.Length)) > 0)
                        {
                            ms.Write(buf, 0, n);
                            if (ms.Length > V3.MaxBody + 64 * 1024) break;
                        }
                        r.Body = ms.ToArray();
                    }
                    return r;
                }
            }
        }
#else
        public static V3Response Send(string method, string url, IDictionary<string, string> headers, byte[] body, int timeoutMs)
        {
            var req = Make(method, url, headers, timeoutMs);
            if (body != null)
            {
                // large uploads: let the server refuse (413 / 429 quota by Content-Length, §10.5.2)
                // before any body byte is sent, instead of losing its answer to a connection reset
                req.ServicePoint.Expect100Continue = body.Length > 1024 * 1024;
                req.ContentType = "application/json";
                req.ContentLength = body.Length;
                try
                {
                    using (var s = req.GetRequestStream()) s.Write(body, 0, body.Length);
                }
                catch (Exception)
                {
                    // the server may answer (e.g. 413 / 429 quota by Content-Length) and close before reading the body
                    try
                    {
                        var early = (HttpWebResponse)req.GetResponse();
                        using (early) return Read(early, 1 << 20);
                    }
                    catch (WebException we)
                    {
                        var er = we.Response as HttpWebResponse;
                        if (er == null) throw;
                        using (er) return Read(er, 1 << 20);
                    }
                }
            }
            else if (method == "POST" || method == "PUT")
            {
                req.ContentLength = 0;
            }
            HttpWebResponse resp;
            try { resp = (HttpWebResponse)req.GetResponse(); }
            catch (WebException we)
            {
                resp = we.Response as HttpWebResponse;
                if (resp == null) throw;
            }
            using (resp) return Read(resp, 32 * 1024 * 1024);
        }
#endif

        public static V3Response Read(HttpWebResponse resp, int max)
        {
            var r = new V3Response { Status = (int)resp.StatusCode };
            foreach (string k in resp.Headers.AllKeys) r.Headers[k] = resp.Headers[k];
            using (var s = resp.GetResponseStream())
            using (var ms = new MemoryStream())
            {
                var buf = new byte[16384];
                int n;
                while ((n = s.Read(buf, 0, buf.Length)) > 0)
                {
                    ms.Write(buf, 0, n);
                    if (ms.Length > max) break;
                }
                r.Body = ms.ToArray();
            }
            return r;
        }

        /// GET {base}/api/health (unsigned). Updates the clock from "ts".
        public static Dictionary<string, object> Health(string baseUrl, V3Clock clock, int timeoutMs)
        {
            DateTime sent = DateTime.UtcNow;
            var r = Send("GET", baseUrl + "/api/health", null, null, timeoutMs);
            var o = r.Json;
            if (r.Status != 200 || o == null) throw new V3Exception("format");
            long? ts = V3.Int(V3.Get(o, "ts"));
            if (ts != null && clock != null) clock.Update(ts.Value, sent, DateTime.UtcNow);
            return o;
        }
    }

    /// Parsed SSE event.
    sealed class V3SseEvent { public string Type = "message"; public string Data = ""; }

    static class V3Sse
    {
        /// A single SSE line or an accumulated event payload beyond this aborts
        /// the stream: largest legit frame is a max-body envelope + envelope JSON.
        public static readonly int MaxLine = V3.MaxBody + 64 * 1024;

        /// Bounded line reader: a peer that never sends '\n' cannot grow the
        /// buffer without limit. Returns null at EOF; throws over MaxLine bytes.
        static string ReadLineBounded(Stream s)
        {
            var buf = new MemoryStream();
            int b;
            while ((b = s.ReadByte()) >= 0)
            {
                if (b == '\n') break;
                if (buf.Length >= MaxLine) throw new IOException("sse line too long");
                buf.WriteByte((byte)b);
            }
            if (b < 0 && buf.Length == 0) return null;
            byte[] raw = buf.ToArray();
            int len = raw.Length;
            if (len > 0 && raw[len - 1] == '\r') len--;
            return Encoding.UTF8.GetString(raw, 0, len);
        }

        /// Reads events until the stream ends or onEvent returns false.
        /// Minimal §10.4 semantics: event:/data: lines, blank line dispatches,
        /// ':' comments ignored; every line and event is capped at MaxLine.
        public static void ReadEvents(Stream s, Func<V3SseEvent, bool> onEvent)
        {
            string type = "";
            var data = new StringBuilder();
            string line;
            while ((line = ReadLineBounded(s)) != null)
            {
                if (line.Length == 0)
                {
                    if (data.Length > 0)
                    {
                        var ev = new V3SseEvent { Type = type.Length == 0 ? "message" : type, Data = data.ToString() };
                        type = "";
                        data.Length = 0;
                        if (!onEvent(ev)) return;
                    }
                    type = "";
                    continue;
                }
                if (line.StartsWith(":", StringComparison.Ordinal)) continue;
                if (line.StartsWith("event:", StringComparison.Ordinal)) type = line.Substring(6).Trim();
                else if (line.StartsWith("data:", StringComparison.Ordinal))
                {
                    if (data.Length > 0) data.Append('\n');
                    data.Append(line.Substring(5).TrimStart(' '));
                    if (data.Length > MaxLine) throw new IOException("sse event too large");
                }
            }
        }
    }

    /// One signed service: relay /r/{room} or LAN hub / inbox (§5).
    sealed class V3Endpoint
    {
        public string Base;       // normalized base, may include a never-signed path prefix
        public string Prefix;     // "/r/<room_id>" on a relay, "" on a LAN hub / inbox
        public string DeviceId;
        public byte[] DevKey;
        public byte[] OwnerKey;
        public byte[] AdminKey;
        public bool Grp;
        public V3Clock Clock;

        public string SignedPath(string route) { return Prefix + "/api/" + route; }

        public Dictionary<string, string> Headers(string method, string route, string query, byte[] body, bool owner, bool admin)
        {
            return V3.SignHeaders(method, SignedPath(route), query ?? "", body ?? new byte[0], DeviceId, DevKey,
                owner ? OwnerKey : null, admin ? AdminKey : null, Grp, Clock.Now(), null);
        }

        public string Url(string route, string query) { return Base + SignedPath(route) + (string.IsNullOrEmpty(query) ? "" : "?" + query); }

        /// One signed call; a 401 stale_ts corrects the clock and retries once (§5.3).
        public V3Response Call(string method, string route, string query, byte[] body, bool owner, bool admin, int timeoutMs)
        {
            for (int attempt = 0; ; attempt++)
            {
                DateTime sent = DateTime.UtcNow;
                var r = V3Http.Send(method, Url(route, query), Headers(method, route, query, body, owner, admin), body, timeoutMs);
                long st;
                if (r.Status == 401 && r.Error == "stale_ts" && attempt == 0 &&
                    long.TryParse(r.Header("X-Pola-Server-Ts"), NumberStyles.None, CultureInfo.InvariantCulture, out st))
                {
                    Clock.Update(st, sent, DateTime.UtcNow);
                    continue;
                }
                return r;
            }
        }

        public V3Response Call(string method, string route, byte[] body, bool owner) { return Call(method, route, "", body, owner, false, 15000); }
    }

    // ====================================================================== persisted group state (§6.1, §12)

    /// Owner-only full roster record (never uploaded).
    sealed class V3MemberRecord
    {
        public string DeviceId = "", Name = "", Platform = "", CreatedAt = "", RevokedAt;
        public byte[] DeviceSecret;
        public string DeviceSecretHash { get { return V3.DeviceSecretHash(DeviceSecret); } }
    }

    /// Everything this device needs for one v3 group. Stored only DPAPI-encrypted
    /// (CurrentUser) on Windows; a 0600-style plain file only in the .NET 8 tests.
    sealed class V3GroupState
    {
        public string RoomId = "", DeviceId = "", OwnerDeviceId = "";
        public byte[] DeviceSecret, GroupSecret;
        public uint Epoch = 1;
        public ulong RosterRev = 1;
        public List<V3.RosterEntry> Roster = new List<V3.RosterEntry>();
        /// Relay base ("" = LAN-only group). From the grant on members.
        public string Relay = "";
        /// Owner LAN hub base for members ("" on the owner / relay-only).
        public string Hub = "";
        // —— owner only ——
        public byte[] OwnerSecret;
        public List<V3MemberRecord> Members = new List<V3MemberRecord>();
        public List<string> Revoked = new List<string>();
        /// LAN hub mailbox (owner): device_id → latest rekey / roster message JSON.
        public Dictionary<string, string> HubRekey = new Dictionary<string, string>();
        public Dictionary<string, string> HubRoster = new Dictionary<string, string>();
        /// The relay closed this room (§10.5.3): keep keys, stop relay sync.
        public bool RelayClosed;

        public bool IsOwner { get { return OwnerSecret != null && DeviceId == OwnerDeviceId; } }
        public V3.GroupKeys GroupKeys() { return V3.DeriveGroupKeys(RoomId, GroupSecret, Epoch); }
        public V3.DeviceKeys DeviceKeys() { return V3.DeriveDeviceKeys(RoomId, DeviceId, DeviceSecret); }
        public V3.OwnerKeys OwnerKeys() { return OwnerSecret == null ? null : V3.DeriveOwnerKeys(RoomId, OwnerSecret); }
        public List<V3MemberRecord> ActiveMembers { get { return Members.Where(m => m.RevokedAt == null).ToList(); } }

        public string NameOf(string id)
        {
            foreach (var r in Roster) if (r.DeviceId == id) return r.Name;
            return null;
        }

        public V3.RosterEntry Entry(string id)
        {
            foreach (var r in Roster) if (r.DeviceId == id) return r;
            return null;
        }

        public bool InRoster(string id) { return Entry(id) != null; }

        public string ToJson()
        {
            var sb = new StringBuilder("{\"v\":3");
            sb.Append(",\"room_id\":").Append(V3.JsonString(RoomId));
            sb.Append(",\"device_id\":").Append(V3.JsonString(DeviceId));
            sb.Append(",\"device_secret\":").Append(V3.JsonString(V3.B64u(DeviceSecret)));
            sb.Append(",\"group_secret\":").Append(V3.JsonString(V3.B64u(GroupSecret)));
            sb.Append(",\"epoch\":").Append(V3.Dec((long)Epoch));
            sb.Append(",\"roster_rev\":").Append(V3.Dec(RosterRev));
            sb.Append(",\"roster\":").Append(V3.RosterJson(Roster));
            sb.Append(",\"owner_device_id\":").Append(V3.JsonString(OwnerDeviceId));
            sb.Append(",\"relay\":").Append(V3.JsonString(Relay));
            sb.Append(",\"hub\":").Append(V3.JsonString(Hub));
            sb.Append(",\"relay_closed\":").Append(RelayClosed ? "true" : "false");
            if (OwnerSecret != null)
            {
                sb.Append(",\"owner_secret\":").Append(V3.JsonString(V3.B64u(OwnerSecret)));
                sb.Append(",\"members\":[");
                for (int i = 0; i < Members.Count; i++)
                {
                    var m = Members[i];
                    if (i > 0) sb.Append(',');
                    sb.Append("{\"device_id\":").Append(V3.JsonString(m.DeviceId)).Append(",\"name\":").Append(V3.JsonString(m.Name))
                      .Append(",\"platform\":").Append(V3.JsonString(m.Platform)).Append(",\"device_secret\":").Append(V3.JsonString(V3.B64u(m.DeviceSecret)))
                      .Append(",\"device_secret_hash\":").Append(V3.JsonString(m.DeviceSecretHash))
                      .Append(",\"created_at\":").Append(V3.JsonString(m.CreatedAt)).Append(",\"revoked_at\":")
                      .Append(m.RevokedAt == null ? "null" : V3.JsonString(m.RevokedAt)).Append('}');
                }
                sb.Append("],\"revoked\":[").Append(string.Join(",", Revoked.Select(V3.JsonString).ToArray())).Append(']');
                sb.Append(",\"hub_rekey\":").Append(MapJson(HubRekey)).Append(",\"hub_roster\":").Append(MapJson(HubRoster));
            }
            return sb.Append('}').ToString();
        }

        static string MapJson(Dictionary<string, string> m)
        {
            return "{" + string.Join(",", m.Select(kv => V3.JsonString(kv.Key) + ":" + V3.JsonString(kv.Value)).ToArray()) + "}";
        }

        public static V3GroupState FromJson(string s)
        {
            var o = V3.ParseObject(s);
            if (o == null || V3.Int(V3.Get(o, "v")) != 3) return null;
            var g = new V3GroupState
            {
                RoomId = V3.StrOf(o, "room_id"), DeviceId = V3.StrOf(o, "device_id"), OwnerDeviceId = V3.StrOf(o, "owner_device_id"),
                DeviceSecret = V3.B64uDecode(V3.StrOf(o, "device_secret"), 32), GroupSecret = V3.B64uDecode(V3.StrOf(o, "group_secret"), 32),
                Relay = V3.StrOf(o, "relay") ?? "", Hub = V3.StrOf(o, "hub") ?? "", RelayClosed = V3.Bool(V3.Get(o, "relay_closed")) == true
            };
            long? ep = V3.Int(V3.Get(o, "epoch")), rev = V3.Int(V3.Get(o, "roster_rev"));
            var roster = V3.RosterFrom(V3.Get(o, "roster"));
            if (!V3.IsHex32(g.RoomId) || !V3.IsHex32(g.DeviceId) || !V3.IsHex32(g.OwnerDeviceId) || g.DeviceSecret == null || g.GroupSecret == null ||
                ep == null || ep.Value < 1 || rev == null || roster == null) return null;
            g.Epoch = (uint)ep.Value;
            g.RosterRev = (ulong)rev.Value;
            g.Roster = roster;
            string osS = V3.StrOf(o, "owner_secret");
            if (osS != null)
            {
                g.OwnerSecret = V3.B64uDecode(osS, 32);
                var ms = V3.Get(o, "members") as List<object>;
                if (ms != null)
                    foreach (var x in ms)
                    {
                        var mo = x as Dictionary<string, object>;
                        var rec = new V3MemberRecord
                        {
                            DeviceId = V3.StrOf(mo, "device_id"), Name = V3.StrOf(mo, "name") ?? "", Platform = V3.StrOf(mo, "platform") ?? "",
                            DeviceSecret = V3.B64uDecode(V3.StrOf(mo, "device_secret"), 32), CreatedAt = V3.StrOf(mo, "created_at") ?? "",
                            RevokedAt = V3.StrOf(mo, "revoked_at")
                        };
                        if (V3.IsHex32(rec.DeviceId) && rec.DeviceSecret != null) g.Members.Add(rec);
                    }
                var rv = V3.Get(o, "revoked") as List<object>;
                if (rv != null) foreach (var x in rv) { var id = x as string; if (V3.IsHex32(id)) g.Revoked.Add(id); }
                ReadMap(V3.Get(o, "hub_rekey"), g.HubRekey);
                ReadMap(V3.Get(o, "hub_roster"), g.HubRoster);
            }
            return g;
        }

        static void ReadMap(object v, Dictionary<string, string> into)
        {
            var m = v as Dictionary<string, object>;
            if (m == null) return;
            foreach (var kv in m) { var s = kv.Value as string; if (s != null) into[kv.Key] = s; }
        }

        public V3GroupState Clone() { return FromJson(ToJson()); }
    }

    /// DPAPI CurrentUser on Windows (§12). The .NET 8 test runner (no DPAPI on
    /// macOS) writes a plain file instead; that path is never compiled into PolaClip.exe.
    static class V3SecureStore
    {
#if NET8_0_OR_GREATER
        public const string FileName = "v3-group.test.json";
#else
        public const string FileName = "v3-group.dat";
        static readonly byte[] Entropy = V3.Utf8("PolaClip.v3.group");
#endif

        public static V3GroupState Load(string dir)
        {
            try
            {
                string p = Path.Combine(dir, FileName);
                if (!File.Exists(p)) return null;
                byte[] raw = File.ReadAllBytes(p);
#if !NET8_0_OR_GREATER
                raw = ProtectedData.Unprotect(raw, Entropy, DataProtectionScope.CurrentUser);
#endif
                return V3GroupState.FromJson(Encoding.UTF8.GetString(raw));
            }
            catch (Exception) { return null; }
        }

        public static bool Save(V3GroupState g, string dir)
        {
            try
            {
                Directory.CreateDirectory(dir);
                byte[] raw = V3.Utf8(g.ToJson());
#if !NET8_0_OR_GREATER
                raw = ProtectedData.Protect(raw, Entropy, DataProtectionScope.CurrentUser);
#endif
                string p = Path.Combine(dir, FileName), tmp = p + ".tmp";
                using (var fs = new FileStream(tmp, FileMode.Create, FileAccess.Write, FileShare.None))
                {
                    fs.Write(raw, 0, raw.Length);
                    fs.Flush(true);
                }
                if (File.Exists(p)) File.Replace(tmp, p, null);
                else File.Move(tmp, p);
                return true;
            }
            catch (Exception) { return false; }
        }

        public static void Wipe(string dir)
        {
            try
            {
                string p = Path.Combine(dir, FileName);
                if (File.Exists(p))
                {
                    var len = new FileInfo(p).Length;
                    File.WriteAllBytes(p, new byte[Math.Min(len, 1 << 20)]);
                    File.Delete(p);
                }
            }
            catch (Exception) { }
        }
    }

    // ====================================================================== v2 → v3 clean migration (§15.3)

    static class V3Migration
    {
        public const string Notice = "PolaClip 已升级为端到端加密，请重新配对";
        /// v2 / v2.1 settings.ini keys (Hub URL, bearer token, E2EE room/key, host-mode PIN hub).
        public static readonly string[] SecretKeys = { "sync.token", "sync.e2eeKey", "sync.hubURL", "sync.lastWorkingHub", "sync.e2eeRelay", "sync.e2eeRoom" };
        public static readonly string[] FlagKeys = { "sync.hostMode", "sync.e2eeMode" };

        /// Wipes every v2 pairing artifact. True when anything was found.
        public static bool WipeLegacy(IKeyValueStore kv)
        {
            bool found = false;
            foreach (var k in SecretKeys)
            {
                string v = kv.GetString(k);
                if (string.IsNullOrEmpty(v)) continue;
                if (v.Trim().Length > 0) found = true;
                kv.SetString(k, "");
            }
            foreach (var k in FlagKeys)
            {
                string v = kv.GetString(k);
                if (string.IsNullOrEmpty(v)) continue;
                if (v == "1") found = true;
                kv.SetString(k, "");
            }
            return found;
        }
    }
}
