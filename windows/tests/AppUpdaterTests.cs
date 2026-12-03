using System;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.Net;
using System.Net.Sockets;
using System.Security.Cryptography;
using System.Text;
using System.Threading;
using PolaClip;

static class AppUpdaterTests
{
    static int failures;
    static void Check(bool ok, string name) { Console.WriteLine((ok ? "PASS  " : "FAIL  ") + name); if (!ok) failures++; }

    sealed class MemKv : IKeyValueStore
    {
        readonly Dictionary<string, string> map = new Dictionary<string, string>(StringComparer.Ordinal);
        public string GetString(string key)
        {
            string v;
            return map.TryGetValue(key, out v) ? v : null;
        }
        public void SetString(string key, string value)
        {
            map[key] = value;
        }
    }

    static string Sha256OfBytes(byte[] data)
    {
        using (var sha = SHA256.Create())
        {
            byte[] h = sha.ComputeHash(data);
            var sb = new StringBuilder(h.Length * 2);
            for (int i = 0; i < h.Length; i++) sb.Append(h[i].ToString("x2", CultureInfo.InvariantCulture));
            return sb.ToString();
        }
    }

    public static int Run()
    {
        failures = 0;
        TestVersionAndUrl();
        TestManifestParser();
        TestContentRange();
        TestExcludedAppMatcher();
        TestCatalogSearch();
        TestResumableRangeDownloadAndCacheHit();
        TestSilentAutoUpdateEndToEnd();
        return failures;
    }

    static void TestVersionAndUrl()
    {
        Check(UpdateVersionComparer.CompareVersions("1.0.0", "1.0.1") < 0, "updater: semver 1.0.0 < 1.0.1");
        Check(UpdateVersionComparer.CompareVersions("1.10.0", "1.2.9") > 0, "updater: semver 1.10.0 > 1.2.9");
        Check(UpdateVersionComparer.IsNewer("1.0.0", 9, "1.0.0", 10), "updater: same version newer build is newer");
        Check(!UpdateVersionComparer.IsNewer("1.0.0", 9, "1.0.0", 9), "updater: same version same build is not newer");
        Check(!UpdateVersionComparer.IsNewer("1.0.1", 1, "1.0.0", 99), "updater: lower version higher build is not newer");
        Check(UpdateVersionComparer.ResolveUrl("https://polaclip.example.com/downloads/updates.json", "/downloads/PolaClip.exe")
              == "https://polaclip.example.com/downloads/PolaClip.exe", "updater: resolves relative artifact url");
        Check(UpdateVersionComparer.IsAllowedUpdateUrl("https://polaclip.example.com/a.exe", false), "updater: allows https");
        Check(!UpdateVersionComparer.IsAllowedUpdateUrl("http://evil.example.com/a.exe", false), "updater: blocks remote http");
        Check(!UpdateVersionComparer.IsAllowedUpdateUrl("http://127.0.0.1:8080/a.exe", false), "updater: blocks loopback http unless test-enabled");
        Check(UpdateVersionComparer.IsAllowedUpdateUrl("http://127.0.0.1:8080/a.exe", true), "updater: allows loopback http in test mode");
    }

    static void TestManifestParser()
    {
        string json = "{\"schema\":1,\"windows\":{\"latestVersion\":\"1.1.0\",\"latestBuild\":15,\"commit\":\"abc123\",\"url\":\"/downloads/PolaClip-1.1.0.exe\",\"minOS\":\"10.0\",\"sha256\":\"deadbeef\",\"sizeBytes\":123456},\"releases\":[{\"version\":\"1.1.0\",\"build\":15,\"date\":\"2026-12-02\",\"features\":[\"支持断点续传静默更新\"],\"improvements\":[\"设置页全新改版\"],\"fixes\":[\"修复模态框焦点\"],\"highlights\":[{\"badge\":\"NEW\",\"title\":\"静默更新\",\"caption\":\"后台断点续传\",\"imageUrl\":\"/img/u.png\"}]},{\"version\":\"1.0.0\",\"build\":8,\"date\":\"2026-11-20\",\"features\":[\"旧版\"]}]}";
        var m = UpdateManifestParser.Parse(json);
        Check(m != null && m.Schema == 1, "updater: parses manifest schema");
        Check(m != null && m.Windows != null && m.Windows.LatestVersion == "1.1.0" && m.Windows.LatestBuild == 15 && m.Windows.SizeBytes == 123456, "updater: parses windows artifact");
        Check(m != null && m.Releases.Count == 2 && m.Releases[0].Highlights.Count == 1 && m.Releases[0].Highlights[0].Badge == "NEW", "updater: parses releases & highlights");
        var since = UpdateVersionComparer.ReleasesSince(m.Releases, "1.0.0", 9);
        Check(since.Count == 1 && since[0].Build == 15, "updater: filters releases newer than current build");
    }

    static void TestContentRange()
    {
        long start, total;
        Check(ResumableFileDownloader.ParseContentRange("bytes 512-1023/1024", out start, out total) && start == 512 && total == 1024, "updater: parses standard Content-Range");
        Check(ResumableFileDownloader.ParseContentRange("bytes 0-99/*", out start, out total) && start == 0 && total == -1, "updater: parses wildcard Content-Range");
        Check(!ResumableFileDownloader.ParseContentRange("items 0-10/20", out start, out total), "updater: rejects non-byte Content-Range");
    }

    static void TestExcludedAppMatcher()
    {
        Check(ExcludedAppMatcher.NormalizeName(@"C:\Program Files\1Password\1Password.exe") == "1password", "excludedApps: normalizes full path and .exe");
        string ser = ExcludedAppMatcher.SerializeList(new[] { "1Password.exe", "KeePass", "1password" });
        Check(ser == "1password,keepass", "excludedApps: deduplicates and serializes cleanly");
        Check(ExcludedAppMatcher.IsExcluded("1Password", ser), "excludedApps: matches case-insensitively");
        Check(ExcludedAppMatcher.IsExcluded("keepass.exe", ser), "excludedApps: matches with .exe suffix");
        Check(!ExcludedAppMatcher.IsExcluded("notepad.exe", ser), "excludedApps: does not exclude unrelated app");
    }

    static void TestCatalogSearch()
    {
        var r1 = SettingsCatalog.Search("断点续传");
        Check(r1.Count > 0 && r1[0].Id == "about.autoDownloadUpdates", "catalog: finds resumable silent update setting");
        var r2 = SettingsCatalog.Search("1password");
        Check(r2.Count > 0 && r2[0].Id == "privacy.excludedApps", "catalog: finds excluded apps setting");
        var r3 = SettingsCatalog.Search("favicon");
        Check(r3.Count > 0 && r3[0].Id == "privacy.loadFavicons", "catalog: finds loadFavicons setting");
    }

    static void TestResumableRangeDownloadAndCacheHit()
    {
        byte[] payload = new byte[40 * 1024];
        for (int i = 0; i < payload.Length; i++) payload[i] = (byte)((i * 31 + 17) & 0xFF);
        string expectedSha = Sha256OfBytes(payload);
        int splitAt = 16 * 1024;
        int requestCount = 0;
        bool sawRangeResume = false;

        var listener = new TcpListener(IPAddress.Loopback, 0);
        listener.Start();
        int port = ((IPEndPoint)listener.LocalEndpoint).Port;
        bool running = true;

        var serverThread = new Thread(new ThreadStart(delegate
        {
            while (running)
            {
                TcpClient client = null;
                try
                {
                    if (!listener.Pending()) { Thread.Sleep(10); continue; }
                    client = listener.AcceptTcpClient();
                    using (client)
                    using (var ns = client.GetStream())
                    {
                        ns.ReadTimeout = 3000;
                        string reqText = ReadHttpHeaders(ns);
                        int reqNo = Interlocked.Increment(ref requestCount);
                        long rangeStart = ParseRangeHeader(reqText);
                        if (rangeStart > 0)
                        {
                            sawRangeResume = true;
                            int rem = payload.Length - (int)rangeStart;
                            string hdr = "HTTP/1.1 206 Partial Content\r\n"
                                       + "Content-Type: application/octet-stream\r\n"
                                       + "Content-Range: bytes " + rangeStart + "-" + (payload.Length - 1) + "/" + payload.Length + "\r\n"
                                       + "Content-Length: " + rem + "\r\n"
                                       + "Connection: close\r\n\r\n";
                            byte[] hb = Encoding.ASCII.GetBytes(hdr);
                            ns.Write(hb, 0, hb.Length);
                            ns.Write(payload, (int)rangeStart, rem);
                            ns.Flush();
                        }
                        else if (reqNo == 1)
                        {
                            // Truncate first response mid-stream to trigger automatic HTTP Range resume!
                            string hdr = "HTTP/1.1 200 OK\r\n"
                                       + "Content-Type: application/octet-stream\r\n"
                                       + "Content-Length: " + payload.Length + "\r\n"
                                       + "Connection: close\r\n\r\n";
                            byte[] hb = Encoding.ASCII.GetBytes(hdr);
                            ns.Write(hb, 0, hb.Length);
                            ns.Write(payload, 0, splitAt);
                            ns.Flush();
                        }
                        else
                        {
                            string hdr = "HTTP/1.1 200 OK\r\n"
                                       + "Content-Type: application/octet-stream\r\n"
                                       + "Content-Length: " + payload.Length + "\r\n"
                                       + "Connection: close\r\n\r\n";
                            byte[] hb = Encoding.ASCII.GetBytes(hdr);
                            ns.Write(hb, 0, hb.Length);
                            ns.Write(payload, 0, payload.Length);
                            ns.Flush();
                        }
                    }
                }
                catch (Exception) { }
            }
        }));
        serverThread.IsBackground = true;
        serverThread.Start();

        string tmpDir = Path.Combine(Path.GetTempPath(), "polaclip-upd-test-" + Guid.NewGuid().ToString("N"));
        try
        {
            string url = "http://127.0.0.1:" + port.ToString(CultureInfo.InvariantCulture) + "/PolaClip-test.exe";
            var r1 = ResumableFileDownloader.DownloadWithResume(url, tmpDir, "PolaClip-test.exe", expectedSha, payload.Length, "Test", 4, 4000, 60, null, null);
            Check(r1 != null && r1.ActualSha256 == expectedSha && r1.TotalBytes == payload.Length, "updater: range resume produces exact SHA-256 artifact");
            Check(sawRangeResume && r1.Attempts >= 2, "updater: interrupted stream resumed via HTTP 206 Range");
            Check(!r1.ResumedFromCache, "updater: first download was not from cache");

            int countBeforeCacheHit = requestCount;
            var r2 = ResumableFileDownloader.DownloadWithResume(url, tmpDir, "PolaClip-test.exe", expectedSha, payload.Length, "Test", 4, 4000, 60, null, null);
            Check(r2.ResumedFromCache && r2.Attempts == 0 && requestCount == countBeforeCacheHit, "updater: verified cache hit uses zero network requests");

            // Negative tamper test: wrong SHA-256 rejected
            bool tamperRejected = false;
            try
            {
                ResumableFileDownloader.DownloadWithResume(url, Path.Combine(tmpDir, "tamper"), "PolaClip-bad.exe",
                    "0000000000000000000000000000000000000000000000000000000000000000", payload.Length, "Test", 1, 4000, 50, null, null);
            }
            catch (Exception) { tamperRejected = true; }
            Check(tamperRejected, "updater: mismatched SHA-256 is rejected");
        }
        finally
        {
            running = false;
            try { listener.Stop(); } catch (Exception) { }
            serverThread.Join(1000);
            try { Directory.Delete(tmpDir, true); } catch (Exception) { }
        }
    }

    static void TestSilentAutoUpdateEndToEnd()
    {
        byte[] bin = Encoding.UTF8.GetBytes("POLACLIP-WINDOWS-NEW-BINARY-PAYLOAD-V1.2.0");
        string sha = Sha256OfBytes(bin);
        string manifestJson = "{\"schema\":1,\"windows\":{\"latestVersion\":\"1.2.0\",\"latestBuild\":20,\"url\":\"/PolaClip-1.2.0.exe\",\"sha256\":\"" + sha + "\",\"sizeBytes\":" + bin.Length + "},\"releases\":[{\"version\":\"1.2.0\",\"build\":20,\"date\":\"2026-12-02\",\"features\":[\"静默更新测试\"]}]}";
        byte[] manifestBytes = Encoding.UTF8.GetBytes(manifestJson);

        var listener = new TcpListener(IPAddress.Loopback, 0);
        listener.Start();
        int port = ((IPEndPoint)listener.LocalEndpoint).Port;
        bool running = true;

        var serverThread = new Thread(new ThreadStart(delegate
        {
            while (running)
            {
                try
                {
                    if (!listener.Pending()) { Thread.Sleep(10); continue; }
                    using (var client = listener.AcceptTcpClient())
                    using (var ns = client.GetStream())
                    {
                        ns.ReadTimeout = 3000;
                        string req = ReadHttpHeaders(ns);
                        bool isManifest = req.IndexOf("/updates.json", StringComparison.OrdinalIgnoreCase) >= 0;
                        byte[] body = isManifest ? manifestBytes : bin;
                        string hdr = "HTTP/1.1 200 OK\r\nContent-Length: " + body.Length + "\r\nConnection: close\r\n\r\n";
                        byte[] hb = Encoding.ASCII.GetBytes(hdr);
                        ns.Write(hb, 0, hb.Length);
                        ns.Write(body, 0, body.Length);
                        ns.Flush();
                    }
                }
                catch (Exception) { }
            }
        }));
        serverThread.IsBackground = true;
        serverThread.Start();

        string cacheDir = Path.Combine(Path.GetTempPath(), "polaclip-silent-test-" + Guid.NewGuid().ToString("N"));
        try
        {
            var kv = new MemKv();
            var engine = new AppUpdaterEngine(kv, cacheDir, "1.0.0", 9);
            Check(engine.AutoDownloadUpdates, "updater: AutoDownloadUpdates defaults to true");
            engine.AllowLoopbackHttp = true;
            engine.ManifestUrl = "http://127.0.0.1:" + port.ToString(CultureInfo.InvariantCulture) + "/updates.json";

            var readyWait = new ManualResetEventSlim(false);
            engine.StateChanged += delegate
            {
                if (engine.State == AppUpdateState.ReadyToInstall) readyWait.Set();
            };
            engine.CheckForUpdatesSync(false);
            bool reachedReady = readyWait.Wait(4000);
            Check(reachedReady && engine.IsReadyToInstall && File.Exists(engine.ReadyFilePath), "updater: silent background check auto-downloads & verifies to ReadyToInstall");
            Check(engine.TopBarLabel == "↑ 重启更新", "updater: topbar label becomes ↑ 重启更新 when ready");

            string script = AppUpdaterEngine.BuildSwapScript(@"C:\Users\demo\PolaClip\PolaClip.exe", engine.ReadyFilePath, 4242);
            Check(script.Contains("$pidToWait = 4242") && script.Contains("Start-Process -FilePath $targetExe"), "updater: swap script waits on PID and relaunches target exe");
        }
        finally
        {
            running = false;
            try { listener.Stop(); } catch (Exception) { }
            serverThread.Join(1000);
            try { Directory.Delete(cacheDir, true); } catch (Exception) { }
        }
    }

    static string ReadHttpHeaders(NetworkStream ns)
    {
        var ms = new MemoryStream();
        byte[] b = new byte[1];
        while (ms.Length < 8192)
        {
            int n = ns.Read(b, 0, 1);
            if (n <= 0) break;
            ms.WriteByte(b[0]);
            if (ms.Length >= 4)
            {
                byte[] arr = ms.ToArray();
                int len = arr.Length;
                if (arr[len - 4] == '\r' && arr[len - 3] == '\n' && arr[len - 2] == '\r' && arr[len - 1] == '\n')
                    break;
            }
        }
        return Encoding.ASCII.GetString(ms.ToArray());
    }

    static long ParseRangeHeader(string req)
    {
        if (string.IsNullOrEmpty(req)) return 0;
        string[] lines = req.Split(new[] { "\r\n" }, StringSplitOptions.RemoveEmptyEntries);
        for (int i = 0; i < lines.Length; i++)
        {
            if (lines[i].StartsWith("Range:", StringComparison.OrdinalIgnoreCase))
            {
                string val = lines[i].Substring(6).Trim();
                if (val.StartsWith("bytes=", StringComparison.OrdinalIgnoreCase))
                {
                    string numPart = val.Substring(6);
                    int dash = numPart.IndexOf('-');
                    if (dash > 0) numPart = numPart.Substring(0, dash);
                    long offset;
                    if (long.TryParse(numPart, NumberStyles.Integer, CultureInfo.InvariantCulture, out offset))
                        return offset;
                }
            }
        }
        return 0;
    }
}
