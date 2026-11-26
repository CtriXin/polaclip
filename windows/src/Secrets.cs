using System;
using System.Collections.Generic;
using System.Text.RegularExpressions;
using System.IO;
using System.Security.Cryptography;
using System.Text;

namespace PolaClip
{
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

        public static bool LooksSecret(string text)
        {
            if (string.IsNullOrEmpty(text)) return false;
            string s = text.Trim();
            if (s.Length == 0) return false;
            if (s.Length > 4096) return false;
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
    }

}
