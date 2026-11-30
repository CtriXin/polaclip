using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using PolaClip;

static class CacheHealthTests
{
    const long Mb = 1024L * 1024L;
    static readonly DateTime Now = new DateTime(2026, 11, 30, 12, 0, 0, DateTimeKind.Utc);

    public static int Run()
    {
        int failures = 0;
        Action<bool, string> check = delegate(bool ok, string name)
        {
            Console.WriteLine((ok ? "PASS  " : "FAIL  ") + "cache health: " + name);
            if (!ok) failures++;
        };
        string root = Path.Combine(AppDomain.CurrentDomain.BaseDirectory, "cache-health-" + Guid.NewGuid().ToString("N"));
        try
        {
            check(new[] { 1, 3, 7, 14, 30 }.All(d => CacheHealthManager.NormalizeRetentionDays(d) == d), "all five retention options");
            check(new[] { -1, 0, 2, 60 }.All(d => CacheHealthManager.NormalizeRetentionDays(d) == 7), "invalid retention falls back to seven days");
            check(CacheHealthManager.FormatMb(3 * Mb / 2) == "1.5 MB", "usage displays one decimal place");

            string primary = Path.Combine(root, "SyncTemp");
            string staging = Path.Combine(root, "downloads");
            string persistent = Path.Combine(root, "data");
            string expired = Write(primary, "expired.png", Now.AddDays(-8), 1);
            string orphan = Write(primary, "orphan.png", Now.AddMinutes(-2), 1);
            string active = Write(primary, "active.png", Now.AddHours(-1), 1);
            string fresh = Write(primary, "fresh.png", Now.AddSeconds(-59), 1);
            string oldStage = Write(staging, "old.zip", Now.AddDays(-8), 1);
            string recentStage = Write(staging, "recent.zip", Now.AddDays(-7), 1);
            string unrelated = Write(persistent, "unrelated.txt", Now.AddDays(-8), 1);
            string[] protectedNames = { "settings.ini", "settings.ini.tmp", "pinboard.dat", "pinboard2.dat.bak1",
                "pinboard2.dat.locked-1", "export.pcvault", "v3-group.dat", "v3-group.dat.tmp", "notsecret.key" };
            var protectedFiles = protectedNames.Select(name => Write(persistent, name, Now.AddDays(-30), Mb)).ToList();
            protectedFiles.AddRange(protectedNames.Select(name => Write(primary, name, Now.AddDays(-30), Mb)));
            var dirs = new[] { primary, staging, primary + Path.DirectorySeparatorChar };
            var references = new HashSet<string> { expired, active.ToUpperInvariant() };
#if NET8_0_OR_GREATER
            string linkedRoot = Path.Combine(root, "linked");
            Directory.CreateSymbolicLink(linkedRoot, persistent);
            string linkedFile = Path.Combine(primary, "linked.png");
            File.CreateSymbolicLink(linkedFile, unrelated);
            dirs = dirs.Concat(new[] { linkedRoot }).ToArray();
#endif
            CacheHealthManager.RunAutomaticCleanup(dirs, primary, references, 7, 80 * Mb, Now);
            check(!File.Exists(expired) && !File.Exists(oldStage) && File.Exists(recentStage), "age expiry includes referenced images and staging files");
            check(!File.Exists(orphan) && File.Exists(active) && File.Exists(fresh), "orphan GC preserves referenced and sub-minute files");
            check(CacheHealthManager.TotalCacheBytes(dirs) == 3, "usage deduplicates paths and excludes protected files");
            check(protectedFiles.All(File.Exists) && File.Exists(unrelated), "automatic cleanup preserves persistent files");

            string oldest = Write(primary, "oldest.png", Now.AddMinutes(-4), 40 * Mb);
            string middle = Write(staging, "middle.zip", Now.AddMinutes(-3), 30 * Mb);
            string newest = Write(primary, "newest.png", Now.AddMinutes(-1), 50 * Mb);
            references.Add(oldest);
            references.Add(newest);
            File.Delete(recentStage);
            File.Delete(active);
            File.Delete(fresh);
            CacheHealthManager.RunAutomaticCleanup(dirs, primary, references, 7, 100 * Mb, Now);
            check(!File.Exists(oldest) && File.Exists(middle) && File.Exists(newest) &&
                CacheHealthManager.TotalCacheBytes(dirs) == 80 * Mb, "LRU evicts oldest files across directories at the hard 80 MB cap");

            CacheHealthManager.ClearAllTemporaryCaches(dirs);
            check(!File.Exists(middle) && !File.Exists(newest) && CacheHealthManager.TotalCacheBytes(dirs) == 0,
                "manual clear removes all eligible files and refreshes usage to zero");
            check(protectedFiles.All(File.Exists) && File.Exists(unrelated), "manual clear preserves persistent files");
#if NET8_0_OR_GREATER
            check(File.Exists(linkedFile) && Directory.Exists(linkedRoot), "cleanup skips reparse-point files and directories");
#endif
            var store = new TempStore(primary, 24, 80, staging);
            store.Now = delegate { return Now; };
            string handoff = store.PutPinned("handoff.png", new byte[40], TimeSpan.FromMinutes(10));
            File.SetLastWriteTimeUtc(handoff, Now.AddDays(-8));
            store.RunAutomaticCleanup(null, 7, Now);
            check(File.Exists(handoff), "automatic cleanup preserves an active outbound file handoff");
            string staged = Write(staging, "new.zip", Now, 20);
            store.Put("fits.png", new byte[21]);
            check(!File.Exists(staged) && store.TotalCacheBytes() == 61, "writes reclaim staging bytes within the shared budget");
            bool admitted = true;
            try { store.Put("overflow.png", new byte[41]); }
            catch (IOException) { admitted = false; }
            check(!admitted && store.TotalCacheBytes() == 61, "write admission preserves the shared byte budget and active handoffs");
            store.RunAutomaticCleanup(null, 7, Now.AddMinutes(11));
            check(!File.Exists(handoff), "automatic cleanup expires released handoffs");
        }
        finally { if (Directory.Exists(root)) Directory.Delete(root, true); }
        return failures;
    }

    static string Write(string dir, string name, DateTime utc, long bytes)
    {
        Directory.CreateDirectory(dir);
        string path = Path.Combine(dir, name);
        using (var file = File.Create(path)) file.SetLength(bytes);
        File.SetLastWriteTimeUtc(path, utc);
        return path;
    }
}
