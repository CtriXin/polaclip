using System;
using System.Collections.Generic;
using System.Security.Cryptography;
using System.Text;

namespace PolaClip
{
    /// Pure history-key and promotion helpers so the Windows recent list can be
    /// tested without loading the WPF application shell.
    static class HistoryDedup
    {
        public static string NormalizeText(string value)
        {
            return (value ?? "").Replace("\r\n", "\n").Replace('\r', '\n').Trim();
        }

        public static string Sha256Hex(byte[] bytes)
        {
            byte[] input = bytes ?? new byte[0];
            using (var sha = SHA256.Create())
            {
                byte[] digest = sha.ComputeHash(input);
                var sb = new StringBuilder(digest.Length * 2);
                for (int i = 0; i < digest.Length; i++)
                    sb.Append(digest[i].ToString("x2"));
                return sb.ToString();
            }
        }

        public static string ContentKey(string kindGroup, string text, byte[] png)
        {
            string group = kindGroup ?? "";
            string digest = group == "image"
                ? Sha256Hex(png)
                : Sha256Hex(Encoding.UTF8.GetBytes(NormalizeText(text)));
            return group + ":" + digest;
        }

        public static void Promote<T>(IList<T> items, T fresh, Func<T, string> keySelector, int limit)
        {
            if (items == null || keySelector == null) return;
            string key = keySelector(fresh);
            for (int i = items.Count - 1; i >= 0; i--)
            {
                if (string.Equals(keySelector(items[i]), key, StringComparison.Ordinal))
                    items.RemoveAt(i);
            }
            items.Insert(0, fresh);
            while (items.Count > limit)
                items.RemoveAt(items.Count - 1);
        }
    }
}
