using System;
namespace PolaClip
{
    static class PrivacySettingsRules
    {
        public static bool ShowGlow(SyncFeedbackMode mode) { return mode != SyncFeedbackMode.Silent; }
        public static bool ShowPlaintextOtp(SyncFeedbackMode mode) { return mode == SyncFeedbackMode.Capsule; }
        public static int ClampTab(int tab) { return Math.Max(0, Math.Min(4, tab)); }
    }
}
