using System;
using System.Collections.Generic;
using System.IO;
using System.Net;
using System.Text;
using System.Threading;

namespace PolaClip
{
    sealed class TempMemberInfo
    {
        public string Id = "";
        public string Name = "";
        public string Platform = "";
        public string Pub = "";
        public bool IsHost;
        public bool Online;
    }

    static class TempSessionCrypto
    {
        static byte[] WrapKey(byte[] shared, string sessionId)
        {
            byte[] prk = V3.HkdfExtract(Encoding.UTF8.GetBytes(sessionId), shared);
            return V3.HkdfExpand(prk, Encoding.UTF8.GetBytes("polaclip-temp-v1-wrap"), 32);
        }

        static byte[] ClipKey(byte[] roomKey, string sessionId)
        {
            byte[] prk = V3.HkdfExtract(Encoding.UTF8.GetBytes(sessionId), roomKey);
            return V3.HkdfExpand(prk, Encoding.UTF8.GetBytes("polaclip-temp-v1-clip"), 32);
        }

        public static string[] SealRoomKey(byte[] roomKey, byte[] shared, string sessionId, string memberId)
        {
            byte[] nonce = V3.Random(12);
            byte[] aad = Encoding.UTF8.GetBytes("grant|" + sessionId + "|" + memberId);
            byte[] sealedBox = V3.GcmSeal(WrapKey(shared, sessionId), nonce, roomKey, aad);
            return new[] { V3.B64u(nonce), V3.B64u(sealedBox) };
        }

        public static byte[] OpenRoomKey(string nonce, string sealedBox, byte[] shared, string sessionId, string memberId)
        {
            byte[] aad = Encoding.UTF8.GetBytes("grant|" + sessionId + "|" + memberId);
            return V3.GcmOpen(WrapKey(shared, sessionId), V3.B64uDecode(nonce, 12), V3.B64uDecode(sealedBox), aad);
        }

        public static string[] SealClip(byte[] inner, byte[] roomKey, string sessionId, string senderId, string kind)
        {
            byte[] nonce = V3.Random(12);
            byte[] aad = Encoding.UTF8.GetBytes("clip|" + sessionId + "|" + senderId + "|" + kind);
            byte[] sealedBox = V3.GcmSeal(ClipKey(roomKey, sessionId), nonce, inner, aad);
            return new[] { V3.B64u(nonce), V3.B64u(sealedBox) };
        }

        public static byte[] OpenClip(string nonce, string sealedBox, byte[] roomKey, string sessionId, string senderId, string kind)
        {
            byte[] aad = Encoding.UTF8.GetBytes("clip|" + sessionId + "|" + senderId + "|" + kind);
            return V3.GcmOpen(ClipKey(roomKey, sessionId), V3.B64uDecode(nonce, 12), V3.B64uDecode(sealedBox), aad);
        }

        public static string NormalizeCode(string raw)
        {
            var b = new StringBuilder();
            foreach (char c in (raw ?? "").ToUpperInvariant())
                if (c != '-' && c != ' ' && c != '_') b.Append(c);
            return b.ToString();
        }

        public static string FormatCode(string raw)
        {
            string s = NormalizeCode(raw);
            return s.Length == 6 ? s.Substring(0, 3) + "-" + s.Substring(3) : s;
        }

        public static bool TryParseInvite(string raw, out string relay, out string sessionId, out byte[] roomKey)
        {
            relay = null;
            sessionId = null;
            roomKey = null;
            try
            {
                var uri = new Uri((raw ?? "").Trim());
                if (!string.Equals(uri.Scheme, "polaclip", StringComparison.OrdinalIgnoreCase) ||
                    !string.Equals(uri.Host, "temp", StringComparison.OrdinalIgnoreCase)) return false;
                string r = null, s = null, k = null;
                string query = uri.Query.TrimStart('?');
                foreach (string pair in query.Split('&'))
                {
                    string[] parts = pair.Split(new[] { '=' }, 2);
                    if (parts.Length != 2) continue;
                    string name = Uri.UnescapeDataString(parts[0]);
                    string value = Uri.UnescapeDataString(parts[1]);
                    if (name == "r") r = value;
                    else if (name == "s") s = value;
                    else if (name == "k") k = value;
                }
                if (string.IsNullOrEmpty(r) || !V3.IsHex32(s)) return false;
                string normalized = V3.NormalizeBase(r);
                byte[] decoded = V3.B64uDecode(k, 32);
                if (normalized == null || decoded == null) return false;
                relay = normalized;
                sessionId = s;
                roomKey = decoded;
                return true;
            }
            catch (Exception) { return false; }
        }

        public static string BuildInvite(string relay, string sessionId, byte[] roomKey)
        {
            string normalized = V3.NormalizeBase(relay);
            if (normalized == null || !V3.IsHex32(sessionId) || roomKey == null || roomKey.Length != 32) return "";
            return "polaclip://temp?r=" + Uri.EscapeDataString(normalized) + "&s=" + sessionId + "&k=" + Uri.EscapeDataString(V3.B64u(roomKey));
        }
    }

    sealed class TempSession
    {
        public static readonly TempSession Shared = new TempSession();

        readonly object gate = new object();
        string relay = "";
        string sessionId = "";
        string memberId = "";
        string token = "";
        string code = "";
        string hostId = "";
        string hostPub = "";
        string statusMessage = "";
        byte[] roomKey;
        V3EcdhKey privateKey;
        bool host;
        bool active;
        bool autoBidirectional;
        readonly List<TempMemberInfo> members = new List<TempMemberInfo>();
        readonly HashSet<string> seen = new HashSet<string>(StringComparer.Ordinal);

        public Action<string, string, string> IncomingText;
        public Action<byte[], string, string, string> IncomingImage;
        public event Action Changed;

        public bool Active { get { lock (gate) return active; } }
        public bool IsHost { get { lock (gate) return host; } }
        public bool AutoBidirectional { get { lock (gate) return autoBidirectional; } set { lock (gate) autoBidirectional = value; NotifyChanged(); } }
        public string Code { get { lock (gate) return code; } }
        public string StatusMessage { get { lock (gate) return statusMessage; } }
        public string InviteLink { get { lock (gate) return roomKey == null ? "" : TempSessionCrypto.BuildInvite(relay, sessionId, roomKey); } }
        public IList<TempMemberInfo> Members { get { lock (gate) return new List<TempMemberInfo>(members); } }

        void NotifyChanged()
        {
            Action handler = Changed;
            if (handler != null) { try { handler(); } catch (Exception) { } }
        }

        TempSession() { }

        public void Create(int ttlSeconds)
        {
            ThreadPool.QueueUserWorkItem(delegate { CreateWorker(ttlSeconds == 7200 ? 7200 : 1800); });
        }

        public void JoinCode(string raw)
        {
            ThreadPool.QueueUserWorkItem(delegate { JoinCodeWorker(TempSessionCrypto.NormalizeCode(raw)); });
        }

        public void JoinLink(string link)
        {
            ThreadPool.QueueUserWorkItem(delegate
            {
                string r, s;
                byte[] key;
                if (!TempSessionCrypto.TryParseInvite(link, out r, out s, out key)) return;
                JoinLinkWorker(r, s, key);
            });
        }

        public void SendText(string text, bool manual)
        {
            if (string.IsNullOrEmpty(text)) return;
            lock (gate)
            {
                if (!active || roomKey == null || (!manual && !autoBidirectional)) return;
            }
            if (!manual && SecretDetector.LooksSecret(text)) return;
            ThreadPool.QueueUserWorkItem(delegate { SendTextWorker(text); });
        }

        public void SendImage(byte[] png, string mime, bool manual)
        {
            if (png == null || png.Length == 0) return;
            lock (gate)
            {
                if (!active || roomKey == null || (!manual && !autoBidirectional)) return;
            }
            ThreadPool.QueueUserWorkItem(delegate { SendImageWorker(png, mime); });
        }

        public void CloseOrLeave()
        {
            string path, url, member, auth;
            lock (gate)
            {
                if (!active) { ClearLocked(); return; }
                path = host ? "close" : "leave";
                url = relay + "/api/temp/" + sessionId + "/" + path;
                member = memberId;
                auth = token;
            }
            try { V3Http.Send("POST", url, Headers(member, auth), Encoding.UTF8.GetBytes("{}"), 15000); }
            catch (Exception) { }
            lock (gate) ClearLocked();
        }

        void CreateWorker(int ttl)
        {
            try
            {
                string r = RelayConfig.EffectiveRelay(null, null);
                V3EcdhKey key = V3EcdhKey.Create();
                byte[] rk = V3.Random(32);
                string body = "{\"ttl_seconds\":" + ttl.ToString(System.Globalization.CultureInfo.InvariantCulture) +
                    ",\"host_name\":" + V3.JsonString(CrossSync.Instance.DeviceName) +
                    ",\"host_platform\":\"windows\",\"host_pub\":\"" + V3.B64u(key.PublicKey) + "\"}";
                V3Response response = V3Http.Send("POST", r + "/api/temp/create", null, Encoding.UTF8.GetBytes(body), 15000);
                Dictionary<string, object> o = response.Json;
                if (response.Status != 200 || o == null) return;
                Apply(o, r, key, rk, true);
                StartEvents();
            }
            catch (Exception) { }
        }

        void JoinCodeWorker(string normalized)
        {
            if (normalized == null || normalized.Length != 6) return;
            try
            {
                string r = RelayConfig.EffectiveRelay(null, null);
                V3EcdhKey key = V3EcdhKey.Create();
                string body = "{\"name\":" + V3.JsonString(CrossSync.Instance.DeviceName) +
                    ",\"platform\":\"windows\",\"pub\":\"" + V3.B64u(key.PublicKey) + "\"}";
                V3Response response = V3Http.Send("POST", r + "/api/temp/code/" + normalized + "/join", null,
                    Encoding.UTF8.GetBytes(body), 15000);
                Dictionary<string, object> o = response.Json;
                if (response.Status != 200 || o == null) return;
                Apply(o, r, key, null, false);
                StartEvents();
            }
            catch (Exception) { }
        }

        void JoinLinkWorker(string r, string s, byte[] key)
        {
            try
            {
                string body = "{\"name\":" + V3.JsonString(CrossSync.Instance.DeviceName) + ",\"platform\":\"windows\"}";
                V3Response response = V3Http.Send("POST", r + "/api/temp/" + s + "/join", null,
                    Encoding.UTF8.GetBytes(body), 15000);
                Dictionary<string, object> o = response.Json;
                if (response.Status != 200 || o == null) return;
                Apply(o, r, null, key, false);
                StartEvents();
            }
            catch (Exception) { }
        }

        void Apply(Dictionary<string, object> o, string r, V3EcdhKey key, byte[] rk, bool isHost)
        {
            lock (gate)
            {
                relay = r;
                sessionId = V3.StrOf(V3.Get(o, "session_id"));
                memberId = V3.StrOf(V3.Get(o, "member_id"));
                token = V3.StrOf(V3.Get(o, "token"));
                code = TempSessionCrypto.NormalizeCode(V3.StrOf(V3.Get(o, "code")));
                hostId = V3.StrOf(V3.Get(o, "host_id"));
                hostPub = V3.StrOf(V3.Get(o, "host_pub"));
                privateKey = key;
                roomKey = rk;
                host = isHost;
                active = !string.IsNullOrEmpty(sessionId) && !string.IsNullOrEmpty(memberId) && !string.IsNullOrEmpty(token);
                statusMessage = isHost ? "临时房间已创建" : (rk != null ? "已加入临时房间" : "已加入，等待房主发送密钥");
                ParseMembers(V3.Get(o, "members"));
            }
            NotifyChanged();
        }

        void StartEvents()
        {
            ThreadPool.QueueUserWorkItem(delegate
            {
                string url, member, auth;
                lock (gate)
                {
                    url = relay + "/api/temp/" + sessionId + "/events";
                    member = memberId;
                    auth = token;
                }
                try
                {
                    HttpWebRequest request = V3Http.Make("GET", url, Headers(member, auth), 0);
                    request.ReadWriteTimeout = 45000;
                    using (HttpWebResponse response = (HttpWebResponse)request.GetResponse())
                    using (Stream stream = response.GetResponseStream())
                    {
                        V3Sse.ReadEvents(stream, delegate(V3SseEvent ev)
                        {
                            HandleEvent(ev.Type, ev.Data);
                            lock (gate) return active;
                        });
                    }
                }
                catch (Exception) { }
            });
        }

        void HandleEvent(string type, string data)
        {
            Dictionary<string, object> o;
            try { o = V3.ParseObject(Encoding.UTF8.GetBytes(data)); }
            catch (Exception) { return; }
            if (o == null) return;
            if (type == "ready")
            {
                lock (gate) ParseMembers(V3.Get(o, "members"));
                object grant = V3.Get(o, "pending_key_grant");
                if (grant is Dictionary<string, object>) OpenGrant((Dictionary<string, object>)grant);
                object pending = V3.Get(o, "pending_joiners");
                if (IsHost && pending is object[])
                    foreach (object item in (object[])pending)
                        if (item is Dictionary<string, object>) Grant((Dictionary<string, object>)item);
            }
            else if (type == "members")
            {
                lock (gate) ParseMembers(V3.Get(o, "members"));
                NotifyChanged();
            }
            else if (type == "member_joined" && IsHost)
            {
                string id = V3.StrOf(V3.Get(o, "member_id"));
                string pub = V3.StrOf(V3.Get(o, "pub"));
                Grant(id, pub);
            }
            else if (type == "key_grant") OpenGrant(o);
            else if (type == "clip") OpenClip(o);
            else if (type == "closed")
            {
                lock (gate) ClearLocked();
                NotifyChanged();
            }
        }

        void Grant(Dictionary<string, object> o)
        {
            Grant(V3.StrOf(V3.Get(o, "member_id")), V3.StrOf(V3.Get(o, "pub")));
        }

        void Grant(string id, string pub)
        {
            V3EcdhKey key;
            byte[] rk;
            string sid;
            string url;
            lock (gate) { key = privateKey; rk = roomKey; sid = sessionId; url = relay; }
            if (key == null || rk == null || string.IsNullOrEmpty(id)) return;
            try
            {
                byte[] shared = key.DeriveDh(V3.B64uDecode(pub, 65));
                string[] sealedKey = TempSessionCrypto.SealRoomKey(rk, shared, sid, id);
                string body = "{\"target_member_id\":" + V3.JsonString(id) + ",\"nonce\":" +
                    V3.JsonString(sealedKey[0]) + ",\"sealed_key\":" + V3.JsonString(sealedKey[1]) + "}";
                V3Http.Send("POST", url + "/api/temp/" + sid + "/key-grant", Headers(memberId, token),
                    Encoding.UTF8.GetBytes(body), 15000);
            }
            catch (Exception) { }
        }

        void OpenGrant(Dictionary<string, object> o)
        {
            string nonce = V3.StrOf(V3.Get(o, "nonce"));
            string sealedKey = V3.StrOf(V3.Get(o, "sealed_key"));
            string target = V3.StrOf(V3.Get(o, "target_member_id"));
            V3EcdhKey key;
            string sid;
            string peerHostPub = "";
            lock (gate)
            {
                key = privateKey;
                sid = sessionId;
                foreach (TempMemberInfo m in members) if (m.IsHost && !string.IsNullOrEmpty(m.Pub)) peerHostPub = m.Pub;
                if (string.IsNullOrEmpty(peerHostPub)) peerHostPub = hostPub;
            }
            if (target != memberId || key == null || string.IsNullOrEmpty(peerHostPub)) return;
            try
            {
                byte[] shared = key.DeriveDh(V3.B64uDecode(peerHostPub, 65));
                byte[] rk = TempSessionCrypto.OpenRoomKey(nonce, sealedKey, shared, sid, memberId);
                lock (gate)
                {
                    roomKey = rk;
                    statusMessage = "临时房间密钥已就绪";
                }
                NotifyChanged();
            }
            catch (Exception) { }
        }

        void SendTextWorker(string text)
        {
            string sid, url, sender;
            byte[] rk;
            lock (gate) { sid = sessionId; url = relay; sender = memberId; rk = roomKey; }
            if (rk == null) return;
            string inner = "{\"kind\":\"text\",\"text\":" + V3.JsonString(text) +
                ",\"mime\":\"\",\"data_b64\":\"\",\"sha256\":" + V3.JsonString(V3.Hex(V3.Sha256(Encoding.UTF8.GetBytes(text)))) + "}";
            SendClip("text", Encoding.UTF8.GetBytes(inner), sid, url, sender, rk);
        }

        void SendImageWorker(byte[] png, string mime)
        {
            string sid, url, sender;
            byte[] rk;
            lock (gate) { sid = sessionId; url = relay; sender = memberId; rk = roomKey; }
            if (rk == null) return;
            string inner = "{\"kind\":\"image\",\"text\":\"\",\"mime\":" + V3.JsonString(mime ?? "image/png") +
                ",\"data_b64\":" + V3.JsonString(V3.B64u(png)) +
                ",\"sha256\":" + V3.JsonString(V3.Hex(V3.Sha256(png))) + "}";
            SendClip("image", Encoding.UTF8.GetBytes(inner), sid, url, sender, rk);
        }

        void SendClip(string kind, byte[] inner, string sid, string url, string sender, byte[] rk)
        {
            try
            {
                string[] sealedClip = TempSessionCrypto.SealClip(inner, rk, sid, sender, kind);
                string body = "{\"v\":1,\"meta_kind\":" + V3.JsonString(kind) + ",\"nonce\":" +
                    V3.JsonString(sealedClip[0]) + ",\"ciphertext\":" + V3.JsonString(sealedClip[1]) + "}";
                V3Http.Send("POST", url + "/api/temp/" + sid + "/clip", Headers(memberId, token),
                    Encoding.UTF8.GetBytes(body), 15000);
            }
            catch (Exception) { }
        }

        void OpenClip(Dictionary<string, object> o)
        {
            string id = V3.StrOf(V3.Get(o, "id"));
            string sender = V3.StrOf(V3.Get(o, "sender_id"));
            string kind = V3.StrOf(V3.Get(o, "meta_kind"));
            string nonce = V3.StrOf(V3.Get(o, "nonce"));
            string ciphertext = V3.StrOf(V3.Get(o, "ciphertext"));
            string name = V3.StrOf(V3.Get(o, "sender_name"));
            string platform = V3.StrOf(V3.Get(o, "sender_platform"));
            byte[] rk;
            string sid, self;
            lock (gate) { if (!seen.Add(id)) return; rk = roomKey; sid = sessionId; self = memberId; }
            if (rk == null || sender == self) return;
            try
            {
                byte[] inner = TempSessionCrypto.OpenClip(nonce, ciphertext, rk, sid, sender, kind);
                Dictionary<string, object> payload = V3.ParseObject(inner);
                string hash = V3.StrOf(V3.Get(payload, "sha256"));
                if (kind == "text")
                {
                    string text = V3.StrOf(V3.Get(payload, "text"));
                    if (!string.Equals(hash, V3.Hex(V3.Sha256(Encoding.UTF8.GetBytes(text))), StringComparison.Ordinal)) return;
                    if (IncomingText != null) IncomingText(text, name, platform);
                }
                else
                {
                    byte[] image = V3.B64uDecode(V3.StrOf(V3.Get(payload, "data_b64")));
                    if (!V3.Equal(V3.Sha256(image), V3.HexDecode(hash))) return;
                    if (IncomingImage != null) IncomingImage(image, name, platform, V3.StrOf(V3.Get(payload, "mime")));
                }
            }
            catch (Exception) { }
        }

        void ParseMembers(object raw)
        {
            object[] list = raw as object[];
            if (list == null) return;
            members.Clear();
            foreach (object item in list)
            {
                Dictionary<string, object> o = item as Dictionary<string, object>;
                if (o == null) continue;
                members.Add(new TempMemberInfo
                {
                    Id = V3.StrOf(V3.Get(o, "member_id")),
                    Name = V3.StrOf(V3.Get(o, "name")),
                    Platform = V3.StrOf(V3.Get(o, "platform")),
                    Pub = V3.StrOf(V3.Get(o, "pub")),
                    IsHost = V3.Bool(V3.Get(o, "is_host")) ?? false,
                    Online = V3.Bool(V3.Get(o, "online")) ?? false
                });
            }
        }

        Dictionary<string, string> Headers(string member, string auth)
        {
            return new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase)
            {
                { "X-Pola-Temp-Member", member },
                { "X-Pola-Temp-Token", auth }
            };
        }

        void ClearLocked()
        {
            if (roomKey != null) Array.Clear(roomKey, 0, roomKey.Length);
            roomKey = null;
            if (privateKey != null) privateKey.Dispose();
            privateKey = null;
            relay = "";
            sessionId = "";
            memberId = "";
            token = "";
            code = "";
            hostId = "";
            hostPub = "";
            statusMessage = "";
            host = false;
            active = false;
            autoBidirectional = false;
            members.Clear();
            seen.Clear();
        }
    }

}
