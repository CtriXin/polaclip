using System;
using System.IO;
using System.Text;
using PolaClip;

/// Vault v2 (PCW2 + DPAPI-wrapped key + AES-256-GCM) unit tests. Runs on the .NET 8 managed
/// crypto path where DPAPI wrap/unwrap is a pass-through — format, locking, backup-rotation,
/// migration and .pcvault semantics are fully exercised. Built by tools/run-tests.sh.
static class PinboardVaultTests
{
    static int failures;
    static void Check(bool ok, string name) { Console.WriteLine((ok ? "PASS  " : "FAIL  ") + name); if (!ok) failures++; }

    static string NewDir(string tag)
    {
        string d = Path.Combine(Path.GetTempPath(), "polaclip-vault-" + tag + "-" + Guid.NewGuid().ToString("N"));
        Directory.CreateDirectory(d);
        return d;
    }

    static PinboardStore OpenStore(string dir)
    {
        var v = new PinboardVaultV2(Path.Combine(dir, "pinboard2.dat"), Path.Combine(dir, "pinboard.dat"));
        return new PinboardStore(v);
    }

    static string V1LineJson()
    {
        // Legacy v1 line-delimited records (same shape DpapiPinboardVault stored).
        return "{\"v\":1}\n" +
               "{\"t\":\"g\",\"id\":\"common\",\"n\":\"常用\",\"c\":\"#FF5A36\",\"b\":true}\n" +
               "{\"t\":\"g\",\"id\":\"secret\",\"n\":\"密钥\",\"c\":\"#FF5A36\",\"b\":true}\n" +
               "{\"t\":\"i\",\"id\":\"it-1\",\"ti\":\"邮箱\",\"tx\":\"user@example.com\",\"g\":\"常用\",\"s\":\"test\",\"at\":1700000000}\n" +
               "{\"t\":\"i\",\"id\":\"it-2\",\"ti\":\"生产key\",\"tx\":\"sk-live-ABCDEF123456\",\"g\":\"密钥\",\"s\":\"test\",\"at\":1700000001}\n";
    }

    // ------------------------------------------------------------------ tests

    static void Migration()
    {
        string dir = NewDir("migrate");
        try
        {
            string legacy = Path.Combine(dir, "pinboard.dat");
            new DpapiPinboardVault(legacy).SaveBytes(Encoding.UTF8.GetBytes(V1LineJson()));
            byte[] legacyBefore = File.ReadAllBytes(legacy);

            var store = OpenStore(dir);
            Check(store.MigratedFromV1, "v1->v2: migration flagged");
            Check(File.Exists(Path.Combine(dir, "pinboard2.dat")), "v1->v2: pinboard2.dat written");
            Check(File.Exists(legacy + ".bak1"), "v1->v2: pre-migration .bak1 of legacy written");
            var before = File.ReadAllBytes(legacy);
            Check(before.Length == legacyBefore.Length, "v1->v2: legacy pinboard.dat left untouched");

            var items = store.AllItems;
            Check(items.Count == 2, "v1->v2: both items migrated");
            PinnedItem secret = null;
            foreach (var it in items) if (it.Id == "it-2") secret = it;
            Check(secret != null && secret.Secret && secret.GroupName == "密钥", "v1->v2: secret-group item keeps secret flag");
            Check(store.CountIn("常用") == 1 && store.CountIn("密钥") == 1, "v1->v2: group counts preserved");

            // Second launch reads the v2 file (not a migration again).
            var store2 = OpenStore(dir);
            Check(!store2.MigratedFromV1 && store2.AllItems.Count == 2, "v1->v2: second launch loads v2 directly");

            // Mutations after migration persist through the v2 path.
            Check(store2.Pin("x-new", "新条目", "常用", "test", false) != null, "v1->v2: pin after migration works");
            var store3 = OpenStore(dir);
            Check(store3.CountIn("常用") == 2, "v1->v2: post-migration write survives reload");
        }
        finally { try { Directory.Delete(dir, true); } catch (Exception) { } }
    }

    static void LockedNeverOverwritten()
    {
        string dir = NewDir("lock");
        try
        {
            string main = Path.Combine(dir, "pinboard2.dat");
            var store = OpenStore(dir);
            store.Pin("tok-abc-1234567890", "令牌", "密钥", "test", true);
            byte[] good = File.ReadAllBytes(main);

            // Corrupt the sealed payload (keep magic so the classification is corrupt/keyMismatch).
            byte[] bad = (byte[])good.Clone();
            bad[bad.Length - 1] ^= 0xFF;
            File.WriteAllBytes(main, bad);
            byte[] corruptOnDisk = File.ReadAllBytes(main);

            var locked = OpenStore(dir);
            Check(locked.IsLocked, "corrupt vault locks the store");
            Check(locked.LockErrorKind == "keyMismatch" || locked.LockErrorKind == "corrupt",
                  "corrupt vault classified (" + (locked.LockErrorKind ?? "?") + ")");
            Check(locked.AllItems.Count == 0, "locked store exposes no items");

            // Every mutation must be refused AND the file must be byte-identical afterwards.
            Check(locked.Pin("new-secret", "x", "常用", "test", false) == null, "locked: Pin refused");
            Check(locked.AddGroup("新组", "#FF5A36") == null, "locked: AddGroup refused");
            var it = locked.AllItems.Count > 0 ? locked.AllItems[0] : null;
            Check(it == null || !locked.RemoveItem(it.Id), "locked: RemoveItem refused");
            Check(!locked.WipeContents(), "locked: WipeContents refused");
            byte[] after = File.ReadAllBytes(main);
            Check(after.Length == corruptOnDisk.Length, "locked vault file NEVER overwritten by saves");
            bool same = true;
            for (int i = 0; i < after.Length; i++) if (after[i] != corruptOnDisk[i]) { same = false; break; }
            Check(same, "locked vault bytes unchanged");

            // Garbage (bad magic) is also classified and locked.
            File.WriteAllBytes(main, new byte[] { 1, 2, 3, 4, 5, 6, 7, 8, 9 });
            var locked2 = OpenStore(dir);
            Check(locked2.IsLocked && locked2.LockErrorKind == "corrupt", "bad magic -> corrupt lock");

            // NewEmptyVault quarantines (never deletes) the unreadable file.
            Check(locked2.NewEmptyVault(), "NewEmptyVault succeeds");
            Check(!File.Exists(main) || locked2.AllItems.Count == 0, "NewEmptyVault starts fresh");
            Check(Directory.GetFiles(dir, "pinboard2.dat.locked-*").Length == 1, "corrupt file quarantined, not deleted");
            Check(locked2.Pin("after-quarantine", "t", "常用", "test", false) != null, "fresh vault writable again");
        }
        finally { try { Directory.Delete(dir, true); } catch (Exception) { } }
    }

    static void BackupRecovery()
    {
        string dir = NewDir("backup");
        try
        {
            string main = Path.Combine(dir, "pinboard2.dat");
            DateTime now = DateTime.UtcNow;
            var vault = new PinboardVaultV2(main, Path.Combine(dir, "pinboard.dat"));
            vault.UtcNow = () => now;

            var store = new PinboardStore(vault);
            store.Pin("item-v1", "第一版", "常用", "test", false);

            // Advance a day so the next save rotates the current file into .bak1.
            now = now.AddDays(1);
            store.Pin("item-v2", "第二版", "常用", "test", false);
            Check(File.Exists(vault.BackupPath(1)), "backup: .bak1 rotated in");

            // Corrupt the main file -> automatic recovery from .bak1 on next load.
            byte[] bad = File.ReadAllBytes(main);
            bad[bad.Length - 1] ^= 0xFF;
            File.WriteAllBytes(main, bad);

            var vault2 = new PinboardVaultV2(main, Path.Combine(dir, "pinboard.dat"));
            var store2 = new PinboardStore(vault2);
            Check(!store2.IsLocked, "backup: auto-recovered from rolling backup");
            Check(store2.RecoveredFrom == ".bak1", "backup: RecoveredFrom reports .bak1");
            Check(store2.FindGroup("常用") != null, "backup: recovered snapshot parses");

            // A second corruption auto-heals the same way — and the good .bak1 is never
            // clobbered by the corrupt main during the recovery save.
            bad = File.ReadAllBytes(main);
            bad[bad.Length - 1] ^= 0xFF;
            File.WriteAllBytes(main, bad);
            var store3 = new PinboardStore(new PinboardVaultV2(main, Path.Combine(dir, "pinboard.dat")));
            Check(!store3.IsLocked && store3.RecoveredFrom == ".bak1", "backup: second corruption auto-heals too");
            Check(File.ReadAllBytes(main)[0] == (byte)'P', "backup: recovery rewrites a valid main file");

            // User-triggered recovery (the lock-banner button) also works.
            Check(store3.RecoverFromBackup() == ".bak1", "backup: explicit RecoverFromBackup works");

            // With main AND every backup unreadable the store locks, and explicit
            // recovery reports failure (null) rather than wiping anything.
            bad = File.ReadAllBytes(main);
            bad[bad.Length - 1] ^= 0xFF;
            File.WriteAllBytes(main, bad);
            var deadVault = new PinboardVaultV2(main, Path.Combine(dir, "pinboard.dat"));
            for (int i = 1; i <= 3; i++)
            {
                string bp = deadVault.BackupPath(i);
                if (!File.Exists(bp)) continue;
                byte[] bb = File.ReadAllBytes(bp);
                bb[bb.Length - 1] ^= 0xFF;
                File.WriteAllBytes(bp, bb);
            }
            var dead = new PinboardStore(deadVault);
            Check(dead.IsLocked, "backup: all-backups-corrupt locks");
            Check(dead.RecoverFromBackup() == null, "backup: no readable backup -> null");
            Check(File.ReadAllBytes(main)[bad.Length - 1] == bad[bad.Length - 1],
                  "backup: corrupt main preserved when recovery fails");
        }
        finally { try { Directory.Delete(dir, true); } catch (Exception) { } }
    }

    static void PcVaultRoundTrip()
    {
        string dir = NewDir("pcvault");
        try
        {
            var store = OpenStore(dir);
            store.Pin("sk-test-99998888", "备用Key", "密钥", "test", true);
            store.Pin("plain-note", "便签", "常用", "test", false);
            string path = Path.Combine(dir, "backup.pcvault");

            string err;
            Check(store.ExportEncrypted(path, "correct horse battery", out err), "pcvault: export ok");
            Check(File.Exists(path), "pcvault: file written");
            string env = File.ReadAllText(path);
            Check(env.Contains("\"format\":\"pcvault\""), "pcvault: envelope format tag");
            Check(!env.Contains("sk-test-99998888"), "pcvault: no plaintext secret in envelope");

            string dirIn = NewDir("pcvault-dest");
            var target = OpenStore(dirIn);
            Check(target.ImportEncrypted(env, "correct horse battery", out err), "pcvault: import ok");
            var items = target.AllItems;
            Check(items.Count == 2, "pcvault: round-trip item count");
            PinnedItem s = null;
            foreach (var it in items) if (it.Secret) s = it;
            Check(s != null && s.Text == "sk-test-99998888" && s.Title == "备用Key", "pcvault: secret item round-trips");

            // The import persisted through the v2 file — a fresh load sees the same contents.
            var reloaded = OpenStore(dirIn);
            Check(reloaded.AllItems.Count == 2, "pcvault: imported contents persisted to v2 file");

            Check(!target.ImportEncrypted(env, "wrong password", out err) && err != null, "pcvault: wrong password rejected");

            // Tampered payload rejected (deterministic: corrupt one b64 char inside the payload).
            int pi = env.IndexOf("\"payload\":", StringComparison.Ordinal) + 12;
            string tampered = env.Substring(0, pi) + (env[pi] == 'A' ? 'B' : 'A') + env.Substring(pi + 1);
            Check(!target.ImportEncrypted(tampered, "correct horse battery", out err), "pcvault: tampered envelope rejected");
            Check(target.ImportEncrypted("{\"format\":\"nope\"}", "pw", out err) == false, "pcvault: bad format rejected");
        }
        finally { try { Directory.Delete(dir, true); } catch (Exception) { } }
    }

    static void SecretTitleValidation()
    {
        Check(PinboardStore.ValidateSecretTitle("邮箱密码", "sk-live-ABCDEF123456") == null, "title: normal remark accepted");
        Check(PinboardStore.ValidateSecretTitle("sk-live-ABCDEF123456", "sk-live-ABCDEF123456") != null, "title: secret-as-title rejected");
        Check(PinboardStore.ValidateSecretTitle("ABCDEF123456", "sk-live-ABCDEF123456") != null, "title: secret substring rejected");
        Check(PinboardStore.ValidateSecretTitle("", "sk-live-ABCDEF123456") != null, "title: empty rejected");
        Check(PinboardStore.ValidateSecretTitle("ab", "sk-live-ABCDEF123456") == null, "title: short non-secret ok");
        Check(PinboardStore.CleanTitle("  多余 空白\n换行  ") == "多余 空白", "title: first line only, trimmed");

        string suggested = PinboardStore.SuggestedTitle("sk-live-ABCDEF123456", "clip", true);
        Check(!string.IsNullOrEmpty(suggested) && suggested.IndexOf("sk-live", StringComparison.Ordinal) < 0,
              "title: suggestion never contains secret body");
    }

    static void Retention()
    {
        Check(!PinboardRetention.ShouldClear(PinboardRetention.Keep, "1.0", "2.0"), "retention: keep never clears");
        Check(!PinboardRetention.ShouldClear(null, "1.0", "1.0"), "retention: unset = keep");
        Check(PinboardRetention.ShouldClear(PinboardRetention.ClearOnLaunch, "1.0", "1.0"), "retention: clearOnLaunch always clears");
        Check(PinboardRetention.ShouldClear(PinboardRetention.ClearOnUpgrade, "1.0", "2.0"), "retention: upgrade version change clears");
        Check(!PinboardRetention.ShouldClear(PinboardRetention.ClearOnUpgrade, "2.0", "2.0"), "retention: same version does not clear");
        Check(PinboardRetention.ShouldClear(PinboardRetention.ClearOnUpgrade, "", "2.0"),
              "retention: unknown prior version counts as upgrade (high-sensitivity)");

        // Locked vault is never wiped by retention.
        string dir = NewDir("retention");
        try
        {
            string main = Path.Combine(dir, "pinboard2.dat");
            var store = OpenStore(dir);
            store.Pin("x", "t", "常用", "test", false);
            byte[] bad = File.ReadAllBytes(main);
            bad[bad.Length - 1] ^= 0xFF;
            File.WriteAllBytes(main, bad);
            var locked = OpenStore(dir);
            Check(locked.IsLocked && !locked.WipeContents(), "retention: locked vault not wiped");
        }
        finally { try { Directory.Delete(dir, true); } catch (Exception) { } }
    }

    static void SecretCopyPolicyT()
    {
        Check(SecretCopyPolicy.BurnSeconds == 60, "copy: 60s burn");
        Check(SecretCopyPolicy.RevealSeconds == 3, "copy: 3s reveal");
        Check(SecretCopyPolicy.Concealed, "copy: always concealed");
        Check(!SecretCopyPolicy.TriggersOutboundSync, "copy: NEVER triggers outbound sync");
        Check(ClipboardPrivacy.ExclusionFormats().Count == 3, "copy: all 3 exclusion formats attached");
        Check(ClipboardPrivacy.ShouldConceal(true, true) && ClipboardPrivacy.ShouldConceal(false, true),
              "copy: secrets concealed local & remote");
        Check(!ClipboardPrivacy.ShouldConceal(true, false), "copy: plain local text not over-concealed");
        string toast = SecretCopyPolicy.CopiedToast("邮箱Key");
        Check(toast.Contains("邮箱Key") && toast.Contains("60") && !toast.Contains("•"), "copy: toast uses remark title only");
        Check(SecretCopyPolicy.CopiedToast("").Contains("密钥"), "copy: empty title falls back to generic label");
    }

    public static int Run()
    {
        failures = 0;
        Migration();
        LockedNeverOverwritten();
        BackupRecovery();
        PcVaultRoundTrip();
        SecretTitleValidation();
        Retention();
        SecretCopyPolicyT();
        return failures;
    }
}
