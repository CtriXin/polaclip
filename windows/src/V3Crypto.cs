using System;
using System.Collections.Generic;
using System.Globalization;
using System.Runtime.InteropServices;
using System.Security.Cryptography;
using System.Text;

namespace PolaClip
{
    /// Raised by every v3 primitive on malformed input (Format), failed
    /// authentication (Auth) or an invalid inner frame (Inner).
    sealed class V3Exception : Exception
    {
        public readonly string Kind;
        public V3Exception(string kind) : base("v3 " + kind) { Kind = kind; }
    }

    /// PolaClip Sync Protocol v3 (PROTOCOL_V3.md v3.0-rc3) primitives and wire
    /// formats, §2–§9. C# 5 / .NET Framework 4.8: AES-256-GCM (with AAD) via the
    /// native Windows CNG bcrypt.dll, P-256 ECDH via ECDiffieHellmanCng with
    /// KeyDerivationFunction=Hash/SHA-256 (yields dh = SHA-256(Z), §7.2, §13).
    /// The .NET 8 test runner (macOS) compiles the managed fallback
    /// (AesGcm / ECDiffieHellman); both paths are checked byte-for-byte against
    /// spec/v3/vectors.json. Replaces the v2.1 RelayCrypto prototype entirely.
    static class V3
    {
        // ------------------------------------------------------------------ constants (§4.7, §5.2, §7.1, §10.5)

        public const int Version = 3;
        public const int MaxBody = 16777216;
        public const int MaxHeader = 4096;
        public const int MaxRawBytes = 12574720;
        public const int EnvelopeOverhead = 4 + 4096 + 16;
        public const long MaxSeq = 9007199254740991L;
        public const int MaxTtlSeconds = 3600;
        public const int MaxLanHint = 256;
        public const long SkewSeconds = 60;
        public const int PairWindowSeconds = 120;
        public const int CommitQuotaPerMode = 3;
        public const int SasAttempts = 3;
        public const int MaxPairName = 64;
        public const int TagBytes = 16;

        public static readonly string[] Platforms = { "macos", "windows", "android", "ios" };
        public static readonly string[] ImageMimes = { "image/png", "image/jpeg", "image/gif", "image/webp", "image/heic", "image/tiff" };

        public static bool Contains(string[] set, string v)
        {
            if (v == null) return false;
            for (int i = 0; i < set.Length; i++) if (set[i] == v) return true;
            return false;
        }

        // ------------------------------------------------------------------ encoding (§2)

        public static byte[] Utf8(string s) { return Encoding.UTF8.GetBytes(s ?? ""); }

        public static string B64u(byte[] d)
        {
            return Convert.ToBase64String(d ?? new byte[0]).Replace('+', '-').Replace('/', '_').TrimEnd('=');
        }

        /// Strict unpadded base64url: rejects '=', '+', '/', whitespace,
        /// impossible lengths and non-canonical trailing bits. length >= 0
        /// additionally requires that many decoded bytes. Returns null on error.
        public static byte[] B64uDecode(string s, int length)
        {
            if (s == null) return null;
            for (int i = 0; i < s.Length; i++)
            {
                char c = s[i];
                bool ok = (c >= 'A' && c <= 'Z') || (c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') || c == '-' || c == '_';
                if (!ok) return null;
            }
            if (s.Length % 4 == 1) return null;
            string std = s.Replace('-', '+').Replace('_', '/');
            int rem = std.Length % 4;
            if (rem != 0) std += new string('=', 4 - rem);
            byte[] d;
            try { d = Convert.FromBase64String(std); }
            catch (FormatException) { return null; }
            if (B64u(d) != s) return null;
            if (length >= 0 && d.Length != length) return null;
            return d;
        }

        public static byte[] B64uDecode(string s) { return B64uDecode(s, -1); }

        public static string Hex(byte[] d)
        {
            var sb = new StringBuilder(d.Length * 2);
            for (int i = 0; i < d.Length; i++) sb.Append(d[i].ToString("x2", CultureInfo.InvariantCulture));
            return sb.ToString();
        }

        public static byte[] HexDecode(string s)
        {
            if (s == null || s.Length % 2 != 0) return null;
            var o = new byte[s.Length / 2];
            for (int i = 0; i < o.Length; i++)
            {
                int h = Nib(s[2 * i]), l = Nib(s[2 * i + 1]);
                if (h < 0 || l < 0) return null;
                o[i] = (byte)(h << 4 | l);
            }
            return o;
        }

        static int Nib(char c)
        {
            if (c >= '0' && c <= '9') return c - '0';
            if (c >= 'a' && c <= 'f') return c - 'a' + 10;
            if (c >= 'A' && c <= 'F') return c - 'A' + 10;
            return -1;
        }

        /// ^[0-9a-f]{32}$ (room_id / device_id).
        public static bool IsHex32(string s)
        {
            if (s == null || s.Length != 32) return false;
            for (int i = 0; i < 32; i++)
            {
                char c = s[i];
                if (!((c >= '0' && c <= '9') || (c >= 'a' && c <= 'f'))) return false;
            }
            return true;
        }

        public static byte[] U32be(uint x)
        {
            return new[] { (byte)(x >> 24), (byte)(x >> 16), (byte)(x >> 8), (byte)x };
        }

        public static byte[] Lp(byte[] x)
        {
            var o = new byte[2 + x.Length];
            o[0] = (byte)(x.Length >> 8);
            o[1] = (byte)x.Length;
            Buffer.BlockCopy(x, 0, o, 2, x.Length);
            return o;
        }

        public static byte[] Concat(params byte[][] parts)
        {
            int n = 0;
            for (int i = 0; i < parts.Length; i++) n += parts[i].Length;
            var o = new byte[n];
            int off = 0;
            for (int i = 0; i < parts.Length; i++)
            {
                Buffer.BlockCopy(parts[i], 0, o, off, parts[i].Length);
                off += parts[i].Length;
            }
            return o;
        }

        public static byte[] Slice(byte[] d, int start, int len)
        {
            var o = new byte[len];
            Buffer.BlockCopy(d, start, o, 0, len);
            return o;
        }

        public static byte[] Lines(params string[] parts) { return Utf8(string.Join("\n", parts)); }

        public static string Dec(long v) { return v.ToString(CultureInfo.InvariantCulture); }
        public static string Dec(ulong v) { return v.ToString(CultureInfo.InvariantCulture); }

        // ------------------------------------------------------------------ hash / MAC / KDF

        public static byte[] Sha256(byte[] d)
        {
            using (var h = SHA256.Create()) return h.ComputeHash(d);
        }

        public static byte[] Hmac(byte[] key, params byte[][] parts)
        {
            using (var h = new HMACSHA256(key))
            {
                byte[] all = Concat(parts);
                return h.ComputeHash(all);
            }
        }

        public static byte[] HkdfExtract(byte[] salt, byte[] ikm) { return Hmac(salt, ikm); }

        public static byte[] HkdfExpand(byte[] prk, byte[] info, int length)
        {
            var o = new byte[length];
            byte[] t = new byte[0];
            int done = 0;
            byte i = 1;
            while (done < length)
            {
                t = Hmac(prk, t, info, new[] { i });
                int n = Math.Min(t.Length, length - done);
                Buffer.BlockCopy(t, 0, o, done, n);
                done += n;
                i++;
            }
            return o;
        }

        /// Constant-time equality (no CryptographicOperations on .NET 4.8, §13).
        public static bool Equal(byte[] a, byte[] b)
        {
            if (a == null || b == null || a.Length != b.Length) return false;
            int acc = 0;
            for (int i = 0; i < a.Length; i++) acc |= a[i] ^ b[i];
            return acc == 0;
        }

        static readonly RandomNumberGenerator rng = RandomNumberGenerator.Create();

        public static byte[] Random(int n)
        {
            var b = new byte[n];
            lock (rng) rng.GetBytes(b);
            return b;
        }

        public static string RandomHex32() { return Hex(Random(16)); }

        // ------------------------------------------------------------------ AES-256-GCM (C ‖ tag16)

        public static byte[] GcmSeal(byte[] key, byte[] nonce, byte[] plaintext, byte[] aad)
        {
            if (key == null || key.Length != 32 || nonce == null || nonce.Length != 12) throw new V3Exception("format");
#if NET8_0_OR_GREATER
            var ct = new byte[plaintext.Length];
            var tag = new byte[TagBytes];
            using (var g = new AesGcm(key, TagBytes)) g.Encrypt(nonce, plaintext, ct, tag, aad);
            return Concat(ct, tag);
#else
            return CngGcm.Encrypt(key, nonce, plaintext, aad ?? new byte[0]);
#endif
        }

        public static byte[] GcmOpen(byte[] key, byte[] nonce, byte[] sealedBox, byte[] aad)
        {
            if (key == null || key.Length != 32 || nonce == null || nonce.Length != 12 || sealedBox == null || sealedBox.Length < TagBytes)
                throw new V3Exception("format");
#if NET8_0_OR_GREATER
            int n = sealedBox.Length - TagBytes;
            var pt = new byte[n];
            try
            {
                using (var g = new AesGcm(key, TagBytes))
                    g.Decrypt(nonce, Slice(sealedBox, 0, n), Slice(sealedBox, n, TagBytes), pt, aad);
            }
            catch (CryptographicException) { throw new V3Exception("auth"); }
            return pt;
#else
            try { return CngGcm.Decrypt(key, nonce, sealedBox, aad ?? new byte[0]); }
            catch (CryptographicException) { throw new V3Exception("auth"); }
#endif
        }

        /// True when this build uses the native Windows CNG path.
        public static string CryptoBackend
        {
#if NET8_0_OR_GREATER
            get { return "managed .NET 8 AesGcm + ECDiffieHellman"; }
#else
            get { return "Windows CNG bcrypt.dll AES-256-GCM + ECDiffieHellmanCng"; }
#endif
        }

        // ------------------------------------------------------------------ key hierarchy (§3.2) — no registry_key (N1)

        public sealed class GroupKeys { public byte[] Prk, Content, GroupMac; public uint Epoch; }
        public sealed class OwnerKeys { public byte[] Prk, AuthRelay, AuthLan; }
        public sealed class DeviceKeys { public byte[] Prk, RelayAuth, LanAuth, Wrap; }

        public static GroupKeys DeriveGroupKeys(string roomId, byte[] groupSecret, uint epoch)
        {
            if (!IsHex32(roomId) || groupSecret == null || groupSecret.Length != 32 || epoch < 1) throw new V3Exception("format");
            byte[] prk = HkdfExtract(HexDecode(roomId), groupSecret);
            return new GroupKeys
            {
                Prk = prk,
                Content = HkdfExpand(prk, Concat(Utf8("polaclip/v3/content"), U32be(epoch)), 32),
                GroupMac = HkdfExpand(prk, Concat(Utf8("polaclip/v3/group-mac"), U32be(epoch)), 32),
                Epoch = epoch
            };
        }

        public static OwnerKeys DeriveOwnerKeys(string roomId, byte[] ownerSecret)
        {
            if (!IsHex32(roomId) || ownerSecret == null || ownerSecret.Length != 32) throw new V3Exception("format");
            byte[] prk = HkdfExtract(HexDecode(roomId), ownerSecret);
            return new OwnerKeys
            {
                Prk = prk,
                AuthRelay = HkdfExpand(prk, Utf8("polaclip/v3/owner-auth/relay"), 32),
                AuthLan = HkdfExpand(prk, Utf8("polaclip/v3/owner-auth/lan"), 32)
            };
        }

        public static DeviceKeys DeriveDeviceKeys(string roomId, string deviceId, byte[] deviceSecret)
        {
            if (!IsHex32(roomId) || !IsHex32(deviceId) || deviceSecret == null || deviceSecret.Length != 32) throw new V3Exception("format");
            byte[] prk = HkdfExtract(Concat(HexDecode(roomId), HexDecode(deviceId)), deviceSecret);
            return new DeviceKeys
            {
                Prk = prk,
                RelayAuth = HkdfExpand(prk, Utf8("polaclip/v3/device/relay-auth"), 32),
                LanAuth = HkdfExpand(prk, Utf8("polaclip/v3/device/lan-auth"), 32),
                Wrap = HkdfExpand(prk, Utf8("polaclip/v3/device/wrap"), 32)
            };
        }

        public static string DeviceSecretHash(byte[] secret) { return B64u(Sha256(secret)); }

        // ------------------------------------------------------------------ JSON helpers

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
                    case (char)0x2028: sb.Append("\\u2028"); break;
                    case (char)0x2029: sb.Append("\\u2029"); break;
                    default:
                        if (c < 0x20) sb.Append("\\u").Append(((int)c).ToString("x4", CultureInfo.InvariantCulture));
                        else sb.Append(c);
                        break;
                }
            }
            return sb.Append('"').ToString();
        }

        public static Dictionary<string, object> ParseObject(byte[] d)
        {
            if (d == null) return null;
            string s;
            try { s = new UTF8Encoding(false, true).GetString(d); }
            catch (ArgumentException) { return null; }
            return MiniJson.Parse(s) as Dictionary<string, object>;
        }

        public static Dictionary<string, object> ParseObject(string s) { return MiniJson.Parse(s) as Dictionary<string, object>; }

        public static object Get(Dictionary<string, object> o, string k)
        {
            object v;
            return o != null && o.TryGetValue(k, out v) ? v : null;
        }

        public static bool Has(Dictionary<string, object> o, string k) { return o != null && o.ContainsKey(k); }

        /// A JSON integer (not a bool, not a fraction).
        public static long? Int(object v)
        {
            if (v is long) return (long)v;
            return null;
        }

        public static bool? Bool(object v)
        {
            if (v is bool) return (bool)v;
            return null;
        }

        public static string Str(object v) { return v as string; }

        public static string StrOf(object v) { return v as string; }

        public static string StrOf(Dictionary<string, object> o, string k) { return Get(o, k) as string; }

        public static bool OnlyKeys(Dictionary<string, object> o, params string[] allowed)
        {
            foreach (var k in o.Keys)
                if (Array.IndexOf(allowed, k) < 0) return false;
            return true;
        }

        // ------------------------------------------------------------------ envelope (§4.1, §4.2, §4.5)

        public static readonly string[] EnvelopeFields =
        {
            "v", "kind", "alg", "room_id", "key_epoch", "sender_device_id", "instance_id", "seq", "ts",
            "meta_kind", "ephemeral", "ttl_seconds", "target_device_id", "nonce", "ciphertext"
        };

        public sealed class Envelope
        {
            public string RoomId = "";
            public uint KeyEpoch;
            public string SenderDeviceId = "";
            public string InstanceId = "";
            public ulong Seq;
            public long Ts;
            public string MetaKind = "text";
            public bool Ephemeral;
            public int TtlSeconds;
            public string TargetDeviceId = "";
            public string Nonce = "";
            public string Ciphertext = "";
            /// relay-added id (never in AAD).
            public string RelayId;

            /// §4.2: 11 lines, no trailing newline.
            public byte[] Aad
            {
                get
                {
                    return Lines("POLA3-AAD", RoomId, Dec((long)KeyEpoch), SenderDeviceId, InstanceId, Dec(Seq), Dec(Ts), MetaKind,
                        Ephemeral ? "1" : "0", Dec((long)TtlSeconds), TargetDeviceId);
                }
            }

            /// Exact §14 E8 byte layout.
            public string Json()
            {
                return "{\"v\":3,\"kind\":\"e2ee\",\"alg\":\"A256GCM\",\"room_id\":" + JsonString(RoomId) + ",\"key_epoch\":" + Dec((long)KeyEpoch) +
                       ",\"sender_device_id\":" + JsonString(SenderDeviceId) + ",\"instance_id\":" + JsonString(InstanceId) +
                       ",\"seq\":" + Dec(Seq) + ",\"ts\":" + Dec(Ts) + ",\"meta_kind\":" + JsonString(MetaKind) +
                       ",\"ephemeral\":" + (Ephemeral ? "true" : "false") + ",\"ttl_seconds\":" + Dec((long)TtlSeconds) +
                       ",\"target_device_id\":" + JsonString(TargetDeviceId) + ",\"nonce\":" + JsonString(Nonce) +
                       ",\"ciphertext\":" + JsonString(Ciphertext) + "}";
            }

            public byte[] Marshal() { return Utf8(Json()); }

            /// Charset / range checks (§4.1). Receivers MUST run this before building the AAD.
            public bool Validate()
            {
                if (!IsHex32(RoomId) || KeyEpoch < 1 || !IsHex32(SenderDeviceId) || Seq < 1 || Seq > (ulong)MaxSeq || Ts < 0) return false;
                if (MetaKind != "text" && MetaKind != "image") return false;
                if (TargetDeviceId.Length != 0 && !IsHex32(TargetDeviceId)) return false;
                if (B64uDecode(InstanceId, 8) == null || B64uDecode(Nonce, 12) == null) return false;
                if (Ciphertext.Length < 22 || B64uDecode(Ciphertext) == null) return false;
                if (Ephemeral) return TtlSeconds >= 1 && TtlSeconds <= MaxTtlSeconds;
                return TtlSeconds == 0;
            }

            public void Seal(byte[] contentKey, byte[] nonce, byte[] inner)
            {
                Nonce = B64u(nonce);
                Ciphertext = B64u(GcmSeal(contentKey, nonce, inner, Aad));
            }

            public byte[] Open(byte[] contentKey)
            {
                byte[] n = B64uDecode(Nonce, 12), ct = B64uDecode(Ciphertext);
                if (!Validate() || n == null || ct == null) throw new V3Exception("format");
                return GcmOpen(contentKey, n, ct, Aad);
            }

            public int CiphertextDecodedLength { get { return Ciphertext.Length * 3 / 4; } }
        }

        public enum EnvelopeParse { Ok, BadRequest, UnknownField, E2eeRequired }

        /// Server-side strict parse (§4.5 rules 2–4, S11).
        public static EnvelopeParse ParseEnvelopeStrict(byte[] body, out Envelope env)
        {
            env = null;
            var o = ParseObject(body);
            if (o == null) return EnvelopeParse.BadRequest;
            string kind = StrOf(o, "kind");
            if (kind == null) return EnvelopeParse.BadRequest;
            if (kind != "e2ee") return EnvelopeParse.E2eeRequired;
            if (!OnlyKeys(o, EnvelopeFields)) return EnvelopeParse.UnknownField;
            var e = EnvelopeFrom(o);
            if (e == null || !e.Validate()) return EnvelopeParse.BadRequest;
            env = e;
            return EnvelopeParse.Ok;
        }

        /// Receiver-side parse (§4.6-1): unknown fields are ignored.
        public static Envelope ParseEnvelope(byte[] body)
        {
            var o = ParseObject(body);
            if (o == null) return null;
            var e = EnvelopeFrom(o);
            return e != null && e.Validate() ? e : null;
        }

        public static Envelope EnvelopeFrom(Dictionary<string, object> o)
        {
            long? v = Int(Get(o, "v")), ep = Int(Get(o, "key_epoch")), seq = Int(Get(o, "seq")), ts = Int(Get(o, "ts")),
                  ttl = Int(Get(o, "ttl_seconds"));
            bool? eph = Bool(Get(o, "ephemeral"));
            string room = StrOf(o, "room_id"), sender = StrOf(o, "sender_device_id"), inst = StrOf(o, "instance_id"),
                   mk = StrOf(o, "meta_kind"), target = StrOf(o, "target_device_id"), nonce = StrOf(o, "nonce"), ct = StrOf(o, "ciphertext");
            if (v != 3 || StrOf(o, "kind") != "e2ee" || StrOf(o, "alg") != "A256GCM") return null;
            if (room == null || ep == null || ep.Value < 1 || ep.Value > uint.MaxValue || sender == null || inst == null) return null;
            if (seq == null || seq.Value < 1 || ts == null || mk == null || eph == null || ttl == null || ttl.Value < 0 || ttl.Value > 3600) return null;
            if (target == null || nonce == null || ct == null) return null;
            return new Envelope
            {
                RoomId = room, KeyEpoch = (uint)ep.Value, SenderDeviceId = sender, InstanceId = inst, Seq = (ulong)seq.Value,
                Ts = ts.Value, MetaKind = mk, Ephemeral = eph.Value, TtlSeconds = (int)ttl.Value, TargetDeviceId = target,
                Nonce = nonce, Ciphertext = ct, RelayId = StrOf(o, "id")
            };
        }

        // ------------------------------------------------------------------ inner framing (§4.3)

        public sealed class InnerHeader { public string Kind, Mime, Sha256; public int Len; }

        public static byte[] InnerHeaderJson(string kind, string mime, byte[] raw)
        {
            string s = "{\"v\":3,\"kind\":" + JsonString(kind) + ",";
            if (mime != null) s += "\"mime\":" + JsonString(mime) + ",";
            s += "\"len\":" + Dec((long)raw.Length) + ",\"sha256\":" + JsonString(B64u(Sha256(raw))) + "}";
            return Utf8(s);
        }

        /// u32be(len(header)) ‖ header ‖ raw ‖ 0x00 pad. padTo 0 = no padding.
        public static byte[] BuildInner(string kind, string mime, byte[] raw, int padTo)
        {
            if (raw.Length > MaxRawBytes) throw new V3Exception("format");
            byte[] header = InnerHeaderJson(kind, mime, raw);
            if (header.Length > MaxHeader) throw new V3Exception("format");
            byte[] o = Concat(U32be((uint)header.Length), header, raw);
            if (padTo > 0)
            {
                if (padTo < o.Length) throw new V3Exception("format");
                var p = new byte[padTo];
                Buffer.BlockCopy(o, 0, p, 0, o.Length);
                o = p;
            }
            return o;
        }

        /// §4.3 SHOULD: pad text/otp to 256 B / 1 KiB / 4 KiB / 16 KiB / 64 KiB …,
        /// capped (§4.7) so len(inner) + 16 ≤ cap + ENVELOPE_OVERHEAD. relayTextCap ≤ 0 = no cap.
        public static int PaddedLength(int innerLength, int relayTextCap)
        {
            long bucket = 256;
            while (bucket < innerLength) bucket *= 4;
            if (relayTextCap > 0) bucket = Math.Min(bucket, (long)relayTextCap + EnvelopeOverhead - 16);
            return (int)Math.Max(bucket, innerLength);
        }

        /// Strict receiver parse incl. inner/outer consistency (§4.3 table).
        public static byte[] ParseInner(byte[] b, string metaKind, bool ephemeral, out InnerHeader header)
        {
            header = null;
            if (b == null || b.Length < 4) throw new V3Exception("inner");
            long hl = ((long)b[0] << 24) | ((long)b[1] << 16) | ((long)b[2] << 8) | b[3];
            if (hl < 2 || hl > MaxHeader || 4 + hl > b.Length) throw new V3Exception("inner");
            var o = ParseObject(Slice(b, 4, (int)hl));
            if (o == null || Int(Get(o, "v")) != 3) throw new V3Exception("inner");
            string kind = StrOf(o, "kind"), sha = StrOf(o, "sha256");
            long? len = Int(Get(o, "len"));
            if (kind == null || sha == null || len == null || len.Value < 0 || len.Value > MaxRawBytes) throw new V3Exception("inner");
            int restStart = 4 + (int)hl;
            if (len.Value > b.Length - restStart) throw new V3Exception("inner");
            int rawEnd = restStart + (int)len.Value;
            for (int i = rawEnd; i < b.Length; i++) if (b[i] != 0) throw new V3Exception("inner");
            byte[] raw = Slice(b, restStart, (int)len.Value);
            if (sha != B64u(Sha256(raw))) throw new V3Exception("inner");
            object mimeObj = Get(o, "mime");
            string mime = mimeObj as string;
            if (Has(o, "mime") && mime == null) throw new V3Exception("inner");
            switch (kind)
            {
                case "text": if (metaKind != "text" || mime != null) throw new V3Exception("inner"); break;
                case "otp": if (metaKind != "text" || !ephemeral || mime != null) throw new V3Exception("inner"); break;
                // §18.2 PinSync carriage: text meta_kind, ephemeral, no mime.
                case "leave":
                case "pin":
                case "member_added": if (metaKind != "text" || !ephemeral || mime != null) throw new V3Exception("inner"); break;
                case "image": if (metaKind != "image" || !Contains(ImageMimes, mime)) throw new V3Exception("inner"); break;
                default: throw new V3Exception("inner");
            }
            header = new InnerHeader { Kind = kind, Mime = mime, Len = (int)len.Value, Sha256 = sha };
            return raw;
        }

        // ------------------------------------------------------------------ request signing (§5)

        public const string LabelReq = "POLA3-REQ";
        public const string LabelOwner = "POLA3-OWNER";
        public const string LabelAdmin = "POLA3-ADMIN";

        public static byte[] Canonical(string label, string method, string path, string rawQuery, string deviceId, long ts, string nonce, byte[] body)
        {
            return Lines(label, method, path, rawQuery ?? "", deviceId ?? "", Dec(ts), nonce, Hex(Sha256(body ?? new byte[0])));
        }

        public static string Sign(byte[] key, byte[] canonical) { return B64u(Hmac(key, canonical)); }

        /// §5.1 S6: the signed path is the request path with the base's path prefix removed.
        public static string SignedPath(string baseUrl, string fullUrl)
        {
            Uri b, f;
            if (!Uri.TryCreate(baseUrl, UriKind.Absolute, out b) || !Uri.TryCreate(fullUrl, UriKind.Absolute, out f)) return null;
            string prefix = b.AbsolutePath.TrimEnd('/');
            string p = f.AbsolutePath;
            if (!p.StartsWith(prefix + "/", StringComparison.Ordinal)) return null;
            return p.Substring(prefix.Length);
        }

        public static bool SkewOK(long ts, long now) { return Math.Abs(now - ts) <= SkewSeconds; }

        /// Builds the §5 header set. deviceKey null → no X-Pola-Sig (admin-only).
        public static Dictionary<string, string> SignHeaders(string method, string path, string rawQuery, byte[] body, string deviceId,
            byte[] deviceKey, byte[] ownerKey, byte[] adminKey, bool grp, long ts, byte[] nonce)
        {
            string n = B64u(nonce ?? Random(16));
            var h = new Dictionary<string, string>();
            h["X-Pola-Ver"] = "3";
            h["X-Pola-Ts"] = Dec(ts);
            h["X-Pola-Nonce"] = n;
            if (!string.IsNullOrEmpty(deviceId)) h["X-Pola-Device"] = deviceId;
            if (deviceKey != null) h["X-Pola-Sig"] = Sign(deviceKey, Canonical(LabelReq, method, path, rawQuery, deviceId, ts, n, body));
            if (ownerKey != null) h["X-Pola-Owner-Sig"] = Sign(ownerKey, Canonical(LabelOwner, method, path, rawQuery, deviceId, ts, n, body));
            if (adminKey != null) h["X-Pola-Admin-Sig"] = Sign(adminKey, Canonical(LabelAdmin, method, path, rawQuery, deviceId, ts, n, body));
            if (grp) h["X-Pola-Auth"] = "grp";
            return h;
        }

        // ------------------------------------------------------------------ mailbox (§6.5)

        public sealed class RosterEntry
        {
            public string DeviceId = "", Name = "", Platform = "", Role = "member";

            public string Json()
            {
                return "{\"device_id\":" + JsonString(DeviceId) + ",\"name\":" + JsonString(Name) + ",\"platform\":" + JsonString(Platform) +
                       ",\"role\":" + JsonString(Role) + "}";
            }

            public static RosterEntry From(object v)
            {
                var o = v as Dictionary<string, object>;
                string id = StrOf(o, "device_id"), n = StrOf(o, "name"), p = StrOf(o, "platform"), r = StrOf(o, "role");
                if (o == null || !IsHex32(id) || n == null || p == null || r == null) return null;
                return new RosterEntry { DeviceId = id, Name = n, Platform = p, Role = r };
            }

            public RosterEntry Clone() { return new RosterEntry { DeviceId = DeviceId, Name = Name, Platform = Platform, Role = Role }; }
        }

        public static string RosterJson(IList<RosterEntry> r)
        {
            var parts = new string[r.Count];
            for (int i = 0; i < r.Count; i++) parts[i] = r[i].Json();
            return "[" + string.Join(",", parts) + "]";
        }

        public static List<RosterEntry> RosterFrom(object v)
        {
            var arr = v as List<object>;
            if (arr == null) return null;
            var o = new List<RosterEntry>();
            foreach (var x in arr)
            {
                var r = RosterEntry.From(x);
                if (r == null) return null;
                o.Add(r);
            }
            return o;
        }

        public sealed class MailboxMsg
        {
            public string Kind = "", RoomId = "", DeviceId = "";
            public uint KeyEpoch;
            public ulong RosterRev;
            public string Nonce = "", Ciphertext = "";

            public byte[] Aad { get { return MailboxAad(Kind, RoomId, DeviceId, KeyEpoch, RosterRev); } }

            public string Json()
            {
                return "{\"v\":3,\"kind\":" + JsonString(Kind) + ",\"room_id\":" + JsonString(RoomId) + ",\"device_id\":" + JsonString(DeviceId) +
                       ",\"key_epoch\":" + Dec((long)KeyEpoch) + ",\"roster_rev\":" + Dec(RosterRev) + ",\"nonce\":" + JsonString(Nonce) +
                       ",\"ciphertext\":" + JsonString(Ciphertext) + "}";
            }

            public static MailboxMsg From(object v)
            {
                var o = v as Dictionary<string, object>;
                if (o == null || Int(Get(o, "v")) != 3) return null;
                string k = StrOf(o, "kind"), room = StrOf(o, "room_id"), dev = StrOf(o, "device_id"), n = StrOf(o, "nonce"), ct = StrOf(o, "ciphertext");
                long? ep = Int(Get(o, "key_epoch")), rev = Int(Get(o, "roster_rev"));
                if ((k != "rekey" && k != "roster") || !IsHex32(room) || !IsHex32(dev) || ep == null || ep.Value < 1 || ep.Value > uint.MaxValue ||
                    rev == null || rev.Value < 1 || n == null || ct == null) return null;
                return new MailboxMsg { Kind = k, RoomId = room, DeviceId = dev, KeyEpoch = (uint)ep.Value, RosterRev = (ulong)rev.Value, Nonce = n, Ciphertext = ct };
            }

            public void Seal(byte[] wrapKey, byte[] nonce, byte[] plaintext)
            {
                Nonce = B64u(nonce);
                Ciphertext = B64u(GcmSeal(wrapKey, nonce, plaintext, Aad));
            }

            public byte[] Open(byte[] wrapKey)
            {
                byte[] n = B64uDecode(Nonce, 12), ct = B64uDecode(Ciphertext);
                if (n == null || ct == null) throw new V3Exception("format");
                return GcmOpen(wrapKey, n, ct, Aad);
            }
        }

        public static byte[] MailboxAad(string kind, string roomId, string deviceId, uint epoch, ulong rev)
        {
            return Lines("POLA3-MBOX", kind, roomId, deviceId, Dec((long)epoch), Dec(rev));
        }

        /// Exact §14 X2 / X5 layout.
        public static byte[] MailboxPlaintext(string kind, uint epoch, ulong rev, byte[] groupSecret, IList<RosterEntry> roster, string issuedBy, long ts)
        {
            string s = "{\"v\":3,\"kind\":" + JsonString(kind) + ",\"key_epoch\":" + Dec((long)epoch) + ",\"roster_rev\":" + Dec(rev) + ",";
            if (groupSecret != null) s += "\"group_secret\":" + JsonString(B64u(groupSecret)) + ",";
            s += "\"roster\":" + RosterJson(roster) + ",\"issued_by\":" + JsonString(issuedBy) + ",\"ts\":" + Dec(ts) + "}";
            return Utf8(s);
        }

        public sealed class MailboxPlain
        {
            public string Kind;
            public uint KeyEpoch;
            public ulong RosterRev;
            public byte[] GroupSecret;
            public List<RosterEntry> Roster;
        }

        /// §6.5 receiver checks: fields match the outer message, issued by the grant's
        /// owner, exactly one owner (== owner_device_id), self present, no owner_secret / registry.
        public static MailboxPlain CheckMailboxPlain(MailboxMsg m, byte[] plaintext, string ownerId, string selfId)
        {
            var o = ParseObject(plaintext);
            if (o == null || Has(o, "owner_secret") || Has(o, "registry") || Int(Get(o, "v")) != 3 || StrOf(o, "kind") != m.Kind) return null;
            if (Int(Get(o, "key_epoch")) != (long)m.KeyEpoch || Int(Get(o, "roster_rev")) != (long)m.RosterRev) return null;
            if (StrOf(o, "issued_by") != ownerId) return null;
            byte[] gs = null;
            if (m.Kind == "rekey")
            {
                gs = B64uDecode(StrOf(o, "group_secret"), 32);
                if (gs == null) return null;
            }
            else if (Has(o, "group_secret")) return null;
            var roster = RosterFrom(Get(o, "roster"));
            if (roster == null || !ValidRoster(roster, ownerId, selfId)) return null;
            return new MailboxPlain { Kind = m.Kind, KeyEpoch = m.KeyEpoch, RosterRev = m.RosterRev, GroupSecret = gs, Roster = roster };
        }

        public static bool ValidRoster(IList<RosterEntry> roster, string ownerId, string selfId)
        {
            int owners = 0;
            bool me = false;
            var seen = new HashSet<string>();
            foreach (var r in roster)
            {
                if (!seen.Add(r.DeviceId)) return false;
                if (r.Role == "owner") { owners++; if (r.DeviceId != ownerId) return false; }
                else if (r.Role != "member") return false;
                if (r.DeviceId == selfId) me = true;
            }
            return owners == 1 && me;
        }

        // ------------------------------------------------------------------ LAN (§9)

        public static byte[] LanHintAad(string roomId, uint epoch, string deviceId)
        {
            return Lines("POLA3-LANHINT", roomId, Dec((long)epoch), deviceId);
        }

        public static string SealLanHint(byte[] contentKey, string roomId, uint epoch, string deviceId, string lanUrl, byte[] nonce)
        {
            byte[] ct = GcmSeal(contentKey, nonce, Utf8(lanUrl), LanHintAad(roomId, epoch, deviceId));
            return B64u(nonce) + "." + B64u(ct);
        }

        public static string OpenLanHint(byte[] contentKey, string roomId, uint epoch, string deviceId, string hint)
        {
            if (hint == null || hint.Length > MaxLanHint) throw new V3Exception("format");
            string[] parts = hint.Split('.');
            if (parts.Length != 2) throw new V3Exception("format");
            byte[] n = B64uDecode(parts[0], 12), ct = B64uDecode(parts[1]);
            if (n == null || ct == null) throw new V3Exception("format");
            byte[] pt = GcmOpen(contentKey, n, ct, LanHintAad(roomId, epoch, deviceId));
            try { return new UTF8Encoding(false, true).GetString(pt); }
            catch (ArgumentException) { throw new V3Exception("format"); }
        }

        /// §9.3: n is the b64u ASCII as sent, not the decoded bytes.
        public static string LanHelloProof(byte[] groupMac, string roomId, string deviceId, string n)
        {
            return B64u(Hmac(groupMac, Lines("POLA3-LAN-HELLO", roomId, deviceId, n)));
        }

        public static string LeaveProof(byte[] wrapKey, string roomId, string deviceId, uint epoch)
        {
            return B64u(Hmac(wrapKey, Lines("POLA3-LEAVE", roomId, deviceId, Dec(epoch))));
        }

        public static string MdnsTag(byte[] groupMac, string roomId, long unix)
        {
            return B64u(Slice(Hmac(groupMac, Lines("POLA3-MDNS", roomId, Dec(unix / 86400))), 0, 8));
        }

        /// §9.2 address rules (the old relay sanitizeLanURL / lanHostOK, now client-side).
        public static string SanitizeLanUrl(string raw)
        {
            if (string.IsNullOrEmpty(raw) || raw.IndexOf('@') >= 0 || raw.IndexOf('?') >= 0 || raw.IndexOf('#') >= 0) return null;
            Uri u;
            if (!Uri.TryCreate(raw, UriKind.Absolute, out u)) return null;
            string scheme = u.Scheme.ToLowerInvariant();
            if (scheme != "http" && scheme != "https") return null;
            if (!string.IsNullOrEmpty(u.UserInfo)) return null;
            if (u.AbsolutePath != "/" && u.AbsolutePath.Length != 0) return null;
            string host = u.Host.ToLowerInvariant();
            if (host.Length == 0 || !LanHostOK(host)) return null;
            string h = host.IndexOf(':') >= 0 && !host.StartsWith("[", StringComparison.Ordinal) ? "[" + host + "]" : host;
            string o = scheme + "://" + h;
            if (!u.IsDefaultPort) o += ":" + u.Port.ToString(CultureInfo.InvariantCulture);
            else
            {
                // keep an explicit default port only when it was written
                int ci = raw.IndexOf("://", StringComparison.Ordinal);
                string auth = ci >= 0 ? raw.Substring(ci + 3).TrimEnd('/') : "";
                if (auth.EndsWith(":" + u.Port.ToString(CultureInfo.InvariantCulture), StringComparison.Ordinal))
                    o += ":" + u.Port.ToString(CultureInfo.InvariantCulture);
            }
            return o;
        }

        public static bool LanHostOK(string host)
        {
            if (string.IsNullOrEmpty(host)) return false;
            host = host.ToLowerInvariant();
            if (host.EndsWith(".local", StringComparison.Ordinal) || host.EndsWith(".ts.net", StringComparison.Ordinal)) return true;
            string[] parts = host.Split('.');
            if (parts.Length == 4)
            {
                var p = new int[4];
                bool allNum = true;
                for (int i = 0; i < 4; i++)
                {
                    if (parts[i].Length == 0 || parts[i].Length > 3 || !int.TryParse(parts[i], NumberStyles.None, CultureInfo.InvariantCulture, out p[i]) || p[i] > 255)
                    { allNum = false; break; }
                }
                if (allNum)
                    return p[0] == 10 || (p[0] == 172 && p[1] >= 16 && p[1] <= 31) || (p[0] == 192 && p[1] == 168)
                           || (p[0] == 100 && p[1] >= 64 && p[1] <= 127) || (p[0] == 169 && p[1] == 254);
            }
            string h = host.Trim('[', ']');
            if (h.IndexOf(':') >= 0)
            {
                string first = h.Split(':')[0];
                ushort v;
                if (first.Length == 0 || !ushort.TryParse(first, NumberStyles.AllowHexSpecifier, CultureInfo.InvariantCulture, out v)) return false;
                return (v & 0xffc0) == 0xfe80 || (v & 0xfe00) == 0xfc00;
            }
            return false;
        }

        // ------------------------------------------------------------------ pairing (§7)

        public static byte[] PairCommit(byte[] ej, byte[] nj) { return Sha256(Concat(Utf8("POLA3-COMMIT"), Lp(ej), Lp(nj))); }

        public static byte[] Transcript(byte[] sid, byte[] eh, byte[] nh, byte[] ej, byte[] nj, string name, string platform, string mode)
        {
            return Sha256(Concat(Utf8("POLA3-PAIR"), Lp(sid), Lp(eh), Lp(nh), Lp(ej), Lp(nj), Lp(Utf8(name)), Lp(Utf8(platform)), Lp(Utf8(mode))));
        }

        /// k_seal ‖ k_confirm = HKDF(salt=TH, IKM = dh ‖ S, "polaclip/v3/pair/keys", 64).
        public static void PairKeys(byte[] th, byte[] dh, byte[] s, out byte[] kSeal, out byte[] kConfirm)
        {
            byte[] okm = HkdfExpand(HkdfExtract(th, Concat(dh, s ?? new byte[0])), Utf8("polaclip/v3/pair/keys"), 64);
            kSeal = Slice(okm, 0, 32);
            kConfirm = Slice(okm, 32, 32);
        }

        public static byte[] ProofJ(byte[] kConfirm, byte[] th) { return Hmac(kConfirm, Utf8("POLA3-J"), th); }
        public static byte[] ProofH(byte[] kConfirm, byte[] th) { return Hmac(kConfirm, Utf8("POLA3-H"), th); }

        public static string Sas(byte[] th, byte[] dh)
        {
            byte[] b = HkdfExpand(HkdfExtract(th, dh), Utf8("polaclip/v3/pair/sas6"), 8);
            ulong v = 0;
            for (int i = 0; i < 8; i++) v = (v << 8) | b[i];
            return (v % 1000000UL).ToString("D6", CultureInfo.InvariantCulture);
        }

        /// "806394" → "806 394".
        public static string FormatSas(string s) { return s != null && s.Length == 6 ? s.Substring(0, 3) + " " + s.Substring(3) : s; }

        /// Input ignores spaces; null unless exactly 6 ASCII digits remain.
        public static string NormalizeSas(string s)
        {
            if (s == null) return null;
            var sb = new StringBuilder();
            foreach (char c in s)
            {
                if (char.IsWhiteSpace(c)) continue;
                if (c < '0' || c > '9') return null;
                sb.Append(c);
            }
            return sb.Length == 6 ? sb.ToString() : null;
        }

        public static byte[] SlotToken(byte[] inviteToken) { return Hmac(inviteToken, Utf8("POLA3-SLOT-TOKEN")); }
        public static string SlotTokenHash(byte[] slot) { return B64u(Sha256(slot)); }

        public static byte[] GrantAad(byte[] th) { return Concat(Utf8("POLA3-GRANT"), th); }
        public static byte[] SealGrant(byte[] kSeal, byte[] th, byte[] nonce, byte[] grant) { return GcmSeal(kSeal, nonce, grant, GrantAad(th)); }
        public static byte[] OpenGrant(byte[] kSeal, byte[] th, byte[] nonce, byte[] sealedBox) { return GcmOpen(kSeal, nonce, sealedBox, GrantAad(th)); }

        // ------------------------------------------------------------------ grant (§7.4)

        public sealed class Grant
        {
            public string RoomId = "", Relay = "", Hub = "", DeviceId = "", OwnerDeviceId = "";
            public byte[] DeviceSecret, GroupSecret;
            public uint KeyEpoch;
            public ulong RosterRev;
            public List<RosterEntry> Roster = new List<RosterEntry>();
            public long IssuedAt;

            public byte[] Json()
            {
                return Utf8("{\"v\":3,\"room_id\":" + JsonString(RoomId) + ",\"relay\":" + JsonString(Relay) + ",\"hub\":" + JsonString(Hub) +
                            ",\"device_id\":" + JsonString(DeviceId) + ",\"device_secret\":" + JsonString(B64u(DeviceSecret)) +
                            ",\"key_epoch\":" + Dec((long)KeyEpoch) + ",\"roster_rev\":" + Dec(RosterRev) + ",\"group_secret\":" + JsonString(B64u(GroupSecret)) +
                            ",\"roster\":" + RosterJson(Roster) + ",\"owner_device_id\":" + JsonString(OwnerDeviceId) + ",\"issued_at\":" + Dec(IssuedAt) + "}");
            }

            /// Rejects grants carrying owner_secret, registry or role (N1).
            public static Grant Parse(byte[] d)
            {
                var o = ParseObject(d);
                if (o == null || Has(o, "owner_secret") || Has(o, "registry") || Has(o, "role") || Int(Get(o, "v")) != 3) return null;
                string room = StrOf(o, "room_id"), relay = StrOf(o, "relay"), hub = StrOf(o, "hub"), dev = StrOf(o, "device_id"), owner = StrOf(o, "owner_device_id");
                byte[] ds = B64uDecode(StrOf(o, "device_secret"), 32), gs = B64uDecode(StrOf(o, "group_secret"), 32);
                long? ep = Int(Get(o, "key_epoch")), rev = Int(Get(o, "roster_rev")), issued = Int(Get(o, "issued_at"));
                if (!IsHex32(room) || relay == null || hub == null || !IsHex32(dev) || ds == null || gs == null || !IsHex32(owner)) return null;
                if (ep == null || ep.Value < 1 || ep.Value > uint.MaxValue || rev == null || rev.Value < 1 || issued == null) return null;
                var roster = RosterFrom(Get(o, "roster"));
                if (roster == null || !ValidRoster(roster, owner, dev)) return null;
                RosterEntry self = null;
                foreach (var r in roster) if (r.DeviceId == dev) self = r;
                if (self == null || self.Role != "member") return null;
                if (relay.Length != 0 && NormalizeBase(relay) == null) return null;
                if (hub.Length != 0 && NormalizeBase(hub) == null) return null;
                return new Grant
                {
                    RoomId = room, Relay = relay, Hub = hub, DeviceId = dev, DeviceSecret = ds, KeyEpoch = (uint)ep.Value,
                    RosterRev = (ulong)rev.Value, GroupSecret = gs, Roster = roster, OwnerDeviceId = owner, IssuedAt = issued.Value
                };
            }
        }

        // ------------------------------------------------------------------ service base URLs (§5.1)

        /// http(s)://host[:port][/prefix], no userinfo / query / fragment, no trailing slash. null if invalid.
        public static string NormalizeBase(string raw)
        {
            if (raw == null) return null;
            string s = raw.Trim().TrimEnd('/');
            if (s.Length == 0 || s.IndexOf('?') >= 0 || s.IndexOf('#') >= 0 || s.IndexOf(' ') >= 0) return null;
            int ci = s.IndexOf("://", StringComparison.Ordinal);
            if (ci <= 0) return null;
            string scheme = s.Substring(0, ci).ToLowerInvariant();
            if (scheme != "http" && scheme != "https") return null;
            string rest = s.Substring(ci + 3);
            int slash = rest.IndexOf('/');
            string authority = slash >= 0 ? rest.Substring(0, slash) : rest;
            if (authority.Length == 0 || authority.IndexOf('@') >= 0) return null;
            Uri u;
            if (!Uri.TryCreate(s, UriKind.Absolute, out u) || string.IsNullOrEmpty(u.Host)) return null;
            return s;
        }

        public static string HostOf(string baseUrl)
        {
            Uri u;
            return Uri.TryCreate(baseUrl ?? "", UriKind.Absolute, out u) ? u.Host.ToLowerInvariant() : "";
        }

        public static bool IsLoopbackHost(string h)
        {
            if (h == null) return false;
            h = h.ToLowerInvariant();
            return h == "127.0.0.1" || h == "localhost" || h == "::1" || h == "[::1]";
        }

        // ------------------------------------------------------------------ pairing URI (§8.1)

        public sealed class PairUri
        {
            public string Via = "lan";   // "lan" | "relay"
            public string Hub = "", Relay = "", Room = "";
            public byte[] Sid, InviteToken;
            public long Exp;
            public string Name = "";

            static string Pct(string s) { return Uri.EscapeDataString(s ?? ""); }

            public override string ToString()
            {
                string q = "via=" + Via;
                if (Via == "lan") q += "&hub=" + Pct(Hub);
                else q += "&relay=" + Pct(Relay) + "&room=" + Room;
                q += "&sid=" + B64u(Sid) + "&it=" + B64u(InviteToken) + "&exp=" + Dec(Exp) + "&n=" + Pct(Name);
                return "polaclip://v3/pair?" + q;
            }

            /// Strict parser: exact parameter set, no duplicates, ≤ 512 chars, '+' is
            /// never turned into a space; relay MUST be https (loopback http only for tests).
            public static PairUri Parse(string raw)
            {
                if (raw == null) return null;
                string s = raw.Trim();
                int qi = s.IndexOf('?');
                if (s.Length > 512 || qi < 0) return null;
                string head = s.Substring(0, qi);
                if (!head.StartsWith("polaclip://", StringComparison.OrdinalIgnoreCase) || head.Substring("polaclip://".Length) != "v3/pair") return null;
                var ps = new Dictionary<string, string>(StringComparer.Ordinal);
                foreach (string pair in s.Substring(qi + 1).Split('&'))
                {
                    int eq = pair.IndexOf('=');
                    if (eq < 0) return null;
                    string k = pair.Substring(0, eq), v;
                    try { v = Uri.UnescapeDataString(pair.Substring(eq + 1)); }
                    catch (Exception) { return null; }
                    if (ps.ContainsKey(k)) return null;
                    ps[k] = v;
                }
                string via, sidS, itS, expS, n;
                if (!ps.TryGetValue("via", out via) || (via != "lan" && via != "relay")) return null;
                if (!ps.TryGetValue("sid", out sidS) || !ps.TryGetValue("it", out itS) || !ps.TryGetValue("exp", out expS) || !ps.TryGetValue("n", out n)) return null;
                byte[] sid = B64uDecode(sidS, 16), it = B64uDecode(itS, 32);
                long exp;
                if (sid == null || it == null || !long.TryParse(expS, NumberStyles.None, CultureInfo.InvariantCulture, out exp) || Dec(exp) != expS || exp <= 0) return null;
                if (Encoding.UTF8.GetByteCount(n) > 64) return null;
                var u = new PairUri { Via = via, Sid = sid, InviteToken = it, Exp = exp, Name = n };
                if (via == "lan")
                {
                    if (ps.Count != 6 || !ps.ContainsKey("hub")) return null;
                    string norm = NormalizeBase(ps["hub"]);
                    if (norm == null) return null;
                    Uri hu = new Uri(norm);
                    if (hu.AbsolutePath != "/" && hu.AbsolutePath.Length != 0) return null;
                    string host = hu.Host.ToLowerInvariant();
                    if (!LanHostOK(host) && !IsLoopbackHost(host)) return null;
                    u.Hub = norm;
                }
                else
                {
                    if (ps.Count != 7 || !ps.ContainsKey("relay") || !ps.ContainsKey("room")) return null;
                    string norm = NormalizeBase(ps["relay"]);
                    if (norm == null || !IsHex32(ps["room"])) return null;
                    Uri ru = new Uri(norm);
                    if (ru.Scheme.ToLowerInvariant() != "https" && !IsLoopbackHost(ru.Host)) return null;
                    u.Relay = norm;
                    u.Room = ps["room"];
                }
                return u;
            }

            /// v2 / v2.1 / rc1 shapes that must be rejected with 「该配对码来自旧版本」.
            public static bool IsLegacy(string raw)
            {
                string s = (raw ?? "").Trim().ToLowerInvariant();
                if (s.StartsWith("polaclip://v3/", StringComparison.Ordinal)) return false;
                return s.StartsWith("polaclip://", StringComparison.Ordinal) || s.StartsWith("clipsync://", StringComparison.Ordinal);
            }
        }
    }

    // ====================================================================== P-256 ECDH (§7.2, §13)

    /// One P-256 key agreement key. Output of DeriveDh is dh = SHA-256(Z).
    /// .NET 4.8: ECDiffieHellmanCng with KeyDerivationFunction = Hash,
    /// HashAlgorithm = SHA-256, no prepend / append (CNG cannot export raw Z).
    /// Public keys travel as SEC1 uncompressed 0x04 ‖ X ‖ Y and are converted
    /// to / from the CNG ECCPUBLICBLOB ("ECK1", magic 0x314B4345, cbKey 32).
    sealed class V3EcdhKey : IDisposable
    {
        public const uint EccPublicP256Magic = 0x314B4345;   // BCRYPT_ECDH_PUBLIC_P256_MAGIC "ECK1"
        public const uint EccPrivateP256Magic = 0x324B4345;  // BCRYPT_ECDH_PRIVATE_P256_MAGIC "ECK2"

#if NET8_0_OR_GREATER
        readonly ECDiffieHellman ecdh;
        V3EcdhKey(ECDiffieHellman e) { ecdh = e; }

        public static V3EcdhKey Create() { return new V3EcdhKey(ECDiffieHellman.Create(ECCurve.NamedCurves.nistP256)); }

        /// Test vectors only: imports a fixed private scalar d with its public point.
        public static V3EcdhKey FromPrivate(byte[] d, byte[] publicKey65)
        {
            if (d == null || d.Length != 32 || publicKey65 == null || publicKey65.Length != 65 || publicKey65[0] != 4) throw new V3Exception("format");
            var p = new ECParameters
            {
                Curve = ECCurve.NamedCurves.nistP256, D = d,
                Q = new ECPoint { X = V3.Slice(publicKey65, 1, 32), Y = V3.Slice(publicKey65, 33, 32) }
            };
            return new V3EcdhKey(ECDiffieHellman.Create(p));
        }

        public byte[] PublicKey
        {
            get
            {
                var q = ecdh.ExportParameters(false).Q;
                return V3.Concat(new byte[] { 4 }, Pad32(q.X), Pad32(q.Y));
            }
        }

        public byte[] DeriveDh(byte[] peer65)
        {
            if (peer65 == null || peer65.Length != 65 || peer65[0] != 4) throw new V3Exception("format");
            try
            {
                var p = new ECParameters { Curve = ECCurve.NamedCurves.nistP256, Q = new ECPoint { X = V3.Slice(peer65, 1, 32), Y = V3.Slice(peer65, 33, 32) } };
                using (var peer = ECDiffieHellman.Create(p))
                    return ecdh.DeriveKeyFromHash(peer.PublicKey, HashAlgorithmName.SHA256);
            }
            catch (CryptographicException) { throw new V3Exception("format"); }
        }

        public void Dispose() { ecdh.Dispose(); }
#else
        readonly ECDiffieHellmanCng ecdh;

        V3EcdhKey(CngKey key)
        {
            ecdh = new ECDiffieHellmanCng(key);
            ecdh.KeyDerivationFunction = ECDiffieHellmanKeyDerivationFunction.Hash;
            ecdh.HashAlgorithm = CngAlgorithm.Sha256;
            ecdh.SecretPrepend = null;
            ecdh.SecretAppend = null;
        }

        public static V3EcdhKey Create()
        {
            return new V3EcdhKey(CngKey.Create(CngAlgorithm.ECDiffieHellmanP256));
        }

        /// Test vectors only: imports a fixed private scalar d (ECCPRIVATEBLOB "ECK2").
        public static V3EcdhKey FromPrivate(byte[] d, byte[] publicKey65)
        {
            if (d == null || d.Length != 32 || publicKey65 == null || publicKey65.Length != 65 || publicKey65[0] != 4) throw new V3Exception("format");
            byte[] blob = V3.Concat(LeU32(EccPrivateP256Magic), LeU32(32), V3.Slice(publicKey65, 1, 64), d);
            return new V3EcdhKey(CngKey.Import(blob, CngKeyBlobFormat.EccPrivateBlob));
        }

        public byte[] PublicKey
        {
            get
            {
                byte[] blob = ecdh.PublicKey.ToByteArray();   // ECCPUBLICBLOB: magic ‖ cbKey ‖ X ‖ Y
                if (blob.Length != 8 + 64) throw new V3Exception("format");
                return V3.Concat(new byte[] { 4 }, V3.Slice(blob, 8, 64));
            }
        }

        public byte[] DeriveDh(byte[] peer65)
        {
            if (peer65 == null || peer65.Length != 65 || peer65[0] != 4) throw new V3Exception("format");
            byte[] blob = V3.Concat(LeU32(EccPublicP256Magic), LeU32(32), V3.Slice(peer65, 1, 64));
            try
            {
                // CNG validates that the imported point lies on P-256.
                using (var peer = ECDiffieHellmanCngPublicKey.FromByteArray(blob, CngKeyBlobFormat.EccPublicBlob))
                    return ecdh.DeriveKeyMaterial(peer);
            }
            catch (CryptographicException) { throw new V3Exception("format"); }
        }

        public void Dispose() { ecdh.Dispose(); }
#endif

        static byte[] LeU32(uint v) { return new[] { (byte)v, (byte)(v >> 8), (byte)(v >> 16), (byte)(v >> 24) }; }

        static byte[] Pad32(byte[] b)
        {
            if (b.Length == 32) return b;
            var o = new byte[32];
            Buffer.BlockCopy(b, 0, o, 32 - b.Length, b.Length);
            return o;
        }

        /// SEC1 public blob ↔ CNG ECCPUBLICBLOB conversion (exposed for tests).
        public static byte[] ToEccPublicBlob(byte[] peer65)
        {
            return V3.Concat(LeU32(EccPublicP256Magic), LeU32(32), V3.Slice(peer65, 1, 64));
        }
    }

#if !NET8_0_OR_GREATER
    /// Native Windows CNG bcrypt.dll AES-256-GCM with arbitrary AAD
    /// (pbAuthData / cbAuthData). .NET Framework 4.8 has no AesGcm class.
    static class CngGcm
    {
        const string BCRYPT_AES_ALGORITHM = "AES";
        const string BCRYPT_CHAINING_MODE = "ChainingMode";
        const string BCRYPT_CHAIN_MODE_GCM = "ChainingModeGCM";
        const int BCRYPT_AUTHENTICATED_CIPHER_MODE_INFO_VERSION = 1;
        const uint STATUS_AUTH_TAG_MISMATCH = 0xC000A002u;

        [StructLayout(LayoutKind.Sequential)]
        struct BCRYPT_AUTHENTICATED_CIPHER_MODE_INFO
        {
            public int cbSize;
            public int dwInfoVersion;
            public IntPtr pbNonce;
            public int cbNonce;
            public IntPtr pbAuthData;
            public int cbAuthData;
            public IntPtr pbTag;
            public int cbTag;
            public IntPtr pbMacContext;
            public int cbMacContext;
            public int cbAAD;
            public long cbData;
            public int dwFlags;
        }

        [DllImport("bcrypt.dll", CharSet = CharSet.Unicode)]
        static extern uint BCryptOpenAlgorithmProvider(out IntPtr phAlgorithm, string pszAlgId, string pszImplementation, uint dwFlags);

        [DllImport("bcrypt.dll")]
        static extern uint BCryptCloseAlgorithmProvider(IntPtr hAlgorithm, uint dwFlags);

        [DllImport("bcrypt.dll", CharSet = CharSet.Unicode)]
        static extern uint BCryptSetProperty(IntPtr hObject, string pszProperty, byte[] pbInput, int cbInput, uint dwFlags);

        [DllImport("bcrypt.dll")]
        static extern uint BCryptGenerateSymmetricKey(IntPtr hAlgorithm, out IntPtr phKey, IntPtr pbKeyObject, int cbKeyObject, byte[] pbSecret, int cbSecret, uint dwFlags);

        [DllImport("bcrypt.dll")]
        static extern uint BCryptDestroyKey(IntPtr hKey);

        [DllImport("bcrypt.dll")]
        static extern uint BCryptEncrypt(IntPtr hKey, byte[] pbInput, int cbInput, ref BCRYPT_AUTHENTICATED_CIPHER_MODE_INFO pPaddingInfo,
            byte[] pbIV, int cbIV, byte[] pbOutput, int cbOutput, out int pcbResult, uint dwFlags);

        [DllImport("bcrypt.dll")]
        static extern uint BCryptDecrypt(IntPtr hKey, byte[] pbInput, int cbInput, ref BCRYPT_AUTHENTICATED_CIPHER_MODE_INFO pPaddingInfo,
            byte[] pbIV, int cbIV, byte[] pbOutput, int cbOutput, out int pcbResult, uint dwFlags);

        static string Hex8(uint st) { return "0x" + st.ToString("X8", CultureInfo.InvariantCulture); }

        static void OpenKey(byte[] key, out IntPtr hAlg, out IntPtr hKey)
        {
            hAlg = IntPtr.Zero;
            hKey = IntPtr.Zero;
            uint st = BCryptOpenAlgorithmProvider(out hAlg, BCRYPT_AES_ALGORITHM, null, 0);
            if (st != 0) throw new CryptographicException("BCryptOpenAlgorithmProvider failed: " + Hex8(st));
            try
            {
                byte[] mode = Encoding.Unicode.GetBytes(BCRYPT_CHAIN_MODE_GCM + "\0");
                st = BCryptSetProperty(hAlg, BCRYPT_CHAINING_MODE, mode, mode.Length, 0);
                if (st != 0) throw new CryptographicException("BCryptSetProperty(GCM) failed: " + Hex8(st));
                st = BCryptGenerateSymmetricKey(hAlg, out hKey, IntPtr.Zero, 0, key, key.Length, 0);
                if (st != 0) throw new CryptographicException("BCryptGenerateSymmetricKey failed: " + Hex8(st));
            }
            catch
            {
                if (hKey != IntPtr.Zero) BCryptDestroyKey(hKey);
                if (hAlg != IntPtr.Zero) BCryptCloseAlgorithmProvider(hAlg, 0);
                throw;
            }
        }

        static IntPtr Alloc(byte[] src, int len)
        {
            if (len == 0) return IntPtr.Zero;
            IntPtr p = Marshal.AllocHGlobal(len);
            if (src != null) Marshal.Copy(src, 0, p, len);
            else for (int i = 0; i < len; i++) Marshal.WriteByte(p, i, 0);
            return p;
        }

        static void Free(IntPtr p, int len)
        {
            if (p == IntPtr.Zero) return;
            for (int i = 0; i < len; i++) Marshal.WriteByte(p, i, 0);
            Marshal.FreeHGlobal(p);
        }

        static BCRYPT_AUTHENTICATED_CIPHER_MODE_INFO Info(IntPtr nonce, int cbNonce, IntPtr aad, int cbAad, IntPtr tag)
        {
            var info = new BCRYPT_AUTHENTICATED_CIPHER_MODE_INFO();
            info.cbSize = Marshal.SizeOf(typeof(BCRYPT_AUTHENTICATED_CIPHER_MODE_INFO));
            info.dwInfoVersion = BCRYPT_AUTHENTICATED_CIPHER_MODE_INFO_VERSION;
            info.pbNonce = nonce;
            info.cbNonce = cbNonce;
            info.pbAuthData = aad;
            info.cbAuthData = cbAad;
            info.pbTag = tag;
            info.cbTag = V3.TagBytes;
            return info;
        }

        public static byte[] Encrypt(byte[] key, byte[] nonce, byte[] plaintext, byte[] aad)
        {
            IntPtr hAlg = IntPtr.Zero, hKey = IntPtr.Zero, pNonce = IntPtr.Zero, pTag = IntPtr.Zero, pAad = IntPtr.Zero;
            try
            {
                OpenKey(key, out hAlg, out hKey);
                pNonce = Alloc(nonce, nonce.Length);
                pTag = Alloc(null, V3.TagBytes);
                pAad = Alloc(aad, aad.Length);
                var info = Info(pNonce, nonce.Length, pAad, aad.Length, pTag);
                byte[] ct = new byte[plaintext.Length];
                int written;
                uint st = BCryptEncrypt(hKey, plaintext, plaintext.Length, ref info, null, 0, ct, ct.Length, out written, 0);
                if (st != 0) throw new CryptographicException("BCryptEncrypt failed: " + Hex8(st));
                byte[] o = new byte[written + V3.TagBytes];
                if (written > 0) Buffer.BlockCopy(ct, 0, o, 0, written);
                Marshal.Copy(pTag, o, written, V3.TagBytes);
                return o;
            }
            finally
            {
                Free(pTag, V3.TagBytes);
                Free(pNonce, nonce.Length);
                Free(pAad, aad.Length);
                if (hKey != IntPtr.Zero) BCryptDestroyKey(hKey);
                if (hAlg != IntPtr.Zero) BCryptCloseAlgorithmProvider(hAlg, 0);
            }
        }

        public static byte[] Decrypt(byte[] key, byte[] nonce, byte[] sealedBox, byte[] aad)
        {
            IntPtr hAlg = IntPtr.Zero, hKey = IntPtr.Zero, pNonce = IntPtr.Zero, pTag = IntPtr.Zero, pAad = IntPtr.Zero;
            try
            {
                OpenKey(key, out hAlg, out hKey);
                int ctLen = sealedBox.Length - V3.TagBytes;
                byte[] ct = V3.Slice(sealedBox, 0, ctLen);
                pNonce = Alloc(nonce, nonce.Length);
                pTag = Alloc(V3.Slice(sealedBox, ctLen, V3.TagBytes), V3.TagBytes);
                pAad = Alloc(aad, aad.Length);
                var info = Info(pNonce, nonce.Length, pAad, aad.Length, pTag);
                byte[] pt = new byte[ctLen];
                int written;
                uint st = BCryptDecrypt(hKey, ct, ct.Length, ref info, null, 0, pt, pt.Length, out written, 0);
                if (st == STATUS_AUTH_TAG_MISMATCH) throw new CryptographicException("Authentication tag mismatch");
                if (st != 0) throw new CryptographicException("BCryptDecrypt failed: " + Hex8(st));
                return written == pt.Length ? pt : V3.Slice(pt, 0, written);
            }
            finally
            {
                Free(pTag, V3.TagBytes);
                Free(pNonce, nonce.Length);
                Free(pAad, aad.Length);
                if (hKey != IntPtr.Zero) BCryptDestroyKey(hKey);
                if (hAlg != IntPtr.Zero) BCryptCloseAlgorithmProvider(hAlg, 0);
            }
        }
    }
#endif

    // ====================================================================== minimal strict JSON (both runtimes)

    /// RFC 8259 parser: objects → Dictionary&lt;string, object&gt; (duplicate keys
    /// rejected), arrays → List&lt;object&gt;, integers → long, other numbers →
    /// double, true/false → bool, null → null. Returns null on any error.
    static class MiniJson
    {
        sealed class Fail : Exception { }

        public static object Parse(string s)
        {
            if (s == null) return null;
            int i = 0;
            try
            {
                Ws(s, ref i);
                object v = Value(s, ref i, 0);
                Ws(s, ref i);
                return i == s.Length ? v : null;
            }
            catch (Fail) { return null; }
        }

        static void Ws(string s, ref int i)
        {
            while (i < s.Length && (s[i] == ' ' || s[i] == '\t' || s[i] == '\n' || s[i] == '\r')) i++;
        }

        static object Value(string s, ref int i, int depth)
        {
            if (depth > 64 || i >= s.Length) throw new Fail();
            char c = s[i];
            if (c == '{') return Obj(s, ref i, depth);
            if (c == '[') return Arr(s, ref i, depth);
            if (c == '"') return Str(s, ref i);
            if (c == 't') { Lit(s, ref i, "true"); return true; }
            if (c == 'f') { Lit(s, ref i, "false"); return false; }
            if (c == 'n') { Lit(s, ref i, "null"); return null; }
            return Num(s, ref i);
        }

        static void Lit(string s, ref int i, string lit)
        {
            if (string.CompareOrdinal(s, i, lit, 0, lit.Length) != 0) throw new Fail();
            i += lit.Length;
        }

        static Dictionary<string, object> Obj(string s, ref int i, int depth)
        {
            var o = new Dictionary<string, object>(StringComparer.Ordinal);
            i++;
            Ws(s, ref i);
            if (i < s.Length && s[i] == '}') { i++; return o; }
            while (true)
            {
                Ws(s, ref i);
                if (i >= s.Length || s[i] != '"') throw new Fail();
                string k = Str(s, ref i);
                Ws(s, ref i);
                if (i >= s.Length || s[i] != ':') throw new Fail();
                i++;
                Ws(s, ref i);
                object v = Value(s, ref i, depth + 1);
                if (o.ContainsKey(k)) throw new Fail();
                o[k] = v;
                Ws(s, ref i);
                if (i >= s.Length) throw new Fail();
                if (s[i] == ',') { i++; continue; }
                if (s[i] == '}') { i++; return o; }
                throw new Fail();
            }
        }

        static List<object> Arr(string s, ref int i, int depth)
        {
            var a = new List<object>();
            i++;
            Ws(s, ref i);
            if (i < s.Length && s[i] == ']') { i++; return a; }
            while (true)
            {
                Ws(s, ref i);
                a.Add(Value(s, ref i, depth + 1));
                Ws(s, ref i);
                if (i >= s.Length) throw new Fail();
                if (s[i] == ',') { i++; continue; }
                if (s[i] == ']') { i++; return a; }
                throw new Fail();
            }
        }

        static string Str(string s, ref int i)
        {
            i++;
            var sb = new StringBuilder();
            while (true)
            {
                if (i >= s.Length) throw new Fail();
                char c = s[i++];
                if (c == '"') return sb.ToString();
                if (c < 0x20) throw new Fail();
                if (c != '\\') { sb.Append(c); continue; }
                if (i >= s.Length) throw new Fail();
                char e = s[i++];
                switch (e)
                {
                    case '"': sb.Append('"'); break;
                    case '\\': sb.Append('\\'); break;
                    case '/': sb.Append('/'); break;
                    case 'b': sb.Append('\b'); break;
                    case 'f': sb.Append('\f'); break;
                    case 'n': sb.Append('\n'); break;
                    case 'r': sb.Append('\r'); break;
                    case 't': sb.Append('\t'); break;
                    case 'u':
                        if (i + 4 > s.Length) throw new Fail();
                        int cp;
                        if (!int.TryParse(s.Substring(i, 4), NumberStyles.AllowHexSpecifier, CultureInfo.InvariantCulture, out cp)) throw new Fail();
                        sb.Append((char)cp);
                        i += 4;
                        break;
                    default: throw new Fail();
                }
            }
        }

        static object Num(string s, ref int i)
        {
            int st = i;
            if (i < s.Length && s[i] == '-') i++;
            if (i >= s.Length || s[i] < '0' || s[i] > '9') throw new Fail();
            if (s[i] == '0') i++;
            else while (i < s.Length && s[i] >= '0' && s[i] <= '9') i++;
            bool frac = false;
            if (i < s.Length && s[i] == '.')
            {
                frac = true;
                i++;
                int d = i;
                while (i < s.Length && s[i] >= '0' && s[i] <= '9') i++;
                if (i == d) throw new Fail();
            }
            if (i < s.Length && (s[i] == 'e' || s[i] == 'E'))
            {
                frac = true;
                i++;
                if (i < s.Length && (s[i] == '+' || s[i] == '-')) i++;
                int d = i;
                while (i < s.Length && s[i] >= '0' && s[i] <= '9') i++;
                if (i == d) throw new Fail();
            }
            string t = s.Substring(st, i - st);
            long l;
            if (!frac && long.TryParse(t, NumberStyles.AllowLeadingSign, CultureInfo.InvariantCulture, out l)) return l;
            double dv;
            if (!double.TryParse(t, NumberStyles.Float, CultureInfo.InvariantCulture, out dv)) throw new Fail();
            return dv;
        }
    }

    // ====================================================================== receiver state (§4.4, §4.6-4, §5.3)

    /// 64-bit sliding replay window per (sender, instance); 8 instances per sender (LRU).
    sealed class V3ReplayGuard
    {
        sealed class Win { public string Instance; public ulong Top; public ulong Bits; }
        readonly Dictionary<string, List<Win>> windows = new Dictionary<string, List<Win>>(StringComparer.Ordinal);
        readonly object gate = new object();

        /// True (and records it) when seq is fresh.
        public bool Accept(string sender, string instance, ulong seq)
        {
            lock (gate)
            {
                List<Win> list;
                if (!windows.TryGetValue(sender, out list)) { list = new List<Win>(); windows[sender] = list; }
                Win w = null;
                for (int i = 0; i < list.Count; i++)
                    if (list[i].Instance == instance) { w = list[i]; list.RemoveAt(i); break; }
                if (w == null) w = new Win { Instance = instance };
                list.Add(w);
                while (list.Count > 8) list.RemoveAt(0);
                if (seq > w.Top)
                {
                    ulong shift = seq - w.Top;
                    w.Bits = shift >= 64 ? 1UL : (w.Bits << (int)shift) | 1UL;
                    w.Top = seq;
                    return true;
                }
                ulong back = w.Top - seq;
                if (back >= 64) return false;
                ulong mask = 1UL << (int)back;
                if ((w.Bits & mask) != 0) return false;
                w.Bits |= mask;
                return true;
            }
        }
    }

    /// Consecutive (kind, sha256) content dedup: suppresses an identical
    /// back-to-back delivery within 15 s (§4.4) while allowing A -> B -> A
    /// and intentional re-copies after 15 s to reach this device live.
    sealed class V3ContentDedup
    {
        public const double WindowSeconds = 15.0;
        string lastKey;
        DateTime lastAt = DateTime.MinValue;
        readonly object gate = new object();
        public Func<DateTime> Now = () => DateTime.UtcNow;

        public bool Seen(string kind, string sha256)
        {
            lock (gate)
            {
                DateTime now = Now();
                string k = (kind == "otp" ? "otp:" : kind == "image" ? "image:" : "text:") + sha256;
                if (lastKey == k && lastAt != DateTime.MinValue && (now - lastAt).TotalSeconds <= WindowSeconds)
                {
                    return true;
                }
                lastKey = k;
                lastAt = now;
                return false;
            }
        }
    }

    /// §5.3 server clock offset: now_corr = local_now + offset.
    sealed class V3Clock
    {
        /// Server timestamps are advisory: clamp the learned offset so a rogue /
        /// buggy server_ts cannot push the corrected clock (and therefore every
        /// signed request) arbitrarily far.
        public const long MaxOffsetSeconds = 86400;
        long offset;
        public long Offset { get { return System.Threading.Interlocked.Read(ref offset); } }

        public static long UnixNow() { return (long)Math.Floor((DateTime.UtcNow - new DateTime(1970, 1, 1, 0, 0, 0, DateTimeKind.Utc)).TotalSeconds); }

        public long Now() { return UnixNow() + Offset; }

        public void Update(long serverTs, DateTime sentUtc, DateTime receivedUtc)
        {
            var epoch = new DateTime(1970, 1, 1, 0, 0, 0, DateTimeKind.Utc);
            double mid = ((sentUtc - epoch).TotalSeconds + (receivedUtc - epoch).TotalSeconds) / 2.0;
            long o = serverTs - (long)Math.Round(mid);
            if (o > MaxOffsetSeconds) o = MaxOffsetSeconds;
            if (o < -MaxOffsetSeconds) o = -MaxOffsetSeconds;
            System.Threading.Interlocked.Exchange(ref offset, o);
        }
    }
}

namespace PolaClip
{
    /// Built-in known-answer self-test (PolaClip.exe --selftest-crypto): §14 E7
    /// open + seal, P6 ECDH (dh = SHA-256(Z)) and T1 tamper rejection on the
    /// running backend (CNG on Windows).
    static class V3SelfTest
    {
        public static bool Run(out string detail)
        {
            try
            {
                byte[] k2 = V3.HexDecode("d7205a81b1990043b51e7e26cdf20d41a5f1469c5628675a77e0c7b433e47e67");
                var e = new V3.Envelope
                {
                    RoomId = "00112233445566778899aabbccddeeff", KeyEpoch = 1, SenderDeviceId = "a0a1a2a3a4a5a6a7a8a9aaabacadaeaf", InstanceId = "sLGys7S1trc",
                    Seq = 42, Ts = 1764057600, MetaKind = "text", Nonce = "AAECAwQFBgcICQoL",
                    Ciphertext = "hgVHAOiOYxIA1NgotGB3tfybKzZT-qUgr_yG734uzvXkG_u8HD0o1ygEG8g9AWGBkj9msPpVeOp56AGJH-AqSf9mL3OeUnX0ftMp6aKAysPnpg7dAn9hblvzpeZJgdi1XKN_U_FQ_ymRm9MwWkFpgWnul6eFUis"
                };
                V3.InnerHeader h;
                byte[] raw = V3.ParseInner(e.Open(k2), "text", false, out h);
                if (Encoding.UTF8.GetString(raw) != "hello polaclip") { detail = "E7 plaintext mismatch"; return false; }
                string ct = e.Ciphertext;
                e.Seal(k2, V3.Slice(V3.HexDecode("000102030405060708090a0b0c0d0e0f"), 0, 12), V3.BuildInner("text", null, raw, 0));
                if (e.Ciphertext != ct) { detail = "E7 seal mismatch"; return false; }
                e.Ephemeral = true;
                e.TtlSeconds = 60;
                bool tamper = false;
                try { e.Open(k2); } catch (V3Exception x) { tamper = x.Kind == "auth"; }
                if (!tamper) { detail = "T1 tamper not rejected"; return false; }
                byte[] eJ = V3.HexDecode("872451517e1fbca270bf46fb5d538b68426923dccc49d4ac8229985e8b9f4686");
                byte[] EJ = V3.B64uDecode("BDfkteKwhyycCj0svLd_2X6oiY-U78HN-lQVCLHqQH2sBQe347tIHWStWB_UhvNyHse8ufyLA9CXfg0x9RqrIjU", 65);
                byte[] EH = V3.B64uDecode("BFhpCmhhPxeHF3JIACksvj2toPFi8wPRAeoD6fbkbRbbQ7iFuQBwaCX3LdTRnGwPFJ9kxLjr1zfmvJnyWdPrDC8", 65);
                using (var k = V3EcdhKey.FromPrivate(eJ, EJ))
                {
                    if (V3.Hex(k.DeriveDh(EH)) != "a40251e79f3153e3e4ce24cb091a07c062d990ba1514c0054d5e51b35d306557") { detail = "P6 ECDH mismatch"; return false; }
                }
                detail = "Protocol v3 self-test passed (E7 open/seal, T1 tamper, P6 ECDH) on " + V3.CryptoBackend;
                return true;
            }
            catch (Exception ex)
            {
                detail = "Self-test exception: " + ex.Message;
                return false;
            }
        }
    }
}
