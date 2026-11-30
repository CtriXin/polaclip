using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;

namespace PolaClip
{
    /// A bounded, least-recently-used folder of temporary files (remote images that must exist as real files
    /// for an outbound drag / FileDrop). Automatic eviction preserves files still pinned for a handoff.
    sealed class TempStore
    {
        readonly string dir;
        readonly int maxFiles;
        readonly long maxBytes;
        readonly IList<string> ownDir;
        readonly IList<string> managedDirs;
        readonly object gate = new object();
        readonly Dictionary<string, long> lastUse = new Dictionary<string, long>(StringComparer.OrdinalIgnoreCase);
        readonly Dictionary<string, DateTime> pinnedUntil = new Dictionary<string, DateTime>(StringComparer.OrdinalIgnoreCase);
        long tick;

        /// Injectable clock (tests).
        public Func<DateTime> Now = () => DateTime.UtcNow;

        public string Dir { get { return dir; } }

        public TempStore(string dir, int maxFiles, long maxBytes, params string[] additionalDirs)
        {
            this.dir = Path.GetFullPath(dir);
            ownDir = new[] { this.dir };
            managedDirs = ownDir.Concat(additionalDirs).ToArray();
            this.maxFiles = Math.Max(1, maxFiles);
            this.maxBytes = Math.Max(1, maxBytes);
        }

        /// Only [A-Za-z0-9._-]: no separators, no traversal.
        public static string SafeName(string name)
        {
            var chars = (name ?? "").Select(c => (char.IsLetterOrDigit(c) && c < 128) || c == '.' || c == '-' || c == '_' ? c : '_').ToArray();
            string s = new string(chars).TrimStart('.');
            return s.Length == 0 ? "clip" : (s.Length > 80 ? s.Substring(0, 80) : s);
        }

        public void Clean()
        {
            lock (gate)
            {
                CacheHealthManager.ClearAllTemporaryCaches(ownDir);
                ForgetDeletedFiles();
            }
        }

        public void ClearTemporaryCaches()
        {
            lock (gate)
            {
                CacheHealthManager.ClearAllTemporaryCaches(managedDirs);
                ForgetDeletedFiles();
            }
        }

        public long TotalCacheBytes()
        {
            lock (gate) return CacheHealthManager.TotalCacheBytes(managedDirs);
        }

        public void RunAutomaticCleanup(HashSet<string> activePaths, int retentionDays, DateTime nowUtc)
        {
            lock (gate)
            {
                var pinnedPaths = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
                foreach (var pin in pinnedUntil)
                    if (pin.Value > nowUtc) pinnedPaths.Add(Path.Combine(dir, pin.Key));
                CacheHealthManager.RunAutomaticCleanup(managedDirs, dir, activePaths, retentionDays, maxBytes, nowUtc, pinnedPaths);
                ForgetDeletedFiles();
            }
        }

        void ForgetDeletedFiles()
        {
            foreach (string name in lastUse.Keys.ToArray())
            {
                if (File.Exists(Path.Combine(dir, name))) continue;
                lastUse.Remove(name);
                pinnedUntil.Remove(name);
            }
        }

        /// Writes (or refreshes) a file and returns its full path; evicts least-recently-used files over budget.
        public string Put(string name, byte[] data)
        {
            return PutPinned(name, data, TimeSpan.Zero);
        }

        /// Like <see cref="Put"/>, and keeps the file safe from eviction for <paramref name="pin"/>.
        public string PutPinned(string name, byte[] data, TimeSpan pin)
        {
            string safe = SafeName(name);
            lock (gate)
            {
                if (CacheHealthManager.IsProtectedFileName(safe)) throw new IOException("Reserved file name.");
                Directory.CreateDirectory(dir);
                if (!CacheHealthManager.IsPlainDirectory(dir)) throw new IOException("Invalid temporary cache directory.");
                string path = Path.Combine(dir, safe);
                var files = CacheHealthManager.ManagedFiles(managedDirs);
                var existing = files.FirstOrDefault(f => string.Equals(f.FullName, path, StringComparison.OrdinalIgnoreCase));
                if (existing == null)
                {
                    try
                    {
                        File.GetAttributes(path);
                        throw new IOException("Invalid temporary cache file.");
                    }
                    catch (FileNotFoundException) { }
                }
                else if (!CacheHealthManager.IsRegularFile(File.GetAttributes(path)))
                    throw new IOException("Invalid temporary cache file.");
                bool fresh = existing == null || !lastUse.ContainsKey(safe) || existing.Length != data.Length;
                if (!Evict(files, path, data.Length)) throw new IOException("Temporary cache is at its byte limit.");
                if (fresh) File.WriteAllBytes(path, data);
                lastUse[safe] = ++tick;
                if (pin > TimeSpan.Zero) pinnedUntil[safe] = Now() + pin;
                return path;
            }
        }

        /// Extends (or sets) the eviction shield of an existing file.
        public void PinFor(string name, TimeSpan pin)
        {
            string safe = SafeName(name);
            lock (gate)
            {
                if (!lastUse.ContainsKey(safe)) return;
                pinnedUntil[safe] = Now() + pin;
                lastUse[safe] = ++tick;
            }
        }

        public bool Exists(string name)
        {
            lock (gate) { return File.Exists(Path.Combine(dir, SafeName(name))); }
        }

        public int FileCount
        {
            get { lock (gate) { try { return Directory.Exists(dir) ? Directory.GetFiles(dir).Length : 0; } catch (Exception) { return 0; } } }
        }

        bool Evict(List<FileInfo> files, string destination, long incomingBytes)
        {
            string primary = Path.GetDirectoryName(destination);
            var others = files.Where(f => !string.Equals(f.FullName, destination, StringComparison.OrdinalIgnoreCase)).ToList();
            DateTime now = Now();
            var evictable = others.Where(f =>
            {
                DateTime until;
                return !IsInStore(f, primary) || !pinnedUntil.TryGetValue(f.Name, out until) || until <= now;
            }).ToList();
            long total = incomingBytes + others.Sum(f => f.Length);
            if (total - evictable.Sum(f => f.Length) > maxBytes) return false;
            int count = 1 + others.Count(f => IsInStore(f, primary));
            foreach (var file in evictable.OrderBy(f =>
            {
                long used;
                return IsInStore(f, primary) && lastUse.TryGetValue(f.Name, out used) ? used : -1;
            }).ThenBy(f => f.LastWriteTimeUtc))
            {
                if (count <= maxFiles && total <= maxBytes) break;
                bool inStore = IsInStore(file, primary);
                if (!inStore && total <= maxBytes) continue;
                long length = file.Length;
                if (!CacheHealthManager.TryDelete(file)) continue;
                total -= length;
                if (!inStore) continue;
                count--;
                lastUse.Remove(file.Name);
                pinnedUntil.Remove(file.Name);
            }
            return total <= maxBytes;
        }

        static bool IsInStore(FileInfo file, string primary)
        {
            return string.Equals(file.DirectoryName, primary, StringComparison.OrdinalIgnoreCase);
        }
    }
}
