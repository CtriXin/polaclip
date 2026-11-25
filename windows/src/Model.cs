using System;
using System.Collections.Generic;
using System.Text.RegularExpressions;
using Forms = System.Windows.Forms;

namespace PolaClip
{
    enum ClipKind { Text, Image }

    /// One "photo" in the drawer. Held in memory only: PolaClip never writes clip history to disk.
    sealed class ClipItem
    {
        static long counter;
        public readonly long Id = System.Threading.Interlocked.Increment(ref counter);
        public ClipKind Kind;
        public string Text = "";
        public byte[] Png;
        /// Where it came from. "" device id = this PC.
        public string Device = "";
        public string DeviceId = "";
        public string Platform = "";
        public bool IsLocal;
        public DateTime At = DateTime.Now;
        public bool Secret;
        /// File name of this image inside <see cref="SyncTemp"/> (used when it is dragged out as a file).
        public string TempName { get { return "pc-" + Id + ".png"; } }
        public bool IsLink
        {
            get
            {
                if (Kind != ClipKind.Text || Secret || string.IsNullOrEmpty(Text)) return false;
                string t = Text.Trim();
                return (t.StartsWith("http://", StringComparison.OrdinalIgnoreCase) || t.StartsWith("https://", StringComparison.OrdinalIgnoreCase))
                       && t.IndexOfAny(new[] { ' ', '\n', '\r', '\t' }) < 0;
            }
        }
        /// The key device ports filter by (id, falling back to name).
        public string DeviceKey { get { return string.IsNullOrEmpty(DeviceId) ? Device : DeviceId; } }
    }

    /// Per-platform color coding of the film sprocket strip: Mac silver, Win teal, iPhone white, Fold / Android purple.
    static class DeviceStyle
    {
        public static string Kind(string platform, string name)
        {
            string p = (platform ?? "").ToLowerInvariant();
            if (p.Contains("mac") || p.Contains("darwin")) return "mac";
            if (p.Contains("win")) return "win";
            if (p.Contains("ios") || p.Contains("iphone") || p.Contains("ipad")) return "ios";
            if (p.Contains("android")) return "android";
            return "other";
        }

        public static System.Windows.Media.Color Strip(string platform, string name)
        {
            switch (Kind(platform, name))
            {
                case "mac": return System.Windows.Media.Color.FromRgb(0xB8, 0xBE, 0xC6);
                case "win": return System.Windows.Media.Color.FromRgb(0x22, 0xB8, 0xB0);
                case "ios": return System.Windows.Media.Color.FromRgb(0xFF, 0xFF, 0xFF);
                case "android": return System.Windows.Media.Color.FromRgb(0x8B, 0x5C, 0xF6);
                default: return System.Windows.Media.Color.FromRgb(0x9A, 0x94, 0x86);
            }
        }

        public static string Glyph(string platform, string name)
        {
            switch (Kind(platform, name))
            {
                case "mac": return "💻";                  // laptop
                case "win": return "🖥";                  // desktop
                case "ios": return "📱";                  // phone
                case "android":
                    return (name ?? "").ToLowerInvariant().Contains("fold") ? "📖" : "📱";
                default: return "●";
            }
        }
    }

    /// Heuristic: does this clip look like a password / API key / token? Those are shown masked ("CONFIDENTIAL").
    static class SecretDetector
    {
        static readonly Regex Known = new Regex(
            @"(-----BEGIN [A-Z ]*PRIVATE KEY-----|\bAKIA[0-9A-Z]{16}\b|\bgh[pousr]_[A-Za-z0-9]{30,}\b|" +
            @"\bsk-[A-Za-z0-9_-]{16,}|\bxox[abprs]-[A-Za-z0-9-]{10,}|\beyJ[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{8,}|" +
            @"bearer\s+[A-Za-z0-9._~+/=-]{16,}|" +
            @"(password|passwd|pwd|secret|token|api[_-]?key|密码|口令|密钥)\s*[:=：]\s*\S{4,})",
            RegexOptions.IgnoreCase | RegexOptions.Singleline | RegexOptions.CultureInvariant);

        public static bool LooksSecret(string text)
        {
            if (string.IsNullOrEmpty(text)) return false;
            string s = text.Trim();
            if (s.Length == 0 || s.Length > 4096) return false;
            if (Known.IsMatch(s)) return true;
            // one long opaque token: no spaces/newlines/slashes, mixed letters and digits
            if (s.Length >= 20 && s.Length <= 256 && s.IndexOf(' ') < 0 && s.IndexOf('\n') < 0 && s.IndexOf('/') < 0)
            {
                bool d = false, l = false;
                foreach (char c in s)
                {
                    if (c >= '0' && c <= '9') d = true;
                    else if (char.IsLetter(c)) l = true;
                }
                return d && l;
            }
            return false;
        }
    }

    enum EdgeSide { Left, Right }

    /// One live trigger strip on one screen edge, in device pixels.
    sealed class EdgeZone
    {
        public Forms.Screen Screen;
        public EdgeSide Side;
        /// The area that reacts to the pointer (wider than what is drawn).
        public System.Drawing.Rectangle Hit;
        /// The thin line that is drawn (hugs the screen edge).
        public System.Drawing.Rectangle Visual;
        public double Scale = 1;
    }

    /// The edge trigger handle settings (all four sliders live here) and the geometry they produce.
    sealed class EdgeConfig
    {
        /// "left" | "right" | "both"
        public string Side = "left";
        /// Vertical position of the strip's center, percent of screen height (default 50 → strip spans 25%–75%).
        public double CenterPct = 50;
        /// Strip length, percent of screen height.
        public double LengthPct = 50;
        /// Effective hit width in dip (the drawn line stays 6 dip).
        public double HitWidthDip = 16;
        /// Downward travel needed to open, in dip (default 56).
        public double TriggerDip = 56;
        /// Edges where another screen sits right next to this one are off by default (no accidental cross-screen triggers).
        public bool InnerEdges = false;

        public const double VisualDip = 6;

        public static EdgeConfig Load()
        {
            var c = new EdgeConfig();
            c.Side = Settings.GetString("edge.side") ?? "left";
            if (c.Side != "right" && c.Side != "both") c.Side = "left";
            c.CenterPct = Clamp(Settings.GetDouble("edge.centerPct", 50), 10, 90);
            c.LengthPct = Clamp(Settings.GetDouble("edge.lengthPct", 50), 10, 100);
            c.HitWidthDip = Clamp(Settings.GetDouble("edge.hitWidth", 16), 6, 40);
            c.TriggerDip = Clamp(Settings.GetDouble("edge.triggerDip", 56), 30, 140);
            c.InnerEdges = Settings.Get("edge.inner", false);
            return c;
        }

        public void Save()
        {
            Settings.SetString("edge.side", Side);
            Settings.SetDouble("edge.centerPct", CenterPct);
            Settings.SetDouble("edge.lengthPct", LengthPct);
            Settings.SetDouble("edge.hitWidth", HitWidthDip);
            Settings.SetDouble("edge.triggerDip", TriggerDip);
            Settings.Set("edge.inner", InnerEdges);
        }

        public void ResetDefaults()
        {
            Side = "left"; CenterPct = 50; LengthPct = 50; HitWidthDip = 16; TriggerDip = 56; InnerEdges = false;
        }

        public static double Clamp(double v, double lo, double hi) { return Math.Max(lo, Math.Min(hi, v)); }

        /// The strip's vertical extent as a fraction pair (top, bottom) of the screen height, kept inside the screen.
        public void Span(out double top, out double bottom)
        {
            double len = Clamp(LengthPct, 10, 100) / 100.0;
            double c = Clamp(CenterPct, 0, 100) / 100.0;
            top = c - len / 2;
            bottom = c + len / 2;
            if (top < 0) { bottom -= top; top = 0; }
            if (bottom > 1) { top -= bottom - 1; bottom = 1; }
            top = Math.Max(0, top);
        }

        public List<EdgeZone> Zones()
        {
            var list = new List<EdgeZone>();
            var screens = Forms.Screen.AllScreens;
            foreach (var s in screens)
            {
                double scale = Screens.ScaleOf(s);
                foreach (EdgeSide side in new[] { EdgeSide.Left, EdgeSide.Right })
                {
                    if (side == EdgeSide.Left && Side == "right") continue;
                    if (side == EdgeSide.Right && Side == "left") continue;
                    if (!InnerEdges && HasNeighbor(s, side, screens)) continue;
                    list.Add(MakeZone(s, side, scale));
                }
            }
            return list;
        }

        public EdgeZone MakeZone(Forms.Screen s, EdgeSide side, double scale)
        {
            double t, b;
            Span(out t, out b);
            var bd = s.Bounds;
            int y0 = bd.Top + (int)Math.Round(bd.Height * t);
            int y1 = bd.Top + (int)Math.Round(bd.Height * b);
            int hitW = (int)Math.Round(HitWidthDip * scale);
            int visW = (int)Math.Round(VisualDip * scale);
            var z = new EdgeZone { Screen = s, Side = side, Scale = scale };
            if (side == EdgeSide.Left)
            {
                z.Hit = new System.Drawing.Rectangle(bd.Left, y0, hitW, y1 - y0);
                z.Visual = new System.Drawing.Rectangle(bd.Left, y0, visW, y1 - y0);
            }
            else
            {
                z.Hit = new System.Drawing.Rectangle(bd.Right - hitW, y0, hitW, y1 - y0);
                z.Visual = new System.Drawing.Rectangle(bd.Right - visW, y0, visW, y1 - y0);
            }
            return z;
        }

        static bool HasNeighbor(Forms.Screen s, EdgeSide side, Forms.Screen[] all)
        {
            var b = s.Bounds;
            foreach (var o in all)
            {
                if (o.Equals(s)) continue;
                var ob = o.Bounds;
                bool overlapY = ob.Top < b.Bottom && ob.Bottom > b.Top;
                if (!overlapY) continue;
                if (side == EdgeSide.Left && Math.Abs(ob.Right - b.Left) <= 2) return true;
                if (side == EdgeSide.Right && Math.Abs(ob.Left - b.Right) <= 2) return true;
            }
            return false;
        }
    }
}
