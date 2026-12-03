using System;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.Media;
using System.Windows;
using System.Windows.Media.Imaging;
using System.Windows.Threading;
using Microsoft.Win32;

namespace PolaClip
{
    static class Loc
    {
        static readonly string lang = CultureInfo.CurrentUICulture.TwoLetterISOLanguageName;

        public static string L(string english, string spanish, string chinese)
        {
            if (lang == "zh") return chinese;
            if (lang == "es") return spanish;
            return english;
        }
    }

    static class Trace
    {
        static readonly bool on = Environment.GetEnvironmentVariable("POLACLIP_TRACE") == "1"
                                  || File.Exists(Path.Combine(Settings.Dir, "trace.on"));

        public static void Write(string message)
        {
            if (!on) return;
            try
            {
                Directory.CreateDirectory(Settings.Dir);
                File.AppendAllText(Path.Combine(Settings.Dir, "trace.log"),
                                   DateTime.Now.ToString("HH:mm:ss.fff") + " " + message + Environment.NewLine);
            }
            catch (Exception) { }
        }
    }

    /// Settings live in %APPDATA%\PolaClip\settings.ini.
    /// Delegates to SettingsFileStore: if reading an existing file fails, never overwrites the original file on disk.
    static class Settings
    {
        public static readonly string Dir = Path.Combine(
            Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData), "PolaClip");
        static readonly SettingsFileStore store = new SettingsFileStore(Path.Combine(Dir, "settings.ini"));

        static Settings() { store.ClearLegacySecretHashes(); }

        public static bool Get(string key)
        {
            return store.GetString(key) == "1";
        }

        public static bool Get(string key, bool def)
        {
            string v = store.GetString(key);
            return v == null ? def : v == "1";
        }

        public static double GetDouble(string key, double def)
        {
            double d;
            string v = store.GetString(key);
            return v != null && double.TryParse(v, NumberStyles.Float,
                CultureInfo.InvariantCulture, out d) ? d : def;
        }

        public static void SetDouble(string key, double value)
        {
            store.SetString(key, value.ToString("0.###", CultureInfo.InvariantCulture));
        }

        public static void Set(string key, bool on)
        {
            store.SetString(key, on ? "1" : "0");
        }

        public static string GetString(string key)
        {
            return store.GetString(key);
        }

        public static void SetString(string key, string value)
        {
            store.SetString(key, value);
        }

        public static bool OnboardingDone
        {
            get { return Get("guide.onboardingDone", false); }
            set { Set("guide.onboardingDone", value); }
        }

        public static int LastSeenGuideBuild
        {
            get
            {
                int value;
                return int.TryParse(GetString("guide.lastSeenBuild"), out value) ? value : 0;
            }
            set { SetString("guide.lastSeenBuild", value.ToString(CultureInfo.InvariantCulture)); }
        }

        public static int CacheRetentionDays
        {
            get
            {
                int days;
                return int.TryParse(GetString("cache.retentionDays"), NumberStyles.Integer, CultureInfo.InvariantCulture, out days)
                    ? CacheHealthManager.NormalizeRetentionDays(days) : CacheHealthManager.DefaultRetentionDays;
            }
            set { SetString("cache.retentionDays", CacheHealthManager.NormalizeRetentionDays(value).ToString(CultureInfo.InvariantCulture)); }
        }

        public static bool HighContrast
        {
            get { return Get("appearance.highContrast", false); }
            set { Set("appearance.highContrast", value); }
        }

        public static AccentTheme AccentTheme
        {
            get { return Feedback.ParseAccentTheme(GetString("appearance.accentTheme")); }
            set { SetString("appearance.accentTheme", Feedback.AccentKey(value)); }
        }

        public static PhotoPaperStyle PhotoPaperStyle
        {
            get { return Feedback.ParsePhotoPaperStyle(GetString("tray.photoPaperStyle")); }
            set { SetString("tray.photoPaperStyle", Feedback.PhotoPaperStyleKey(value)); }
        }

        /// "system" (default) | "light" | "dark"
        public static string AppearanceMode
        {
            get
            {
                string raw = (GetString("appearance.mode") ?? "system").Trim().ToLowerInvariant();
                return raw == "light" || raw == "dark" ? raw : "system";
            }
            set
            {
                string norm = (value ?? "system").Trim().ToLowerInvariant();
                SetString("appearance.mode", norm == "light" || norm == "dark" ? norm : "system");
            }
        }

        public static ShutterSoundStyle ShutterSound
        {
            get { return Feedback.ParseShutterSound(GetString("feedback.shutterSoundStyle")); }
            set { SetString("feedback.shutterSoundStyle", Feedback.ShutterSoundKey(value)); }
        }

        public static CopySoundStyle CopySound
        {
            get { return Feedback.ParseCopySound(GetString("feedback.copySoundStyle")); }
            set { SetString("feedback.copySoundStyle", Feedback.CopySoundKey(value)); }
        }

        public static ScreenshotAnimationStyle ScreenshotAnimation
        {
            get { return Feedback.ParseScreenshotAnimation(GetString("feedback.screenshotAnimationStyle")); }
            set { SetString("feedback.screenshotAnimationStyle", Feedback.ScreenshotAnimationKey(value)); }
        }

        /// Silent background resumable auto-update prefetch (default ON, matches macOS AppUpdater).
        public static bool AutoDownloadUpdates
        {
            get { return Get(AppUpdaterEngine.AutoDownloadSettingKey, true); }
            set { Set(AppUpdaterEngine.AutoDownloadSettingKey, value); }
        }

        const string RunKey = @"Software\Microsoft\Windows\CurrentVersion\Run";

        public static bool OpensAtLogin
        {
            get
            {
                using (var key = Registry.CurrentUser.OpenSubKey(RunKey))
                    return key != null && key.GetValue("PolaClip") != null;
            }
            set
            {
                using (var key = Registry.CurrentUser.CreateSubKey(RunKey))
                {
                    if (value) key.SetValue("PolaClip", "\"" + System.Reflection.Assembly.GetEntryAssembly().Location + "\"");
                    else key.DeleteValue("PolaClip", false);
                }
            }
        }
    }

    /// settings.ini adapter for the UI-free sync engine.
    sealed class AppSettingsStore : IKeyValueStore
    {
        public string GetString(string key) { return Settings.GetString(key); }
        public void SetString(string key, string value) { Settings.SetString(key, value); }
    }

    static class ShortcutDisplay
    {
        public static string Label(ShortcutHotkey hotkey)
        {
            if (!hotkey.IsSet) return "未设置";
            var parts = new List<string>();
            if ((hotkey.Modifiers & HotkeyModifiers.Control) != 0) parts.Add("Ctrl");
            if ((hotkey.Modifiers & HotkeyModifiers.Alt) != 0) parts.Add("Alt");
            if ((hotkey.Modifiers & HotkeyModifiers.Shift) != 0) parts.Add("Shift");
            if ((hotkey.Modifiers & HotkeyModifiers.Windows) != 0) parts.Add("Win");
            uint vk = hotkey.VirtualKey;
            if (vk >= '0' && vk <= '9') parts.Add(((char)vk).ToString());
            else parts.Add(System.Windows.Input.KeyInterop.KeyFromVirtualKey((int)vk).ToString());
            return string.Join("+", parts);
        }
    }

    sealed partial class CrossSync
    {
        /// The app's single engine: settings.ini + DPAPI group store in %APPDATA%\PolaClip, LAN port 8766.
        public static readonly CrossSync Instance = new CrossSync(new AppSettingsStore(), Settings.Dir, DefaultHostPort, true);
    }

    /// Privacy, restrained top-glow triggers, and copy preferences.
    static class Privacy
    {
        public static bool OutboundSyncEnabled
        {
            get { return CrossSync.Instance.OutboundSyncEnabled; }
            set { CrossSync.Instance.OutboundSyncEnabled = value; }
        }

        public static bool IsNotSecret(string text)
        {
            return SecretOverrides.Contains(Settings.GetString(SecretOverrides.SettingsKey), text);
        }

        public static void MarkNotSecret(string text)
        {
            Settings.SetString(SecretOverrides.SettingsKey, SecretOverrides.Add(Settings.GetString(SecretOverrides.SettingsKey), text));
        }
        public static SyncFeedbackMode Mode
        {
            get { return Feedback.ParseMode(Settings.GetString("privacy.feedbackMode")); }
            set { Settings.SetString("privacy.feedbackMode", Feedback.ModeKey(value)); }
        }

        /// 提示胶囊中显示明文验证码 — off by default.
        public static bool ShowPlaintextOtpInToast
        {
            get { return Settings.Get("privacy.showPlaintextOtpInToast", false); }
            set { Settings.Set("privacy.showPlaintextOtpInToast", value); }
        }

        /// 三项独立轻闪开关
        public static bool GlowOnLocalText
        {
            get { return Settings.Get("glow.onLocalText", false); }
            set { Settings.Set("glow.onLocalText", value); }
        }

        public static bool GlowOnLocalImage
        {
            get { return Settings.Get("glow.onLocalImage", true); }
            set { Settings.Set("glow.onLocalImage", value); }
        }

        public static bool GlowOnRemoteArrival
        {
            get { return Settings.Get("glow.onRemoteArrival", true); }
            set { Settings.Set("glow.onRemoteArrival", value); }
        }

        public static GlowScreenScope GlowScreens
        {
            get
            {
                string s = (Settings.GetString("glow.screens") ?? "pointer").Trim().ToLowerInvariant();
                return s == "all" ? GlowScreenScope.All : GlowScreenScope.Pointer;
            }
            set { Settings.SetString("glow.screens", value == GlowScreenScope.All ? "all" : "pointer"); }
        }

        /// Falbe audit #4: secrets are NOT synced across devices by default.
        public static bool SyncSecrets
        {
            get { return Settings.Get("sync.syncSecrets", false); }
            set { Settings.Set("sync.syncSecrets", value); }
        }

        /// Desktop default ON (Mac & Windows): local screenshots & images auto-sync unless user toggles off.
        public static bool SyncScreenshots
        {
            get { return Settings.Get("sync.syncScreenshots", true); }
            set { Settings.Set("sync.syncScreenshots", value); }
        }

        /// Tesla-style per-item blue-dot acknowledged badge IDs (comma-separated).
        public static string SeenUpdateBadges
        {
            get { return Settings.GetString("settings.seenUpdateBadges") ?? ""; }
            set { Settings.SetString("settings.seenUpdateBadges", value ?? ""); }
        }

        /// Settings complexity tier: false = 常规/精简视图 (default), true = 高级设置.
        public static bool AdvancedSettingsMode
        {
            get { return Settings.Get("settings.advancedMode", false); }
            set { Settings.Set("settings.advancedMode", value); }
        }

        /// Explicit user acceptance of the built-in official demo public relay terms & free-tier limits.
        public static bool AcceptedPublicRelayTerms
        {
            get { return Settings.Get("sync.acceptedPublicRelayTerms", false); }
            set { Settings.Set("sync.acceptedPublicRelayTerms", value); }
        }

        public static int UnreadUpdateBadgeCount
        {
            get { return SettingsCatalog.UnreadEntries(SeenUpdateBadges, null).Count; }
        }

        public static bool HasUnreadUpdateBadges(int? tabIndex)
        {
            return SettingsCatalog.HasUnread(SeenUpdateBadges, tabIndex);
        }

        public static bool IsUpdateBadgeUnread(string badgeId)
        {
            return SettingsCatalog.IsUnread(badgeId, SeenUpdateBadges);
        }

        public static void MarkUpdateBadgeSeen(string badgeId)
        {
            SeenUpdateBadges = SettingsCatalog.MarkSeen(SeenUpdateBadges, badgeId);
        }

        public static void MarkTabBadgesSeen(int tabIndex)
        {
            SeenUpdateBadges = SettingsCatalog.MarkTabSeen(SeenUpdateBadges, tabIndex);
        }

        /// Falbe audit #6: loadFavicons default off.
        public static bool LoadFavicons
        {
            get { return Settings.Get("ui.loadFavicons", false); }
            set { Settings.Set("ui.loadFavicons", value); }
        }

        /// Strip Markdown formatting by default when clicking a Markdown card.
        public static bool StripMarkdownByDefault
        {
            get { return Settings.Get("copy.stripMarkdownDefault", false); }
            set { Settings.Set("copy.stripMarkdownDefault", value); }
        }

        /// Windows WDA_EXCLUDEFROMCAPTURE screen-share hiding. Default off so remote desktop tools
        /// (UU Remote / ToDesk / Parsec / RustDesk) remain usable; 1-click toggle in tray & Settings for meetings.
        public static bool ExcludeFromCapture
        {
            get { return Settings.Get("privacy.excludeFromCapture", false); }
            set { Settings.Set("privacy.excludeFromCapture", value); }
        }

        /// Process names excluded from clipboard recording ("不记录这些 App").
        public static string ExcludedAppsRaw
        {
            get { return Settings.GetString(ExcludedAppMatcher.SettingsKey) ?? ""; }
            set { Settings.SetString(ExcludedAppMatcher.SettingsKey, value ?? ""); }
        }

        public static List<string> ExcludedApps
        {
            get { return ExcludedAppMatcher.ParseList(ExcludedAppsRaw); }
            set { ExcludedAppsRaw = ExcludedAppMatcher.SerializeList(value); }
        }

        public static bool IsProcessExcluded(string processName)
        {
            return ExcludedAppMatcher.IsExcluded(processName, ExcludedAppsRaw);
        }
    }

    /// Singleton host for Windows HTTP Range resumable + silent background auto-updater.
    static class AppUpdaterHost
    {
        static readonly string cacheRoot = Path.Combine(
            Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),
            "PolaClip", "UpdateCache");

        public static readonly AppUpdaterEngine Shared = CreateEngine();

        static AppUpdaterEngine CreateEngine()
        {
            int buildNum;
            if (!int.TryParse(AppVersionInfo.Build, NumberStyles.Integer, CultureInfo.InvariantCulture, out buildNum))
                buildNum = 1;
            return new AppUpdaterEngine(new AppSettingsStore(), cacheRoot, AppVersionInfo.Version, buildNum);
        }

        public static bool TryInstallAndRelaunch(out string error)
        {
            error = "";
            if (!Shared.IsReadyToInstall || !File.Exists(Shared.ReadyFilePath))
            {
                error = "安装包未就绪或已失效，请重新下载。";
                return false;
            }
            try
            {
                string currentExe = System.Reflection.Assembly.GetEntryAssembly().Location;
                int pid = System.Diagnostics.Process.GetCurrentProcess().Id;
                string script = AppUpdaterEngine.BuildSwapScript(currentExe, Shared.ReadyFilePath, pid);
                string encoded = Convert.ToBase64String(System.Text.Encoding.Unicode.GetBytes(script));
                Shared.MarkInstalling();
                var psi = new System.Diagnostics.ProcessStartInfo
                {
                    FileName = "powershell.exe",
                    Arguments = "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -EncodedCommand " + encoded,
                    UseShellExecute = false,
                    CreateNoWindow = true
                };
                System.Diagnostics.Process.Start(psi);
                var app = Application.Current;
                if (app != null) app.Dispatcher.BeginInvoke(new Action(delegate { app.Shutdown(); }));
                return true;
            }
            catch (Exception ex)
            {
                error = "启动自动更新失败：" + ex.Message;
                return false;
            }
        }
    }

    /// Falbe audit #2 & #3: privacy-hardened clipboard writes that exclude Win+V history,
    /// Microsoft Cloud Clipboard, and third-party clipboard monitors, with optional auto-burn.
    static class SecureClipboard
    {
        static DispatcherTimer burnTimer;
        static string pendingBurnText;

        static void AttachPrivacyFlags(DataObject data)
        {
            foreach (var kv in ClipboardPrivacy.ExclusionFormats())
                data.SetData(kv.Key, new MemoryStream(kv.Value));
        }

        /// Writes text to clipboard. If concealed=true, attaches all three Windows exclusion formats.
        /// If burnSeconds > 0, clears the clipboard after burnSeconds if unchanged.
        public static bool WriteText(string text, bool concealed, int burnSeconds)
        {
            ClipboardWatcher.IgnoreNext();
            try
            {
                if (concealed)
                {
                    var data = new DataObject();
                    data.SetText(text ?? "", TextDataFormat.UnicodeText);
                    AttachPrivacyFlags(data);
                    Clipboard.SetDataObject(data, true);
                }
                else
                {
                    Clipboard.SetText(text ?? "");
                }
                if (burnSeconds > 0 && !string.IsNullOrEmpty(text))
                    ScheduleBurn(text, burnSeconds);
                return true;
            }
            catch (Exception ex)
            {
                Trace.Write("clipboard text write failed: " + ex.Message);
                return false;
            }
        }

        public static bool WriteFileDropList(System.Collections.Specialized.StringCollection files)
        {
            if (files == null || files.Count == 0) return false;
            ClipboardWatcher.IgnoreNext();
            try
            {
                var data = new DataObject();
                data.SetFileDropList(files);
                Clipboard.SetDataObject(data, true);
                return true;
            }
            catch (Exception ex)
            {
                Trace.Write("clipboard file drop write failed: " + ex.Message);
                return false;
            }
        }

        public static bool WriteImage(byte[] png, bool concealed)
        {
            if (png == null || png.Length == 0) return false;
            ClipboardWatcher.IgnoreNext();
            try
            {
                var bi = new BitmapImage();
                bi.BeginInit();
                bi.CacheOption = BitmapCacheOption.OnLoad;
                bi.StreamSource = new MemoryStream(png);
                bi.EndInit();
                bi.Freeze();
                if (concealed)
                {
                    var data = new DataObject();
                    data.SetImage(bi);
                    AttachPrivacyFlags(data);
                    Clipboard.SetDataObject(data, true);
                }
                else
                {
                    Clipboard.SetImage(bi);
                }
                return true;
            }
            catch (Exception ex)
            {
                Trace.Write("clipboard image write failed: " + ex.Message);
                return false;
            }
        }

        static void ScheduleBurn(string secretText, int seconds)
        {
            var app = Application.Current;
            if (app == null) return;
            app.Dispatcher.BeginInvoke(new Action(delegate
            {
                if (burnTimer != null) burnTimer.Stop();
                pendingBurnText = secretText;
                burnTimer = new DispatcherTimer { Interval = TimeSpan.FromSeconds(seconds) };
                burnTimer.Tick += delegate
                {
                    burnTimer.Stop();
                    string expected = pendingBurnText;
                    pendingBurnText = null;
                    if (string.IsNullOrEmpty(expected)) return;
                    try
                    {
                        if (Clipboard.ContainsText() && Clipboard.GetText() == expected)
                        {
                            ClipboardWatcher.IgnoreNext();
                            Clipboard.Clear();
                        }
                    }
                    catch (Exception) { }
                };
                burnTimer.Start();
            }));
        }
    }

    static class SyncTemp
    {
        static readonly string localRoot = Path.Combine(
            Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "PolaClip");
        public static readonly TempStore Store = new TempStore(
            Path.Combine(localRoot, "SyncTemp"), 24, CacheHealthManager.MaxCacheBytes,
            Path.Combine(localRoot, "cache"), Path.Combine(Path.GetTempPath(), "PolaClip"));
    }

    static class Sounds
    {
        static byte[] tink, pop, rustle, leica, polaroid, pen, stamp;

        public static void Tink() { Play(ref tink, 0, false); }
        public static void Pop() { Play(ref pop, 1, false); }
        public static void Rustle() { Play(ref rustle, 2, false); }

        public static void PlayShutter() { PlayShutterInternal(false); }
        public static void PreviewShutter() { PlayShutterInternal(true); }
        public static void PlayCopy() { PlayCopyInternal(false); }
        public static void PreviewCopy() { PlayCopyInternal(true); }

        static void PlayShutterInternal(bool force)
        {
            switch (Settings.ShutterSound)
            {
                case ShutterSoundStyle.Leica: Play(ref leica, 3, force); break;
                case ShutterSoundStyle.Polaroid: Play(ref polaroid, 4, force); break;
                case ShutterSoundStyle.Classic: Play(ref tink, 0, force); break;
                default: break;
            }
        }

        static void PlayCopyInternal(bool force)
        {
            switch (Settings.CopySound)
            {
                case CopySoundStyle.Pen: Play(ref pen, 5, force); break;
                case CopySoundStyle.Stamp: Play(ref stamp, 6, force); break;
                case CopySoundStyle.Classic: Play(ref tink, 0, force); break;
                default: break;
            }
        }

        static void Play(ref byte[] cache, int kind, bool force)
        {
            try
            {
                if (!force)
                {
                    if (!Settings.Get("sound", true)) return;
                    if (Privacy.Mode == SyncFeedbackMode.Silent) return;
                }
                if (cache == null) cache = Make(kind);
                new SoundPlayer(new MemoryStream(cache)).Play();
            }
            catch (Exception) { }
        }

        static byte[] Make(int kind)
        {
            const int rate = 44100;
            double seconds = kind == 0 ? 0.12 : kind == 1 ? 0.08 : kind == 2 ? 0.18 :
                kind == 3 ? 0.058 : kind == 4 ? 0.135 : kind == 5 ? 0.082 : 0.068;
            int n = (int)(rate * seconds);
            var samples = new short[n];
            var rnd = new Random(17 + kind * 37);
            double phase = 0, lp1 = 0, lp2 = 0, prev = 0;
            for (int i = 0; i < n; i++)
            {
                double t = (double)i / rate, v;
                if (kind == 0)
                {
                    // Restrained classic tick (softened so it never startles)
                    double env = Math.Exp(-t * 42);
                    v = 0.14 * env * (Math.Sin(2 * Math.PI * 1320 * t) * 0.72 + Math.Sin(2 * Math.PI * 2640 * t) * 0.28);
                }
                else if (kind == 1)
                {
                    double f = 360 - 1800 * t;
                    phase += 2 * Math.PI * Math.Max(90, f) / rate;
                    double env = Math.Sin(Math.PI * Math.Min(1, t / seconds)) * Math.Exp(-t * 24);
                    v = 0.14 * env * Math.Sin(phase);
                }
                else if (kind == 2)
                {
                    lp1 += (rnd.NextDouble() * 2 - 1 - lp1) * 0.18;
                    double env = Math.Sin(Math.PI * Math.Min(1, t / seconds));
                    v = 0.11 * env * lp1;
                }
                else if (kind == 3)
                {
                    // Leica M cloth focal-plane shutter: dry, understated, low-mid "thk" (zero shrill high sine!)
                    double white = rnd.NextDouble() * 2 - 1;
                    lp1 += (white - lp1) * 0.16;     // warm ~700 Hz body
                    lp2 += (lp1 - lp2) * 0.12;       // deeper ~360 Hz damped cavity
                    double band = lp1 - lp2 * 0.45;
                    double bodyFreq = 510 - 240 * Math.Min(1, t / 0.025);
                    phase += 2 * Math.PI * bodyFreq / rate;
                    double c1 = Math.Exp(-t * 155) * (0.58 * band + 0.42 * Math.Sin(phase));
                    double t2 = t - 0.024;
                    double c2 = t2 >= 0 ? Math.Exp(-t2 * 180) * (0.28 * band) : 0;
                    v = 0.16 * (c1 + c2);
                }
                else if (kind == 4)
                {
                    // Polaroid velvet film-glide: only the gentle middle 135ms air/paper slide, zero harsh motor buzz
                    double white = rnd.NextDouble() * 2 - 1;
                    lp1 += (white - lp1) * 0.14;
                    lp2 += (lp1 - lp2) * 0.08;
                    double silk = lp1 - lp2 * 0.55;
                    double u = Math.Min(1.0, t / seconds);
                    double env = Math.Sin(Math.PI * u);
                    env = env * env; // smooth Hanning bell
                    double microClick = Math.Exp(-t * 190) * 0.18 * lp2;
                    v = 0.14 * (env * silk * 1.45 + microClick);
                }
                else if (kind == 5)
                {
                    // Subtle pencil/cotton-paper brush: very light, warm & non-intrusive
                    double white = rnd.NextDouble() * 2 - 1;
                    double hp = white - prev * 0.55; prev = white;
                    lp1 += (hp - lp1) * 0.18;
                    lp2 += (lp1 - lp2) * 0.14;
                    double u = Math.Min(1.0, t / seconds);
                    double env = Math.Sin(Math.PI * u);
                    env = env * env;
                    v = 0.105 * env * lp2 * 1.8;
                }
                else
                {
                    // Soft felt-pad rubber stamp thump
                    double f = 145 - 65 * Math.Min(1, t / seconds);
                    phase += 2 * Math.PI * f / rate;
                    double env = Math.Exp(-t * 62);
                    double white = rnd.NextDouble() * 2 - 1;
                    lp1 += (white - lp1) * 0.15;
                    double pad = Math.Exp(-t * 150) * lp1 * 0.25;
                    v = 0.15 * (env * Math.Sin(phase) + pad);
                }
                samples[i] = (short)(Math.Max(-1, Math.Min(1, v)) * short.MaxValue);
            }
            var ms = new MemoryStream();
            var w = new BinaryWriter(ms);
            w.Write(new[] { 'R', 'I', 'F', 'F' }); w.Write(36 + n * 2);
            w.Write(new[] { 'W', 'A', 'V', 'E', 'f', 'm', 't', ' ' });
            w.Write(16); w.Write((short)1); w.Write((short)1); w.Write(rate); w.Write(rate * 2);
            w.Write((short)2); w.Write((short)16);
            w.Write(new[] { 'd', 'a', 't', 'a' }); w.Write(n * 2);
            foreach (var s in samples) w.Write(s);
            return ms.ToArray();
        }
    }

    class Spring
    {
        public double Value, Velocity, Target;
        double k, c;

        public Spring(double response, double damping, double value)
        {
            SetResponse(response, damping);
            Value = Target = value;
        }

        public void SetResponse(double response, double damping)
        {
            k = Math.Pow(2 * Math.PI / response, 2);
            c = 4 * Math.PI * damping / response;
        }

        public void SetStiffness(double stiffness, double damping)
        {
            k = stiffness;
            c = damping;
        }

        public void Step(double dt)
        {
            int steps = Math.Max(1, (int)Math.Ceiling(dt / (1.0 / 240)));
            double h = dt / steps;
            for (int i = 0; i < steps; i++)
            {
                double a = -k * (Value - Target) - c * Velocity;
                Velocity += a * h;
                Value += Velocity * h;
            }
        }

        public bool Settled
        {
            get { return Math.Abs(Value - Target) < 0.001 && Math.Abs(Velocity) < 0.001; }
        }
    }

    static class Ease
    {
        public static double InOutCubic(double x)
        {
            return x < 0.5 ? 4 * x * x * x : 1 - Math.Pow(-2 * x + 2, 3) / 2;
        }

        public static double Smooth(double x, double a, double b)
        {
            double t = Math.Max(0, Math.Min(1, (x - a) / (b - a)));
            return t * t * (3 - 2 * t);
        }

        public static double OutQuad(double x) { return 1 - (1 - x) * (1 - x); }
    }
}
