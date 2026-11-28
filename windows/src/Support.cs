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
        public static readonly TempStore Store = new TempStore(
            Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "PolaClip", "SyncTemp"),
            24, 96L * 1024 * 1024);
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
            double seconds = kind == 0 ? 0.18 : kind == 1 ? 0.09 : kind == 2 ? 0.28 :
                kind == 3 ? 0.11 : kind == 4 ? 0.26 : kind == 5 ? 0.14 : 0.13;
            int n = (int)(rate * seconds);
            var samples = new short[n];
            var rnd = new Random(7 + kind * 31);
            double phase = 0, low = 0, prev = 0;
            for (int i = 0; i < n; i++)
            {
                double t = (double)i / rate, v;
                if (kind == 0)
                {
                    double env = Math.Exp(-t * 32);
                    v = 0.35 * env * (Math.Sin(2 * Math.PI * 1760 * t) * 0.7 + Math.Sin(2 * Math.PI * 3520 * t) * 0.3);
                }
                else if (kind == 1)
                {
                    double f = 420 - 2400 * t;
                    phase += 2 * Math.PI * f / rate;
                    double env = Math.Sin(Math.PI * Math.Min(1, t / seconds)) * Math.Exp(-t * 18);
                    v = 0.28 * env * Math.Sin(phase);
                }
                else if (kind == 2)
                {
                    low += (rnd.NextDouble() * 2 - 1 - low) * 0.35;
                    double env = Math.Sin(Math.PI * t / seconds) * (0.6 + 0.4 * Math.Sin(t * 90));
                    v = 0.22 * env * low;
                }
                else if (kind == 3)
                {
                    // Leica mechanical two-curtain shutter click
                    double white = rnd.NextDouble() * 2 - 1;
                    double hp = white - prev; prev = white;
                    double c1 = Math.Exp(-t * 115) * (0.65 * Math.Sin(2 * Math.PI * 2400 * t) + 0.45 * hp);
                    double t2 = Math.Max(0, t - 0.038);
                    double c2 = t >= 0.038 ? Math.Exp(-t2 * 95) * (0.55 * Math.Sin(2 * Math.PI * 1680 * t2) + 0.40 * hp) : 0;
                    v = 0.44 * (c1 + c2);
                }
                else if (kind == 4)
                {
                    // Polaroid shutter click + soft motor film ejection whir
                    double white = rnd.NextDouble() * 2 - 1;
                    low += (white - low) * 0.18;
                    double snap = Math.Exp(-t * 90) * Math.Sin(2 * Math.PI * 1250 * t) * 0.55;
                    double motorEnv = t > 0.03 ? Math.Sin(Math.PI * Math.Min(1, (t - 0.03) / (seconds - 0.03))) : 0;
                    double motor = motorEnv * (0.18 * Math.Sin(2 * Math.PI * (220 + 65 * t) * t) + 0.28 * low);
                    v = 0.45 * (snap + motor);
                }
                else if (kind == 5)
                {
                    // Light paper-pen stroke scratch
                    double white = rnd.NextDouble() * 2 - 1;
                    double hp = white - prev; prev = white;
                    low += (hp - low) * 0.42;
                    double env = Math.Sin(Math.PI * Math.Min(1, t / seconds)) * (0.7 + 0.3 * Math.Sin(2 * Math.PI * 38 * t));
                    v = 0.26 * env * low;
                }
                else
                {
                    // Crisp Polaroid rubber stamp thud
                    double env = Math.Exp(-t * 48);
                    double body = Math.Sin(2 * Math.PI * (190 - 90 * t) * t);
                    double tap = Math.Exp(-t * 140) * (rnd.NextDouble() * 2 - 1) * 0.35;
                    v = 0.46 * (env * body + tap);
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
