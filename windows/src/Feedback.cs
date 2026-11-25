using System;
using System.Text;

namespace PolaClip
{
    /// Privacy tiers for sync feedback (DESIGN_SPEC §5). Default is Capsule.
    enum SyncFeedbackMode
    {
        /// 仅边条呼吸灯: edge-handle pulse / breathing dot + tray dot only.
        BreathOnly,
        /// 脱敏微胶囊 (default): additionally a ~180px sanitized, non-activating capsule.
        Capsule,
        /// 完全静音: no visual or audible feedback at all.
        Silent
    }

    /// Pure (UI-free) rules for what the discreet feedback may say. Nothing here ever receives clip content:
    /// capsules show a device name and a fixed phrase, never a thumbnail, excerpt or code.
    static class Feedback
    {
        public const string LocalCapsule = "已收入拍立贴";
        public const int LocalCapsuleMs = 1200;
        public const int RemoteCapsuleMs = 1800;
        public const int LocalPulseMs = 800;
        public const int MaxDeviceChars = 10;

        public static SyncFeedbackMode ParseMode(string raw)
        {
            switch ((raw ?? "").Trim().ToLowerInvariant())
            {
                case "breath":
                case "breathonly": return SyncFeedbackMode.BreathOnly;
                case "silent": return SyncFeedbackMode.Silent;
                default: return SyncFeedbackMode.Capsule;
            }
        }

        public static string ModeKey(SyncFeedbackMode mode)
        {
            switch (mode)
            {
                case SyncFeedbackMode.BreathOnly: return "breath";
                case SyncFeedbackMode.Silent: return "silent";
                default: return "capsule";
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
