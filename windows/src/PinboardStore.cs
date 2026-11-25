using System;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.Security.Cryptography;
using System.Text;

namespace PolaClip
{
    sealed class PinGroup
    {
        public string Id = Guid.NewGuid().ToString("D");
        public string Name = "";
        public string ColorHex = "#3D8FFF";
        public bool IsBuiltIn;
        public bool IsSecretGroup { get { return Name == PinboardStore.SecretGroupName; } }
    }

    sealed class PinnedItem
    {
        public string Id = Guid.NewGuid().ToString("D");
        public string Title = "";
        public string Text = "";
        public string GroupName = "";
        public string Source = "";
        public long CreatedAtUnix;
    }

    interface IPinboardVault
    {
        byte[] LoadBytes();
        void SaveBytes(byte[] plainUtf8);
    }

    /// Windows DPAPI encrypted vault at %APPDATA%\PolaClip\pinboard.dat (atomic write-then-replace).
    sealed class DpapiPinboardVault : IPinboardVault
    {
        readonly string filePath;

        public DpapiPinboardVault(string path)
        {
            filePath = path;
        }

        public static string DefaultPath
        {
            get
            {
                string dir = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData), "PolaClip");
                return Path.Combine(dir, "pinboard.dat");
            }
        }

        public byte[] LoadBytes()
        {
            if (!File.Exists(filePath)) return null;
            byte[] enc = File.ReadAllBytes(filePath);
            if (enc == null || enc.Length == 0) return null;
#if NET8_0_OR_GREATER
            return enc;
#else
            return ProtectedData.Unprotect(enc, null, DataProtectionScope.CurrentUser);
#endif
        }

        public void SaveBytes(byte[] plainUtf8)
        {
            string dir = Path.GetDirectoryName(filePath);
            if (!string.IsNullOrEmpty(dir)) Directory.CreateDirectory(dir);
#if NET8_0_OR_GREATER
            byte[] toWrite = plainUtf8;
#else
            byte[] toWrite = ProtectedData.Protect(plainUtf8, null, DataProtectionScope.CurrentUser);
#endif
            string tmp = filePath + ".tmp";
            File.WriteAllBytes(tmp, toWrite);
            if (File.Exists(filePath)) File.Replace(tmp, filePath, null);
            else File.Move(tmp, filePath);
        }
    }

    /// Persistent grouped Pinboard: built-in 常用 & 密钥 plus custom groups.
    /// Zero external serializer deps so it runs identically on .NET 4.8 and .NET 8 unit tests.
    sealed class PinboardStore
    {
        public const string RecentTabName = "最近";
        public const string CommonGroupName = "常用";
        public const string SecretGroupName = "密钥";
        public const int MaxNameLength = 12;
        public const int MaxTitleLength = 40;

        public static readonly string[] PaletteHex = new[]
        {
            "#FF5A36", "#FF7A66", "#F5A623", "#3D8FFF", "#2BB673", "#9B6CFF", "#7A8494"
        };

        public static readonly string[] PaletteNames = new[]
        {
            "朱红", "珊瑚", "琥珀", "钴蓝", "翡翠", "紫罗兰", "石板"
        };

        readonly IPinboardVault vault;
        readonly List<PinGroup> groups = new List<PinGroup>();
        readonly List<PinnedItem> items = new List<PinnedItem>();
        readonly object gate = new object();

        public event Action Changed;

        public PinboardStore(IPinboardVault vault)
        {
            this.vault = vault;
            Load();
        }

        public List<PinGroup> Groups
        {
            get { lock (gate) { return new List<PinGroup>(groups); } }
        }

        public List<PinnedItem> AllItems
        {
            get { lock (gate) { return new List<PinnedItem>(items); } }
        }

        public PinGroup FindGroup(string name)
        {
            lock (gate) { return FindGroupLocked(name); }
        }

        PinGroup FindGroupLocked(string name)
        {
            for (int i = 0; i < groups.Count; i++)
                if (groups[i].Name == name) return groups[i];
            return null;
        }

        public List<PinnedItem> ItemsIn(string groupName)
        {
            lock (gate)
            {
                var res = new List<PinnedItem>();
                for (int i = 0; i < items.Count; i++)
                    if (items[i].GroupName == groupName) res.Add(items[i]);
                return res;
            }
        }

        public PinnedItem FindItem(string id)
        {
            lock (gate)
            {
                for (int i = 0; i < items.Count; i++)
                    if (items[i].Id == id) return items[i];
                return null;
            }
        }

        public int CountIn(string groupName)
        {
            lock (gate)
            {
                int c = 0;
                for (int i = 0; i < items.Count; i++)
                    if (items[i].GroupName == groupName) c++;
                return c;
            }
        }

        public static string CleanName(string s)
        {
            string t = (s ?? "").Trim();
            return t.Length > MaxNameLength ? t.Substring(0, MaxNameLength) : t;
        }

        public static string CleanTitle(string s)
        {
            string raw = (s ?? "").Replace("\r\n", "\n").Replace("\r", "\n");
            int nl = raw.IndexOf('\n');
            string one = (nl >= 0 ? raw.Substring(0, nl) : raw).Trim();
            return one.Length > MaxTitleLength ? one.Substring(0, MaxTitleLength) : one;
        }

        /// Falbe audit #4: secret items NEVER leak plaintext or body characters into the default title.
        public static string SuggestedTitle(string text, string source, bool isSecret)
        {
            if (isSecret)
            {
                string src = CleanTitle(source);
                return string.IsNullOrEmpty(src) ? "密钥条目" : CleanTitle(src + " · 密钥");
            }
            string trimmed = (text ?? "").Trim();
            if (trimmed.StartsWith("http://", StringComparison.OrdinalIgnoreCase) || trimmed.StartsWith("https://", StringComparison.OrdinalIgnoreCase))
            {
                try
                {
                    string host = new Uri(trimmed).Host;
                    if (host.StartsWith("www.", StringComparison.OrdinalIgnoreCase)) host = host.Substring(4);
                    if (host.Length > 0) return CleanTitle(host);
                }
                catch (Exception) { }
            }
            string[] lines = trimmed.Replace("\r\n", "\n").Replace("\r", "\n").Split('\n');
            for (int i = 0; i < lines.Length; i++)
            {
                string ln = lines[i].Trim();
                if (ln.Length > 0)
                {
                    if (ln.Length > 24) ln = ln.Substring(0, 24);
                    return CleanTitle(ln);
                }
            }
            return string.IsNullOrEmpty(source) ? "常驻条目" : CleanTitle(source);
        }

        public PinGroup AddGroup(string name, string colorHex)
        {
            string n = CleanName(name);
            if (string.IsNullOrEmpty(n) || n == RecentTabName) return null;
            PinGroup created;
            lock (gate)
            {
                if (FindGroupLocked(n) != null) return null;
                created = new PinGroup
                {
                    Id = Guid.NewGuid().ToString("D"),
                    Name = n,
                    ColorHex = string.IsNullOrWhiteSpace(colorHex) ? "#3D8FFF" : colorHex.Trim(),
                    IsBuiltIn = false
                };
                groups.Add(created);
                PersistLocked();
            }
            RaiseChanged();
            return created;
        }

        public bool RenameGroup(string groupId, string newName)
        {
            string n = CleanName(newName);
            if (string.IsNullOrEmpty(n) || n == RecentTabName) return false;
            lock (gate)
            {
                PinGroup g = null;
                for (int i = 0; i < groups.Count; i++)
                    if (groups[i].Id == groupId) { g = groups[i]; break; }
                if (g == null || g.IsBuiltIn) return false;
                PinGroup dup = FindGroupLocked(n);
                if (dup != null && dup != g) return false;
                string old = g.Name;
                g.Name = n;
                for (int i = 0; i < items.Count; i++)
                    if (items[i].GroupName == old) items[i].GroupName = n;
                PersistLocked();
            }
            RaiseChanged();
            return true;
        }

        public bool DeleteGroup(string groupId)
        {
            lock (gate)
            {
                int idx = -1;
                for (int i = 0; i < groups.Count; i++)
                    if (groups[i].Id == groupId) { idx = i; break; }
                if (idx < 0 || groups[idx].IsBuiltIn) return false;
                string old = groups[idx].Name;
                groups.RemoveAt(idx);
                for (int i = 0; i < items.Count; i++)
                    if (items[i].GroupName == old) items[i].GroupName = CommonGroupName;
                PersistLocked();
            }
            RaiseChanged();
            return true;
        }

        public PinnedItem Pin(string text, string title, string groupName, string source, bool looksSecret)
        {
            if (string.IsNullOrWhiteSpace(text)) return null;
            PinnedItem res;
            lock (gate)
            {
                if (FindGroupLocked(groupName) == null) return null;
                bool isSecret = groupName == SecretGroupName || looksSecret;
                for (int i = 0; i < items.Count; i++)
                {
                    if (items[i].Text == text && items[i].GroupName == groupName)
                    {
                        var existing = items[i];
                        items.RemoveAt(i);
                        string ct = CleanTitle(title);
                        if (!string.IsNullOrEmpty(ct)) existing.Title = ct;
                        items.Insert(0, existing);
                        PersistLocked();
                        res = existing;
                        goto done;
                    }
                }
                string finalTitle = CleanTitle(title);
                if (string.IsNullOrEmpty(finalTitle))
                    finalTitle = SuggestedTitle(text, source, isSecret);
                res = new PinnedItem
                {
                    Id = Guid.NewGuid().ToString("D"),
                    Title = finalTitle,
                    Text = text,
                    GroupName = groupName,
                    Source = source ?? "",
                    CreatedAtUnix = ToUnixSeconds(DateTime.UtcNow)
                };
                items.Insert(0, res);
                PersistLocked();
            }
        done:
            RaiseChanged();
            return res;
        }

        public bool RenameItem(string id, string newTitle)
        {
            string t = CleanTitle(newTitle);
            if (string.IsNullOrEmpty(t)) return false;
            lock (gate)
            {
                for (int i = 0; i < items.Count; i++)
                {
                    if (items[i].Id == id)
                    {
                        items[i].Title = t;
                        PersistLocked();
                        goto changed;
                    }
                }
                return false;
            }
        changed:
            RaiseChanged();
            return true;
        }

        public bool MoveItem(string id, string targetGroup)
        {
            lock (gate)
            {
                if (FindGroupLocked(targetGroup) == null) return false;
                for (int i = 0; i < items.Count; i++)
                {
                    if (items[i].Id == id)
                    {
                        if (items[i].GroupName == targetGroup) return true;
                        var it = items[i];
                        items.RemoveAt(i);
                        it.GroupName = targetGroup;
                        items.Insert(0, it);
                        PersistLocked();
                        goto changed;
                    }
                }
                return false;
            }
        changed:
            RaiseChanged();
            return true;
        }

        public bool RemoveItem(string id)
        {
            bool removed = false;
            lock (gate)
            {
                for (int i = items.Count - 1; i >= 0; i--)
                {
                    if (items[i].Id == id)
                    {
                        items.RemoveAt(i);
                        removed = true;
                    }
                }
                if (removed) PersistLocked();
            }
            if (removed) RaiseChanged();
            return removed;
        }

        void RaiseChanged()
        {
            var h = Changed;
            if (h != null) h();
        }

        void Load()
        {
            lock (gate)
            {
                groups.Clear();
                items.Clear();
                if (vault != null)
                {
                    try
                    {
                        byte[] raw = vault.LoadBytes();
                        if (raw != null && raw.Length > 0)
                            DeserializeLocked(Encoding.UTF8.GetString(raw));
                    }
                    catch (Exception) { }
                }
                EnsureBuiltInGroupsLocked();
            }
        }

        void EnsureBuiltInGroupsLocked()
        {
            EnsureBuiltInAtLocked(0, CommonGroupName, "#3D8FFF");
            EnsureBuiltInAtLocked(1, SecretGroupName, "#FF5A36");
            var validNames = new HashSet<string>(StringComparer.Ordinal);
            for (int i = 0; i < groups.Count; i++) validNames.Add(groups[i].Name);
            for (int i = 0; i < items.Count; i++)
                if (!validNames.Contains(items[i].GroupName)) items[i].GroupName = CommonGroupName;
        }

        void EnsureBuiltInAtLocked(int targetIndex, string name, string defaultColor)
        {
            int found = -1;
            for (int i = 0; i < groups.Count; i++)
                if (groups[i].Name == name) { found = i; break; }
            PinGroup g;
            if (found >= 0)
            {
                g = groups[found];
                groups.RemoveAt(found);
                g.IsBuiltIn = true;
            }
            else
            {
                g = new PinGroup { Id = Guid.NewGuid().ToString("D"), Name = name, ColorHex = defaultColor, IsBuiltIn = true };
            }
            groups.Insert(Math.Min(targetIndex, groups.Count), g);
        }

        void PersistLocked()
        {
            if (vault == null) return;
            try
            {
                string json = SerializeLocked();
                vault.SaveBytes(Encoding.UTF8.GetBytes(json));
            }
            catch (Exception) { }
        }

        /// Simple line-delimited JSON records (one header + group records + item records) for zero-dependency C# 5 safety.
        string SerializeLocked()
        {
            var sb = new StringBuilder();
            sb.Append("{\"v\":1}\n");
            for (int i = 0; i < groups.Count; i++)
            {
                var g = groups[i];
                sb.Append("{\"t\":\"g\",\"id\":").Append(SyncProtocol.JsonString(g.Id))
                  .Append(",\"n\":").Append(SyncProtocol.JsonString(g.Name))
                  .Append(",\"c\":").Append(SyncProtocol.JsonString(g.ColorHex))
                  .Append(",\"b\":").Append(g.IsBuiltIn ? "true" : "false").Append("}\n");
            }
            for (int i = 0; i < items.Count; i++)
            {
                var it = items[i];
                sb.Append("{\"t\":\"i\",\"id\":").Append(SyncProtocol.JsonString(it.Id))
                  .Append(",\"ti\":").Append(SyncProtocol.JsonString(it.Title))
                  .Append(",\"tx\":").Append(SyncProtocol.JsonString(it.Text))
                  .Append(",\"g\":").Append(SyncProtocol.JsonString(it.GroupName))
                  .Append(",\"s\":").Append(SyncProtocol.JsonString(it.Source))
                  .Append(",\"at\":").Append(it.CreatedAtUnix.ToString(CultureInfo.InvariantCulture)).Append("}\n");
            }
            return sb.ToString();
        }

        void DeserializeLocked(string raw)
        {
            string[] lines = raw.Replace("\r\n", "\n").Split('\n');
            for (int i = 0; i < lines.Length; i++)
            {
                string line = lines[i].Trim();
                if (line.Length == 0) continue;
                var map = SyncProtocol.ParseFlatJson(line);
                if (map == null) continue;
                string t;
                if (!map.TryGetValue("t", out t)) continue;
                if (t == "g")
                {
                    string id, name, color, bi;
                    map.TryGetValue("id", out id);
                    map.TryGetValue("n", out name);
                    map.TryGetValue("c", out color);
                    map.TryGetValue("b", out bi);
                    if (!string.IsNullOrWhiteSpace(name))
                    {
                        groups.Add(new PinGroup
                        {
                            Id = string.IsNullOrWhiteSpace(id) ? Guid.NewGuid().ToString("D") : id,
                            Name = name,
                            ColorHex = string.IsNullOrWhiteSpace(color) ? "#3D8FFF" : color,
                            IsBuiltIn = string.Equals(bi, "true", StringComparison.OrdinalIgnoreCase)
                        });
                    }
                }
                else if (t == "i")
                {
                    string id, ti, tx, g, s, at;
                    map.TryGetValue("id", out id);
                    map.TryGetValue("ti", out ti);
                    map.TryGetValue("tx", out tx);
                    map.TryGetValue("g", out g);
                    map.TryGetValue("s", out s);
                    map.TryGetValue("at", out at);
                    long unix = 0;
                    if (!string.IsNullOrEmpty(at)) long.TryParse(at, NumberStyles.Integer, CultureInfo.InvariantCulture, out unix);
                    if (!string.IsNullOrEmpty(tx))
                    {
                        items.Add(new PinnedItem
                        {
                            Id = string.IsNullOrWhiteSpace(id) ? Guid.NewGuid().ToString("D") : id,
                            Title = ti ?? "",
                            Text = tx,
                            GroupName = string.IsNullOrWhiteSpace(g) ? CommonGroupName : g,
                            Source = s ?? "",
                            CreatedAtUnix = unix
                        });
                    }
                }
            }
        }

        static long ToUnixSeconds(DateTime utc)
        {
            return (long)(utc - new DateTime(1970, 1, 1, 0, 0, 0, DateTimeKind.Utc)).TotalSeconds;
        }
    }
}
