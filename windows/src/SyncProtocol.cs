using System;
using System.Collections.Generic;
using System.Globalization;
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

    /// Pure (UI-free, platform-free) Protocol v2.1 + E2EE rules shared by the engine and unit tests.
    static class SyncProtocol
    {
        public const string RevokedStatus = "已被主机断开连接";
        public const string RevokedTokenResetStatus = "已被主机断开连接（Token 已重置，请重新配对）";
        public const string AuthFailedStatus = "认证失败（401），请重新配对";
        public const string LeftStatus = "已退出同步并清除配对";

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

        /// Whitelist for image MIME types (Falbe audit #6).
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

        // ------------------------------------------------------------------ pairing

        /// Parses:
        /// - polaclip://e2ee?relay=...&room=...&auth=...&key=...
        /// - polaclip://pair?hub=...&token=...
        /// - polaclip://<base64> (and silent legacy scheme compatibility)
        /// - bare JSON {"hub":...,"token":...}
        /// - hub web link /#pair=<token> or ?pair=<token>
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
                        var cfg = new E2eeRoomConfig
                        {
                            RelayBase = string.IsNullOrWhiteSpace(relay) ? E2eeRoomConfig.DefaultRelayBase : relay.Trim().TrimEnd('/'),
                            RoomId = (room ?? "").Trim(),
                            RoomAuth = (auth ?? "").Trim(),
                            KeyBase64Url = (key ?? "").Trim()
                        };
                        if (!cfg.IsValid) return null;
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
                        string h, t;
                        if (query.TryGetValue("hub", out h) && query.TryGetValue("token", out t))
                            return Make(h, t);
                        return null;
                    }
                }
                return DecodeBase64Pair(rest);
            }
            // Silent backward compatibility for legacy URI scheme (never surfaced in UI)
            if (lower.StartsWith("clipsync://", StringComparison.Ordinal))
                return DecodeBase64Pair(s.Substring("clipsync://".Length));

            if (s[0] == '{')
                return FromJson(s);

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

        static PairingInfo Make(string hub, string token)
        {
            hub = (hub ?? "").Trim().TrimEnd('/');
            token = (token ?? "").Trim();
            if (hub.Length == 0 || token.Length == 0) return null;
            return new PairingInfo { Hub = hub, Token = token };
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

        static Dictionary<string, string> ParseQuery(string q)
        {
            var d = new Dictionary<string, string>(StringComparer.Ordinal);
            if (string.IsNullOrEmpty(q)) return d;
            foreach (var kv in q.Split('&'))
            {
                int i = kv.IndexOf('=');
                if (i <= 0) continue;
                try { d[kv.Substring(0, i)] = Uri.UnescapeDataString(kv.Substring(i + 1).Replace('+', ' ')).Trim(); }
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
