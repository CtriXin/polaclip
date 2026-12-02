using System;
using System.Collections.Generic;
using System.Text.RegularExpressions;
using System.IO;
using System.Security.Cryptography;
using System.Text;

namespace PolaClip
{
    static class Secrets
    {
        public static string ExtractOtp(string text)
        {
            return SecretDetector.ExtractOtp(text);
        }

        public static string ExtractSecretValue(string text)
        {
            return SecretDetector.ExtractSecretValue(text);
        }
    }

    static class SecretOverrides
    {
        public const string SettingsKey = "NotSecretHmacs";
        static readonly object gate = new object();
        static byte[] localKey;
#if NET8_0_OR_GREATER
        public static void SetTestKey(byte[] key) { lock (gate) localKey = key == null ? null : (byte[])key.Clone(); }
#endif

        static byte[] Key()
        {
            lock (gate)
            {
                if (localKey != null) return localKey;
#if NET8_0_OR_GREATER
                return null;
#else
                string dir = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "PolaClip");
                string path = Path.Combine(dir, "notsecret.key");
                string tmp = path + "." + Guid.NewGuid().ToString("N");
                try
                {
                    Directory.CreateDirectory(dir);
                    if (!File.Exists(path))
                    {
                        byte[] fresh = V3.Random(32);
                        File.WriteAllBytes(tmp, ProtectedData.Protect(fresh, null, DataProtectionScope.CurrentUser));
                        try { File.Move(tmp, path); }
                        catch (IOException) { if (!File.Exists(path)) throw; }
                    }
                    byte[] key = ProtectedData.Unprotect(File.ReadAllBytes(path), null, DataProtectionScope.CurrentUser);
                    return localKey = key.Length == 32 ? key : null;
                }
                catch (Exception) { return null; }
                finally { try { File.Delete(tmp); } catch (Exception) { } }
#endif
            }
        }
        public static string Hash(string text)
        {
            byte[] key = Key();
            if (key == null) return null;
            using (var h = new HMACSHA256(key))
                return Convert.ToBase64String(h.ComputeHash(Encoding.UTF8.GetBytes("POLACLIP-NOT-SECRET\n" + (text ?? "").Trim())));
        }
        public static bool Contains(string stored, string text)
        {
            return !string.IsNullOrEmpty(stored) && Array.IndexOf(stored.Split(','), Hash(text)) >= 0;
        }
        public static string Add(string stored, string text)
        {
            var hashes = new List<string>((stored ?? "").Split(new[] { ',' }, StringSplitOptions.RemoveEmptyEntries));
            string hash = Hash(text);
            if (hash == null) return stored;
            hashes.Remove(hash);
            hashes.Add(hash);
            while (hashes.Count > 200) hashes.RemoveAt(0);
            return string.Join(",", hashes.ToArray());
        }
        public static bool Effective(bool detected, bool secretGroup, string stored, string text)
        {
            return secretGroup || (detected && !Contains(stored, text));
        }
    }
    /// Heuristic: does this clip look like a password / API key / token? Those are shown masked ("CONFIDENTIAL").
    static class SecretDetector
    {
        static readonly Regex Known = new Regex(
            @"(-----BEGIN [A-Z ]*PRIVATE KEY-----|\bAKIA[0-9A-Z]{16}\b|\bgh[pousr]_[A-Za-z0-9]{30,}\b|" +
            @"\bsk-[A-Za-z0-9_-]{16,}|\bxox[abprs]-[A-Za-z0-9-]{10,}|\beyJ[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{8,}|" +
            @"bearer\s+[A-Za-z0-9._~+/=-]{16,}|" +
            @"(password|passwd|pwd|secret|token|api[_-]?key|密码|口令|密钥)\s*[:=：]\s*\S{4,})",
            RegexOptions.IgnoreCase | RegexOptions.Singleline | RegexOptions.CultureInvariant);

        /// Pure single HTTP/HTTPS URLs are classified as links rather than secrets,
        /// matching macOS ClipStore.classify so URLs with query tokens are not blocked from sync.
        public static bool IsHttpUrl(string text)
        {
            if (string.IsNullOrEmpty(text)) return false;
            string s = text.Trim();
            if (s.Length == 0) return false;
            for (int i = 0; i < s.Length; i++)
                if (char.IsWhiteSpace(s[i])) return false;
            Uri u;
            if (!Uri.TryCreate(s, UriKind.Absolute, out u)) return false;
            if (!string.Equals(u.Scheme, Uri.UriSchemeHttp, StringComparison.OrdinalIgnoreCase) &&
                !string.Equals(u.Scheme, Uri.UriSchemeHttps, StringComparison.OrdinalIgnoreCase))
                return false;
            return !string.IsNullOrEmpty(u.Host);
        }

        public static bool LooksSecret(string text)
        {
            if (string.IsNullOrEmpty(text)) return false;
            string s = text.Trim();
            if (s.Length == 0) return false;
            if (s.Length > 4096) return false;
            if (IsHttpUrl(s)) return false;
            if (Known.IsMatch(s)) return true;
            if (s != text || Regex.IsMatch(s, @"\s|[/\\]|^[a-zA-Z]:|\.[a-zA-Z]{1,5}$")) return false;
            if (s.Length >= 8 && s.Length <= 32 && s == text &&
                !Regex.IsMatch(s, @"\s|[/\\]|^[a-zA-Z]:|\.[a-zA-Z]{1,5}$"))
            {
                bool upper = false, lower = false, digit = false, symbol = false;
                var unique = new HashSet<char>();
                foreach (char c in s)
                {
                    unique.Add(c);
                    if (char.IsUpper(c)) upper = true;
                    else if (char.IsLower(c)) lower = true;
                    else if (char.IsDigit(c)) digit = true;
                    else if (!char.IsWhiteSpace(c)) symbol = true;
                }
                if (upper && lower && digit && symbol && unique.Count >= 6 && !Regex.IsMatch(s, @"(.{1,4})\1{2,}")) return true;
            }
            if (s.Length > 32 && s.Length <= 256)
            {
                bool d = false, l = false;
                foreach (char c in s)
                {
                    if (c >= '0' && c <= '9') d = true;
                    else if (char.IsLetter(c)) l = true;
                }
                return d && l;
            }
            return false;
        }

        /// Returns the first explicit one-time-password value in a clip.
        /// Digits are intentionally ASCII-only to avoid matching dates or
        /// non-ASCII numerals as an OTP.
        public static string ExtractOtp(string text)
        {
            if (string.IsNullOrEmpty(text)) return null;
            string source = text.Trim();
            if (source.Length == 0 || source.Length > 4096) return null;

            Match labelled = Regex.Match(source,
                @"(?im)(?:otp|totp|2fa|mfa|one[\s-]*time(?:\s+password)?|验证码|动态码|安全码)\s*[:：=]\s*([0-9]{4,8})(?![0-9])",
                RegexOptions.CultureInvariant);
            if (labelled.Success) return labelled.Groups[1].Value;

            Match codeLabel = Regex.Match(source, @"(?im)(?:code|码)\s*[:：=]\s*([0-9]{4,8})(?![0-9])",
                RegexOptions.CultureInvariant);
            if (codeLabel.Success) return codeLabel.Groups[1].Value;

            Match standalone = Regex.Match(source, @"(?<![A-Za-z0-9])([0-9]{6,8})(?![A-Za-z0-9])",
                RegexOptions.CultureInvariant);
            if (!standalone.Success) return null;
            string candidate = standalone.Groups[1].Value;
            if (LooksLikeUuidOrDate(source, candidate)) return null;
            return candidate;
        }

        /// Returns the secret payload after a common key/password label.
        /// Standalone UUIDs, URLs, paths and namespaced UUIDs are excluded.
        public static string ExtractSecretValue(string text)
        {
            if (string.IsNullOrEmpty(text)) return null;
            string source = text.Trim();
            if (source.Length == 0 || source.Length > 4096) return null;

            Match labelled = Regex.Match(source,
                @"(?im)^(?:password|passwd|pwd|secret|token|api[_-]?key|private[_-]?key|密钥|口令|密码|令牌)\s*[:：=]\s*(.+?)\s*$",
                RegexOptions.CultureInvariant);
            if (!labelled.Success)
            {
                labelled = Regex.Match(source,
                    @"(?im)(?:password|passwd|pwd|secret|token|api[_-]?key|private[_-]?key|密钥|口令|密码|令牌)\s*[:：=]\s*([^\r\n]+)",
                    RegexOptions.CultureInvariant);
            }
            string value = labelled.Success ? labelled.Groups[1].Value.Trim() : source;
            value = TrimSecretDecorators(value);
            if (value.Length == 0 || IsFalsePositiveSecretValue(value)) return null;
            return value;
        }

        static string TrimSecretDecorators(string value)
        {
            string v = (value ?? "").Trim();
            if (v.Length >= 2)
            {
                char left = v[0];
                char right = v[v.Length - 1];
                if ((left == '"' && right == '"') || (left == '\'' && right == '\'') ||
                    (left == '`' && right == '`')) v = v.Substring(1, v.Length - 2).Trim();
            }
            return v;
        }

        static bool IsFalsePositiveSecretValue(string value)
        {
            if (Regex.IsMatch(value, @"^(?:https?|ftp)://", RegexOptions.IgnoreCase | RegexOptions.CultureInvariant))
                return true;
            if (Regex.IsMatch(value, @"^(?:urn:uuid:)?[0-9a-f]{8}-[0-9a-f]{4}-[1-5][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$",
                RegexOptions.IgnoreCase | RegexOptions.CultureInvariant)) return true;
            if (Regex.IsMatch(value, @"^(?:[a-zA-Z]:[\\/]|[\\/]{1,2})", RegexOptions.CultureInvariant))
                return true;
            if (value.IndexOf('\r') >= 0 || value.IndexOf('\n') >= 0) return true;
            return false;
        }

        static bool LooksLikeUuidOrDate(string source, string candidate)
        {
            if (candidate == null) return true;
            if (Regex.IsMatch(source, @"(?i)(?:urn:uuid:)?[0-9a-f]{8}-[0-9a-f]{4}-[1-5][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}"))
                return true;
            if (Regex.IsMatch(candidate, @"^(?:19|20)[0-9]{2}(?:0[1-9]|1[0-2])(?:0[1-9]|[12][0-9]|3[01])$"))
                return true;
            return false;
        }
    }

}
