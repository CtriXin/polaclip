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
        /// True when reachable via direct LAN inbox (LanUrl) OR currently connected via the local LAN Hub.
        public bool IsLanDirect;
        /// roster role ("owner" | "member"); from the owner-signed roster only (S4).
        public string Role = "member";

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

    /// 1-click concealed secret copy contract (pinned CONFIDENTIAL cards):
    /// primary click writes the plaintext to the OS clipboard with all three Windows
    /// privacy exclusion formats and a 60-second conditional burn — WITHOUT revealing
    /// plaintext on screen. The write goes through SecureClipboard + ClipboardWatcher
    /// .IgnoreNext / the monitor-exclusion flag, so it is a terminal local action that
    /// can NEVER be re-captured by our own watcher or pushed to outbound sync.
    static class SecretCopyPolicy
    {
        /// Seconds the concealed secret stays on the clipboard before auto-clearing
        /// (cleared only if the clipboard still holds exactly our text).
        public const int BurnSeconds = 60;

        /// Seconds the secondary "eye" action may reveal plaintext on the card.
        public const int RevealSeconds = 3;

        /// Secret copies are always concealed (privacy exclusion formats attached).
        public static bool Concealed { get { return true; } }

        /// A concealed secret copy is terminal: it must never trigger outbound sync.
        public static bool TriggersOutboundSync { get { return false; } }

        /// Toast shown after a 1-click concealed copy. Uses only the remark title — never
        /// the secret body, length, prefix or suffix.
        public static string CopiedToast(string title)
        {
            string t = PinboardStore.CleanTitle(title);
            if (t.Length == 0) t = "密钥";
            return "已复制「" + t + "」· " + BurnSeconds.ToString(CultureInfo.InvariantCulture) + " 秒后清除";
        }
    }

    /// Testable key=value settings file store: if reading an existing file fails, NEVER overwrites it on disk.
    sealed class SettingsFileStore : IKeyValueStore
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

        public void ClearLegacySecretHashes()
        {
            lock (ioLock)
            {
                EnsureLoadedLocked();
                bool removed = values.Remove("NotSecretHashes");
                if (values.Remove("SecretOverrides")) removed = true;
                if (removed) SaveLocked();
            }
        }

        public void SetString(string key, string value)
        {
            value = (value ?? "").Replace("\r", " ").Replace("\n", " ");
            lock (ioLock)
            {
                EnsureLoadedLocked();
                values[key] = value;
                SaveLocked();
            }
        }

        void SaveLocked()
        {
            if (loadFailed) return;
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

    /// Small UI-free helpers shared by the app and the unit tests (Protocol v3;
    /// every v2 pairing / bearer-token / PIN / plaintext helper was removed, §15.4).
    static class SyncProtocol
    {
        public const string LeftStatus = "已退出同步并清除配对";

        /// v3: only the single owner may kick, never itself (409 owner_cannot_be_kicked) — no kick by name.
        public static bool CanKick(RemoteDevice dev, string selfId, bool selfIsOwner)
        {
            if (dev == null || !selfIsOwner || string.IsNullOrEmpty(dev.Id)) return false;
            if (string.Equals(dev.Id, selfId, StringComparison.OrdinalIgnoreCase)) return false;
            return dev.Role != "owner";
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
