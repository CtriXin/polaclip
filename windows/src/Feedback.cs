using System;
using System.Text;

namespace PolaClip
{
    enum AccentTheme { LeicaOrange, CobaltBlue, ForestFilm, AmberGold, BurgundyRed, GraphiteInk }
    static partial class Feedback
    {
        public static string AccentHex(AccentTheme value)
        {
            switch (value)
            {
                case AccentTheme.CobaltBlue: return "#2F7CF6";
                case AccentTheme.ForestFilm: return "#1E9E63";
                case AccentTheme.AmberGold: return "#D98218";
                case AccentTheme.BurgundyRed: return "#C93852";
                case AccentTheme.GraphiteInk: return "#3F4652";
                default: return "#FF5A36";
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
