using System;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.Media;
using Microsoft.Win32;

namespace PolaClip
{
    /// Tiny three-language helper. The app has a handful of strings, so a
    /// resource file setup would be more ceremony than content.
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

    /// Set POLACLIP_TRACE=1, or create trace.on in %APPDATA%\PolaClip, to log gestures to trace.log there.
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

    /// Settings live in a plain key=value file under %APPDATA%\PolaClip (never shared with Clipline).
    static class Settings
    {
        public static readonly string Dir = Path.Combine(
            Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData), "PolaClip");
        static readonly string file = Path.Combine(Dir, "settings.ini");
        static readonly object ioLock = new object();
        static Dictionary<string, string> values;

        static Dictionary<string, string> ValuesLocked
        {
            get
            {
                if (values != null) return values;
                values = new Dictionary<string, string>();
                try
                {
                    if (File.Exists(file))
                        foreach (var line in File.ReadAllLines(file))
                        {
                            int i = line.IndexOf('=');
                            if (i > 0) values[line.Substring(0, i)] = line.Substring(i + 1);
                        }
                }
                catch (IOException) { }
                return values;
            }
        }

        public static bool Get(string key)
        {
            lock (ioLock)
            {
                string v;
                return ValuesLocked.TryGetValue(key, out v) && v == "1";
            }
        }

        /// A boolean that defaults to <paramref name="def"/> until it is ever set.
        public static bool Get(string key, bool def)
        {
            string v = GetString(key);
            return v == null ? def : v == "1";
        }

        public static double GetDouble(string key, double def)
        {
            double d;
            string v = GetString(key);
            return v != null && double.TryParse(v, System.Globalization.NumberStyles.Float,
                CultureInfo.InvariantCulture, out d) ? d : def;
        }

        public static void SetDouble(string key, double value)
        {
            SetString(key, value.ToString("0.###", CultureInfo.InvariantCulture));
        }

        public static void Set(string key, bool on)
        {
            SetString(key, on ? "1" : "0");
        }

        /// A text setting, or null when it was never set.
        public static string GetString(string key)
        {
            lock (ioLock)
            {
                string v;
                return ValuesLocked.TryGetValue(key, out v) ? v : null;
            }
        }

        public static void SetString(string key, string value)
        {
            // One value per line: a stray line break would corrupt the file (and could smuggle in other keys).
            value = (value ?? "").Replace("\r", " ").Replace("\n", " ");
            lock (ioLock)
            {
                ValuesLocked[key] = value;
                try
                {
                    Directory.CreateDirectory(Dir);
                    var lines = new List<string>();
                    foreach (var kv in ValuesLocked) lines.Add(kv.Key + "=" + kv.Value);
                    // Write-then-swap under the lock: a crash never leaves a half-written settings file.
                    string tmp = file + ".tmp";
                    File.WriteAllLines(tmp, lines);
                    if (File.Exists(file)) File.Replace(tmp, file, null);
                    else File.Move(tmp, file);
                }
                catch (IOException) { }
                catch (UnauthorizedAccessException) { }
            }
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

    /// Discreet-feedback privacy settings (DESIGN_SPEC §5): three tiers + whether OTP digits may appear in the toast.
    static class Privacy
    {
        public static SyncFeedbackMode Mode
        {
            get { return Feedback.ParseMode(Settings.GetString("privacy.feedbackMode")); }
            set { Settings.SetString("privacy.feedbackMode", Feedback.ModeKey(value)); }
        }

        /// 提示胶囊中显示明文验证码 — off unless the user turns it on.
        public static bool ShowPlaintextOtpInToast
        {
            get { return Settings.Get("privacy.showPlaintextOtpInToast", false); }
            set { Settings.Set("privacy.showPlaintextOtpInToast", value); }
        }
    }

    /// Remote / dragged images that must exist as real files (outbound drag as FileDrop). Lives under the
    /// machine-local app data (never roaming), bounded to 24 files / 96 MiB, wiped on startup and exit.
    static class SyncTemp
    {
        public static readonly TempStore Store = new TempStore(
            Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "PolaClip", "SyncTemp"),
            24, 96L * 1024 * 1024);
    }

    /// The three small sounds, synthesized once in memory: a light tink when
    /// a print develops, a soft pop when the drawer opens, and a paper rustle. No files to ship, no volume surprises.
    static class Sounds
    {
        static byte[] tink, pop, rustle;

        public static void Tink() { Play(ref tink, 0); }
        public static void Pop() { Play(ref pop, 1); }
        public static void Rustle() { Play(ref rustle, 2); }

        static void Play(ref byte[] cache, int kind)
        {
            try
            {
                if (!Settings.Get("sound", true)) return;
                if (cache == null) cache = Make(kind);
                new SoundPlayer(new MemoryStream(cache)).Play();
            }
            catch (Exception) { }
        }

        static byte[] Make(int kind)
        {
            const int rate = 44100;
            double seconds = kind == 0 ? 0.18 : kind == 1 ? 0.09 : 0.28;
            int n = (int)(rate * seconds);
            var samples = new short[n];
            var rnd = new Random(7);
            double phase = 0, low = 0;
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
                else
                {
                    low += (rnd.NextDouble() * 2 - 1 - low) * 0.35;
                    double env = Math.Sin(Math.PI * t / seconds) * (0.6 + 0.4 * Math.Sin(t * 90));
                    v = 0.22 * env * low;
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

    /// A damped spring, integrated by hand every frame. The Mac version gets
    /// these from SwiftUI; here each value that moves owns one.
    class Spring
    {
        public double Value, Velocity, Target;
        double k, c;

        /// SwiftUI's spring(response:dampingFraction:).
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

        /// SwiftUI's interpolatingSpring(stiffness:damping:), unit mass.
        public void SetStiffness(double stiffness, double damping)
        {
            k = stiffness;
            c = damping;
        }

        public void Step(double dt)
        {
            // Small sub-steps keep stiff springs stable at any frame rate.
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
