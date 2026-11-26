using System;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Security.Cryptography;
using System.Text;

namespace PolaClip
{
    sealed class PinGroup
    {
        /// Stable id: "common" / "secret" for the two built-ins, a UUID for custom groups.
        public string Id = Guid.NewGuid().ToString("D");
        public string Name = "";
        public string ColorHex = "#FF5A36";
        public bool IsBuiltIn;
        /// Monotonic mutation revision (vault v2 sync-ready schema).
        public long Rev;
        /// Actor tag of the last writer ("win-<machine>").
        public string By = "";
        /// Tombstoned marker (only ever true inside serialized tombstone records).
        public bool Del = false;
        /// Display order stamp.
        public long Ord;
        public bool IsSecretGroup { get { return Id == "secret" || Name == PinboardStore.SecretGroupName; } }
    }

    sealed class PinnedItem
    {
        public string Id = Guid.NewGuid().ToString("D");
        public string Title = "";
        public string Text = "";
        /// Stable group id (vault v2 "gid"); survives group renames.
        public string Gid = "";
        /// Resolved group name (kept in sync with Gid for the UI).
        public string GroupName = "";
        public string Source = "";
        public long CreatedAtUnix;
        public long CreatedAtRemainder;
        public long Rev;
        public string By = "";
        public bool Del = false;
        /// Persisted secret flag (set when pinned; never re-inferred from body on read).
        public bool Secret;
        public long Ord;
    }

    /// A deleted id remembered so vault merges / diagnostics can honour removals.
    sealed class VaultTomb
    {
        public string Id = "";
        public string Kind = "item";   // "item" | "group"
        public long Rev;
        public string By = "";
        public long At;
        /// Scope flag of the deleted item (PinSync scope k records stay secret).
        public bool Secret;
    }

    interface IPinboardVault
    {
        byte[] LoadBytes();
        void SaveBytes(byte[] plainUtf8);
    }

    /// Windows DPAPI encrypted vault at %APPDATA%\PolaClip\pinboard.dat (atomic write-then-replace).
    /// LEGACY v1 container — kept read-only as the migration source & on-disk safety fallback.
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

    /// Vault v2 container at %APPDATA%\PolaClip\pinboard2.dat:
    ///   "PCW2" + u16le wrappedKeyLen + DPAPI-wrapped 32-byte data key
    ///          + 12-byte nonce + AES-256-GCM(JSON snapshot, aad="PCW2")
    /// Durable writes: FileStream.Flush(true) + rolling .bak1..3 + File.Replace.
    /// Load failures are CLASSIFIED (io / corrupt / keyUnavailable / keyMismatch) and surfaced
    /// to PinboardStore so it can lock instead of clobbering the file. The .NET 8 test runner
    /// compiles the managed AesGcm path and treats DPAPI wrap/unwrap as pass-through.
    sealed class PinboardVaultV2 : IPinboardVault
    {
        public const string Magic = "PCW2";
        static readonly byte[] Aad = V3.Utf8("PCW2");

        readonly string filePath;
        readonly string legacyPath;
        byte[] dataKey;
        DateTime lastBackupUtc = DateTime.MinValue;

        // Test seams: fake clock for the once-a-day backup budget; DPAPI hooks so the
        // macOS runner can simulate wrap/unwrap failures.
        public Func<DateTime> UtcNow = () => DateTime.UtcNow;
        public Func<byte[], byte[]> WrapKey = DefaultWrap;
        public Func<byte[], byte[]> UnwrapKey = DefaultUnwrap;
        public Func<byte[], byte[]> UnwrapLegacy = DefaultWrap; // legacy unwrap = same DPAPI

        public PinboardVaultV2(string path)
        {
            filePath = path;
            string dir = Path.GetDirectoryName(path) ?? "";
            legacyPath = Path.Combine(dir, "pinboard.dat");
        }

        public PinboardVaultV2(string path, string legacy)
        {
            filePath = path;
            legacyPath = legacy;
        }

        public static string DefaultPath
        {
            get
            {
                string dir = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData), "PolaClip");
                return Path.Combine(dir, "pinboard2.dat");
            }
        }

        public string FilePath { get { return filePath; } }
        public string LegacyPath { get { return legacyPath; } }
        public string BackupPath(int n) { return filePath + ".bak" + n.ToString(CultureInfo.InvariantCulture); }
        public string LockKind { get; private set; }       // io | corrupt | keyUnavailable | keyMismatch
        public string LockDetail { get; private set; }
        public string RecoveredFrom { get; private set; }  // ".bak1" etc when the main file was corrupt
        public bool MigratedFromV1 { get; private set; }
        public DateTime? LastSavedUtc { get; private set; }
        public string LastSaveError { get; private set; }
        public void NoteSaveError(string message) { LastSaveError = message; }

        static byte[] DefaultWrap(byte[] key)
        {
#if NET8_0_OR_GREATER
            return key;
#else
            return ProtectedData.Protect(key, null, DataProtectionScope.CurrentUser);
#endif
        }

        static byte[] DefaultUnwrap(byte[] blob)
        {
#if NET8_0_OR_GREATER
            return blob;
#else
            return ProtectedData.Unprotect(blob, null, DataProtectionScope.CurrentUser);
#endif
        }

        public sealed class LoadResult
        {
            public string Payload;
            public int Format;      // 0 empty | 1 legacy line-json | 2 v2 snapshot
            public bool Recovered;
        }

        sealed class OpenOutcome
        {
            public string Payload;
            public byte[] Key;
            public string ErrKind;
            public string ErrDetail;
        }

        static OpenOutcome Err(string kind, string detail)
        {
            return new OpenOutcome { ErrKind = kind, ErrDetail = detail ?? "" };
        }

        /// Reads & decrypts one PCW2 blob. Never throws; failures are classified.
        OpenOutcome TryOpen(string path)
        {
            byte[] blob;
            try
            {
                if (!File.Exists(path)) return Err("missing", "no such file");
                blob = File.ReadAllBytes(path);
            }
            catch (IOException ex) { return Err("io", ex.Message); }
            catch (UnauthorizedAccessException ex) { return Err("io", ex.Message); }
            catch (Exception ex) { return Err("io", ex.Message); }

            try
            {
                if (blob == null || blob.Length < 4 + 2 + 12 + V3.TagBytes) return Err("corrupt", "file too short");
                if (!(blob[0] == 'P' && blob[1] == 'C' && blob[2] == 'W' && blob[3] == '2')) return Err("corrupt", "bad magic");
                int wlen = blob[4] | (blob[5] << 8);
                if (wlen <= 0 || 6 + wlen + 12 + V3.TagBytes > blob.Length) return Err("corrupt", "bad wrapped-key length");
                byte[] wrapped = V3.Slice(blob, 6, wlen);
                byte[] key;
                try { key = UnwrapKey(wrapped); }
                catch (Exception ex) { return Err("keyUnavailable", ex.Message); }
                if (key == null || key.Length != 32) return Err("corrupt", "unwrapped key is not 32 bytes");
                byte[] nonce = V3.Slice(blob, 6 + wlen, 12);
                byte[] sealedBox = V3.Slice(blob, 6 + wlen + 12, blob.Length - (6 + wlen + 12));
                byte[] plain;
                try { plain = V3.GcmOpen(key, nonce, sealedBox, Aad); }
                catch (V3Exception ex) { return Err(ex.Kind == "auth" ? "keyMismatch" : "corrupt", ex.Message); }
                catch (CryptographicException ex) { return Err("keyMismatch", ex.Message); }
                string json;
                try { json = new UTF8Encoding(false, true).GetString(plain); }
                catch (ArgumentException) { return Err("corrupt", "snapshot is not valid UTF-8"); }
                if (V3.ParseObject(json) == null) return Err("corrupt", "snapshot is not a JSON object");
                return new OpenOutcome { Payload = json, Key = key };
            }
            catch (Exception ex) { return Err("corrupt", ex.Message); }
        }

        /// Detailed load: v2 file → rolling backup recovery → legacy v1 migration → empty.
        public LoadResult LoadDetailed()
        {
            LockKind = null; LockDetail = null; RecoveredFrom = null; MigratedFromV1 = false;

            if (File.Exists(filePath))
            {
                var main = TryOpen(filePath);
                if (main.Payload != null)
                {
                    dataKey = main.Key;
                    return new LoadResult { Payload = main.Payload, Format = 2 };
                }
                string kind = main.ErrKind, detail = main.ErrDetail;
                for (int i = 1; i <= 3; i++)
                {
                    string bp = BackupPath(i);
                    if (!File.Exists(bp)) continue;
                    var b = TryOpen(bp);
                    if (b.Payload != null)
                    {
                        dataKey = b.Key;
                        RecoveredFrom = ".bak" + i.ToString(CultureInfo.InvariantCulture);
                        return new LoadResult { Payload = b.Payload, Format = 2, Recovered = true };
                    }
                }
                LockKind = kind;
                LockDetail = detail;
                return null;
            }

            if (File.Exists(legacyPath))
            {
                byte[] enc;
                try { enc = File.ReadAllBytes(legacyPath); }
                catch (IOException ex) { LockKind = "io"; LockDetail = ex.Message; return null; }
                catch (UnauthorizedAccessException ex) { LockKind = "io"; LockDetail = ex.Message; return null; }
                catch (Exception ex) { LockKind = "io"; LockDetail = ex.Message; return null; }
                if (enc == null || enc.Length == 0) { LockKind = "corrupt"; LockDetail = "legacy vault file is empty"; return null; }
                byte[] raw;
                try { raw = UnwrapLegacy(enc); }
                catch (Exception ex) { LockKind = "keyUnavailable"; LockDetail = "DPAPI unwrap failed: " + ex.Message; return null; }
                if (raw == null || raw.Length == 0) { LockKind = "corrupt"; LockDetail = "legacy vault decoded to nothing"; return null; }
                string payload;
                try { payload = new UTF8Encoding(false, true).GetString(raw); }
                catch (ArgumentException) { LockKind = "corrupt"; LockDetail = "legacy payload is not valid UTF-8"; return null; }
                // Pre-migration backup: preserve the raw v1 blob next to the (untouched) original.
                try { File.Copy(legacyPath, legacyPath + ".bak1", true); } catch (Exception) { }
                MigratedFromV1 = true;
                dataKey = V3.Random(32);
                return new LoadResult { Payload = payload, Format = 1 };
            }

            return new LoadResult { Format = 0 };
        }

        /// Explicit user-triggered recovery: returns the backup name that worked (".bak1") or null.
        public string RecoverFromBackup()
        {
            for (int i = 1; i <= 3; i++)
            {
                string bp = BackupPath(i);
                if (!File.Exists(bp)) continue;
                var b = TryOpen(bp);
                if (b.Payload != null)
                {
                    dataKey = b.Key;
                    RecoveredFrom = ".bak" + i.ToString(CultureInfo.InvariantCulture);
                    LockKind = null;
                    LockDetail = null;
                    return RecoveredFrom;
                }
            }
            return null;
        }

        /// Payload of the recovered backup (only valid right after RecoverFromBackup succeeded).
        public string OpenBackupPayload(string backupName)
        {
            if (string.IsNullOrEmpty(backupName)) return null;
            var b = TryOpen(filePath + backupName);
            if (b.Payload != null) { dataKey = b.Key; return b.Payload; }
            return null;
        }

        /// Moves the unreadable main file aside (never deletes it) so a fresh vault can start.
        public string QuarantineMainFile()
        {
            if (!File.Exists(filePath)) return null;
            string q = filePath + ".locked-" + UtcNow().ToString("yyyyMMdd-HHmmss", CultureInfo.InvariantCulture);
            File.Move(filePath, q);
            return q;
        }

        /// Secure erase: v2 file, tmp, rolling backups, quarantined files AND the legacy v1 vault.
        /// Remote devices are untouched (this is a local-only wipe).
        public void WipeLocal()
        {
            foreach (string p in new[] { filePath, filePath + ".tmp" })
                try { if (File.Exists(p)) File.Delete(p); } catch (Exception) { }
            for (int i = 1; i <= 3; i++)
                try { if (File.Exists(BackupPath(i))) File.Delete(BackupPath(i)); } catch (Exception) { }
            try
            {
                string dir = Path.GetDirectoryName(filePath);
                string name = Path.GetFileName(filePath);
                if (!string.IsNullOrEmpty(dir) && Directory.Exists(dir))
                    foreach (string p in Directory.GetFiles(dir, name + ".locked-*"))
                        try { File.Delete(p); } catch (Exception) { }
            }
            catch (Exception) { }
            foreach (string p in new[] { legacyPath, legacyPath + ".tmp", legacyPath + ".bak1", legacyPath + ".bak2", legacyPath + ".bak3" })
                try { if (File.Exists(p)) File.Delete(p); } catch (Exception) { }
            dataKey = null;
            LockKind = null;
            LockDetail = null;
            RecoveredFrom = null;
            MigratedFromV1 = false;
        }

        /// Rotates .bak1 <- main, .bak2 <- .bak1, .bak3 <- .bak2 — at most once per day
        /// (or when forced, e.g. right before a migration overwrite).
        /// NEVER rotates an unreadable/corrupt main over a good backup: a corrupt file
        /// is left in place (the caller decides) and the healthy .bak chain is preserved.
        public void RotateBackups(bool force)
        {
            if (!File.Exists(filePath)) return;
            if (TryOpen(filePath).Payload == null) return;
            DateTime now = UtcNow();
            if (!force && lastBackupUtc != DateTime.MinValue && (now - lastBackupUtc).TotalDays < 1.0) return;
            for (int i = 3; i >= 2; i--)
            {
                string src = BackupPath(i - 1), dst = BackupPath(i);
                try { if (File.Exists(src)) File.Copy(src, dst, true); } catch (Exception) { }
            }
            try { File.Copy(filePath, BackupPath(1), true); } catch (Exception) { }
            lastBackupUtc = now;
        }

        /// Atomic durable write of a v2 snapshot JSON. Throws on IO/crypto failure (caller decides).
        public void Save(string snapshotJson, bool rotateBackups = true)
        {
            if (dataKey == null || dataKey.Length != 32) dataKey = V3.Random(32);
            byte[] wrapped = WrapKey(dataKey);
            if (wrapped == null || wrapped.Length == 0 || wrapped.Length > 0xFFFF) throw new CryptographicException("wrapped key invalid");
            byte[] nonce = V3.Random(12);
            byte[] sealedBox = V3.GcmSeal(dataKey, nonce, V3.Utf8(snapshotJson), Aad);
            var blob = new byte[4 + 2 + wrapped.Length + 12 + sealedBox.Length];
            blob[0] = (byte)'P'; blob[1] = (byte)'C'; blob[2] = (byte)'W'; blob[3] = (byte)'2';
            blob[4] = (byte)wrapped.Length; blob[5] = (byte)(wrapped.Length >> 8);
            Buffer.BlockCopy(wrapped, 0, blob, 6, wrapped.Length);
            Buffer.BlockCopy(nonce, 0, blob, 6 + wrapped.Length, 12);
            Buffer.BlockCopy(sealedBox, 0, blob, 6 + wrapped.Length + 12, sealedBox.Length);

            string dir = Path.GetDirectoryName(filePath);
            if (!string.IsNullOrEmpty(dir)) Directory.CreateDirectory(dir);
            if (rotateBackups) RotateBackups(false);
            string tmp = filePath + "." + Guid.NewGuid().ToString("N") + ".tmp";
            try
            {
                using (var fs = new FileStream(tmp, FileMode.CreateNew, FileAccess.Write, FileShare.None))
                {
                    fs.Write(blob, 0, blob.Length);
                    fs.Flush(true);
                }
                if (File.Exists(filePath)) File.Replace(tmp, filePath, null);
                else File.Move(tmp, filePath);
            }
            finally { try { File.Delete(tmp); } catch (Exception) { } }
            LastSavedUtc = UtcNow();
            LastSaveError = null;
        }

        // ---- IPinboardVault bridge (unused by the v2 store path; keeps the interface satisfied) ----
        public byte[] LoadBytes() { return null; }
        public void SaveBytes(byte[] plainUtf8) { }

        public static string PcVaultSeal(string snapshotJson, string password)
        {
            return Encoding.UTF8.GetString(PinSyncCore.SealVault(PinSyncCore.VaultPassword(password),
                V3.Random(16), V3.Random(12), V3.Utf8(snapshotJson), PinSyncCore.VaultIter));
        }

        public static string PcVaultOpen(string envelopeJson, string password, out string payload)
        {
            payload = null;
            if (Encoding.UTF8.GetByteCount(envelopeJson ?? "") > PinSyncCore.VaultMaxFileBytes)
                return "备份文件超过 64 MiB 限制";
            try
            {
                byte[] plain = PinSyncCore.OpenVault(V3.Utf8(envelopeJson ?? ""), PinSyncCore.VaultPassword(password));
                payload = new UTF8Encoding(false, true).GetString(plain);
                return null;
            }
            catch (PinSyncCore.PinSyncException ex)
            {
                return ex.Kind == PinSyncCore.VaultAuthError ? "密码错误或备份已损坏" : "备份格式无效";
            }
            catch (ArgumentException) { return "备份内容或密码格式无效"; }
        }

    }

    /// Local pinboard retention policy (Settings tab 3): what happens to the vault at startup.
    static class PinboardRetention
    {
        public const string Keep = "keep";                  // 保留（默认，更新/重启不清空）
        public const string ClearOnLaunch = "clearOnLaunch";   // 每次启动清空本机常驻库
        public const string ClearOnUpgrade = "clearOnUpgrade"; // 版本升级后清空（高敏模式）

        /// storedVersion = the app version recorded last launch ("" = first run / unknown).
        public static bool ShouldClear(string policy, string storedVersion, string currentVersion)
        {
            switch ((policy ?? Keep).Trim())
            {
                case ClearOnLaunch:
                    return true;
                case ClearOnUpgrade:
                    return !string.IsNullOrEmpty(currentVersion) && storedVersion != currentVersion;
                default:
                    return false;
            }
        }
    }

    /// Persistent grouped Pinboard: built-in 常用 & 密钥 plus custom groups.
    /// Zero external serializer deps so it runs identically on .NET 4.8 and .NET 8 unit tests.
    /// Vault v2: on ANY load error the store enters a read-only locked state and NEVER writes.
    sealed class PinboardStore
    {
        public const string RecentTabName = "最近";
        public const string CommonGroupName = "常用";
        public const string SecretGroupName = "密钥";
        public const string CommonGroupId = "common";
        public const string SecretGroupId = "secret";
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
        readonly PinboardVaultV2 vault2;    // non-null when backed by the v2 container
        List<PinGroup> groups = new List<PinGroup>();
        List<PinnedItem> items = new List<PinnedItem>();
        List<VaultTomb> tombs = new List<VaultTomb>();
        readonly object gate = new object();
        long revCounter, floorC, floorK;
        bool locked;
        string lockKind;
        string lockReason;

        public event Action Changed;
        public event Action ReplicaReset;
        public event Action Imported;

        /// Legacy v1-backed store (in-memory / DPAPI whole-blob vaults).
        public PinboardStore(IPinboardVault vault)
        {
            this.vault = vault;
            Load();
        }

        /// Vault v2-backed store with classified errors + read-only lock on failure.
        public PinboardStore(PinboardVaultV2 vault)
        {
            this.vault = vault;
            vault2 = vault;
            Load();
        }

        // ------------------------------------------------------------------ lock state

        /// True when the vault could not be read/decrypted. The store is read-only and
        /// every write is refused so the on-disk file can NEVER be overwritten.
        public bool IsLocked { get { lock (gate) { return locked; } } }
        /// io | corrupt | keyUnavailable | keyMismatch
        public string LockErrorKind { get { lock (gate) { return lockKind; } } }
        public string LockReason { get { lock (gate) { return lockReason; } } }

        public DateTime? LastSavedUtc { get { return vault2 == null ? null : vault2.LastSavedUtc; } }
        public string RecoveredFrom { get { return vault2 == null ? null : vault2.RecoveredFrom; } }
        public bool MigratedFromV1 { get { return vault2 != null && vault2.MigratedFromV1; } }
        public string LastSaveError { get { return vault2 == null ? null : vault2.LastSaveError; } }

        /// Diagnostic line for Settings — counts & storage status only, zero plaintext.
        public string DiagnosticsLine()
        {
            lock (gate)
            {
                int n = 0;
                for (int i = 0; i < items.Count; i++) if (!items[i].Del) n++;
                string status;
                if (locked)
                    status = "已锁定（" + (lockKind ?? "error") + "）· 本地文件未被改写";
                else if (vault2 != null)
                    status = "AES-256-GCM + DPAPI 加密存储";
                else
                    status = "DPAPI 加密存储";
                string saved = "";
                if (vault2 != null && vault2.LastSavedUtc.HasValue)
                    saved = " · 上次保存 " + vault2.LastSavedUtc.Value.ToLocalTime().ToString("yyyy-MM-dd HH:mm:ss", CultureInfo.InvariantCulture);
                if (vault2 != null && !string.IsNullOrEmpty(vault2.LastSaveError))
                    saved += " · 写入异常";
                return n.ToString(CultureInfo.InvariantCulture) + " 条 · " + status + saved;
            }
        }

        // ------------------------------------------------------------------ queries

        public List<PinGroup> Groups
        {
            get
            {
                lock (gate)
                {
                    var res = new List<PinGroup>();
                    for (int i = 0; i < groups.Count; i++) if (!groups[i].Del) res.Add(groups[i]);
                    return res;
                }
            }
        }

        public List<PinnedItem> AllItems
        {
            get
            {
                lock (gate)
                {
                    var res = new List<PinnedItem>();
                    for (int i = 0; i < items.Count; i++) if (!items[i].Del) res.Add(items[i]);
                    return res;
                }
            }
        }

        public PinGroup FindGroup(string name)
        {
            lock (gate) { return FindGroupLocked(name); }
        }

        public PinGroup FindGroupById(string id)
        {
            lock (gate)
            {
                for (int i = 0; i < groups.Count; i++)
                    if (!groups[i].Del && groups[i].Id == id) return groups[i];
                return null;
            }
        }

        PinGroup FindGroupLocked(string name)
        {
            for (int i = 0; i < groups.Count; i++)
                if (!groups[i].Del && groups[i].Name == name) return groups[i];
            return null;
        }

        public List<PinnedItem> ItemsIn(string groupName)
        {
            lock (gate)
            {
                var res = new List<PinnedItem>();
                for (int i = 0; i < items.Count; i++)
                    if (!items[i].Del && items[i].GroupName == groupName) res.Add(items[i]);
                return res;
            }
        }

        public PinnedItem FindItem(string id)
        {
            lock (gate)
            {
                for (int i = 0; i < items.Count; i++)
                    if (!items[i].Del && items[i].Id == id) return items[i];
                return null;
            }
        }

        public int CountIn(string groupName)
        {
            lock (gate)
            {
                int c = 0;
                for (int i = 0; i < items.Count; i++)
                    if (!items[i].Del && items[i].GroupName == groupName) c++;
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

        /// 备注名会明文显示 — validates a user-entered secret remark title.
        /// Returns null when safe; otherwise a user-facing error string.
        /// Blocks empty titles, the secret value itself, and any >=8-char chunk of the secret.
        public static string ValidateSecretTitle(string title, string secretText)
        {
            string t = CleanTitle(title);
            string s = (secretText ?? "").Trim();
            if (t.Length == 0) return "备注名不能为空";
            if (s.Length > 0)
            {
                if (string.Equals(t, s, StringComparison.Ordinal)) return "备注名不能就是密钥本身";
                if (t.Length >= 8 && s.IndexOf(t, StringComparison.Ordinal) >= 0) return "备注名不能包含密钥内容";
            }
            return null;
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

        // ------------------------------------------------------------------ mutations (all refused while locked)

        public PinGroup AddGroup(string name, string colorHex)
        {
            string n = CleanName(name);
            if (string.IsNullOrEmpty(n) || n == RecentTabName) return null;
            PinGroup created;
            lock (gate)
            {
                if (locked) return null;
                if (FindGroupLocked(n) != null || groups.Count(g => !g.IsBuiltIn && !g.Del) >= PinSyncCore.MaxGroups) return null;
                created = new PinGroup
                {
                    Id = Guid.NewGuid().ToString("D"),
                    Name = n,
                    ColorHex = string.IsNullOrWhiteSpace(colorHex) ? "#FF5A36" : colorHex.Trim(),
                    IsBuiltIn = false,
                    Rev = ++revCounter,
                    By = ActorTag(),
                    Ord = ++revCounter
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
                if (locked) return false;
                PinGroup g = null;
                for (int i = 0; i < groups.Count; i++)
                    if (!groups[i].Del && groups[i].Id == groupId) { g = groups[i]; break; }
                if (g == null || g.IsBuiltIn) return false;
                PinGroup dup = FindGroupLocked(n);
                if (dup != null && dup != g) return false;
                string old = g.Name;
                g.Name = n;
                g.Rev = ++revCounter;
                g.By = ActorTag();
                for (int i = 0; i < items.Count; i++)
                    if (!items[i].Del && items[i].GroupName == old) items[i].GroupName = n;
                PersistLocked();
            }
            RaiseChanged();
            return true;
        }

        public bool DeleteGroup(string groupId)
        {
            lock (gate)
            {
                if (locked) return false;
                int idx = -1;
                for (int i = 0; i < groups.Count; i++)
                    if (!groups[i].Del && groups[i].Id == groupId) { idx = i; break; }
                if (idx < 0 || groups[idx].IsBuiltIn) return false;
                string old = groups[idx].Name;
                string gid = groups[idx].Id;
                groups.RemoveAt(idx);
                AddTombLocked(gid, "group");
                for (int i = 0; i < items.Count; i++)
                    if (!items[i].Del && items[i].GroupName == old)
                    {
                        items[i].GroupName = CommonGroupName;
                        if (items[i].Gid.Length == 0) items[i].Gid = CommonGroupId;
                        items[i].Rev = ++revCounter;
                        items[i].By = ActorTag();
                    }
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
                if (locked) return null;
                PinGroup grp = FindGroupLocked(groupName);
                if (grp == null) return null;
                bool isSecret = grp.IsSecretGroup || looksSecret;
                for (int i = 0; i < items.Count; i++)
                {
                    if (!items[i].Del && items[i].Text == text && items[i].GroupName == groupName)
                    {
                        var existing = items[i];
                        items.RemoveAt(i);
                        string ct = CleanTitle(title);
                        if (!string.IsNullOrEmpty(ct)) existing.Title = ct;
                        if (existing.Secret != isSecret)
                        {
                            AddTombLocked(existing.Id, "item", ++revCounter, ActorTag(), existing.Secret);
                            existing.Id = Guid.NewGuid().ToString("D");
                            existing.Secret = isSecret;
                        }
                        existing.Rev = ++revCounter;
                        existing.By = ActorTag();
                        existing.Ord = ++revCounter;
                        items.Insert(0, existing);
                        PersistLocked();
                        res = existing;
                        goto done;
                    }
                }
                if (items.Count(it => !it.Del) >= PinSyncCore.MaxItems) return null;
                string finalTitle = CleanTitle(title);
                if (string.IsNullOrEmpty(finalTitle))
                    finalTitle = SuggestedTitle(text, source, isSecret);
                res = new PinnedItem
                {
                    Id = Guid.NewGuid().ToString("D"),
                    Title = finalTitle,
                    Text = text,
                    Gid = grp.Id,
                    GroupName = groupName,
                    Source = source ?? "",
                    CreatedAtUnix = ToUnixSeconds(DateTime.UtcNow),
                    Rev = ++revCounter,
                    By = ActorTag(),
                    Secret = isSecret,
                    Ord = ++revCounter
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
                if (locked) return false;
                for (int i = 0; i < items.Count; i++)
                {
                    if (!items[i].Del && items[i].Id == id)
                    {
                        items[i].Title = t;
                        items[i].Rev = ++revCounter;
                        items[i].By = ActorTag();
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
                if (locked) return false;
                PinGroup grp = FindGroupLocked(targetGroup);
                if (grp == null) return false;
                for (int i = 0; i < items.Count; i++)
                {
                    if (!items[i].Del && items[i].Id == id)
                    {
                        if (items[i].GroupName == targetGroup) return true;
                        var it = items[i];
                        items.RemoveAt(i);
                        if (grp.IsSecretGroup && !it.Secret)
                        {
                            AddTombLocked(it.Id, "item", ++revCounter, ActorTag(), false);
                            it.Id = Guid.NewGuid().ToString("D");
                            it.Secret = true;
                        }
                        it.GroupName = targetGroup;
                        it.Gid = grp.Id;
                        it.Rev = ++revCounter;
                        it.By = ActorTag();
                        it.Ord = ++revCounter;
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
                if (locked) return false;
                for (int i = items.Count - 1; i >= 0; i--)
                {
                    if (!items[i].Del && items[i].Id == id)
                    {
                        AddTombLocked(items[i].Id, "item");
                        items.RemoveAt(i);
                        removed = true;
                    }
                }
                if (removed) PersistLocked();
            }
            if (removed) RaiseChanged();
            return removed;
        }

        /// Clears ALL pinboard contents (items, custom groups, tombstones) and persists the
        /// now-empty vault — used by the 每次启动清空 / 升级清空 retention policies.
        /// Refused while locked: the unreadable file is never touched.
        public bool WipeContents()
        {
            lock (gate)
            {
                if (locked) return false;
                items.Clear();
                tombs.Clear();
                for (int i = groups.Count - 1; i >= 0; i--)
                    if (!groups[i].IsBuiltIn) groups.RemoveAt(i);
                EnsureBuiltInGroupsLocked();
                revCounter++;
                floorC = floorK = 0;
                if (vault2 != null) vault2.WipeLocal();
                PersistLocked();
            }
            RaiseReplicaReset();
            RaiseChanged();
            return true;
        }

        // ------------------------------------------------------------------ vault recovery / backup / export

        /// Re-runs the load path. Returns true when the vault unlocked.
        public bool RetryLoad()
        {
            Load();
            bool unlocked = !IsLocked;
            if (unlocked) RaiseReplicaReset();
            RaiseChanged();
            return unlocked;
        }

        /// Restores the newest readable rolling backup (.bak1..3), rewrites the main file.
        /// Returns the backup name that worked, or null.
        public string RecoverFromBackup()
        {
            if (vault2 == null) return null;
            string used = vault2.RecoverFromBackup();   // sets dataKey + clears lock on first good backup
            if (used == null) return null;
            string payload = vault2.OpenBackupPayload(used);
            if (payload == null) return null;
            lock (gate)
            {
                groups.Clear(); items.Clear(); tombs.Clear(); floorC = floorK = 0;
                locked = false; lockKind = null; lockReason = null;
                DeserializeV2Locked(payload);
                EnsureBuiltInGroupsLocked();
                PersistLocked();
            }
            RaiseReplicaReset();
            RaiseChanged();
            return used;
        }

        /// Moves the unreadable main file aside (filename.locked-<ts>) and starts a fresh empty vault.
        /// The corrupted file is preserved on disk — nothing is deleted.
        public bool NewEmptyVault()
        {
            if (vault2 == null) return false;
            try { vault2.QuarantineMainFile(); } catch (Exception) { }
            lock (gate)
            {
                locked = false; lockKind = null; lockReason = null;
                groups.Clear(); items.Clear(); tombs.Clear(); floorC = floorK = 0;
                EnsureBuiltInGroupsLocked();
                PersistLocked();
            }
            RaiseReplicaReset();
            RaiseChanged();
            return true;
        }

        /// Secure erase of every local vault artifact: v2 file, tmp, rolling backups,
        /// quarantined files, legacy v1 file + its backups. Remote devices are NOT affected.
        public bool WipeLocalVault()
        {
            if (vault2 == null) return false;
            lock (gate)
            {
                vault2.WipeLocal();
                locked = false; lockKind = null; lockReason = null;
                groups.Clear(); items.Clear(); tombs.Clear(); floorC = floorK = 0;
                EnsureBuiltInGroupsLocked();
            }
            RaiseReplicaReset();
            RaiseChanged();
            return true;
        }

        /// Exports the current snapshot as a .pcvault encrypted backup (PBKDF2 + AES-256-GCM).
        public bool ExportEncrypted(string path, string password, out string error)
        {
            error = null;
            if (!PinSyncCore.ValidVaultPassphrase(password)) { error = "备份密码至少需要 8 个字符"; return false; }
            string snapshot;
            lock (gate)
            {
                if (locked) { error = "请先解锁本机常驻库"; return false; }
                var state = SyncSnapshot();
                if (state.G.Count(g => !g.Del) != groups.Count(g => !g.IsBuiltIn && !g.Del) ||
                    state.I.Count(it => !it.Del) != items.Count(it => !it.Del))
                { error = "有条目超出备份格式限制"; return false; }
                snapshot = Encoding.UTF8.GetString(PinSyncCore.VaultPlaintext(state, NowMilliseconds(),
                    state.I.Any(it => !it.Del && it.Secret)));
            }
            try
            {
                string env = PinboardVaultV2.PcVaultSeal(snapshot, password);
                string dir = Path.GetDirectoryName(path);
                if (!string.IsNullOrEmpty(dir)) Directory.CreateDirectory(dir);
                string tmp = path + ".tmp";
                using (var fs = new FileStream(tmp, FileMode.Create, FileAccess.Write, FileShare.None))
                {
                    byte[] b = V3.Utf8(env);
                    fs.Write(b, 0, b.Length);
                    fs.Flush(true);
                }
                if (File.Exists(path)) File.Replace(tmp, path, null);
                else File.Move(tmp, path);
                return true;
            }
            catch (Exception ex) { error = ex.Message; return false; }
        }

        public static System.Threading.Tasks.Task<T> RunVaultWork<T>(Func<T> work)
        {
            return System.Threading.Tasks.Task.Run(work);
        }

        public bool ImportEncryptedFile(string path, string password, out string error)
        {
            error = null;
            try
            {
                if (new FileInfo(path).Length > PinSyncCore.VaultMaxFileBytes)
                { error = "备份文件超过 64 MiB 限制"; return false; }
                using (var stream = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.Read))
                {
                    if (stream.Length > PinSyncCore.VaultMaxFileBytes)
                    { error = "备份文件超过 64 MiB 限制"; return false; }
                    using (var reader = new BinaryReader(stream))
                    {
                        byte[] bytes = reader.ReadBytes((int)stream.Length);
                        if (stream.Position != stream.Length) { error = "读取备份时文件发生变化"; return false; }
                        return ImportEncrypted(new UTF8Encoding(false, true).GetString(bytes), password, out error);
                    }
                }
            }
            catch (Exception ex) { error = ex.Message; return false; }
        }

        public bool ImportEncrypted(string envelopeJson, string password, out string error)
        {
            error = null;
            if (vault2 == null) { error = "当前库不支持导入"; return false; }
            string payload;
            error = PinboardVaultV2.PcVaultOpen(envelopeJson, password, out payload);
            if (error != null) return false;

            var root = V3.ParseObject(payload);
            var g = V3.Get(root, "g") as List<object>;
            var i = V3.Get(root, "i") as List<object>;
            var scopes = V3.Get(root, "sc") as List<object>;
            long? exportedAt = V3.Int(V3.Get(root, "exported_at"));
            if (root == null || root.Count != 5 || V3.Int(V3.Get(root, "v")) != 1 ||
                exportedAt == null || exportedAt < 0 || g == null || i == null ||
                scopes == null || scopes.Count < 1 || scopes.Count > 2 || (scopes[0] as string) != "c" ||
                (scopes.Count == 2 && (scopes[1] as string) != "k"))
            { error = "备份内容格式无效"; return false; }
            if (g.Count > PinSyncCore.MaxGroups || i.Count > PinSyncCore.MaxItems)
            { error = "备份中的分组或条目数量超出上限"; return false; }

            var state = PinSyncCore.DecodeState(root);
            if (state.G.Count != g.Count || state.I.Count != i.Count ||
                state.G.Any(x => x.Del || !x.Valid()) ||
                state.I.Any(x => x.Del || !x.Valid() || (x.Secret && scopes.Count != 2)) ||
                state.G.Select(x => x.Id).Distinct().Count() != g.Count ||
                state.I.Select(x => x.Id).Distinct().Count() != i.Count)
            { error = "备份中的分组或条目无效"; return false; }

            if (!ReplaceWithReplica(state, true, out error)) return false;
            RaiseReplicaReset();
            RaiseChanged();
            var imported = Imported;
            if (imported != null) imported();
            return true;
        }

        static long NowMilliseconds()
        {
            return (long)(DateTime.UtcNow - new DateTime(1970, 1, 1, 0, 0, 0, DateTimeKind.Utc)).TotalMilliseconds;
        }

        public PinSyncCore.State SyncSnapshot()
        {
            lock (gate)
            {
                var state = new PinSyncCore.State { Fc = floorC, Fk = floorK };
                foreach (var g in groups)
                {
                    if (g.IsBuiltIn || g.Del) continue;
                    var record = new PinSyncCore.Group { Id = g.Id, Name = g.Name, Color = g.ColorHex.ToUpperInvariant(),
                        Rev = Math.Max(1, g.Rev), By = PinSyncCore.IsBy(g.By) ? g.By : PinSyncCore.SystemBy, Ord = g.Ord };
                    if (record.Valid()) state.G.Add(record);
                }
                foreach (var it in items)
                {
                    if (it.Del) continue;
                    var record = new PinSyncCore.Item { Id = it.Id, Gid = it.Gid, Title = it.Title, Text = it.Text,
                        Secret = it.Secret, Src = it.Source, Cat = it.CreatedAtUnix * 1000 + it.CreatedAtRemainder,
                        Rev = Math.Max(1, it.Rev), By = PinSyncCore.IsBy(it.By) ? it.By : PinSyncCore.SystemBy, Ord = it.Ord };
                    if (record.Valid()) state.I.Add(record);
                }
                foreach (var t in tombs)
                {
                    if (t.Kind == "group")
                    {
                        var g = new PinSyncCore.Group { Id = t.Id, Rev = t.Rev, By = t.By, Del = true };
                        if (g.Valid() && state.FindGroup(g.Id) == null) state.G.Add(g);
                    }
                    else
                    {
                        var it = new PinSyncCore.Item { Id = t.Id, Rev = t.Rev, By = t.By, Del = true, Secret = t.Secret };
                        if (it.Valid() && state.FindItem(it.Id) == null) state.I.Add(it);
                    }
                }
                return state;
            }
        }

        public bool ReplaceWithReplica(PinSyncCore.State state, bool importing, out string error)
        {
            error = null;
            lock (gate)
            {
                if (vault2 == null || (locked && !importing)) { error = "本机常驻库未解锁"; return false; }
                var nextGroups = state.G.Where(g => !g.Del).OrderBy(g => g.Ord).Select(g => new PinGroup
                    { Id = g.Id, Name = g.Name, ColorHex = g.Color, Rev = g.Rev, By = g.By, Ord = g.Ord }).ToList();
                var groupNames = nextGroups.ToDictionary(g => g.Id, g => g.Name);
                var nextItems = new List<PinnedItem>();
                foreach (var it in state.I.Where(it => !it.Del).OrderByDescending(it => it.Ord))
                {
                    string name;
                    if (it.Gid == SecretGroupId) name = SecretGroupName;
                    else if (!groupNames.TryGetValue(it.Gid, out name)) name = CommonGroupName;
                    nextItems.Add(new PinnedItem { Id = it.Id, Gid = it.Gid, GroupName = name, Title = it.Title,
                        Text = it.Text, Secret = it.Secret, Source = it.Src, Rev = it.Rev, By = it.By, Ord = it.Ord,
                        CreatedAtUnix = it.Cat / 1000, CreatedAtRemainder = it.Cat % 1000 });
                }
                var nextTombs = state.G.Where(g => g.Del).Select(g => new VaultTomb { Id = g.Id, Kind = "group", Rev = g.Rev, By = g.By })
                    .Concat(state.I.Where(it => it.Del).Select(it => new VaultTomb { Id = it.Id, Rev = it.Rev, By = it.By, Secret = it.Secret })).ToList();
                if (!importing)
                {
                    var current = SyncSnapshot();
                    nextGroups.AddRange(groups.Where(g => !g.IsBuiltIn && current.FindGroup(g.Id) == null && !groupNames.ContainsKey(g.Id)));
                    nextItems.AddRange(items.Where(it => current.FindItem(it.Id) == null && state.FindItem(it.Id) == null));
                }
                nextGroups.Insert(0, new PinGroup { Id = SecretGroupId, Name = SecretGroupName, ColorHex = "#FF5A36", IsBuiltIn = true });
                nextGroups.Insert(0, new PinGroup { Id = CommonGroupId, Name = CommonGroupName, ColorHex = "#FF5A36", IsBuiltIn = true });

                var oldGroups = groups; var oldItems = items; var oldTombs = tombs;
                long previousC = floorC, previousK = floorK, previousRev = revCounter;
                groups = nextGroups; items = nextItems; tombs = nextTombs;
                floorC = state.Fc; floorK = state.Fk;
                revCounter = state.G.Select(g => Math.Max(g.Rev, g.Ord)).Concat(state.I.Select(it => Math.Max(it.Rev, it.Ord)))
                    .Concat(new[] { previousRev, floorC, floorK }).Max();
                try { vault2.Save(SerializeV2Locked(), !importing); }
                catch (Exception ex)
                {
                    groups = oldGroups; items = oldItems; tombs = oldTombs;
                    floorC = previousC; floorK = previousK; revCounter = previousRev;
                    error = ex.Message;
                    return false;
                }
                locked = false; lockKind = null; lockReason = null;
            }
            if (!importing) RaiseChanged();
            return true;
        }

        void RaiseReplicaReset()
        {
            var handler = ReplicaReset;
            if (handler != null) handler();
        }

        void RaiseChanged()
        {
            var h = Changed;
            if (h != null) h();
        }

        void AddTombLocked(string id, string kind)
        {
            AddTombLocked(id, kind, ++revCounter, ActorTag(), false);
        }

        void AddTombLocked(string id, string kind, long rev, string by, bool secret)
        {
            tombs.Add(new VaultTomb { Id = id, Kind = kind, Rev = rev, By = by, At = ToUnixSeconds(DateTime.UtcNow), Secret = secret });
        }

        // ------------------------------------------------------------------ load / persist

        void Load()
        {
            lock (gate)
            {
                groups.Clear();
                items.Clear();
                tombs.Clear();
                floorC = floorK = 0;
                locked = false; lockKind = null; lockReason = null;

                if (vault2 != null)
                {
                    var res = vault2.LoadDetailed();
                    if (res == null)
                    {
                        locked = true;
                        lockKind = vault2.LockKind;
                        lockReason = vault2.LockDetail;
                        EnsureBuiltInGroupsLocked();
                        return;   // NEVER continue to an empty writable store
                    }
                    if (res.Format == 1 && res.Payload != null)
                    {
                        DeserializeLegacyLocked(res.Payload);
                        EnsureBuiltInGroupsLocked();
                        PersistLocked();   // migrate v1 -> v2 immediately (file stays as safety fallback)
                    }
                    else if (res.Format == 2 && res.Payload != null)
                    {
                        DeserializeV2Locked(res.Payload);
                        EnsureBuiltInGroupsLocked();
                        if (res.Recovered) PersistLocked();  // re-seal the recovered snapshot as the main file
                    }
                    else
                    {
                        EnsureBuiltInGroupsLocked();
                    }
                    return;
                }

                if (vault != null)
                {
                    try
                    {
                        byte[] raw = vault.LoadBytes();
                        if (raw != null && raw.Length > 0)
                            DeserializeLegacyLocked(Encoding.UTF8.GetString(raw));
                    }
                    catch (Exception) { }
                }
                EnsureBuiltInGroupsLocked();
            }
        }

        void EnsureBuiltInGroupsLocked()
        {
            EnsureBuiltInAtLocked(0, CommonGroupId, CommonGroupName, "#FF5A36");
            EnsureBuiltInAtLocked(1, SecretGroupId, SecretGroupName, "#FF5A36");
            var validIds = new HashSet<string>(StringComparer.Ordinal);
            var validNames = new HashSet<string>(StringComparer.Ordinal);
            var idToName = new Dictionary<string, string>(StringComparer.Ordinal);
            for (int i = 0; i < groups.Count; i++)
            {
                if (groups[i].Del) continue;
                validIds.Add(groups[i].Id);
                validNames.Add(groups[i].Name);
                idToName[groups[i].Id] = groups[i].Name;
            }
            for (int i = 0; i < items.Count; i++)
            {
                if (items[i].Del) continue;
                if (items[i].Gid.Length > 0 && validIds.Contains(items[i].Gid))
                    items[i].GroupName = idToName[items[i].Gid];
                else if (items[i].GroupName.Length > 0 && validNames.Contains(items[i].GroupName))
                {
                    PinGroup g = FindGroupLocked(items[i].GroupName);
                    if (items[i].Gid.Length == 0) items[i].Gid = g == null ? CommonGroupId : g.Id;
                }
                else
                {
                    items[i].GroupName = CommonGroupName;
                    if (items[i].Gid.Length == 0) items[i].Gid = CommonGroupId;
                }
            }
        }

        void EnsureBuiltInAtLocked(int targetIndex, string stableId, string name, string defaultColor)
        {
            int found = -1;
            for (int i = 0; i < groups.Count; i++)
                if (!groups[i].Del && groups[i].Name == name) { found = i; break; }
            PinGroup g;
            if (found >= 0)
            {
                g = groups[found];
                groups.RemoveAt(found);
                g.IsBuiltIn = true;
                // Normalize built-ins to their stable ids, remapping any item references.
                if (g.Id != stableId)
                {
                    string oldId = g.Id;
                    g.Id = stableId;
                    for (int i = 0; i < items.Count; i++)
                        if (items[i].Gid == oldId) items[i].Gid = stableId;
                }
            }
            else
            {
                g = new PinGroup { Id = stableId, Name = name, ColorHex = defaultColor, IsBuiltIn = true };
            }
            groups.Insert(Math.Min(targetIndex, groups.Count), g);
        }

        void PersistLocked()
        {
            if (locked) return;              // HARD RULE: a locked vault is NEVER overwritten
            try
            {
                if (vault2 != null)
                {
                    vault2.Save(SerializeV2Locked());
                }
                else if (vault != null)
                {
                    string json = SerializeLegacyLocked();
                    vault.SaveBytes(Encoding.UTF8.GetBytes(json));
                }
            }
            catch (Exception ex)
            {
                if (vault2 != null) vault2.NoteSaveError(ex.Message);
            }
        }

        static string ActorTag()
        {
            try
            {
                using (var h = SHA256.Create())
                {
                    byte[] b = h.ComputeHash(V3.Utf8((Environment.MachineName ?? "") + "|PolaClip|Windows"));
                    var sb = new StringBuilder(32);
                    for (int i = 0; i < 16; i++) sb.Append(b[i].ToString("x2", CultureInfo.InvariantCulture));
                    return sb.ToString();
                }
            }
            catch (Exception) { return "00000000000000000000000000000000"; }
        }

        /// Vault v1 line-delimited JSON records (kept for the legacy / in-memory vault path).
        string SerializeLegacyLocked()
        {
            var sb = new StringBuilder();
            sb.Append("{\"v\":1}\n");
            for (int i = 0; i < groups.Count; i++)
            {
                var g = groups[i];
                if (g.Del) continue;
                sb.Append("{\"t\":\"g\",\"id\":").Append(SyncProtocol.JsonString(g.Id))
                  .Append(",\"n\":").Append(SyncProtocol.JsonString(g.Name))
                  .Append(",\"c\":").Append(SyncProtocol.JsonString(g.ColorHex))
                  .Append(",\"b\":").Append(g.IsBuiltIn ? "true" : "false").Append("}\n");
            }
            for (int i = 0; i < items.Count; i++)
            {
                var it = items[i];
                if (it.Del) continue;
                sb.Append("{\"t\":\"i\",\"id\":").Append(SyncProtocol.JsonString(it.Id))
                  .Append(",\"ti\":").Append(SyncProtocol.JsonString(it.Title))
                  .Append(",\"tx\":").Append(SyncProtocol.JsonString(it.Text))
                  .Append(",\"g\":").Append(SyncProtocol.JsonString(it.GroupName))
                  .Append(",\"s\":").Append(SyncProtocol.JsonString(it.Source))
                  .Append(",\"at\":").Append(it.CreatedAtUnix.ToString(CultureInfo.InvariantCulture)).Append("}\n");
            }
            return sb.ToString();
        }

        /// Vault v2 snapshot: {"version":2,"by":..,"saved":..,"seq":..,"groups":[..],"items":[..],"tombstones":[..]}
        string SerializeV2Locked()
        {
            var sb = new StringBuilder();
            sb.Append("{\"version\":2,\"by\":").Append(SyncProtocol.JsonString(ActorTag()))
              .Append(",\"saved\":").Append(ToUnixSeconds(DateTime.UtcNow).ToString(CultureInfo.InvariantCulture))
              .Append(",\"seq\":").Append(revCounter.ToString(CultureInfo.InvariantCulture))
              .Append(",\"fc\":").Append(V3.Dec(floorC)).Append(",\"fk\":").Append(V3.Dec(floorK))
              .Append(",\"groups\":[");
            bool first = true;
            for (int i = 0; i < groups.Count; i++)
            {
                var g = groups[i];
                if (g.Del) continue;
                if (!first) sb.Append(',');
                first = false;
                sb.Append("{\"id\":").Append(SyncProtocol.JsonString(g.Id))
                  .Append(",\"name\":").Append(SyncProtocol.JsonString(g.Name))
                  .Append(",\"color\":").Append(SyncProtocol.JsonString(g.ColorHex))
                  .Append(",\"builtin\":").Append(g.IsBuiltIn ? "true" : "false")
                  .Append(",\"rev\":").Append(g.Rev.ToString(CultureInfo.InvariantCulture))
                  .Append(",\"by\":").Append(SyncProtocol.JsonString(g.By))
                  .Append(",\"del\":false")
                  .Append(",\"ord\":").Append(g.Ord.ToString(CultureInfo.InvariantCulture))
                  .Append('}');
            }
            sb.Append("],\"items\":[");
            first = true;
            for (int i = 0; i < items.Count; i++)
            {
                var it = items[i];
                if (it.Del) continue;
                if (!first) sb.Append(',');
                first = false;
                sb.Append("{\"id\":").Append(SyncProtocol.JsonString(it.Id))
                  .Append(",\"rev\":").Append(it.Rev.ToString(CultureInfo.InvariantCulture))
                  .Append(",\"by\":").Append(SyncProtocol.JsonString(it.By))
                  .Append(",\"del\":false")
                  .Append(",\"gid\":").Append(SyncProtocol.JsonString(it.Gid))
                  .Append(",\"title\":").Append(SyncProtocol.JsonString(it.Title))
                  .Append(",\"text\":").Append(SyncProtocol.JsonString(it.Text))
                  .Append(",\"secret\":").Append(it.Secret ? "true" : "false")
                  .Append(",\"src\":").Append(SyncProtocol.JsonString(it.Source))
                  .Append(",\"cat\":").Append(V3.Dec(it.CreatedAtUnix))
                  .Append(",\"cat_ms_remainder\":").Append(V3.Dec(it.CreatedAtRemainder))
                  .Append(",\"ord\":").Append(it.Ord.ToString(CultureInfo.InvariantCulture))
                  .Append('}');
            }
            sb.Append("],\"tombstones\":[");
            first = true;
            for (int i = 0; i < tombs.Count; i++)
            {
                var t = tombs[i];
                if (!first) sb.Append(',');
                first = false;
                sb.Append("{\"id\":").Append(SyncProtocol.JsonString(t.Id))
                  .Append(",\"kind\":").Append(SyncProtocol.JsonString(t.Kind))
                  .Append(",\"rev\":").Append(t.Rev.ToString(CultureInfo.InvariantCulture))
                  .Append(",\"by\":").Append(SyncProtocol.JsonString(t.By))
                  .Append(",\"at\":").Append(t.At.ToString(CultureInfo.InvariantCulture))
                  .Append(",\"secret\":").Append(t.Secret ? "true" : "false")
                  .Append('}');
            }
            sb.Append("]}");
            return sb.ToString();
        }

        void DeserializeLegacyLocked(string raw)
        {
            string[] lines = raw.Replace("\r\n", "\n").Split('\n');
            var gidByName = new Dictionary<string, string>(StringComparer.Ordinal);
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
                        var g = new PinGroup
                        {
                            Id = string.IsNullOrWhiteSpace(id) ? Guid.NewGuid().ToString("D") : id,
                            Name = name,
                            ColorHex = string.IsNullOrWhiteSpace(color) ? "#FF5A36" : color,
                            IsBuiltIn = string.Equals(bi, "true", StringComparison.OrdinalIgnoreCase)
                        };
                        groups.Add(g);
                        gidByName[name] = g.Id;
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
                        string gname = string.IsNullOrWhiteSpace(g) ? CommonGroupName : g;
                        string gid;
                        if (!gidByName.TryGetValue(gname, out gid)) gid = gname == CommonGroupName ? CommonGroupId : "";
                        items.Add(new PinnedItem
                        {
                            Id = string.IsNullOrWhiteSpace(id) ? Guid.NewGuid().ToString("D") : id,
                            Title = ti ?? "",
                            Text = tx,
                            Gid = gid,
                            GroupName = gname,
                            Source = s ?? "",
                            CreatedAtUnix = unix,
                            Secret = gname == SecretGroupName
                        });
                    }
                }
            }
        }

        static string JStr(Dictionary<string, object> o, string k)
        {
            return V3.StrOf(o, k) ?? "";
        }

        static long JLong(Dictionary<string, object> o, string k, long def)
        {
            long? v = V3.Int(V3.Get(o, k));
            return v.HasValue ? v.Value : def;
        }

        static bool JBool(Dictionary<string, object> o, string k)
        {
            bool? v = V3.Bool(V3.Get(o, k));
            return v.HasValue && v.Value;
        }

        /// All v2 fields are optional on read: unknown/missing values fall back cleanly.
        void DeserializeV2Locked(string json)
        {
            var o = V3.ParseObject(json);
            if (o == null) return;
            floorC = JLong(o, "fc", 0); floorK = JLong(o, "fk", 0);
            long seq = JLong(o, "seq", 0);
            if (seq > revCounter) revCounter = seq;

            var gidToName = new Dictionary<string, string>(StringComparer.Ordinal);
            var garr = V3.Get(o, "groups") as List<object>;
            if (garr != null)
            {
                for (int i = 0; i < garr.Count; i++)
                {
                    var go = garr[i] as Dictionary<string, object>;
                    if (go == null) continue;
                    string id = JStr(go, "id");
                    if (JBool(go, "del"))
                    {
                        if (id.Length > 0) tombs.Add(new VaultTomb { Id = id, Kind = "group", Rev = JLong(go, "rev", 0), By = JStr(go, "by"), At = JLong(go, "at", 0) });
                        continue;
                    }
                    string name = JStr(go, "name");
                    if (name.Length == 0) name = JStr(go, "n");
                    if (name.Length == 0) continue;
                    var g = new PinGroup
                    {
                        Id = id.Length > 0 ? id : Guid.NewGuid().ToString("D"),
                        Name = name,
                        ColorHex = JStr(go, "color").Length > 0 ? JStr(go, "color") : "#FF5A36",
                        IsBuiltIn = JBool(go, "builtin") || JBool(go, "b"),
                        Rev = JLong(go, "rev", 0),
                        By = JStr(go, "by"),
                        Ord = JLong(go, "ord", i)
                    };
                    groups.Add(g);
                    gidToName[g.Id] = g.Name;
                    if (g.Rev > revCounter) revCounter = g.Rev;
                }
            }

            var iarr = V3.Get(o, "items") as List<object>;
            if (iarr != null)
            {
                for (int i = 0; i < iarr.Count; i++)
                {
                    var io = iarr[i] as Dictionary<string, object>;
                    if (io == null) continue;
                    string id = JStr(io, "id");
                    if (JBool(io, "del"))
                    {
                        if (id.Length > 0) tombs.Add(new VaultTomb { Id = id, Kind = "item", Rev = JLong(io, "rev", 0), By = JStr(io, "by"), At = JLong(io, "at", 0) });
                        continue;
                    }
                    string text = JStr(io, "text");
                    if (text.Length == 0) text = JStr(io, "tx");
                    if (text.Length == 0) continue;
                    string gid = JStr(io, "gid");
                    string gname;
                    if (gid.Length > 0 && gidToName.ContainsKey(gid)) gname = gidToName[gid];
                    else
                    {
                        gname = JStr(io, "g");
                        if (gname.Length == 0) gname = CommonGroupName;
                        if (gid.Length == 0)
                        {
                            // resolve a name-only group reference to a stable id when possible
                            foreach (var kv in gidToName)
                                if (kv.Value == gname) { gid = kv.Key; break; }
                        }
                    }
                    var it = new PinnedItem
                    {
                        Id = id.Length > 0 ? id : Guid.NewGuid().ToString("D"),
                        Title = JStr(io, "title").Length > 0 ? JStr(io, "title") : JStr(io, "ti"),
                        Text = text,
                        Gid = gid,
                        GroupName = gname,
                        Source = JStr(io, "src").Length > 0 ? JStr(io, "src") : JStr(io, "s"),
                        CreatedAtUnix = JLong(io, "cat", JLong(io, "at", 0)),
                        CreatedAtRemainder = JLong(io, "cat_ms_remainder", 0),
                        Rev = JLong(io, "rev", 0),
                        By = JStr(io, "by"),
                        Secret = JBool(io, "secret") || gname == SecretGroupName,
                        Ord = JLong(io, "ord", i)
                    };
                    items.Add(it);
                    if (it.Rev > revCounter) revCounter = it.Rev;
                    if (it.Ord > revCounter) revCounter = it.Ord;
                }
            }

            var tarr = V3.Get(o, "tombstones") as List<object>;
            if (tarr != null)
            {
                for (int i = 0; i < tarr.Count; i++)
                {
                    var to = tarr[i] as Dictionary<string, object>;
                    if (to == null) continue;
                    string id = JStr(to, "id");
                    if (id.Length == 0) continue;
                    tombs.Add(new VaultTomb
                    {
                        Id = id,
                        Kind = JStr(to, "kind").Length > 0 ? JStr(to, "kind") : "item",
                        Rev = JLong(to, "rev", 0),
                        By = JStr(to, "by"),
                        At = JLong(to, "at", 0), Secret = JBool(to, "secret")
                    });
                }
                }
        }

        static long ToUnixSeconds(DateTime utc)
        {
            return (long)(utc - new DateTime(1970, 1, 1, 0, 0, 0, DateTimeKind.Utc)).TotalSeconds;
        }
    }
}
