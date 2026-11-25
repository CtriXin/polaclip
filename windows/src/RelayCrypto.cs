using System;
using System.Collections.Generic;
using System.Globalization;
using System.Runtime.InteropServices;
using System.Security.Cryptography;
using System.Text;

namespace PolaClip
{
    /// E2EE room credentials parsed from or formatted as:
    /// polaclip://e2ee?relay=<url-encoded-base>&room=<room_id>&auth=<room_auth>&key=<e2ee_key_b64url>
    sealed class E2eeRoomConfig
    {
        public const string DefaultRelayBase = "https://polaclip.evilsngx.ccwu.cc";

        public string RelayBase = DefaultRelayBase;
        public string RoomId = "";
        public string RoomAuth = "";
        public string KeyBase64Url = "";

        public bool IsValid
        {
            get
            {
                if (string.IsNullOrWhiteSpace(RelayBase)) return false;
                if (string.IsNullOrWhiteSpace(RoomId) || RoomId.Length < 16 || RoomId.Length > 64) return false;
                if (string.IsNullOrWhiteSpace(RoomAuth) || RoomAuth.Length < 16) return false;
                byte[] k = RelayCrypto.DecodeBase64Url(KeyBase64Url);
                return k != null && k.Length == 32;
            }
        }

        /// Room API base: <relay>/r/<room_id>
        public string RoomApiBase
        {
            get
            {
                string b = (RelayBase ?? "").Trim().TrimEnd('/');
                return b + "/r/" + (RoomId ?? "").Trim();
            }
        }

        public string ToPairingUri()
        {
            return "polaclip://e2ee?relay=" + Uri.EscapeDataString((RelayBase ?? DefaultRelayBase).Trim().TrimEnd('/'))
                + "&room=" + Uri.EscapeDataString(RoomId ?? "")
                + "&auth=" + Uri.EscapeDataString(RoomAuth ?? "")
                + "&key=" + Uri.EscapeDataString(KeyBase64Url ?? "");
        }
    }

    /// Plaintext inner payload inside an E2EE envelope.
    sealed class E2eeInnerPayload
    {
        public string Kind = "text";   // "text" | "image" | "otp"
        public string Text = "";
        public string Mime = "";
        public string DataBase64 = "";
        public int TtlSeconds;
    }

    /// Outer E2EE envelope exchanged over the blind relay or LAN direct path.
    sealed class E2eeEnvelope
    {
        public string NonceBase64 = "";
        public string CiphertextBase64 = "";
        public string MetaKind = "text";
        public int SizeBytes;
        public string Hash = "";
    }

    /// End-to-end AES-256-GCM encryption compatible byte-for-byte with Apple CryptoKit AES.GCM (RFC 5116).
    /// Wire format: 12-byte random nonce (standard base64), ciphertext || 16-byte tag (standard base64), empty AAD.
    /// Uses native Windows CNG bcrypt.dll on .NET Framework 4.8, and System.Security.Cryptography.AesGcm on .NET 8 tests.
    static class RelayCrypto
    {
        public const int KeyBytes = 32;
        public const int NonceBytes = 12;
        public const int TagBytes = 16;

        public static byte[] RandomBytes(int length)
        {
            byte[] buf = new byte[length];
            using (var rng = new RNGCryptoServiceProvider())
                rng.GetBytes(buf);
            return buf;
        }

        public static string RandomHex(int byteCount)
        {
            byte[] b = RandomBytes(byteCount);
            var sb = new StringBuilder(byteCount * 2);
            for (int i = 0; i < b.Length; i++) sb.Append(b[i].ToString("x2", CultureInfo.InvariantCulture));
            return sb.ToString();
        }

        public static string EncodeBase64Url(byte[] data)
        {
            if (data == null || data.Length == 0) return "";
            return Convert.ToBase64String(data).TrimEnd('=').Replace('+', '-').Replace('/', '_');
        }

        public static byte[] DecodeBase64Url(string text)
        {
            if (string.IsNullOrWhiteSpace(text)) return null;
            string s = text.Trim().Replace('-', '+').Replace('_', '/');
            int rem = s.Length % 4;
            if (rem == 1) return null;
            if (rem != 0) s += new string('=', 4 - rem);
            try { return Convert.FromBase64String(s); }
            catch (FormatException) { return null; }
        }

        public static E2eeRoomConfig CreateNewRoom(string relayBase)
        {
            string b = string.IsNullOrWhiteSpace(relayBase) ? E2eeRoomConfig.DefaultRelayBase : relayBase.Trim().TrimEnd('/');
            return new E2eeRoomConfig
            {
                RelayBase = b,
                RoomId = RandomHex(16),                      // 32 lowercase hex chars
                RoomAuth = EncodeBase64Url(RandomBytes(32)), // 32 random bytes base64url (no '=')
                KeyBase64Url = EncodeBase64Url(RandomBytes(32))
            };
        }

        /// sha256(room_id + ":" + plaintext_bytes) as lowercase hex.
        public static string ComputePlaintextHash(string roomId, byte[] plaintext)
        {
            byte[] prefix = Encoding.UTF8.GetBytes((roomId ?? "") + ":");
            byte[] pt = plaintext ?? new byte[0];
            byte[] combined = new byte[prefix.Length + pt.Length];
            Buffer.BlockCopy(prefix, 0, combined, 0, prefix.Length);
            if (pt.Length > 0) Buffer.BlockCopy(pt, 0, combined, prefix.Length, pt.Length);
            using (var sha = SHA256.Create())
            {
                byte[] sum = sha.ComputeHash(combined);
                var sb = new StringBuilder(sum.Length * 2);
                for (int i = 0; i < sum.Length; i++) sb.Append(sum[i].ToString("x2", CultureInfo.InvariantCulture));
                return sb.ToString();
            }
        }

        /// Encrypts plaintext with AES-256-GCM using a fresh 12-byte random nonce.
        /// Returns ciphertext || 16-byte tag in <paramref name="ciphertextAndTag"/>.
        public static void Encrypt(byte[] key, byte[] plaintext, out byte[] nonce, out byte[] ciphertextAndTag)
        {
            nonce = RandomBytes(NonceBytes);
            ciphertextAndTag = EncryptWithNonce(key, nonce, plaintext);
        }

        /// Deterministic AES-256-GCM encryption with caller-supplied 12-byte nonce (used for RFC/NIST vector verification).
        public static byte[] EncryptWithNonce(byte[] key, byte[] nonce, byte[] plaintext)
        {
            if (key == null || key.Length != KeyBytes) throw new ArgumentException("AES-256 key must be 32 bytes");
            if (nonce == null || nonce.Length != NonceBytes) throw new ArgumentException("GCM nonce must be 12 bytes");
            byte[] pt = plaintext ?? new byte[0];
#if NET8_0_OR_GREATER
            byte[] ct = new byte[pt.Length];
            byte[] tag = new byte[TagBytes];
            using (var aes = new AesGcm(key, TagBytes))
                aes.Encrypt(nonce, pt, ct, tag, null);
            byte[] combined = new byte[ct.Length + TagBytes];
            if (ct.Length > 0) Buffer.BlockCopy(ct, 0, combined, 0, ct.Length);
            Buffer.BlockCopy(tag, 0, combined, ct.Length, TagBytes);
            return combined;
#else
            return CngEncrypt(key, nonce, pt);
#endif
        }

        /// Decrypts ciphertext || 16-byte tag using AES-256-GCM. Throws CryptographicException on tag mismatch.
        public static byte[] Decrypt(byte[] key, byte[] nonce, byte[] ciphertextAndTag)
        {
            if (key == null || key.Length != KeyBytes) throw new ArgumentException("AES-256 key must be 32 bytes");
            if (nonce == null || nonce.Length != NonceBytes) throw new ArgumentException("GCM nonce must be 12 bytes");
            if (ciphertextAndTag == null || ciphertextAndTag.Length < TagBytes)
                throw new CryptographicException("Ciphertext too short");
#if NET8_0_OR_GREATER
            int ctLen = ciphertextAndTag.Length - TagBytes;
            byte[] ct = new byte[ctLen];
            byte[] tag = new byte[TagBytes];
            if (ctLen > 0) Buffer.BlockCopy(ciphertextAndTag, 0, ct, 0, ctLen);
            Buffer.BlockCopy(ciphertextAndTag, ctLen, tag, 0, TagBytes);
            byte[] pt = new byte[ctLen];
            using (var aes = new AesGcm(key, TagBytes))
                aes.Decrypt(nonce, ct, tag, pt, null);
            return pt;
#else
            return CngDecrypt(key, nonce, ciphertextAndTag);
#endif
        }

        /// Builds the inner JSON plaintext and seals it into an E2eeEnvelope.
        public static E2eeEnvelope SealPayload(string roomId, byte[] key, E2eeInnerPayload inner)
        {
            string innerJson = SerializeInner(inner);
            byte[] pt = Encoding.UTF8.GetBytes(innerJson);
            byte[] nonce;
            byte[] ctAndTag;
            Encrypt(key, pt, out nonce, out ctAndTag);
            return new E2eeEnvelope
            {
                NonceBase64 = Convert.ToBase64String(nonce),
                CiphertextBase64 = Convert.ToBase64String(ctAndTag),
                MetaKind = string.IsNullOrEmpty(inner.Kind) ? "text" : inner.Kind,
                SizeBytes = pt.Length,
                Hash = ComputePlaintextHash(roomId, pt)
            };
        }

        /// Opens an E2EE envelope back into its inner payload and plaintext hash.
        public static E2eeInnerPayload OpenPayload(string roomId, byte[] key, string nonceB64, string ciphertextB64, out string plaintextHash)
        {
            plaintextHash = "";
            if (string.IsNullOrWhiteSpace(nonceB64) || string.IsNullOrWhiteSpace(ciphertextB64))
                throw new CryptographicException("Missing nonce or ciphertext");
            byte[] nonce = Convert.FromBase64String(nonceB64.Trim());
            byte[] ctAndTag = Convert.FromBase64String(ciphertextB64.Trim());
            byte[] pt = Decrypt(key, nonce, ctAndTag);
            plaintextHash = ComputePlaintextHash(roomId, pt);
            string json = Encoding.UTF8.GetString(pt);
            return ParseInner(json);
        }

        public static string SerializeInner(E2eeInnerPayload inner)
        {
            var sb = new StringBuilder();
            sb.Append("{\"kind\":");
            sb.Append(SyncProtocol.JsonString(inner.Kind ?? "text"));
            if (inner.Kind == "image")
            {
                sb.Append(",\"mime\":");
                sb.Append(SyncProtocol.JsonString(string.IsNullOrEmpty(inner.Mime) ? "image/png" : inner.Mime));
                sb.Append(",\"data_base64\":");
                sb.Append(SyncProtocol.JsonString(inner.DataBase64 ?? ""));
            }
            else
            {
                sb.Append(",\"text\":");
                sb.Append(SyncProtocol.JsonString(inner.Text ?? ""));
            }
            if (inner.TtlSeconds > 0)
            {
                sb.Append(",\"ttl_seconds\":");
                sb.Append(inner.TtlSeconds.ToString(CultureInfo.InvariantCulture));
            }
            sb.Append('}');
            return sb.ToString();
        }

        public static E2eeInnerPayload ParseInner(string json)
        {
            var map = SyncProtocol.ParseFlatJson(json);
            if (map == null) throw new CryptographicException("Invalid inner E2EE JSON");
            var res = new E2eeInnerPayload();
            string v;
            if (map.TryGetValue("kind", out v)) res.Kind = v;
            if (map.TryGetValue("text", out v)) res.Text = v;
            if (map.TryGetValue("mime", out v)) res.Mime = v;
            if (map.TryGetValue("data_base64", out v)) res.DataBase64 = v;
            if (map.TryGetValue("ttl_seconds", out v))
            {
                double d;
                if (double.TryParse(v, NumberStyles.Float, CultureInfo.InvariantCulture, out d))
                    res.TtlSeconds = (int)Math.Round(d);
            }
            if (string.IsNullOrEmpty(res.Kind))
                res.Kind = string.IsNullOrEmpty(res.DataBase64) ? "text" : "image";
            return res;
        }

        /// Self-test with NIST SP 800-38D Test Case 15 (AES-256-GCM, 96-bit IV, 0 AAD) plus round-trip and tamper checks.
        public static bool RunSelfTest(out string detail)
        {
            try
            {
                // NIST SP 800-38D Case 14 (256-bit key, 96-bit IV, 128-bit plaintext, empty AAD)
                byte[] key = HexToBytes("0000000000000000000000000000000000000000000000000000000000000000");
                byte[] iv = HexToBytes("000000000000000000000000");
                byte[] pt = HexToBytes("00000000000000000000000000000000");
                byte[] expectedCtTag = HexToBytes("cea7403d4d606b6e074ec5d3baf39d18d0d1c8a799996bf0265b98b5d48ab919");

                byte[] actual = EncryptWithNonce(key, iv, pt);
                if (!BytesEqual(actual, expectedCtTag))
                {
                    detail = "NIST AES-256-GCM vector mismatch";
                    return false;
                }
                byte[] dec = Decrypt(key, iv, actual);
                if (!BytesEqual(dec, pt))
                {
                    detail = "NIST AES-256-GCM decrypt mismatch";
                    return false;
                }

                // Tampered tag must fail
                byte[] tampered = (byte[])actual.Clone();
                tampered[tampered.Length - 1] ^= 0x01;
                bool rejected = false;
                try { Decrypt(key, iv, tampered); }
                catch (CryptographicException) { rejected = true; }
                if (!rejected)
                {
                    detail = "Tampered tag was not rejected";
                    return false;
                }

                // UTF-8 Chinese + envelope round-trip
                byte[] rkey = RandomBytes(32);
                var env = SealPayload("aabbccdd11223344aabbccdd11223344", rkey, new E2eeInnerPayload { Kind = "text", Text = "拍立贴 PolaClip E2EE 自检 OK!" });
                string hash;
                var opened = OpenPayload("aabbccdd11223344aabbccdd11223344", rkey, env.NonceBase64, env.CiphertextBase64, out hash);
                if (opened.Text != "拍立贴 PolaClip E2EE 自检 OK!" || hash != env.Hash)
                {
                    detail = "Envelope round-trip mismatch";
                    return false;
                }

                detail = "AES-256-GCM self-test passed (NIST Case 14 + tamper rejection + envelope round-trip)";
                return true;
            }
            catch (Exception ex)
            {
                detail = "Self-test exception: " + ex.Message;
                return false;
            }
        }

        static byte[] HexToBytes(string hex)
        {
            byte[] res = new byte[hex.Length / 2];
            for (int i = 0; i < res.Length; i++)
                res[i] = byte.Parse(hex.Substring(i * 2, 2), NumberStyles.HexNumber, CultureInfo.InvariantCulture);
            return res;
        }

        static bool BytesEqual(byte[] a, byte[] b)
        {
            if (a == null || b == null || a.Length != b.Length) return false;
            int diff = 0;
            for (int i = 0; i < a.Length; i++) diff |= a[i] ^ b[i];
            return diff == 0;
        }

#if !NET8_0_OR_GREATER
        // ------------------------------------------------------------------ Windows CNG bcrypt.dll AES-256-GCM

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

        static void OpenAesGcmKey(byte[] key, out IntPtr hAlg, out IntPtr hKey)
        {
            hAlg = IntPtr.Zero;
            hKey = IntPtr.Zero;
            uint st = BCryptOpenAlgorithmProvider(out hAlg, BCRYPT_AES_ALGORITHM, null, 0);
            if (st != 0) throw new CryptographicException("BCryptOpenAlgorithmProvider failed: 0x" + st.ToString("X8", CultureInfo.InvariantCulture));
            try
            {
                byte[] mode = Encoding.Unicode.GetBytes(BCRYPT_CHAIN_MODE_GCM + "\0");
                st = BCryptSetProperty(hAlg, BCRYPT_CHAINING_MODE, mode, mode.Length, 0);
                if (st != 0) throw new CryptographicException("BCryptSetProperty(GCM) failed: 0x" + st.ToString("X8", CultureInfo.InvariantCulture));

                st = BCryptGenerateSymmetricKey(hAlg, out hKey, IntPtr.Zero, 0, key, key.Length, 0);
                if (st != 0) throw new CryptographicException("BCryptGenerateSymmetricKey failed: 0x" + st.ToString("X8", CultureInfo.InvariantCulture));
            }
            catch
            {
                if (hKey != IntPtr.Zero) BCryptDestroyKey(hKey);
                if (hAlg != IntPtr.Zero) BCryptCloseAlgorithmProvider(hAlg, 0);
                throw;
            }
        }

        static byte[] CngEncrypt(byte[] key, byte[] nonce, byte[] plaintext)
        {
            IntPtr hAlg = IntPtr.Zero;
            IntPtr hKey = IntPtr.Zero;
            IntPtr pNonce = IntPtr.Zero;
            IntPtr pTag = IntPtr.Zero;
            try
            {
                OpenAesGcmKey(key, out hAlg, out hKey);
                pNonce = Marshal.AllocHGlobal(nonce.Length);
                Marshal.Copy(nonce, 0, pNonce, nonce.Length);
                pTag = Marshal.AllocHGlobal(TagBytes);
                for (int i = 0; i < TagBytes; i++) Marshal.WriteByte(pTag, i, 0);

                var info = new BCRYPT_AUTHENTICATED_CIPHER_MODE_INFO
                {
                    cbSize = Marshal.SizeOf(typeof(BCRYPT_AUTHENTICATED_CIPHER_MODE_INFO)),
                    dwInfoVersion = BCRYPT_AUTHENTICATED_CIPHER_MODE_INFO_VERSION,
                    pbNonce = pNonce,
                    cbNonce = nonce.Length,
                    pbTag = pTag,
                    cbTag = TagBytes
                };

                byte[] ct = new byte[plaintext.Length];
                int written;
                uint st = BCryptEncrypt(hKey, plaintext, plaintext.Length, ref info, null, 0, ct, ct.Length, out written, 0);
                if (st != 0) throw new CryptographicException("BCryptEncrypt failed: 0x" + st.ToString("X8", CultureInfo.InvariantCulture));

                byte[] combined = new byte[written + TagBytes];
                if (written > 0) Buffer.BlockCopy(ct, 0, combined, 0, written);
                Marshal.Copy(pTag, combined, written, TagBytes);
                return combined;
            }
            finally
            {
                if (pTag != IntPtr.Zero) { ZeroMemory(pTag, TagBytes); Marshal.FreeHGlobal(pTag); }
                if (pNonce != IntPtr.Zero) { ZeroMemory(pNonce, nonce.Length); Marshal.FreeHGlobal(pNonce); }
                if (hKey != IntPtr.Zero) BCryptDestroyKey(hKey);
                if (hAlg != IntPtr.Zero) BCryptCloseAlgorithmProvider(hAlg, 0);
            }
        }

        static byte[] CngDecrypt(byte[] key, byte[] nonce, byte[] ciphertextAndTag)
        {
            IntPtr hAlg = IntPtr.Zero;
            IntPtr hKey = IntPtr.Zero;
            IntPtr pNonce = IntPtr.Zero;
            IntPtr pTag = IntPtr.Zero;
            try
            {
                OpenAesGcmKey(key, out hAlg, out hKey);
                int ctLen = ciphertextAndTag.Length - TagBytes;
                byte[] ct = new byte[ctLen];
                if (ctLen > 0) Buffer.BlockCopy(ciphertextAndTag, 0, ct, 0, ctLen);

                pNonce = Marshal.AllocHGlobal(nonce.Length);
                Marshal.Copy(nonce, 0, pNonce, nonce.Length);
                pTag = Marshal.AllocHGlobal(TagBytes);
                Marshal.Copy(ciphertextAndTag, ctLen, pTag, TagBytes);

                var info = new BCRYPT_AUTHENTICATED_CIPHER_MODE_INFO
                {
                    cbSize = Marshal.SizeOf(typeof(BCRYPT_AUTHENTICATED_CIPHER_MODE_INFO)),
                    dwInfoVersion = BCRYPT_AUTHENTICATED_CIPHER_MODE_INFO_VERSION,
                    pbNonce = pNonce,
                    cbNonce = nonce.Length,
                    pbTag = pTag,
                    cbTag = TagBytes
                };

                byte[] pt = new byte[ctLen];
                int written;
                uint st = BCryptDecrypt(hKey, ct, ct.Length, ref info, null, 0, pt, pt.Length, out written, 0);
                if (st == STATUS_AUTH_TAG_MISMATCH)
                    throw new CryptographicException("Authentication tag mismatch");
                if (st != 0)
                    throw new CryptographicException("BCryptDecrypt failed: 0x" + st.ToString("X8", CultureInfo.InvariantCulture));

                if (written == pt.Length) return pt;
                byte[] trimmed = new byte[written];
                if (written > 0) Buffer.BlockCopy(pt, 0, trimmed, 0, written);
                return trimmed;
            }
            finally
            {
                if (pTag != IntPtr.Zero) { ZeroMemory(pTag, TagBytes); Marshal.FreeHGlobal(pTag); }
                if (pNonce != IntPtr.Zero) { ZeroMemory(pNonce, nonce.Length); Marshal.FreeHGlobal(pNonce); }
                if (hKey != IntPtr.Zero) BCryptDestroyKey(hKey);
                if (hAlg != IntPtr.Zero) BCryptCloseAlgorithmProvider(hAlg, 0);
            }
        }

        static void ZeroMemory(IntPtr ptr, int len)
        {
            for (int i = 0; i < len; i++) Marshal.WriteByte(ptr, i, 0);
        }
#endif
    }
}
