using System;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.Net;
using System.Text;

namespace PolaClip
{
    enum SyncTransportMode
    {
        None,
        LocalHost,
        LanDirect,
        CloudRelay
    }

    enum StickyResolution
    {
        Broadcast,
        TargetOnline,
        TargetOffline
    }

    class RemoteDevice
    {
        public string Id = "";
        public string Name;
        public string Platform;
        public string LanUrl = "";

        public string Key { get { return string.IsNullOrEmpty(Id) ? Name : Id; } }

        public string Icon
        {
            get { return IconFor(Platform); }
        }

        public static string IconFor(string platform)
        {
            switch ((platform ?? "").ToLowerInvariant())
            {
                case "macos": return "[Mac]";
                case "windows": return "[Win]";
                case "ios": return "[iOS]";
                case "android": return "[And]";
                case "web": return "[Web]";
                default: return "[Sync]";
            }
        }
    }

    /// A pairing payload: either a direct LAN/self-hosted Hub, or an E2EE blind-relay room.
    sealed class PairingInfo
    {
        public string Hub = "";
        public string Token = "";
        public bool IsE2ee;
        public E2eeRoomConfig E2eeRoom;

        public string DisplayEndpoint
        {
            get
            {
                if (IsE2ee && E2eeRoom != null)
                    return E2eeRoom.RoomApiBase;
                return Hub ?? "";
            }
        }

        public bool IsPlainHttp
        {
            get
            {
                string u = DisplayEndpoint;
                return u.StartsWith("http://", StringComparison.OrdinalIgnoreCase);
            }
        }
    }

    sealed class SseFrame
    {
        public string Type = "";
        public string Data = "";
    }

    interface ISyncGroupStore
    {
        bool Enabled { get; set; }
        string HubURL { get; set; }
        string Token { get; set; }
        string LastWorkingHub { get; set; }
        string StickyTargetId { get; set; }
        string StickyTargetName { get; set; }
        string Notice { get; set; }
        void ClearOnlineDevices();
    }

    /// Pure A->B->A safe deduplicator (Falbe re-review #1):
    /// - Suppresses immediate echo of a just-received remote clip (preventing loop back to sender)
    /// - Suppresses duplicate OS clipboard notifications for the exact same consecutive local clip within 2s
    /// - NEVER suppresses A -> B -> A when the user deliberately copies A again after B!
    /// - Inbound remote dedup still filters duplicate delivery of the same remote hash within 15s.
    sealed class SyncDedup
    {
        readonly object gate = new object();
        readonly Dictionary<string, DateTime> recentInbound = new Dictionary<string, DateTime>(StringComparer.Ordinal);
        string lastRemoteEchoHash = "";
        DateTime lastRemoteEchoAt = DateTime.MinValue;
        string lastOutboundHash = "";
        DateTime lastOutboundAt = DateTime.MinValue;

        public Func<DateTime> Now = () => DateTime.UtcNow;

        /// Call when a remote clip arrives. Returns true if it is a duplicate within 15s and should be dropped.
        public bool TryAcceptInbound(string hash)
        {
            if (string.IsNullOrEmpty(hash)) return true;
            lock (gate)
            {
                DateTime now = Now();
                PruneLocked(now);
                DateTime ts;
                if (recentInbound.TryGetValue(hash, out ts) && (now - ts).TotalSeconds <= 15.0)
                    return false;
                recentInbound[hash] = now;
                lastRemoteEchoHash = hash;
                lastRemoteEchoAt = now;
                return true;
            }
        }

        /// Records an explicit hash (e.g. outer wire hash or plaintext hash) in inbound dedup without touching echo state.
        public void RememberInboundHash(string hash)
        {
            if (string.IsNullOrEmpty(hash)) return;
            lock (gate)
            {
                DateTime now = Now();
                PruneLocked(now);
                recentInbound[hash] = now;
            }
        }

        /// Call before pushing a local clipboard change.
        /// Returns false ONLY when it is an echo of the immediately preceding remote clip (<=15s)
        /// or a consecutive duplicate OS event for the exact same content (<=2s).
        /// For A -> B -> A, copying B resets lastOutboundHash and clears the remote echo for A, so A sends again!
        public bool ShouldPushOutbound(string hash)
        {
            if (string.IsNullOrEmpty(hash)) return false;
            lock (gate)
            {
                DateTime now = Now();
                if (hash == lastRemoteEchoHash && (now - lastRemoteEchoAt).TotalSeconds <= 15.0)
                {
                    // Consume the one-shot echo suppression so a deliberate manual re-copy still works.
                    lastRemoteEchoHash = "";
                    return false;
                }
                if (hash == lastOutboundHash && (now - lastOutboundAt).TotalSeconds <= 2.0)
                    return false;

                // New local content (e.g. B after A) clears previous remote echo and updates consecutive state.
                lastRemoteEchoHash = "";
                lastOutboundHash = hash;
                lastOutboundAt = now;
                return true;
            }
        }

        void PruneLocked(DateTime now)
        {
            var expired = new List<string>();
            foreach (var kv in recentInbound)
                if ((now - kv.Value).TotalSeconds > 20.0) expired.Add(kv.Key);
            for (int i = 0; i < expired.Count; i++) recentInbound.Remove(expired[i]);
        }
    }

    /// Pure Windows clipboard privacy exclusion rules (shared by SecureClipboard and unit tests).
    static class ClipboardPrivacy
    {
        public const string FmtExcludeMonitor = "ExcludeClipboardContentFromMonitorProcessing";
        public const string FmtHistory = "CanIncludeInClipboardHistory";
        public const string FmtCloud = "CanUploadToCloudClipboard";

        public static Dictionary<string, byte[]> ExclusionFormats()
        {
            return new Dictionary<string, byte[]>(StringComparer.Ordinal)
            {
                { FmtExcludeMonitor, new byte[] { 1, 0, 0, 0 } },
                { FmtHistory, new byte[] { 0, 0, 0, 0 } },
                { FmtCloud, new byte[] { 0, 0, 0, 0 } }
            };
        }

        /// Remote clips and secret items MUST ALWAYS carry the three Windows exclusion formats.
        public static bool ShouldConceal(bool isLocal, bool isSecret)
        {
            return !isLocal || isSecret;
        }
    }

    /// Testable key=value settings file store: if reading an existing file fails, NEVER overwrites it on disk.
    sealed class SettingsFileStore
    {
        readonly string filePath;
        readonly object ioLock = new object();
        Dictionary<string, string> values;
        bool loadFailed;

        public Func<string, string[]> FileReader = path => File.ReadAllLines(path);
        public bool LoadFailed { get { lock (ioLock) { EnsureLoadedLocked(); return loadFailed; } } }

        public SettingsFileStore(string path)
        {
            filePath = path;
        }

        void EnsureLoadedLocked()
        {
            if (values != null) return;
            values = new Dictionary<string, string>();
            try
            {
                if (File.Exists(filePath))
                {
                    foreach (var line in FileReader(filePath))
                    {
                        int i = line.IndexOf('=');
                        if (i > 0) values[line.Substring(0, i)] = line.Substring(i + 1);
                    }
                }
            }
            catch (IOException) { loadFailed = true; }
            catch (UnauthorizedAccessException) { loadFailed = true; }
        }

        public string GetString(string key)
        {
            lock (ioLock)
            {
                EnsureLoadedLocked();
                string v;
                return values.TryGetValue(key, out v) ? v : null;
            }
        }

        public void SetString(string key, string value)
        {
            value = (value ?? "").Replace("\r", " ").Replace("\n", " ");
            lock (ioLock)
            {
                EnsureLoadedLocked();
                values[key] = value;
                if (loadFailed) return; // Falbe audit #6: preserve unreadable file rather than clobbering it
                try
                {
                    string dir = Path.GetDirectoryName(filePath);
                    if (!string.IsNullOrEmpty(dir)) Directory.CreateDirectory(dir);
                    var lines = new List<string>();
                    foreach (var kv in values) lines.Add(kv.Key + "=" + kv.Value);
                    string tmp = filePath + ".tmp";
                    File.WriteAllLines(tmp, lines);
                    if (File.Exists(filePath)) File.Replace(tmp, filePath, null);
                    else File.Move(tmp, filePath);
                }
                catch (IOException) { }
                catch (UnauthorizedAccessException) { }
            }
        }
    }

    /// Pure (UI-free, platform-free) Protocol v2.1 + E2EE + security rules shared by the engine and unit tests.
    static class SyncProtocol
    {
        public const string RevokedStatus = "已被主机断开连接";
        public const string RevokedTokenResetStatus = "已被主机断开连接（Token 已重置，请重新配对）";
        public const string AuthFailedStatus = "认证失败（401），请重新配对";
        public const string LeftStatus = "已退出同步并清除配对";

        // ------------------------------------------------------------------ Host header validation (DNS rebinding guard)

        /// Allows only IP literals, localhost, *.local, or *.ts.net (with optional :port).
        /// Rejects arbitrary public domains like evil.com to prevent DNS rebinding attacks against LocalWindowsHub.
        public static bool IsAllowedLocalHostHeader(string hostHeader)
        {
            if (string.IsNullOrWhiteSpace(hostHeader)) return false;
            string h = hostHeader.Trim();
            string hostOnly;
            if (h.StartsWith("[", StringComparison.Ordinal))
            {
                int close = h.IndexOf(']');
                if (close <= 1) return false;
                hostOnly = h.Substring(1, close - 1);
                if (close + 1 < h.Length)
                {
                    if (h[close + 1] != ':') return false;
                    int p;
                    if (!int.TryParse(h.Substring(close + 2), NumberStyles.None, CultureInfo.InvariantCulture, out p) || p < 1 || p > 65535) return false;
                }
            }
            else
            {
                int colon = h.LastIndexOf(':');
                int firstColon = h.IndexOf(':');
                if (colon > 0 && colon == firstColon)
                {
                    hostOnly = h.Substring(0, colon);
                    int p;
                    if (!int.TryParse(h.Substring(colon + 1), NumberStyles.None, CultureInfo.InvariantCulture, out p) || p < 1 || p > 65535) return false;
                }
                else
                {
                    hostOnly = h;
                }
            }

            string lower = hostOnly.TrimEnd('.').ToLowerInvariant();
            if (lower.Length == 0) return false;
            if (lower == "localhost") return true;
            if (lower.EndsWith(".local", StringComparison.Ordinal) && lower.Length > 6) return true;
            if (lower.EndsWith(".ts.net", StringComparison.Ordinal) && lower.Length > 7) return true;
            IPAddress ip;
            return IPAddress.TryParse(lower, out ip);
        }

        /// Constant-time token check (shared by LocalWindowsHub and unit tests).
        public static bool FixedTimeEquals(string a, string b)
        {
            if (a == null || b == null) return false;
            byte[] x = Encoding.UTF8.GetBytes(a), y = Encoding.UTF8.GetBytes(b);
            if (y.Length == 0) return false;
            int diff = x.Length ^ y.Length;
            for (int i = 0; i < x.Length; i++) diff |= x[i] ^ y[i % y.Length];
            return diff == 0;
        }

        public static bool IsHubRequestAuthorized(IDictionary<string, string> headers, IDictionary<string, string> query, string expectedToken)
        {
            if (string.IsNullOrEmpty(expectedToken)) return false;
            string got = "";
            string val;
            if (headers != null && headers.TryGetValue("Authorization", out val) && val != null && val.StartsWith("Bearer ", StringComparison.OrdinalIgnoreCase))
                got = val.Substring(7).Trim();
            else if (headers != null && headers.TryGetValue("X-Token", out val) && !string.IsNullOrEmpty(val))
                got = val.Trim();
            else if (query != null && query.TryGetValue("token", out val) && !string.IsNullOrEmpty(val))
                got = val.Trim();
            return !string.IsNullOrEmpty(got) && FixedTimeEquals(got, expectedToken);
        }

        // ------------------------------------------------------------------ Sticky target resolution

        /// Resolves whether a sticky target is unset (Broadcast), online (TargetOnline), or offline (TargetOffline).
        /// Falbe re-review #4: an offline sticky target MUST NOT silently fall back to broadcast!
        public static StickyResolution ResolveStickyState(string stickyId, string stickyName, IList<RemoteDevice> onlineDevices)
        {
            string tid = (stickyId ?? "").Trim();
            string tname = (stickyName ?? "").Trim();
            if (tid.Length == 0 && tname.Length == 0) return StickyResolution.Broadcast;
            if (onlineDevices != null)
            {
                for (int i = 0; i < onlineDevices.Count; i++)
                {
                    var d = onlineDevices[i];
                    if (d == null) continue;
                    if (tid.Length > 0 && string.Equals(d.Id, tid, StringComparison.OrdinalIgnoreCase))
                        return StickyResolution.TargetOnline;
                    if (tid.Length == 0 && string.Equals(d.Name, tname, StringComparison.OrdinalIgnoreCase))
                        return StickyResolution.TargetOnline;
                }
            }
            return StickyResolution.TargetOffline;
        }

        // ------------------------------------------------------------------ SSE framing

        public sealed class SseLineParser
        {
            string eventType = "";

            public SseFrame Feed(string line)
            {
                if (line == null) return null;
                if (line.StartsWith("event:", StringComparison.Ordinal))
                {
                    eventType = line.Substring(6).Trim();
                    return null;
                }
                if (line.StartsWith("data:", StringComparison.Ordinal))
                    return new SseFrame { Type = eventType, Data = line.Substring(5).Trim() };
                if (line.Length == 0) eventType = "";
                return null;
            }
        }

        // ------------------------------------------------------------------ revoked / kick / leave

        public static string ParseRevokedReason(string data)
        {
            var map = ParseFlatJson(data);
            string reason;
            return map != null && map.TryGetValue("reason", out reason) && !string.IsNullOrEmpty(reason) ? reason : "kicked_by_host";
        }

        public static string RevokedStatusFor(string reason)
        {
            if (reason == "token_reset") return RevokedTokenResetStatus;
            if (reason == "unauthorized") return AuthFailedStatus;
            return RevokedStatus;
        }

        public static string ApplyRevoked(ISyncGroupStore store, string reason)
        {
            string status = RevokedStatusFor(reason);
            store.Enabled = false;
            store.ClearOnlineDevices();
            store.Notice = status;
            return status;
        }

        public static void ApplyLeave(ISyncGroupStore store)
        {
            store.Enabled = false;
            store.HubURL = "";
            store.Token = "";
            store.LastWorkingHub = "";
            store.StickyTargetId = "";
            store.StickyTargetName = "";
            store.ClearOnlineDevices();
            store.Notice = LeftStatus;
        }

        public static bool CanKick(RemoteDevice dev, string selfId, string selfName)
        {
            if (dev == null || string.IsNullOrEmpty(dev.Key)) return false;
            if (!string.IsNullOrEmpty(dev.Id))
                return !string.Equals(dev.Id, selfId, StringComparison.OrdinalIgnoreCase);
            return !string.Equals(dev.Name, selfName, StringComparison.OrdinalIgnoreCase);
        }

        public static string KickBody(string deviceId)
        {
            return "{\"device_id\":" + JsonString(deviceId ?? "") + "}";
        }

        public static int ParseKicked(string json)
        {
            var map = ParseFlatJson(json);
            string v;
            int n;
            return map != null && map.TryGetValue("kicked", out v) && int.TryParse(v, NumberStyles.None, CultureInfo.InvariantCulture, out n) ? n : 0;
        }

        public static List<RemoteDevice> WithoutDevice(List<RemoteDevice> list, string key)
        {
            var res = new List<RemoteDevice>();
            if (list == null) return res;
            foreach (var d in list)
                if (!string.Equals(d.Key, key, StringComparison.OrdinalIgnoreCase)) res.Add(d);
            return res;
        }

        public static bool HealthSupportsTargets(string healthJson)
        {
            return HealthHasFeature(healthJson, "target_device");
        }

        public static bool HealthHasFeature(string healthJson, string feature)
        {
            string s = healthJson ?? "";
            int f = s.IndexOf("\"features\"", StringComparison.Ordinal);
            if (f < 0) return false;
            int open = s.IndexOf('[', f);
            int close = open < 0 ? -1 : s.IndexOf(']', open);
            if (open < 0 || close < 0) return false;
            string inner = s.Substring(open + 1, close - open - 1);
            foreach (var part in inner.Split(','))
            {
                string t = part.Trim().Trim('"');
                if (string.Equals(t, feature, StringComparison.Ordinal)) return true;
            }
            return false;
        }

        public static string SanitizeImageMime(string raw)
        {
            string m = (raw ?? "").Split(';')[0].Trim().ToLowerInvariant();
            switch (m)
            {
                case "image/png":
                case "image/jpeg":
                case "image/jpg":
                case "image/gif":
                case "image/webp":
                case "image/bmp":
                case "image/tiff":
                    return m;
                default:
                    return "image/png";
            }
        }

        // ------------------------------------------------------------------ canonical pairing parser (matches pairing_vectors.tsv)

        /// Parses canonical cross-platform pairing payloads:
        /// - polaclip://e2ee?relay=...&room=...&auth=...&key=...
        /// - polaclip://pair?hub=...&token=...  and  polaclip://pair?data=<base64>
        /// - polaclip://<base64> (and silent legacy scheme compatibility)
        /// - bare JSON {"hub":...,"token":...}
        /// - hub web link /#pair=<token> or ?pair=<token>
        /// - bare "<url> <token>" or "<url>\n<token>"
        /// Never converts '+' to space in URL queries (Falbe re-review #6); rejects javascript:/ftp:/userinfo/spaces in token.
        public static PairingInfo ParsePairing(string raw)
        {
            string s = (raw ?? "").Trim().Trim('"', '\'', '<', '>', '`', ' ', '\t', '\r', '\n');
            if (s.Length == 0) return null;
            string lower = s.ToLowerInvariant();

            if (lower.StartsWith("polaclip://", StringComparison.Ordinal))
            {
                string rest = s.Substring("polaclip://".Length);
                int q = rest.IndexOf('?');
                if (q >= 0)
                {
                    string action = rest.Substring(0, q).Trim('/').ToLowerInvariant();
                    var query = ParseQuery(rest.Substring(q + 1));
                    if (action == "e2ee")
                    {
                        string relay, room, auth, key;
                        query.TryGetValue("relay", out relay);
                        query.TryGetValue("room", out room);
                        query.TryGetValue("auth", out auth);
                        query.TryGetValue("key", out key);
                        string cleanRelay = string.IsNullOrWhiteSpace(relay) ? E2eeRoomConfig.DefaultRelayBase : relay.Trim().TrimEnd('/');
                        if (!IsValidHttpUrl(cleanRelay)) return null;
                        room = (room ?? "").Trim();
                        auth = (auth ?? "").Trim();
                        key = (key ?? "").Trim();
                        if (room.Length < 16 || auth.Length == 0 || key.Length == 0) return null;
                        if (HasWhitespace(room) || HasWhitespace(auth) || HasWhitespace(key)) return null;
                        var cfg = new E2eeRoomConfig
                        {
                            RelayBase = cleanRelay,
                            RoomId = room,
                            RoomAuth = auth,
                            KeyBase64Url = key
                        };
                        return new PairingInfo
                        {
                            IsE2ee = true,
                            E2eeRoom = cfg,
                            Hub = cfg.RoomApiBase,
                            Token = cfg.RoomAuth
                        };
                    }
                    if (action == "pair")
                    {
                        string dataB64;
                        if (query.TryGetValue("data", out dataB64) && !string.IsNullOrWhiteSpace(dataB64))
                            return DecodeBase64Pair(dataB64);
                        string h, t;
                        if (query.TryGetValue("hub", out h) && query.TryGetValue("token", out t))
                            return Make(h, t);
                        return null;
                    }
                }
                return DecodeBase64Pair(rest);
            }
            // Silent backward compatibility for legacy scheme
            if (lower.StartsWith("clipsync://", StringComparison.Ordinal))
                return DecodeBase64Pair(s.Substring("clipsync://".Length));

            if (s[0] == '{')
                return FromJson(s);

            // Bare "<url> <token>" or "<url>\n<token>"
            string[] parts = s.Split(new[] { ' ', '\t', '\r', '\n' }, StringSplitOptions.RemoveEmptyEntries);
            if (parts.Length == 2 && (parts[0].StartsWith("http://", StringComparison.OrdinalIgnoreCase) || parts[0].StartsWith("https://", StringComparison.OrdinalIgnoreCase)))
                return Make(parts[0], parts[1]);

            Uri uri;
            if (Uri.TryCreate(s, UriKind.Absolute, out uri) && (uri.Scheme == "http" || uri.Scheme == "https"))
            {
                string tok = null;
                string frag = uri.Fragment.TrimStart('#');
                string pair;
                if (ParseQuery(frag).TryGetValue("pair", out pair)) tok = pair;
                if (string.IsNullOrWhiteSpace(tok) && ParseQuery(uri.Query.TrimStart('?')).TryGetValue("pair", out pair)) tok = pair;
                if (!string.IsNullOrWhiteSpace(tok))
                    return Make(uri.GetLeftPart(UriPartial.Path), tok);
            }
            return null;
        }

        static bool HasWhitespace(string s)
        {
            for (int i = 0; i < s.Length; i++)
                if (char.IsWhiteSpace(s[i])) return true;
            return false;
        }

        static bool IsValidHttpUrl(string url)
        {
            Uri u;
            if (!Uri.TryCreate(url, UriKind.Absolute, out u)) return false;
            if (u.Scheme != "http" && u.Scheme != "https") return false;
            if (string.IsNullOrEmpty(u.Host)) return false;
            if (!string.IsNullOrEmpty(u.UserInfo)) return false;
            return true;
        }

        static PairingInfo Make(string hub, string token)
        {
            hub = (hub ?? "").Trim();
            token = (token ?? "").Trim();
            if (hub.Length == 0 || token.Length == 0 || HasWhitespace(token)) return null;

            string[] rawUrls = hub.Split(',');
            var cleanUrls = new List<string>();
            for (int i = 0; i < rawUrls.Length; i++)
            {
                string one = rawUrls[i].Trim().TrimEnd('/');
                if (one.Length == 0 || !IsValidHttpUrl(one)) return null;
                cleanUrls.Add(one);
            }
            if (cleanUrls.Count == 0) return null;
            return new PairingInfo { Hub = string.Join(",", cleanUrls.ToArray()), Token = token };
        }

        static PairingInfo FromJson(string json)
        {
            var map = ParseFlatJson(json);
            if (map == null) return null;
            string h, t;
            if (!map.TryGetValue("hub", out h) || !map.TryGetValue("token", out t)) return null;
            return Make(h, t);
        }

        static PairingInfo DecodeBase64Pair(string b64Raw)
        {
            string b64 = (b64Raw ?? "").Trim().Trim('/').Replace('-', '+').Replace('_', '/');
            if (b64.Length == 0) return null;
            int rem = b64.Length % 4;
            if (rem == 1) return null;
            if (rem != 0) b64 += new string('=', 4 - rem);
            try
            {
                byte[] data = Convert.FromBase64String(b64);
                return FromJson(Encoding.UTF8.GetString(data));
            }
            catch (FormatException) { return null; }
        }

        /// Parses URL query parameters WITHOUT converting '+' to space (preserves literal '+' in base64 tokens).
        static Dictionary<string, string> ParseQuery(string q)
        {
            var d = new Dictionary<string, string>(StringComparer.Ordinal);
            if (string.IsNullOrEmpty(q)) return d;
            foreach (var kv in q.Split('&'))
            {
                int i = kv.IndexOf('=');
                if (i <= 0) continue;
                try { d[kv.Substring(0, i)] = Uri.UnescapeDataString(kv.Substring(i + 1)).Trim(); }
                catch (UriFormatException) { }
            }
            return d;
        }

        // ------------------------------------------------------------------ tiny JSON helpers

        public static string JsonString(string s)
        {
            var sb = new StringBuilder("\"");
            foreach (char c in s ?? "")
            {
                switch (c)
                {
                    case '"': sb.Append("\\\""); break;
                    case '\\': sb.Append("\\\\"); break;
                    case '\n': sb.Append("\\n"); break;
                    case '\r': sb.Append("\\r"); break;
                    case '\t': sb.Append("\\t"); break;
                    default:
                        if (c < 0x20) sb.Append("\\u").Append(((int)c).ToString("x4", CultureInfo.InvariantCulture));
                        else sb.Append(c);
                        break;
                }
            }
            return sb.Append('"').ToString();
        }

        public static Dictionary<string, string> ParseFlatJson(string json)
        {
            if (json == null) return null;
            int i = 0;
            SkipWs(json, ref i);
            if (i >= json.Length || json[i] != '{') return null;
            i++;
            var res = new Dictionary<string, string>(StringComparer.Ordinal);
            while (true)
            {
                SkipWs(json, ref i);
                if (i >= json.Length) return null;
                if (json[i] == '}') return res;
                if (json[i] == ',') { i++; continue; }
                string key;
                if (!ReadString(json, ref i, out key)) return null;
                SkipWs(json, ref i);
                if (i >= json.Length || json[i] != ':') return null;
                i++;
                SkipWs(json, ref i);
                if (i >= json.Length) return null;
                string val;
                if (json[i] == '"')
                {
                    if (!ReadString(json, ref i, out val)) return null;
                }
                else if (json[i] == '{' || json[i] == '[')
                {
                    if (!SkipNested(json, ref i)) return null;
                    val = null;
                }
                else
                {
                    int start = i;
                    while (i < json.Length && json[i] != ',' && json[i] != '}' && !char.IsWhiteSpace(json[i])) i++;
                    val = json.Substring(start, i - start);
                }
                if (val != null) res[key] = val;
            }
        }

        static void SkipWs(string s, ref int i)
        {
            while (i < s.Length && char.IsWhiteSpace(s[i])) i++;
        }

        static bool ReadString(string s, ref int i, out string value)
        {
            value = null;
            if (i >= s.Length || s[i] != '"') return false;
            i++;
            var sb = new StringBuilder();
            while (i < s.Length)
            {
                char c = s[i++];
                if (c == '"') { value = sb.ToString(); return true; }
                if (c != '\\') { sb.Append(c); continue; }
                if (i >= s.Length) return false;
                char e = s[i++];
                switch (e)
                {
                    case 'n': sb.Append('\n'); break;
                    case 'r': sb.Append('\r'); break;
                    case 't': sb.Append('\t'); break;
                    case 'b': sb.Append('\b'); break;
                    case 'f': sb.Append('\f'); break;
                    case 'u':
                        int code;
                        if (i + 4 > s.Length || !int.TryParse(s.Substring(i, 4), NumberStyles.HexNumber, CultureInfo.InvariantCulture, out code)) return false;
                        sb.Append((char)code);
                        i += 4;
                        break;
                    default: sb.Append(e); break;
                }
            }
            return false;
        }

        static bool SkipNested(string s, ref int i)
        {
            int depth = 0;
            while (i < s.Length)
            {
                char c = s[i];
                if (c == '"')
                {
                    string ignored;
                    if (!ReadString(s, ref i, out ignored)) return false;
                    continue;
                }
                if (c == '{' || c == '[') depth++;
                else if (c == '}' || c == ']') { depth--; if (depth == 0) { i++; return true; } }
                i++;
            }
            return false;
        }
    }
}
