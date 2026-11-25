using System;
using System.Collections.Generic;
using System.Globalization;
using System.Text;

namespace PolaClip
{
    class RemoteDevice
    {
        public string Id = "";
        public string Name;
        public string Platform;

        /// The key the UI filters / targets by: the hub's device id, or the name when it gave none.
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

    /// A pairing payload: where the hub is and the shared token.
    sealed class PairingInfo
    {
        public string Hub = "";
        public string Token = "";
    }

    /// One SSE data frame: the event name (may be empty) and its raw data line.
    sealed class SseFrame
    {
        public string Type = "";
        public string Data = "";
    }

    /// Where the sync group's persistent bits live (settings, DPAPI token, online device list). CrossSync adapts its
    /// settings to this; tests use an in-memory fake. Setting these never restarts or stops the engine by itself.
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

    /// Pure (UI-free, platform-free) Protocol v2.1 rules shared by the engine and the tests:
    /// pairing-code parsing, SSE line framing, the `revoked` event, kick requests and leaving a sync group.
    static class SyncProtocol
    {
        public const string RevokedStatus = "已被主机断开连接";
        public const string RevokedTokenResetStatus = "已被主机断开连接（Token 已重置，请重新配对）";
        public const string LeftStatus = "已退出同步并清除配对";

        // ------------------------------------------------------------------ SSE framing

        /// Feeds one line of an SSE stream. Returns a frame when the line is a `data:` line (the engine dispatches on it
        /// immediately, exactly like before); `event:` lines set the pending type, a blank line resets it.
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

        /// The reason carried by an `event: revoked` frame (`kicked_by_host`, `token_reset`, ...). Never throws.
        public static string ParseRevokedReason(string data)
        {
            var map = ParseFlatJson(data);
            string reason;
            return map != null && map.TryGetValue("reason", out reason) && !string.IsNullOrEmpty(reason) ? reason : "kicked_by_host";
        }

        public static string RevokedStatusFor(string reason)
        {
            return reason == "token_reset" ? RevokedTokenResetStatus : RevokedStatus;
        }

        /// Revoked by the hub: stop for good (no auto-reconnect), keep hub + token so the user can re-pair,
        /// show the status text. Returns that text.
        public static string ApplyRevoked(ISyncGroupStore store, string reason)
        {
            string status = RevokedStatusFor(reason);
            store.Enabled = false;
            store.ClearOnlineDevices();
            store.Notice = status;
            return status;
        }

        /// Leaving the group: stop, forget the hub, the token (DPAPI setting), the sticky target and the device list.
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

        /// Only remote devices can be disconnected — never this machine.
        public static bool CanKick(RemoteDevice dev, string selfId, string selfName)
        {
            if (dev == null || string.IsNullOrEmpty(dev.Key)) return false;
            if (!string.IsNullOrEmpty(dev.Id))
                return !string.Equals(dev.Id, selfId, StringComparison.OrdinalIgnoreCase);
            return !string.Equals(dev.Name, selfName, StringComparison.OrdinalIgnoreCase);
        }

        /// Body of `POST /api/devices/kick`.
        public static string KickBody(string deviceId)
        {
            return "{\"device_id\":" + JsonString(deviceId ?? "") + "}";
        }

        /// How many devices the hub kicked (`{"kicked":N}`); 0 when the answer is unreadable.
        public static int ParseKicked(string json)
        {
            var map = ParseFlatJson(json);
            string v;
            int n;
            return map != null && map.TryGetValue("kicked", out v) && int.TryParse(v, NumberStyles.None, CultureInfo.InvariantCulture, out n) ? n : 0;
        }

        /// The device list after a successful kick (the hub also pushes a `devices` event; this makes the UI instant).
        public static List<RemoteDevice> WithoutDevice(List<RemoteDevice> list, string key)
        {
            var res = new List<RemoteDevice>();
            if (list == null) return res;
            foreach (var d in list)
                if (!string.Equals(d.Key, key, StringComparison.OrdinalIgnoreCase)) res.Add(d);
            return res;
        }

        /// `/api/health` → does this hub understand targeted sends (`target_device`)? Never throws.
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

        // ------------------------------------------------------------------ pairing

        /// Understands `polaclip://pair?hub=..&token=..`, `polaclip://<base64>`, `clipsync://<base64>` (standard or
        /// URL-safe base64, padded or not), a bare JSON `{"hub":..,"token":..}`, and a hub web link carrying
        /// `/#pair=<token>` (or `?pair=`). Surrounding whitespace, quotes and brackets are ignored. Null = not a code.
        public static PairingInfo ParsePairing(string raw)
        {
            string s = (raw ?? "").Trim().Trim('"', '\'', '<', '>', '`', ' ', '\t', '\r', '\n');
            if (s.Length == 0) return null;
            string lower = s.ToLowerInvariant();

            if (lower.StartsWith("polaclip://", StringComparison.Ordinal))
            {
                string rest = s.Substring("polaclip://".Length);
                int q = rest.IndexOf('?');
                if (q >= 0 && rest.Substring(0, q).Trim('/').ToLowerInvariant() == "pair")
                {
                    var query = ParseQuery(rest.Substring(q + 1));
                    string h, t;
                    if (query.TryGetValue("hub", out h) && query.TryGetValue("token", out t))
                        return Make(h, t);
                    return null;
                }
                return DecodeBase64Pair(rest);
            }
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

        // ------------------------------------------------------------------ tiny JSON helpers (flat objects of scalars)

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

        /// Parses a flat JSON object into key -> scalar text (strings unescaped; numbers / true / false / null as written).
        /// Nested values are skipped. Returns null when the text is not an object.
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
                    default: sb.Append(e); break;   // \" \\ \/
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
