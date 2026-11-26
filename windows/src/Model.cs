using System;
using System.Collections.Generic;
using System.Text.RegularExpressions;
using Forms = System.Windows.Forms;

namespace PolaClip
{
    static class AppVersionInfo
    {
        public const string AppName = "PolaClip";
        public const string Version = "1.0.0";
        public const string Build = "7";
        public const string BundleId = "io.github.ctrixin.polaclip";
        public const string Protocol = "Protocol v3 · 端到端加密";
        public static string VersionDisplay { get { return "v" + Version + " (Build " + Build + ")"; } }
        public static string AboutCopyText { get { return AppName + " " + VersionDisplay + " · Protocol v3 E2EE · Windows · " + BundleId; } }
    }

    enum ClipKind { Text, Image }

    enum PlacementMode { Top, Left, Right, Both }

    enum SideTriggerMode { Hover, Zipper }

    enum TrayCardSize { Small, Medium, Large }

    enum GlowScreenScope { Pointer, All }

    /// One "photo" in the drawer (in-memory recent clip OR a persistent Pinboard item).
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
        public string SourceApp = "";
        public bool IsLocal;
        public DateTime At = DateTime.Now;
        public bool Secret;

        // Pinboard fields (empty when in "最近")
        public string PinnedId = "";
        public string Title = "";
        public string PinGroup = "";
        public string PinColorHex = "";

        public bool IsPinnedEntry { get { return !string.IsNullOrEmpty(PinnedId); } }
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

        public bool LooksMarkdown
        {
            get { return Kind == ClipKind.Text && !Secret && !IsLink && MarkdownStripper.LooksLikeMarkdown(Text); }
        }

        public string DeviceKey { get { return string.IsNullOrEmpty(DeviceId) ? Device : DeviceId; } }
    }

    /// Per-platform color coding: Mac silver, Win teal, iPhone warm-gray/white, Android purple.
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
                case "mac": return System.Windows.Media.Color.FromRgb(0x94, 0xA3, 0xB8);
                case "win": return System.Windows.Media.Color.FromRgb(0x22, 0xB8, 0xB0);
                case "ios": return System.Windows.Media.Color.FromRgb(0x64, 0x74, 0x8B);
                case "android": return System.Windows.Media.Color.FromRgb(0x8B, 0x5C, 0xF6);
                default: return System.Windows.Media.Color.FromRgb(0x9A, 0x94, 0x86);
            }
        }

        public static string Glyph(string platform, string name)
        {
            switch (Kind(platform, name))
            {
                case "mac": return "💻";
                case "win": return "🖥";
                case "ios": return "📱";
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

    enum EdgeSide { Top, Left, Right }

    /// One live trigger strip on one screen edge (top-center or left/right), in device pixels.
    sealed class EdgeZone
    {
        public Forms.Screen Screen;
        public EdgeSide Side;
        public System.Drawing.Rectangle Hit;
        public System.Drawing.Rectangle Visual;
        public double Scale = 1;
        public double GlowBarWidthDip = 148;
        public double GlowLineWidthDip = 3.2;
    }

    /// Trigger placement & geometry settings: Top-center (default) or Left / Right / Both edges.
    sealed class EdgeConfig
    {
        /// "top" (default) | "left" | "right" | "both"
        public PlacementMode Placement = PlacementMode.Top;
        /// Side trigger behavior when Placement != Top: Hover (default) or Zipper pull-down.
        public SideTriggerMode SideMode = SideTriggerMode.Hover;

        // Top-center trigger parameters
        public double TopCenterPct = 50;   // 25..75 (% screen width)
        public double TopWidthPct = 28;    // 15..60 (% screen width)
        public double DwellMs = 160;       // 50..600 ms (shared by top dwell & side hover)
        public double TopHitHeightDip = 8; // hit depth at top edge

        // Side trigger parameters
        public double CenterPct = 50;      // 10..90 (% screen height)
        public double LengthPct = 50;      // 10..100 (% screen height)
        public double HitWidthDip = 16;    // 6..40 dip
        public double TriggerDip = 56;     // 30..140 dip (zipper pull distance)
        public bool InnerEdges = false;

        // Tray geometry & top glow bar appearance
        public TrayCardSize CardSize = TrayCardSize.Medium;
        public double TrayWidthPct = 68;     // 40..90 (% screen width)
        public double GlowBarWidthDip = 148; // 80..360 dip
        public double GlowLineWidthDip = 3.2; // 1.5..6.0 dip

        public const double VisualDip = 6;
        public const double TopVisualHeightDip = 4;

        public string Side
        {
            get
            {
                switch (Placement)
                {
                    case PlacementMode.Right: return "right";
                    case PlacementMode.Both: return "both";
                    case PlacementMode.Left: return "left";
                    default: return "top";
                }
            }
        }

        public static EdgeConfig Load()
        {
            var c = new EdgeConfig();
            string pl = Settings.GetString("trigger.placement");
            if (string.IsNullOrEmpty(pl))
            {
                // Fresh default is always Top-center floating Polaroid tray
                c.Placement = PlacementMode.Top;
            }
            else
            {
                switch (pl.Trim().ToLowerInvariant())
                {
                    case "left": c.Placement = PlacementMode.Left; break;
                    case "right": c.Placement = PlacementMode.Right; break;
                    case "both": c.Placement = PlacementMode.Both; break;
                    default: c.Placement = PlacementMode.Top; break;
                }
            }
            string sm = (Settings.GetString("trigger.sideMode") ?? "hover").Trim().ToLowerInvariant();
            c.SideMode = sm == "zipper" ? SideTriggerMode.Zipper : SideTriggerMode.Hover;

            c.TopCenterPct = Clamp(Settings.GetDouble("trigger.topCenterPct", 50), 25, 75);
            c.TopWidthPct = Clamp(Settings.GetDouble("trigger.topWidthPct", 28), 15, 60);
            c.DwellMs = Clamp(Settings.GetDouble("trigger.dwellMs", 160), 50, 600);
            c.TopHitHeightDip = Clamp(Settings.GetDouble("trigger.topHitHeight", 8), 4, 18);

            c.CenterPct = Clamp(Settings.GetDouble("edge.centerPct", 50), 10, 90);
            c.LengthPct = Clamp(Settings.GetDouble("edge.lengthPct", 50), 10, 100);
            c.HitWidthDip = Clamp(Settings.GetDouble("edge.hitWidth", 16), 6, 40);
            c.TriggerDip = Clamp(Settings.GetDouble("edge.triggerDip", 56), 30, 140);
            c.InnerEdges = Settings.Get("edge.inner", false);

            string cs = (Settings.GetString("tray.cardSize") ?? "medium").Trim().ToLowerInvariant();
            c.CardSize = cs == "small" ? TrayCardSize.Small : (cs == "large" ? TrayCardSize.Large : TrayCardSize.Medium);
            c.TrayWidthPct = Clamp(Settings.GetDouble("tray.widthPct", 68), 40, 90);
            c.GlowBarWidthDip = Clamp(Settings.GetDouble("glow.barWidthDip", 148), 80, 360);
            c.GlowLineWidthDip = Clamp(Settings.GetDouble("glow.lineWidthDip", 3.2), 1.5, 6.0);
            return c;
        }

        public void Save()
        {
            Settings.SetString("trigger.placement", Side);
            Settings.SetString("trigger.sideMode", SideMode == SideTriggerMode.Zipper ? "zipper" : "hover");
            Settings.SetDouble("trigger.topCenterPct", TopCenterPct);
            Settings.SetDouble("trigger.topWidthPct", TopWidthPct);
            Settings.SetDouble("trigger.dwellMs", DwellMs);
            Settings.SetDouble("trigger.topHitHeight", TopHitHeightDip);

            Settings.SetDouble("edge.centerPct", CenterPct);
            Settings.SetDouble("edge.lengthPct", LengthPct);
            Settings.SetDouble("edge.hitWidth", HitWidthDip);
            Settings.SetDouble("edge.triggerDip", TriggerDip);
            Settings.Set("edge.inner", InnerEdges);

            Settings.SetString("tray.cardSize", CardSize == TrayCardSize.Small ? "small" : (CardSize == TrayCardSize.Large ? "large" : "medium"));
            Settings.SetDouble("tray.widthPct", TrayWidthPct);
            Settings.SetDouble("glow.barWidthDip", GlowBarWidthDip);
            Settings.SetDouble("glow.lineWidthDip", GlowLineWidthDip);
        }

        public void ResetDefaults()
        {
            Placement = PlacementMode.Top;
            SideMode = SideTriggerMode.Hover;
            TopCenterPct = 50; TopWidthPct = 28; DwellMs = 160; TopHitHeightDip = 8;
            CenterPct = 50; LengthPct = 50; HitWidthDip = 16; TriggerDip = 56; InnerEdges = false;
            CardSize = TrayCardSize.Medium; TrayWidthPct = 68; GlowBarWidthDip = 148; GlowLineWidthDip = 3.2;
        }

        public static double Clamp(double v, double lo, double hi) { return Math.Max(lo, Math.Min(hi, v)); }

        public void TopSpan(out double left, out double right)
        {
            double w = Clamp(TopWidthPct, 15, 60) / 100.0;
            double c = Clamp(TopCenterPct, 25, 75) / 100.0;
            left = c - w / 2.0;
            right = c + w / 2.0;
            if (left < 0) { right -= left; left = 0; }
            if (right > 1) { left -= right - 1; right = 1; }
            left = Math.Max(0, left);
        }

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
                if (Placement == PlacementMode.Top)
                {
                    list.Add(MakeZone(s, EdgeSide.Top, scale));
                    continue;
                }
                foreach (EdgeSide side in new[] { EdgeSide.Left, EdgeSide.Right })
                {
                    if (side == EdgeSide.Left && Placement == PlacementMode.Right) continue;
                    if (side == EdgeSide.Right && Placement == PlacementMode.Left) continue;
                    if (!InnerEdges && HasNeighbor(s, side, screens)) continue;
                    list.Add(MakeZone(s, side, scale));
                }
            }
            return list;
        }

        public EdgeZone MakeZone(Forms.Screen s, EdgeSide side, double scale)
        {
            var bd = s.Bounds;
            var z = new EdgeZone { Screen = s, Side = side, Scale = scale, GlowBarWidthDip = GlowBarWidthDip, GlowLineWidthDip = GlowLineWidthDip };
            if (side == EdgeSide.Top)
            {
                double l, r;
                TopSpan(out l, out r);
                int x0 = bd.Left + (int)Math.Round(bd.Width * l);
                int x1 = bd.Left + (int)Math.Round(bd.Width * r);
                int hitH = (int)Math.Round(TopHitHeightDip * scale);
                int visH = (int)Math.Round(TopVisualHeightDip * scale);
                z.Hit = new System.Drawing.Rectangle(x0, bd.Top, Math.Max(40, x1 - x0), Math.Max(4, hitH));
                z.Visual = new System.Drawing.Rectangle(x0, bd.Top, Math.Max(40, x1 - x0), Math.Max(3, visH));
                return z;
            }

            double t, b;
            Span(out t, out b);
            int y0 = bd.Top + (int)Math.Round(bd.Height * t);
            int y1 = bd.Top + (int)Math.Round(bd.Height * b);
            int hitW = (int)Math.Round(HitWidthDip * scale);
            int visW = (int)Math.Round(VisualDip * scale);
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
