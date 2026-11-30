using System;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Security;

namespace PolaClip
{
    static class CacheHealthManager
    {
        public const int DefaultRetentionDays = 7;
        public const long MaxCacheBytes = 80L * 1024L * 1024L;
        static readonly StringComparer PathComparer = StringComparer.OrdinalIgnoreCase;

        public static int NormalizeRetentionDays(int days)
        {
            switch (days)
            {
                case 1: case 3: case 7: case 14: case 30: return days;
                default: return DefaultRetentionDays;
            }
        }

        public static string FormatMb(long bytes)
        {
            return (bytes / (1024.0 * 1024.0)).ToString("0.0", CultureInfo.InvariantCulture) + " MB";
        }

        public static void RunAutomaticCleanup(IList<string> managedDirs, string primaryCacheDir,
            HashSet<string> activeReferencedPaths, int retentionDays, long maxBytes, DateTime nowUtc)
        {
            RunAutomaticCleanup(managedDirs, primaryCacheDir, activeReferencedPaths, retentionDays, maxBytes, nowUtc, null);
        }

        internal static void RunAutomaticCleanup(IList<string> managedDirs, string primaryCacheDir,
            HashSet<string> activeReferencedPaths, int retentionDays, long maxBytes, DateTime nowUtc,
            HashSet<string> pinnedPaths)
        {
            string primary = FullPath(primaryCacheDir);
            var references = new HashSet<string>(PathComparer);
            if (activeReferencedPaths != null)
                foreach (string path in activeReferencedPaths) references.Add(FullPath(path));

            TimeSpan retention = TimeSpan.FromDays(NormalizeRetentionDays(retentionDays));
            TimeSpan orphanGrace = TimeSpan.FromSeconds(60);
            var remaining = new List<FileInfo>();
            long total = 0;
            foreach (FileInfo file in ManagedFiles(managedDirs))
            {
                TimeSpan age = nowUtc - file.LastWriteTimeUtc;
                bool pinned = pinnedPaths != null && pinnedPaths.Contains(file.FullName);
                bool orphan = PathComparer.Equals(file.DirectoryName, primary) &&
                    age >= orphanGrace && !references.Contains(file.FullName);
                long length = file.Length;
                if (!pinned && (age > retention || orphan) && TryDelete(file)) continue;

                remaining.Add(file);
                total += length;
            }

            long budget = Math.Max(0, Math.Min(maxBytes, MaxCacheBytes));
            foreach (FileInfo file in remaining.OrderBy(f => f.LastWriteTimeUtc).ThenBy(f => f.FullName, PathComparer))
            {
                if (total <= budget) break;
                if (pinnedPaths != null && pinnedPaths.Contains(file.FullName)) continue;
                long length = file.Length;
                if (TryDelete(file)) total -= length;
            }
        }

        public static void ClearAllTemporaryCaches(IList<string> managedDirs)
        {
            foreach (FileInfo file in ManagedFiles(managedDirs)) TryDelete(file);
        }

        public static long TotalCacheBytes(IList<string> managedDirs)
        {
            return ManagedFiles(managedDirs).Sum(file => file.Length);
        }

        // The caller passes an explicit directory allowlist. Only direct, regular files are eligible.
        internal static List<FileInfo> ManagedFiles(IList<string> managedDirs)
        {
            var result = new List<FileInfo>();
            if (managedDirs == null) return result;
            var seen = new HashSet<string>(PathComparer);
            foreach (string entry in managedDirs)
            {
                string dir = FullPath(entry);
                if (dir == null || !seen.Add(dir) || !IsPlainDirectory(dir)) continue;

                FileInfo[] files;
                try { files = new DirectoryInfo(dir).GetFiles(); }
                catch (IOException) { continue; }
                catch (UnauthorizedAccessException) { continue; }
                catch (SecurityException) { continue; }
                foreach (FileInfo file in files)
                {
                    if (IsProtectedFileName(file.Name)) continue;
                    try
                    {
                        if (IsRegularFile(file.Attributes))
                            result.Add(file);
                    }
                    catch (IOException) { }
                    catch (UnauthorizedAccessException) { }
                    catch (SecurityException) { }
                }
            }
            return result;
        }

        internal static bool IsRegularFile(FileAttributes flags)
        {
            return (flags & (FileAttributes.Directory | FileAttributes.ReparsePoint)) == 0;
        }

        // Check the whole path because an ancestor can also redirect into persistent data.
        internal static bool IsPlainDirectory(string path)
        {
            try
            {
                for (var dir = new DirectoryInfo(path); dir != null; dir = dir.Parent)
                {
                    FileAttributes flags = dir.Attributes;
                    if ((flags & (FileAttributes.Directory | FileAttributes.ReparsePoint)) != FileAttributes.Directory)
                        return false;
                }
                return true;
            }
            catch (IOException) { return false; }
            catch (UnauthorizedAccessException) { return false; }
            catch (SecurityException) { return false; }
        }

        internal static bool IsProtectedFileName(string name)
        {
            string normalized = name.TrimEnd(' ', '.').ToLowerInvariant();
            return IsFileOrSidecar(normalized, "settings.ini") ||
                IsFileOrSidecar(normalized, "pinboard.dat") || IsFileOrSidecar(normalized, "pinboard2.dat") ||
                normalized.Contains(".pcvault") || normalized.StartsWith("v3-group.", StringComparison.Ordinal) ||
                IsFileOrSidecar(normalized, "notsecret.key");
        }

        static bool IsFileOrSidecar(string name, string basename)
        {
            return name == basename || name.StartsWith(basename + ".", StringComparison.Ordinal);
        }

        static string FullPath(string path)
        {
            if (string.IsNullOrWhiteSpace(path)) return null;
            try
            {
                string full = Path.GetFullPath(path);
                return full.Length == Path.GetPathRoot(full).Length ? full :
                    full.TrimEnd(Path.DirectorySeparatorChar, Path.AltDirectorySeparatorChar);
            }
            catch (ArgumentException) { return null; }
            catch (NotSupportedException) { return null; }
            catch (IOException) { return null; }
            catch (SecurityException) { return null; }
        }

        internal static bool TryDelete(FileInfo file)
        {
            try
            {
                if (IsProtectedFileName(file.Name) || !IsPlainDirectory(file.DirectoryName)) return false;
                FileAttributes flags = File.GetAttributes(file.FullName);
                if (!IsRegularFile(flags)) return false;
                file.Delete();
                return true;
            }
            catch (FileNotFoundException) { return true; }
            catch (IOException) { return false; }
            catch (UnauthorizedAccessException) { return false; }
            catch (SecurityException) { return false; }
        }
    }
}
