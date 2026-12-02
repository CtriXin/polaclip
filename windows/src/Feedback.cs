using System;
using System.Text;

namespace PolaClip
{
    enum AccentTheme { LeicaOrange, CobaltBlue, ForestFilm, AmberGold, BurgundyRed, GraphiteInk }
    enum PhotoPaperStyle { LeicaWhite, DarkroomFilm, VintagePolaroid, PastelDream }
    enum ShutterSoundStyle { Leica, Polaroid, Classic, None }
    enum CopySoundStyle { Pen, Stamp, Classic, None }
    enum ScreenshotAnimationStyle { DynamicIsland, GhostLens, Off }

    static partial class Feedback
    {
        public static AccentTheme ParseAccentTheme(string raw)
        {
            switch ((raw ?? "").Trim().ToLowerInvariant())
            {
                case "cobaltblue": return AccentTheme.CobaltBlue;
                case "forestfilm": return AccentTheme.ForestFilm;
                case "ambergold": return AccentTheme.AmberGold;
                case "burgundyred": return AccentTheme.BurgundyRed;
                case "graphiteink": return AccentTheme.GraphiteInk;
                default: return AccentTheme.LeicaOrange;
            }
        }

        public static string AccentKey(AccentTheme value)
        {
            switch (value)
            {
                case AccentTheme.CobaltBlue: return "cobaltBlue";
                case AccentTheme.ForestFilm: return "forestFilm";
                case AccentTheme.AmberGold: return "amberGold";
                case AccentTheme.BurgundyRed: return "burgundyRed";
                case AccentTheme.GraphiteInk: return "graphiteInk";
                default: return "leicaOrange";
            }
        }

        public static string AccentName(AccentTheme value)
        {
            switch (value)
            {
                case AccentTheme.CobaltBlue: return "光学钴蓝";
                case AccentTheme.ForestFilm: return "胶片森绿";
                case AccentTheme.AmberGold: return "暗房琥珀";
                case AccentTheme.BurgundyRed: return "徕卡酒红";
                case AccentTheme.GraphiteInk: return "极简石墨";
                default: return "徕卡橙";
            }
        }

        public static string AccentHex(AccentTheme value)
        {
            return AccentHex(value, false);
        }

        public static string AccentHex(AccentTheme value, bool dark)
        {
            switch (value)
            {
                case AccentTheme.CobaltBlue: return "#2F7CF6";
                case AccentTheme.ForestFilm: return "#1E9E63";
                case AccentTheme.AmberGold: return "#D98218";
                case AccentTheme.BurgundyRed: return "#C93852";
                case AccentTheme.GraphiteInk: return dark ? "#C2C8D4" : "#3F4652";
                default: return "#FF5A36";
            }
        }

        public static string[] ShutterGradientHexes(AccentTheme value)
        {
            switch (value)
            {
                case AccentTheme.CobaltBlue: return new[] { "#8DB6FF", "#2F7CF6", "#1553C7" };
                case AccentTheme.ForestFilm: return new[] { "#7AD6A8", "#1E9E63", "#0F6D43" };
                case AccentTheme.AmberGold: return new[] { "#FFC66E", "#D98218", "#9D5608" };
                case AccentTheme.BurgundyRed: return new[] { "#F18A9A", "#C93852", "#8F2037" };
                case AccentTheme.GraphiteInk: return new[] { "#E5E8EE", "#3F4652", "#202631" };
                default: return new[] { "#FF987D", "#FF5A36", "#D93618" };
            }
        }

        public static bool UseDarkForegroundOnAccent(AccentTheme value, bool dark)
        {
            if (value == AccentTheme.AmberGold) return true;
            if (value == AccentTheme.GraphiteInk && dark) return true;
            return false;
        }

        public static PhotoPaperStyle ParsePhotoPaperStyle(string raw)
        {
            switch ((raw ?? "").Trim().ToLowerInvariant())
            {
                case "darkroomfilm": return PhotoPaperStyle.DarkroomFilm;
                case "vintagepolaroid": return PhotoPaperStyle.VintagePolaroid;
                case "pasteldream": return PhotoPaperStyle.PastelDream;
                default: return PhotoPaperStyle.LeicaWhite;
            }
        }

        public static string PhotoPaperStyleKey(PhotoPaperStyle value)
        {
            switch (value)
            {
                case PhotoPaperStyle.DarkroomFilm: return "darkroomFilm";
                case PhotoPaperStyle.VintagePolaroid: return "vintagePolaroid";
                case PhotoPaperStyle.PastelDream: return "pastelDream";
                default: return "leicaWhite";
            }
        }

        public static string PhotoPaperStyleTitle(PhotoPaperStyle value)
        {
            switch (value)
            {
                case PhotoPaperStyle.DarkroomFilm: return "暗房胶片黑";
                case PhotoPaperStyle.VintagePolaroid: return "复古拍立得";
                case PhotoPaperStyle.PastelDream: return "柔彩相纸";
                default: return "徕卡画廊白";
            }
        }

        public static string PhotoPaperStyleSubtitle(PhotoPaperStyle value)
        {
            switch (value)
            {
                case PhotoPaperStyle.DarkroomFilm: return "哑光炭黑 · 胶片微孔";
                case PhotoPaperStyle.VintagePolaroid: return "暖象牙纸 · 经典留白";
                case PhotoPaperStyle.PastelDream: return "轻透淡虹 · 彩边相纸";
                default: return "纯白装裱 · 红标竖线";
            }
        }

        public static ShutterSoundStyle ParseShutterSound(string raw)
        {
            switch ((raw ?? "").Trim().ToLowerInvariant())
            {
                case "polaroid": return ShutterSoundStyle.Polaroid;
                case "classic": return ShutterSoundStyle.Classic;
                case "none": return ShutterSoundStyle.None;
                default: return ShutterSoundStyle.Leica;
            }
        }

        public static string ShutterSoundKey(ShutterSoundStyle value)
        {
            switch (value)
            {
                case ShutterSoundStyle.Polaroid: return "polaroid";
                case ShutterSoundStyle.Classic: return "classic";
                case ShutterSoundStyle.None: return "none";
                default: return "leica";
            }
        }

        public static string ShutterSoundTitle(ShutterSoundStyle value)
        {
            switch (value)
            {
                case ShutterSoundStyle.Polaroid: return "拍立得吐片";
                case ShutterSoundStyle.Classic: return "经典轻响";
                case ShutterSoundStyle.None: return "静音";
                default: return "徕卡机械快门";
            }
        }

        public static CopySoundStyle ParseCopySound(string raw)
        {
            switch ((raw ?? "").Trim().ToLowerInvariant())
            {
                case "stamp": return CopySoundStyle.Stamp;
                case "classic": return CopySoundStyle.Classic;
                case "none": return CopySoundStyle.None;
                default: return CopySoundStyle.Pen;
            }
        }

        public static string CopySoundKey(CopySoundStyle value)
        {
            switch (value)
            {
                case CopySoundStyle.Stamp: return "stamp";
                case CopySoundStyle.Classic: return "classic";
                case CopySoundStyle.None: return "none";
                default: return "pen";
            }
        }

        public static string CopySoundTitle(CopySoundStyle value)
        {
            switch (value)
            {
                case CopySoundStyle.Stamp: return "拍立得盖章";
                case CopySoundStyle.Classic: return "经典轻响";
                case CopySoundStyle.None: return "静音";
                default: return "纸笔轻划";
            }
        }

        public static ScreenshotAnimationStyle ParseScreenshotAnimation(string raw)
        {
            switch ((raw ?? "").Trim().ToLowerInvariant())
            {
                case "ghostlens": return ScreenshotAnimationStyle.GhostLens;
                case "off": return ScreenshotAnimationStyle.Off;
                default: return ScreenshotAnimationStyle.DynamicIsland;
            }
        }

        public static string ScreenshotAnimationKey(ScreenshotAnimationStyle value)
        {
            switch (value)
            {
                case ScreenshotAnimationStyle.GhostLens: return "ghostLens";
                case ScreenshotAnimationStyle.Off: return "off";
                default: return "dynamicIsland";
            }
        }

        public static string ScreenshotAnimationTitle(ScreenshotAnimationStyle value)
        {
            switch (value)
            {
                case ScreenshotAnimationStyle.GhostLens: return "快门拍照动效";
                case ScreenshotAnimationStyle.Off: return "关闭动效";
                default: return "灵动岛收片（默认）";
            }
        }
    }
    /// Privacy tiers for sync & capture feedback. Default is BreathOnly (restrained top-edge glow).
    enum SyncFeedbackMode
    {
        /// 顶边微光呼吸（克制，默认）: subtle 3px top-edge vermilion breath + tray dot only.
        BreathOnly,
        /// 微光 + 脱敏文字胶囊: additionally a compact sanitized, non-activating capsule.
        Capsule,
        /// 完全静音: no visual or audible feedback at all.
        Silent
    }

    /// Pure (UI-free) rules for what discreet feedback may say. Never receives clip content:
    /// capsules show a device name and a fixed phrase, never a thumbnail, excerpt or code.
    static partial class Feedback
    {
        public const string LocalCapsule = "已收入拍立贴";
        public const int LocalCapsuleMs = 1200;
        public const int RemoteCapsuleMs = 1800;
        public const int LocalPulseMs = 550;
        public const int MaxDeviceChars = 10;

        public static SyncFeedbackMode ParseMode(string raw)
        {
            switch ((raw ?? "").Trim().ToLowerInvariant())
            {
                case "capsule": return SyncFeedbackMode.Capsule;
                case "silent": return SyncFeedbackMode.Silent;
                case "breath":
                case "breathonly":
                default: return SyncFeedbackMode.BreathOnly;
            }
        }

        public static string ModeKey(SyncFeedbackMode mode)
        {
            switch (mode)
            {
                case SyncFeedbackMode.Capsule: return "capsule";
                case SyncFeedbackMode.Silent: return "silent";
                default: return "breath";
            }
        }

        /// A device name that is safe to put in a one-line capsule: no control characters, collapsed spaces, short.
        public static string SafeDevice(string name)
        {
            var sb = new StringBuilder();
            bool space = false;
            foreach (char c in name ?? "")
            {
                if (char.IsControl(c) || char.IsWhiteSpace(c))
                {
                    if (sb.Length > 0) space = true;
                    continue;
                }
                if (space) { sb.Append(' '); space = false; }
                sb.Append(c);
            }
            string s = sb.ToString();
            if (s.Length == 0) return "其他设备";
            if (s.Length > MaxDeviceChars) s = s.Substring(0, MaxDeviceChars - 1) + "…";
            return s;
        }

        /// 「来自 <设备名> · 收到新照片」 / 「来自 <设备名> · 收到 1 项新内容」.
        public static string RemoteCapsule(string device, bool photo)
        {
            return "来自 " + SafeDevice(device) + " · " + (photo ? "收到新照片" : "收到 1 项新内容");
        }

        /// Headline of the OTP toast: the digits only when the user explicitly opted in.
        public static string OtpTitle(string code, bool showPlaintext, int secondsLeft)
        {
            if (showPlaintext) return code;
            return "验证码已就绪 · " + Math.Max(0, secondsLeft) + "秒后自动清除";
        }

        /// Second line of the OTP toast.
        public static string OtpSub(string device, bool showPlaintext, bool copied, int secondsLeft)
        {
            string from = "来自 " + SafeDevice(device);
            if (!showPlaintext)
                return from + (copied ? " · 按 Ctrl+V 直接粘贴" : " · 点击复制");
            return "🔐 " + (copied ? "已复制" : "已收到") + " · " + from + " · " + Math.Max(0, secondsLeft) + " 秒后自动焚毁 · 点击" + (copied ? "立即焚毁" : "复制");
        }

        /// Hard cap: an OTP never outlives 60 s on this PC, whatever TTL the sender asked for.
        public static int OtpSeconds(int requestedTtl)
        {
            if (requestedTtl <= 0) return 60;
            return Math.Max(5, Math.Min(requestedTtl, 60));
        }
    }
}
