using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;

namespace PolaClip
{
    /// A bounded, least-recently-used folder of temporary files (remote images that must exist as real files
    /// for an outbound drag / FileDrop). It is wiped on startup, never exceeds its file / byte budget, and never
    /// evicts a file that is pinned (an outbound drag is still reading it).
    sealed class TempStore
    {
        readonly string dir;
        readonly int maxFiles;
        readonly long maxBytes;
        readonly object gate = new object();
        readonly Dictionary<string, long> lastUse = new Dictionary<string, long>(StringComparer.OrdinalIgnoreCase);
        readonly Dictionary<string, DateTime> pinnedUntil = new Dictionary<string, DateTime>(StringComparer.OrdinalIgnoreCase);
        long tick;

        /// Injectable clock (tests).
        public Func<DateTime> Now = () => DateTime.UtcNow;

        public string Dir { get { return dir; } }

        public TempStore(string dir, int maxFiles, long maxBytes)
        {
            this.dir = dir;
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

        /// Startup / shutdown sweep: removes every file this store could have left behind.
        public void Clean()
        {
            lock (gate)
            {
                lastUse.Clear();
                pinnedUntil.Clear();
                try
                {
                    Directory.CreateDirectory(dir);
                    foreach (var f in Directory.GetFiles(dir))
                        try { File.Delete(f); } catch (Exception) { }
                }
                catch (Exception) { }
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
                Directory.CreateDirectory(dir);
                string path = Path.Combine(dir, safe);
                bool fresh = !File.Exists(path) || new FileInfo(path).Length != data.Length;
                if (fresh) File.WriteAllBytes(path, data);
                lastUse[safe] = ++tick;
                if (pin > TimeSpan.Zero) pinnedUntil[safe] = Now() + pin;
                Evict(safe);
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

        void Evict(string keep)
        {
            string[] files;
            try { files = Directory.GetFiles(dir); } catch (Exception) { return; }
            var infos = files.Select(f => new FileInfo(f)).ToList();
            long total = infos.Sum(i => i.Length);
            int count = infos.Count;
            DateTime now = Now();
            foreach (var i in infos.OrderBy(i => { long t; return lastUse.TryGetValue(i.Name, out t) ? t : -1; }))
            {
                if (count <= maxFiles && total <= maxBytes) break;
                if (string.Equals(i.Name, keep, StringComparison.OrdinalIgnoreCase)) continue;
                DateTime until;
                if (pinnedUntil.TryGetValue(i.Name, out until) && until > now) continue;
                try
                {
                    long len = i.Length;
                    i.Delete();
                    total -= len;
                    count--;
                    lastUse.Remove(i.Name);
                    pinnedUntil.Remove(i.Name);
                }
                catch (Exception) { }
            }
        }
    }
}
