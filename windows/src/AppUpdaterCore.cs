using System;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.Net;
using System.Security.Cryptography;
using System.Text;
using System.Threading;

namespace PolaClip
{
    /// Single visual highlight entry inside a release note.
    sealed class ReleaseHighlight
    {
        public string Badge = "";
        public string Title = "";
        public string Caption = "";
        public string ImageUrl = "";
    }

    /// One version entry in updates.json `releases`.
    sealed class ReleaseNotesEntry
    {
        public string Version = "";
        public int Build;
        public string Date = "";
        public readonly List<string> Features = new List<string>();
        public readonly List<string> Improvements = new List<string>();
        public readonly List<string> Fixes = new List<string>();
        public readonly List<ReleaseHighlight> Highlights = new List<ReleaseHighlight>();
    }

    /// Platform artifact section (`windows`) in updates.json.
    sealed class PlatformArtifact
    {
        public string LatestVersion = "";
        public int LatestBuild;
        public string Commit = "";
        public string Url = "";
        public string Sha256 = "";
        public long SizeBytes;
        public string MinOS = "";
    }

    /// Parsed updates.json manifest.
    sealed class UpdateManifest
    {
        public int Schema;
        public PlatformArtifact Windows;
        public readonly List<ReleaseNotesEntry> Releases = new List<ReleaseNotesEntry>();
    }

    /// Resolved update candidate ready for display / download / install.
    sealed class UpdateInfo
    {
        public string CurrentVersion = "";
        public int CurrentBuild;
        public PlatformArtifact Artifact;
        public string ResolvedDownloadUrl = "";
        public readonly List<ReleaseNotesEntry> Releases = new List<ReleaseNotesEntry>();
    }

    enum AppUpdateState
    {
        Idle,
        Checking,
        UpToDate,
        Available,
        Downloading,
        Verifying,
        ReadyToInstall,
        Installing,
        Error
    }

    sealed class ResumableDownloadProgress
    {
        public long DownloadedBytes;
        public long TotalBytes;
        public int Attempt;
        public int MaxAttempts;
        public bool Retrying;
        public long ResumedBytes;

        public double Fraction
        {
            get
            {
                if (TotalBytes <= 0) return 0;
                double f = (double)DownloadedBytes / (double)TotalBytes;
                if (f < 0) return 0;
                if (f > 1) return 1;
                return f;
            }
        }
    }

    sealed class ResumableDownloadResult
    {
        public string FilePath = "";
        public string ActualSha256 = "";
        public long TotalBytes;
        public int Attempts;
        public bool ResumedFromCache;
        public long ResumedFromPartBytes;
    }

    /// Pure C# 5 semantic version + build comparator and manifest helper.
    static class UpdateVersionComparer
    {
        public static int CompareVersions(string a, string b)
        {
            int[] pa = ParseParts(a);
            int[] pb = ParseParts(b);
            int n = Math.Max(pa.Length, pb.Length);
            for (int i = 0; i < n; i++)
            {
                int va = i < pa.Length ? pa[i] : 0;
                int vb = i < pb.Length ? pb[i] : 0;
                if (va != vb) return va < vb ? -1 : 1;
            }
            return 0;
        }

        public static bool IsNewer(string currentVersion, int currentBuild, string candidateVersion, int candidateBuild)
        {
            int cmp = CompareVersions(candidateVersion, currentVersion);
            if (cmp > 0) return true;
            if (cmp < 0) return false;
            return candidateBuild > currentBuild;
        }

        public static List<ReleaseNotesEntry> ReleasesSince(IList<ReleaseNotesEntry> all, string currentVersion, int currentBuild)
        {
            var result = new List<ReleaseNotesEntry>();
            if (all == null) return result;
            for (int i = 0; i < all.Count; i++)
            {
                ReleaseNotesEntry r = all[i];
                if (r == null) continue;
                if (IsNewer(currentVersion, currentBuild, r.Version, r.Build))
                    result.Add(r);
            }
            result.Sort(delegate(ReleaseNotesEntry x, ReleaseNotesEntry y)
            {
                int v = CompareVersions(y.Version, x.Version);
                if (v != 0) return v;
                return y.Build.CompareTo(x.Build);
            });
            return result;
        }

        public static string ResolveUrl(string manifestUrl, string artifactUrl)
        {
            if (string.IsNullOrWhiteSpace(artifactUrl)) return "";
            string trimmed = artifactUrl.Trim();
            Uri abs;
            if ((trimmed.StartsWith("http://", StringComparison.OrdinalIgnoreCase)
                 || trimmed.StartsWith("https://", StringComparison.OrdinalIgnoreCase))
                && Uri.TryCreate(trimmed, UriKind.Absolute, out abs))
                return abs.AbsoluteUri;
            Uri baseUri;
            if (!string.IsNullOrWhiteSpace(manifestUrl) && Uri.TryCreate(manifestUrl, UriKind.Absolute, out baseUri))
            {
                Uri combined;
                if (Uri.TryCreate(baseUri, trimmed, out combined))
                    return combined.AbsoluteUri;
            }
            return trimmed;
        }

        public static bool IsAllowedUpdateUrl(string url, bool allowLoopbackHttp)
        {
            Uri uri;
            if (string.IsNullOrWhiteSpace(url) || !Uri.TryCreate(url, UriKind.Absolute, out uri))
                return false;
            if (string.Equals(uri.Scheme, "https", StringComparison.OrdinalIgnoreCase))
                return true;
            if (allowLoopbackHttp && string.Equals(uri.Scheme, "http", StringComparison.OrdinalIgnoreCase))
            {
                string host = (uri.Host ?? "").ToLowerInvariant();
                return host == "127.0.0.1" || host == "localhost" || host == "::1";
            }
            return false;
        }

        public static string FormatMB(long bytes)
        {
            if (bytes <= 0) return "0.0 MB";
            double mb = (double)bytes / (1024.0 * 1024.0);
            return mb.ToString("0.0", CultureInfo.InvariantCulture) + " MB";
        }

        static int[] ParseParts(string v)
        {
            if (string.IsNullOrWhiteSpace(v)) return new[] { 0 };
            string clean = v.Trim();
            if (clean.StartsWith("v", StringComparison.OrdinalIgnoreCase)) clean = clean.Substring(1);
            int dash = clean.IndexOf('-');
            if (dash >= 0) clean = clean.Substring(0, dash);
            string[] segs = clean.Split('.');
            int[] nums = new int[segs.Length];
            for (int i = 0; i < segs.Length; i++)
            {
                int val;
                nums[i] = int.TryParse(segs[i], NumberStyles.Integer, CultureInfo.InvariantCulture, out val) ? val : 0;
            }
            return nums;
        }
    }

    /// Minimal, zero-dependency recursive JSON parser for nested updates.json manifests (C# 5).
    static class UpdateManifestParser
    {
        public static UpdateManifest Parse(string json)
        {
            if (string.IsNullOrWhiteSpace(json)) return null;
            int idx = 0;
            object rootObj = ParseValue(json, ref idx);
            var root = rootObj as Dictionary<string, object>;
            if (root == null) return null;

            var manifest = new UpdateManifest();
            manifest.Schema = GetInt(root, "schema");

            var winDict = GetDict(root, "windows");
            if (winDict != null)
            {
                var art = new PlatformArtifact();
                art.LatestVersion = GetString(winDict, "latestVersion");
                art.LatestBuild = GetInt(winDict, "latestBuild");
                art.Commit = GetString(winDict, "commit");
                art.Url = GetString(winDict, "url");
                art.Sha256 = GetString(winDict, "sha256");
                art.SizeBytes = GetLong(winDict, "sizeBytes");
                art.MinOS = GetString(winDict, "minOS");
                if (!string.IsNullOrWhiteSpace(art.LatestVersion) && !string.IsNullOrWhiteSpace(art.Url))
                    manifest.Windows = art;
            }

            var relList = GetList(root, "releases");
            if (relList != null)
            {
                for (int i = 0; i < relList.Count; i++)
                {
                    var rd = relList[i] as Dictionary<string, object>;
                    if (rd == null) continue;
                    var entry = new ReleaseNotesEntry();
                    entry.Version = GetString(rd, "version");
                    entry.Build = GetInt(rd, "build");
                    entry.Date = GetString(rd, "date");
                    CopyStrings(GetList(rd, "features"), entry.Features);
                    CopyStrings(GetList(rd, "improvements"), entry.Improvements);
                    CopyStrings(GetList(rd, "fixes"), entry.Fixes);
                    var hlList = GetList(rd, "highlights");
                    if (hlList != null)
                    {
                        for (int h = 0; h < hlList.Count; h++)
                        {
                            var hd = hlList[h] as Dictionary<string, object>;
                            if (hd == null) continue;
                            var hl = new ReleaseHighlight
                            {
                                Badge = GetString(hd, "badge"),
                                Title = GetString(hd, "title"),
                                Caption = GetString(hd, "caption"),
                                ImageUrl = GetString(hd, "imageUrl")
                            };
                            if (!string.IsNullOrWhiteSpace(hl.Title))
                                entry.Highlights.Add(hl);
                        }
                    }
                    manifest.Releases.Add(entry);
                }
            }
            return manifest;
        }

        static void CopyStrings(List<object> src, List<string> dst)
        {
            if (src == null) return;
            for (int i = 0; i < src.Count; i++)
            {
                string s = src[i] as string;
                if (!string.IsNullOrWhiteSpace(s)) dst.Add(s);
            }
        }

        static Dictionary<string, object> GetDict(Dictionary<string, object> d, string k)
        {
            object v;
            return d != null && d.TryGetValue(k, out v) ? v as Dictionary<string, object> : null;
        }

        static List<object> GetList(Dictionary<string, object> d, string k)
        {
            object v;
            return d != null && d.TryGetValue(k, out v) ? v as List<object> : null;
        }

        static string GetString(Dictionary<string, object> d, string k)
        {
            object v;
            return d != null && d.TryGetValue(k, out v) && v != null ? Convert.ToString(v, CultureInfo.InvariantCulture) : "";
        }

        static int GetInt(Dictionary<string, object> d, string k)
        {
            long lv = GetLong(d, k);
            if (lv > int.MaxValue) return int.MaxValue;
            if (lv < int.MinValue) return int.MinValue;
            return (int)lv;
        }

        static long GetLong(Dictionary<string, object> d, string k)
        {
            object v;
            if (d == null || !d.TryGetValue(k, out v) || v == null) return 0;
            if (v is long) return (long)v;
            if (v is double) return (long)(double)v;
            long parsed;
            return long.TryParse(Convert.ToString(v, CultureInfo.InvariantCulture), NumberStyles.Integer, CultureInfo.InvariantCulture, out parsed) ? parsed : 0;
        }

        static void SkipWs(string s, ref int i)
        {
            while (i < s.Length && char.IsWhiteSpace(s[i])) i++;
        }

        static object ParseValue(string s, ref int i)
        {
            SkipWs(s, ref i);
            if (i >= s.Length) return null;
            char c = s[i];
            if (c == '{') return ParseObject(s, ref i);
            if (c == '[') return ParseArray(s, ref i);
            if (c == '"') return ParseString(s, ref i);
            if (c == 't' && i + 4 <= s.Length && s.Substring(i, 4) == "true") { i += 4; return true; }
            if (c == 'f' && i + 5 <= s.Length && s.Substring(i, 5) == "false") { i += 5; return false; }
            if (c == 'n' && i + 4 <= s.Length && s.Substring(i, 4) == "null") { i += 4; return null; }
            return ParseNumber(s, ref i);
        }

        static Dictionary<string, object> ParseObject(string s, ref int i)
        {
            var dict = new Dictionary<string, object>(StringComparer.Ordinal);
            i++; // '{'
            while (i < s.Length)
            {
                SkipWs(s, ref i);
                if (i >= s.Length) break;
                if (s[i] == '}') { i++; return dict; }
                if (s[i] == ',') { i++; continue; }
                if (s[i] != '"') break;
                string key = ParseString(s, ref i);
                SkipWs(s, ref i);
                if (i >= s.Length || s[i] != ':') break;
                i++;
                object val = ParseValue(s, ref i);
                dict[key] = val;
            }
            return dict;
        }

        static List<object> ParseArray(string s, ref int i)
        {
            var list = new List<object>();
            i++; // '['
            while (i < s.Length)
            {
                SkipWs(s, ref i);
                if (i >= s.Length) break;
                if (s[i] == ']') { i++; return list; }
                if (s[i] == ',') { i++; continue; }
                list.Add(ParseValue(s, ref i));
            }
            return list;
        }

        static string ParseString(string s, ref int i)
        {
            i++; // '"'
            var sb = new StringBuilder();
            while (i < s.Length)
            {
                char c = s[i++];
                if (c == '"') return sb.ToString();
                if (c != '\\') { sb.Append(c); continue; }
                if (i >= s.Length) break;
                char e = s[i++];
                switch (e)
                {
                    case 'n': sb.Append('\n'); break;
                    case 'r': sb.Append('\r'); break;
                    case 't': sb.Append('\t'); break;
                    case 'b': sb.Append('\b'); break;
                    case 'f': sb.Append('\f'); break;
                    case 'u':
                        if (i + 4 <= s.Length)
                        {
                            int code;
                            if (int.TryParse(s.Substring(i, 4), NumberStyles.HexNumber, CultureInfo.InvariantCulture, out code))
                                sb.Append((char)code);
                            i += 4;
                        }
                        break;
                    default: sb.Append(e); break;
                }
            }
            return sb.ToString();
        }

        static object ParseNumber(string s, ref int i)
        {
            int start = i;
            bool isFloat = false;
            if (i < s.Length && s[i] == '-') i++;
            while (i < s.Length)
            {
                char c = s[i];
                if (c >= '0' && c <= '9') { i++; continue; }
                if (c == '.' || c == 'e' || c == 'E' || c == '+' || c == '-') { isFloat = true; i++; continue; }
                break;
            }
            string token = s.Substring(start, i - start);
            if (!isFloat)
            {
                long lv;
                if (long.TryParse(token, NumberStyles.Integer, CultureInfo.InvariantCulture, out lv)) return lv;
            }
            double dv;
            if (double.TryParse(token, NumberStyles.Float, CultureInfo.InvariantCulture, out dv)) return dv;
            return 0L;
        }
    }

    /// HTTP Range resumable downloader + persistent verified cache (1:1 parity with macOS ResumableFileDownloader).
    static class ResumableFileDownloader
    {
        public static bool ParseContentRange(string header, out long start, out long total)
        {
            start = 0;
            total = -1;
            if (string.IsNullOrWhiteSpace(header)) return false;
            string trimmed = header.Trim();
            if (!trimmed.StartsWith("bytes ", StringComparison.OrdinalIgnoreCase)) return false;
            string spec = trimmed.Substring(6).Trim();
            int slash = spec.IndexOf('/');
            if (slash < 0) return false;
            string rangePart = spec.Substring(0, slash).Trim();
            string totalPart = spec.Substring(slash + 1).Trim();
            int dash = rangePart.IndexOf('-');
            if (dash <= 0) return false;
            if (!long.TryParse(rangePart.Substring(0, dash), NumberStyles.Integer, CultureInfo.InvariantCulture, out start))
                return false;
            if (totalPart == "*")
            {
                total = -1;
                return true;
            }
            return long.TryParse(totalPart, NumberStyles.Integer, CultureInfo.InvariantCulture, out total);
        }

        public static string Sha256Hex(string filePath)
        {
            using (var sha = SHA256.Create())
            using (var fs = new FileStream(filePath, FileMode.Open, FileAccess.Read, FileShare.Read))
            {
                byte[] hash = sha.ComputeHash(fs);
                var sb = new StringBuilder(hash.Length * 2);
                for (int i = 0; i < hash.Length; i++)
                    sb.Append(hash[i].ToString("x2", CultureInfo.InvariantCulture));
                return sb.ToString();
            }
        }

        public static void PruneStaleCacheDirs(string rootDir, string keepDirName)
        {
            if (string.IsNullOrWhiteSpace(rootDir) || !Directory.Exists(rootDir)) return;
            try
            {
                string[] dirs = Directory.GetDirectories(rootDir);
                for (int i = 0; i < dirs.Length; i++)
                {
                    string name = Path.GetFileName(dirs[i]);
                    if (!string.Equals(name, keepDirName, StringComparison.OrdinalIgnoreCase))
                    {
                        try { Directory.Delete(dirs[i], true); } catch (Exception) { }
                    }
                }
            }
            catch (Exception) { }
        }

        static long FileSize(string path)
        {
            try
            {
                if (!File.Exists(path)) return 0;
                return new FileInfo(path).Length;
            }
            catch (Exception) { return 0; }
        }

        static void EnsureTls12()
        {
            try { ServicePointManager.SecurityProtocol |= SecurityProtocolType.Tls12; }
            catch (Exception) { }
        }

        public static ResumableDownloadResult DownloadWithResume(
            string url,
            string cacheDir,
            string fileName,
            string expectedSha256,
            long expectedTotalBytes,
            string userAgent,
            int maxAttempts,
            int stallTimeoutMs,
            int retryDelayBaseMs,
            Func<bool> isCancelled,
            Action<ResumableDownloadProgress> onProgress)
        {
            EnsureTls12();
            Directory.CreateDirectory(cacheDir);
            string finalPath = Path.Combine(cacheDir, fileName);
            string partPath = Path.Combine(cacheDir, fileName + ".part");
            string normalizedSha = (expectedSha256 ?? "").Trim().ToLowerInvariant();
            int attemptsLimit = Math.Max(1, maxAttempts);

            // 1. Verified cache hit — zero network traffic
            if (normalizedSha.Length > 0 && File.Exists(finalPath))
            {
                try
                {
                    string cachedHash = Sha256Hex(finalPath);
                    if (string.Equals(cachedHash, normalizedSha, StringComparison.OrdinalIgnoreCase))
                    {
                        long sz = FileSize(finalPath);
                        if (onProgress != null)
                        {
                            onProgress(new ResumableDownloadProgress
                            {
                                DownloadedBytes = sz,
                                TotalBytes = sz,
                                Attempt = 1,
                                MaxAttempts = attemptsLimit,
                                Retrying = false,
                                ResumedBytes = sz
                            });
                        }
                        return new ResumableDownloadResult
                        {
                            FilePath = finalPath,
                            ActualSha256 = cachedHash,
                            TotalBytes = sz,
                            Attempts = 0,
                            ResumedFromCache = true,
                            ResumedFromPartBytes = sz
                        };
                    }
                }
                catch (Exception) { }
                try { File.Delete(finalPath); } catch (Exception) { }
            }

            long initialResumedBytes = 0;
            Exception lastError = null;

            for (int attempt = 1; attempt <= attemptsLimit; attempt++)
            {
                if (isCancelled != null && isCancelled())
                    throw new OperationCanceledException("下载已取消");

                long existingBytes = FileSize(partPath);
                if (attempt == 1) initialResumedBytes = existingBytes;

                // If `.part` already matches SHA-256, promote atomically without network round-trip.
                if (normalizedSha.Length > 0 && existingBytes > 0)
                {
                    try
                    {
                        string partHash = Sha256Hex(partPath);
                        if (string.Equals(partHash, normalizedSha, StringComparison.OrdinalIgnoreCase))
                        {
                            PromoteAtomic(partPath, finalPath);
                            if (onProgress != null)
                            {
                                onProgress(new ResumableDownloadProgress
                                {
                                    DownloadedBytes = existingBytes,
                                    TotalBytes = existingBytes,
                                    Attempt = attempt,
                                    MaxAttempts = attemptsLimit,
                                    Retrying = false,
                                    ResumedBytes = existingBytes
                                });
                            }
                            return new ResumableDownloadResult
                            {
                                FilePath = finalPath,
                                ActualSha256 = partHash,
                                TotalBytes = existingBytes,
                                Attempts = attempt,
                                ResumedFromCache = false,
                                ResumedFromPartBytes = existingBytes
                            };
                        }
                    }
                    catch (Exception) { }
                }

                HttpWebResponse response = null;
                try
                {
                    var req = (HttpWebRequest)WebRequest.Create(url);
                    req.Method = "GET";
                    req.UserAgent = string.IsNullOrWhiteSpace(userAgent) ? "PolaClip-Windows" : userAgent;
                    req.Timeout = Math.Max(2000, stallTimeoutMs);
                    req.ReadWriteTimeout = Math.Max(2000, stallTimeoutMs);
                    req.AllowAutoRedirect = true;
                    req.AutomaticDecompression = DecompressionMethods.None;
                    if (existingBytes > 0)
                        req.AddRange(existingBytes);

                    try
                    {
                        response = (HttpWebResponse)req.GetResponse();
                    }
                    catch (WebException wex)
                    {
                        var errResp = wex.Response as HttpWebResponse;
                        if (errResp != null && (int)errResp.StatusCode == 416)
                        {
                            try { errResp.Close(); } catch (Exception) { }
                            try { File.Delete(partPath); } catch (Exception) { }
                            existingBytes = 0;
                            throw new IOException("HTTP 416 Range 偏移失效，正在重新下载");
                        }
                        throw;
                    }

                    int code = (int)response.StatusCode;
                    if (code != 200 && code != 206)
                        throw new IOException("服务器返回异常状态码 HTTP " + code.ToString(CultureInfo.InvariantCulture));

                    bool isPartial = false;
                    long totalBytes = expectedTotalBytes > 0 ? expectedTotalBytes : 0;
                    if (code == 206 && existingBytes > 0)
                    {
                        string cr = response.Headers["Content-Range"];
                        long crStart, crTotal;
                        if (ParseContentRange(cr, out crStart, out crTotal) && crStart == existingBytes)
                        {
                            isPartial = true;
                            if (crTotal > 0) totalBytes = crTotal;
                        }
                        else
                        {
                            isPartial = true;
                            if (response.ContentLength > 0)
                                totalBytes = existingBytes + response.ContentLength;
                        }
                    }
                    else
                    {
                        isPartial = false;
                        existingBytes = 0;
                        if (response.ContentLength > 0)
                            totalBytes = response.ContentLength;
                    }

                    long writtenBytes = existingBytes;
                    FileMode mode = isPartial ? FileMode.Append : FileMode.Create;
                    using (Stream netStream = response.GetResponseStream())
                    using (var fs = new FileStream(partPath, mode, FileAccess.Write, FileShare.Read))
                    {
                        if (netStream == null) throw new IOException("空响应流");
                        byte[] buf = new byte[16 * 1024];
                        long lastTick = Environment.TickCount;
                        int read;
                        while ((read = netStream.Read(buf, 0, buf.Length)) > 0)
                        {
                            if (isCancelled != null && isCancelled())
                            {
                                fs.Flush();
                                throw new OperationCanceledException("下载已取消");
                            }
                            fs.Write(buf, 0, read);
                            writtenBytes += read;
                            long nowTick = Environment.TickCount;
                            if (onProgress != null && Math.Abs(nowTick - lastTick) >= 75)
                            {
                                lastTick = nowTick;
                                onProgress(new ResumableDownloadProgress
                                {
                                    DownloadedBytes = writtenBytes,
                                    TotalBytes = totalBytes,
                                    Attempt = attempt,
                                    MaxAttempts = attemptsLimit,
                                    Retrying = false,
                                    ResumedBytes = isPartial ? existingBytes : 0
                                });
                            }
                        }
                        fs.Flush();
                    }

                    long actualSize = FileSize(partPath);
                    if (totalBytes > 0 && actualSize < totalBytes)
                        throw new IOException("连接提前结束（已收 " + actualSize + "/" + totalBytes + " 字节）");

                    string actualSha = Sha256Hex(partPath);
                    if (normalizedSha.Length > 0 && !string.Equals(actualSha, normalizedSha, StringComparison.OrdinalIgnoreCase))
                    {
                        try { File.Delete(partPath); } catch (Exception) { }
                        throw new InvalidDataException("安装包 SHA-256 校验未通过");
                    }

                    PromoteAtomic(partPath, finalPath);
                    long finalSize = FileSize(finalPath);
                    if (onProgress != null)
                    {
                        onProgress(new ResumableDownloadProgress
                        {
                            DownloadedBytes = finalSize,
                            TotalBytes = Math.Max(totalBytes, finalSize),
                            Attempt = attempt,
                            MaxAttempts = attemptsLimit,
                            Retrying = false,
                            ResumedBytes = initialResumedBytes
                        });
                    }
                    return new ResumableDownloadResult
                    {
                        FilePath = finalPath,
                        ActualSha256 = actualSha,
                        TotalBytes = finalSize,
                        Attempts = attempt,
                        ResumedFromCache = false,
                        ResumedFromPartBytes = initialResumedBytes
                    };
                }
                catch (OperationCanceledException)
                {
                    throw;
                }
                catch (Exception ex)
                {
                    lastError = ex;
                    if (attempt >= attemptsLimit) break;
                    long curPart = FileSize(partPath);
                    if (onProgress != null)
                    {
                        onProgress(new ResumableDownloadProgress
                        {
                            DownloadedBytes = curPart,
                            TotalBytes = expectedTotalBytes > 0 ? expectedTotalBytes : 0,
                            Attempt = attempt + 1,
                            MaxAttempts = attemptsLimit,
                            Retrying = true,
                            ResumedBytes = curPart
                        });
                    }
                    int delayMs = Math.Min(8000, Math.Max(50, retryDelayBaseMs * (1 << Math.Min(3, attempt - 1))));
                    int slept = 0;
                    while (slept < delayMs)
                    {
                        if (isCancelled != null && isCancelled())
                            throw new OperationCanceledException("下载已取消");
                        int step = Math.Min(80, delayMs - slept);
                        Thread.Sleep(step);
                        slept += step;
                    }
                }
                finally
                {
                    if (response != null)
                    {
                        try { response.Close(); } catch (Exception) { }
                    }
                }
            }

            throw new IOException(lastError != null ? lastError.Message : "下载失败");
        }

        static void PromoteAtomic(string partPath, string finalPath)
        {
            if (File.Exists(finalPath))
                File.Delete(finalPath);
            File.Move(partPath, finalPath);
        }
    }

    /// Silent background + manual auto-updater engine (pure C# 5 / UI-free).
    sealed class AppUpdaterEngine
    {
        public const string DefaultManifestUrl = "https://polaclip.evilsngx.ccwu.cc/downloads/updates.json";
        public const string AutoDownloadSettingKey = "updater.autoDownloadUpdates";
        public const string PendingWhatsNewKey = "updater.pendingWhatsNewVersion";

        readonly IKeyValueStore store;
        readonly string cacheRoot;
        readonly string currentVersion;
        readonly int currentBuild;
        readonly object gate = new object();

        public string ManifestUrl { get; set; }
        public bool AllowLoopbackHttp { get; set; }

        public AppUpdateState State { get; private set; }
        public UpdateInfo CurrentInfo { get; private set; }
        public double DownloadProgress { get; private set; }
        public long ReceivedBytes { get; private set; }
        public long TotalBytes { get; private set; }
        public string ReadyFilePath { get; private set; }
        public string ErrorMessage { get; private set; }
        public string DownloadStatusNote { get; private set; }
        public bool IsSilentBackgroundDownload { get; private set; }
        public string LastCheckedAt { get; private set; }

        int downloadEpoch;
        string suppressedSilentSha256;

        public event EventHandler StateChanged;

        public AppUpdaterEngine(IKeyValueStore store, string cacheRoot, string currentVersion, int currentBuild)
        {
            this.store = store;
            this.cacheRoot = cacheRoot;
            this.currentVersion = currentVersion ?? "1.0.0";
            this.currentBuild = currentBuild;
            ManifestUrl = DefaultManifestUrl;
            State = AppUpdateState.Idle;
            LastCheckedAt = "";
            DownloadStatusNote = "";
            ErrorMessage = "";
            ReadyFilePath = "";
        }

        public bool AutoDownloadUpdates
        {
            get
            {
                if (store == null) return true;
                string raw = store.GetString(AutoDownloadSettingKey);
                return raw == null ? true : raw == "1";
            }
            set
            {
                if (store != null)
                    store.SetString(AutoDownloadSettingKey, value ? "1" : "0");
            }
        }

        public bool HasUpdate
        {
            get
            {
                return State == AppUpdateState.Available
                    || State == AppUpdateState.Downloading
                    || State == AppUpdateState.Verifying
                    || State == AppUpdateState.ReadyToInstall
                    || State == AppUpdateState.Installing;
            }
        }

        public bool IsReadyToInstall
        {
            get { return State == AppUpdateState.ReadyToInstall && !string.IsNullOrEmpty(ReadyFilePath); }
        }

        public string TopBarLabel
        {
            get
            {
                if (State == AppUpdateState.ReadyToInstall) return "↑ 重启更新";
                if (State == AppUpdateState.Available) return "↑ 有更新";
                if (State == AppUpdateState.Downloading)
                    return "↓ " + ((int)Math.Round(DownloadProgress * 100.0)).ToString(CultureInfo.InvariantCulture) + "%";
                if (State == AppUpdateState.Verifying) return "校验中…";
                return "";
            }
        }

        void Notify()
        {
            var h = StateChanged;
            if (h != null) h(this, EventArgs.Empty);
        }

        public void HandleAutoDownloadPreferenceChanged(bool enabled)
        {
            AutoDownloadUpdates = enabled;
            if (enabled)
            {
                suppressedSilentSha256 = null;
                if (State == AppUpdateState.Available && CurrentInfo != null)
                    StartDownload(true);
            }
            else if (IsSilentBackgroundDownload && State == AppUpdateState.Downloading)
            {
                CancelDownload(false);
            }
            Notify();
        }

        public void CheckForUpdatesAsync(bool userInitiated)
        {
            lock (gate)
            {
                if (State == AppUpdateState.Checking || State == AppUpdateState.Installing) return;
                if (State == AppUpdateState.Downloading || State == AppUpdateState.Verifying) return;
                if (userInitiated)
                {
                    State = AppUpdateState.Checking;
                    ErrorMessage = "";
                }
            }
            if (userInitiated) Notify();

            ThreadPool.QueueUserWorkItem(delegate
            {
                CheckForUpdatesSync(userInitiated);
            });
        }

        public void CheckForUpdatesSync(bool userInitiated)
        {
            try
            {
                try { ServicePointManager.SecurityProtocol |= SecurityProtocolType.Tls12; } catch (Exception) { }
                if (!UpdateVersionComparer.IsAllowedUpdateUrl(ManifestUrl, AllowLoopbackHttp))
                    throw new InvalidOperationException("更新源地址不安全");

                var req = (HttpWebRequest)WebRequest.Create(ManifestUrl);
                req.Method = "GET";
                req.Timeout = 10000;
                req.ReadWriteTimeout = 10000;
                req.UserAgent = "PolaClip-Windows/" + currentVersion + " (" + currentBuild.ToString(CultureInfo.InvariantCulture) + ")";

                string body;
                using (var resp = (HttpWebResponse)req.GetResponse())
                using (var sr = new StreamReader(resp.GetResponseStream(), Encoding.UTF8))
                {
                    body = sr.ReadToEnd();
                }

                UpdateManifest manifest = UpdateManifestParser.Parse(body);
                if (manifest == null)
                    throw new InvalidDataException("更新清单格式无效");

                LastCheckedAt = DateTime.Now.ToString("HH:mm", CultureInfo.InvariantCulture);

                if (manifest.Windows == null
                    || !UpdateVersionComparer.IsNewer(currentVersion, currentBuild, manifest.Windows.LatestVersion, manifest.Windows.LatestBuild))
                {
                    lock (gate)
                    {
                        CurrentInfo = null;
                        ReadyFilePath = "";
                        DownloadProgress = 0;
                        DownloadStatusNote = "";
                        ErrorMessage = "";
                        State = AppUpdateState.UpToDate;
                    }
                    Notify();
                    return;
                }

                string resolvedUrl = UpdateVersionComparer.ResolveUrl(ManifestUrl, manifest.Windows.Url);
                if (!UpdateVersionComparer.IsAllowedUpdateUrl(resolvedUrl, AllowLoopbackHttp))
                    throw new InvalidOperationException("安装包下载地址仅允许 HTTPS");

                var info = new UpdateInfo
                {
                    CurrentVersion = currentVersion,
                    CurrentBuild = currentBuild,
                    Artifact = manifest.Windows,
                    ResolvedDownloadUrl = resolvedUrl
                };
                var rels = UpdateVersionComparer.ReleasesSince(manifest.Releases, currentVersion, currentBuild);
                for (int i = 0; i < rels.Count; i++) info.Releases.Add(rels[i]);

                // Check if already downloaded & verified on disk
                string dirName = ArtifactCacheFolderName(info.Artifact);
                string artDir = Path.Combine(cacheRoot, dirName);
                string fileName = ArtifactFileName(info.Artifact, resolvedUrl);
                string finalPath = Path.Combine(artDir, fileName);
                string expectedSha = (info.Artifact.Sha256 ?? "").Trim().ToLowerInvariant();
                if (expectedSha.Length > 0 && File.Exists(finalPath))
                {
                    try
                    {
                        if (string.Equals(ResumableFileDownloader.Sha256Hex(finalPath), expectedSha, StringComparison.OrdinalIgnoreCase))
                        {
                            lock (gate)
                            {
                                CurrentInfo = info;
                                ReadyFilePath = finalPath;
                                DownloadProgress = 1.0;
                                ReceivedBytes = info.Artifact.SizeBytes;
                                TotalBytes = info.Artifact.SizeBytes;
                                DownloadStatusNote = "已就绪（命中本地已校验缓存）";
                                ErrorMessage = "";
                                State = AppUpdateState.ReadyToInstall;
                            }
                            Notify();
                            return;
                        }
                    }
                    catch (Exception) { }
                }

                bool shouldSilentDownload;
                lock (gate)
                {
                    CurrentInfo = info;
                    ReadyFilePath = "";
                    DownloadProgress = 0;
                    ReceivedBytes = 0;
                    TotalBytes = info.Artifact.SizeBytes;
                    ErrorMessage = "";
                    State = AppUpdateState.Available;
                    shouldSilentDownload = !userInitiated && AutoDownloadUpdates
                        && !string.Equals(suppressedSilentSha256, expectedSha, StringComparison.OrdinalIgnoreCase);
                }
                Notify();

                if (shouldSilentDownload)
                    StartDownload(true);
            }
            catch (Exception ex)
            {
                if (userInitiated)
                {
                    lock (gate)
                    {
                        ErrorMessage = "检查更新失败：" + ex.Message;
                        State = AppUpdateState.Error;
                    }
                    Notify();
                }
            }
        }

        public void StartDownload(bool silent)
        {
            UpdateInfo info;
            int myEpoch;
            lock (gate)
            {
                info = CurrentInfo;
                if (info == null || info.Artifact == null) return;
                if (State == AppUpdateState.Downloading)
                {
                    if (!silent && IsSilentBackgroundDownload)
                    {
                        IsSilentBackgroundDownload = false;
                        Notify();
                    }
                    return;
                }
                if (State == AppUpdateState.ReadyToInstall && !string.IsNullOrEmpty(ReadyFilePath) && File.Exists(ReadyFilePath))
                {
                    Notify();
                    return;
                }
                myEpoch = ++downloadEpoch;
                IsSilentBackgroundDownload = silent;
                DownloadProgress = 0;
                ReceivedBytes = 0;
                TotalBytes = info.Artifact.SizeBytes;
                DownloadStatusNote = silent ? "正在后台静默下载（支持断点续传）…" : "正在下载更新（支持断点续传）…";
                ErrorMessage = "";
                State = AppUpdateState.Downloading;
            }
            Notify();

            ThreadPool.QueueUserWorkItem(delegate
            {
                RunDownloadWorker(info, myEpoch, silent);
            });
        }

        void RunDownloadWorker(UpdateInfo info, int myEpoch, bool silent)
        {
            try
            {
                string folderName = ArtifactCacheFolderName(info.Artifact);
                ResumableFileDownloader.PruneStaleCacheDirs(cacheRoot, folderName);
                string artDir = Path.Combine(cacheRoot, folderName);
                string fileName = ArtifactFileName(info.Artifact, info.ResolvedDownloadUrl);

                ResumableDownloadResult result = ResumableFileDownloader.DownloadWithResume(
                    info.ResolvedDownloadUrl,
                    artDir,
                    fileName,
                    info.Artifact.Sha256,
                    info.Artifact.SizeBytes,
                    "PolaClip-Windows/" + currentVersion,
                    6,
                    30000,
                    1000,
                    delegate
                    {
                        lock (gate) { return myEpoch != downloadEpoch; }
                    },
                    delegate(ResumableDownloadProgress p)
                    {
                        lock (gate)
                        {
                            if (myEpoch != downloadEpoch) return;
                            DownloadProgress = p.Fraction;
                            ReceivedBytes = p.DownloadedBytes;
                            TotalBytes = p.TotalBytes > 0 ? p.TotalBytes : info.Artifact.SizeBytes;
                            if (p.Retrying)
                                DownloadStatusNote = "网络波动，正在自动断点续传（第 " + p.Attempt + "/" + p.MaxAttempts + " 次）…";
                            else if (p.ResumedBytes > 0)
                                DownloadStatusNote = "已从断点 " + UpdateVersionComparer.FormatMB(p.ResumedBytes) + " 续传中…";
                            else
                                DownloadStatusNote = IsSilentBackgroundDownload
                                    ? "正在后台静默下载（支持断点续传）…"
                                    : "正在下载更新（支持断点续传）…";
                        }
                        Notify();
                    });

                lock (gate)
                {
                    if (myEpoch != downloadEpoch) return;
                    State = AppUpdateState.Verifying;
                    DownloadStatusNote = result.ResumedFromCache
                        ? "已命中本地已校验缓存，免重复下载"
                        : "正在校验 SHA-256 完整性…";
                }
                Notify();

                // Verify SHA-256 once more on final promoted path
                string expectedSha = (info.Artifact.Sha256 ?? "").Trim().ToLowerInvariant();
                if (expectedSha.Length > 0)
                {
                    string actual = ResumableFileDownloader.Sha256Hex(result.FilePath);
                    if (!string.Equals(actual, expectedSha, StringComparison.OrdinalIgnoreCase))
                        throw new InvalidDataException("安装包 SHA-256 校验未通过，已中止安装");
                }

                lock (gate)
                {
                    if (myEpoch != downloadEpoch) return;
                    ReadyFilePath = result.FilePath;
                    DownloadProgress = 1.0;
                    ReceivedBytes = result.TotalBytes;
                    TotalBytes = result.TotalBytes;
                    IsSilentBackgroundDownload = false;
                    DownloadStatusNote = result.ResumedFromCache ? "已命中本地已校验缓存，随时可重启更新" : "校验通过，随时可重启并更新";
                    ErrorMessage = "";
                    State = AppUpdateState.ReadyToInstall;
                }
                Notify();
            }
            catch (OperationCanceledException)
            {
                lock (gate)
                {
                    if (myEpoch == downloadEpoch)
                    {
                        IsSilentBackgroundDownload = false;
                        DownloadStatusNote = "";
                        State = CurrentInfo != null ? AppUpdateState.Available : AppUpdateState.Idle;
                    }
                }
                Notify();
            }
            catch (Exception ex)
            {
                lock (gate)
                {
                    if (myEpoch != downloadEpoch) return;
                    bool wasSilent = silent || IsSilentBackgroundDownload;
                    IsSilentBackgroundDownload = false;
                    DownloadStatusNote = "";
                    if (wasSilent)
                    {
                        // Never disturb user for background prefetch failures; `.part` remains on disk for next resume.
                        State = CurrentInfo != null ? AppUpdateState.Available : AppUpdateState.Idle;
                    }
                    else
                    {
                        ErrorMessage = "下载失败（断点进度已保留，重试将自动续传）：" + ex.Message;
                        State = AppUpdateState.Error;
                    }
                }
                Notify();
            }
        }

        public void CancelDownload(bool suppressAutoRetry)
        {
            lock (gate)
            {
                if (suppressAutoRetry && CurrentInfo != null && CurrentInfo.Artifact != null)
                    suppressedSilentSha256 = (CurrentInfo.Artifact.Sha256 ?? "").Trim().ToLowerInvariant();
                downloadEpoch++;
                IsSilentBackgroundDownload = false;
                DownloadStatusNote = "";
                if (State == AppUpdateState.Downloading || State == AppUpdateState.Verifying)
                    State = CurrentInfo != null ? AppUpdateState.Available : AppUpdateState.Idle;
            }
            Notify();
        }

        public void MarkInstalling()
        {
            lock (gate)
            {
                if (CurrentInfo != null && CurrentInfo.Artifact != null && store != null)
                    store.SetString(PendingWhatsNewKey, CurrentInfo.Artifact.LatestVersion + "#" + CurrentInfo.Artifact.LatestBuild.ToString(CultureInfo.InvariantCulture));
                State = AppUpdateState.Installing;
                DownloadStatusNote = "正在替换应用并自动重启…";
            }
            Notify();
        }

        public static string BuildSwapScript(string currentExePath, string stagedFilePath, int currentPid)
        {
            string qExe = (currentExePath ?? "").Replace("'", "''");
            string qStaged = (stagedFilePath ?? "").Replace("'", "''");
            string qDir = Path.GetDirectoryName(currentExePath ?? "") ?? "";
            string qDirEsc = qDir.Replace("'", "''");
            bool isZip = (stagedFilePath ?? "").EndsWith(".zip", StringComparison.OrdinalIgnoreCase);

            var sb = new StringBuilder();
            sb.AppendLine("$ErrorActionPreference = 'Stop'");
            sb.AppendLine("$pidToWait = " + currentPid.ToString(CultureInfo.InvariantCulture));
            sb.AppendLine("for ($i = 0; $i -lt 40; $i++) { if (-not (Get-Process -Id $pidToWait -ErrorAction SilentlyContinue)) { break }; Start-Sleep -Milliseconds 250 }");
            sb.AppendLine("$targetExe = '" + qExe + "'");
            sb.AppendLine("$staged = '" + qStaged + "'");
            sb.AppendLine("$targetDir = '" + qDirEsc + "'");
            sb.AppendLine("$bak = $targetExe + '.bak'");
            if (isZip)
            {
                sb.AppendLine("$tmpDir = Join-Path ([System.IO.Path]::GetTempPath()) ('polaclip-update-' + [guid]::NewGuid().ToString('N'))");
                sb.AppendLine("Expand-Archive -Path $staged -DestinationPath $tmpDir -Force");
                sb.AppendLine("$newExe = Get-ChildItem -Path $tmpDir -Filter 'PolaClip.exe' -Recurse | Select-Object -First 1");
                sb.AppendLine("if (-not $newExe) { throw 'PolaClip.exe not found in archive' }");
                sb.AppendLine("if (Test-Path $targetExe) { Copy-Item -Path $targetExe -Destination $bak -Force }");
                sb.AppendLine("Copy-Item -Path $newExe.FullName -Destination $targetExe -Force");
                sb.AppendLine("Remove-Item -Path $tmpDir -Recurse -Force -ErrorAction SilentlyContinue");
            }
            else
            {
                sb.AppendLine("if (Test-Path $targetExe) { Copy-Item -Path $targetExe -Destination $bak -Force }");
                sb.AppendLine("Copy-Item -Path $staged -Destination $targetExe -Force");
            }
            sb.AppendLine("Start-Process -FilePath $targetExe -WorkingDirectory $targetDir");
            return sb.ToString();
        }

        static string ArtifactCacheFolderName(PlatformArtifact art)
        {
            string sha = (art.Sha256 ?? "").Trim().ToLowerInvariant();
            string shortSha = sha.Length >= 12 ? sha.Substring(0, 12) : "nosha";
            return "v" + art.LatestVersion + "-b" + art.LatestBuild.ToString(CultureInfo.InvariantCulture) + "-" + shortSha;
        }

        static string ArtifactFileName(PlatformArtifact art, string url)
        {
            try
            {
                Uri u = new Uri(url);
                string leaf = Path.GetFileName(u.LocalPath);
                if (!string.IsNullOrWhiteSpace(leaf)) return leaf;
            }
            catch (Exception) { }
            return "PolaClip-" + art.LatestVersion + ".exe";
        }
    }

    /// Pure C# 5 excluded Windows process name matcher ("不记录这些 App").
    static class ExcludedAppMatcher
    {
        public const string SettingsKey = "privacy.excludedApps";

        public static string NormalizeName(string raw)
        {
            if (string.IsNullOrWhiteSpace(raw)) return "";
            string s = raw.Trim();
            int slash = Math.Max(s.LastIndexOf('\\'), s.LastIndexOf('/'));
            if (slash >= 0 && slash + 1 < s.Length) s = s.Substring(slash + 1);
            if (s.EndsWith(".exe", StringComparison.OrdinalIgnoreCase))
                s = s.Substring(0, s.Length - 4);
            return s.Trim().ToLowerInvariant();
        }

        public static List<string> ParseList(string raw)
        {
            var list = new List<string>();
            if (string.IsNullOrWhiteSpace(raw)) return list;
            string[] parts = raw.Split(new[] { '\n', '\r', ',', ';' }, StringSplitOptions.RemoveEmptyEntries);
            var seen = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
            for (int i = 0; i < parts.Length; i++)
            {
                string norm = NormalizeName(parts[i]);
                if (norm.Length > 0 && seen.Add(norm))
                    list.Add(norm);
            }
            return list;
        }

        public static string SerializeList(IList<string> items)
        {
            if (items == null || items.Count == 0) return "";
            var norm = new List<string>();
            var seen = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
            for (int i = 0; i < items.Count; i++)
            {
                string n = NormalizeName(items[i]);
                if (n.Length > 0 && seen.Add(n)) norm.Add(n);
            }
            return string.Join(",", norm.ToArray());
        }

        public static bool IsExcluded(string processName, string rawList)
        {
            string norm = NormalizeName(processName);
            if (norm.Length == 0) return false;
            var list = ParseList(rawList);
            for (int i = 0; i < list.Count; i++)
            {
                if (string.Equals(list[i], norm, StringComparison.OrdinalIgnoreCase))
                    return true;
            }
            return false;
        }
    }
}
