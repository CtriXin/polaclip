using System;
using System.IO;

namespace PolaClip
{
    static class GuidePersistence
    {
        public static GuideSnapshot Read()
        {
            return new GuideSnapshot
            {
                OnboardingDone = Settings.OnboardingDone,
                LastSeenGuideBuild = Settings.LastSeenGuideBuild,
                HasLegacyHistory = File.Exists(PinboardVaultV2.DefaultPath),
                HasPairedGroup = CrossSync.Instance.IsPaired,
                HasExistingSettings = HasLegacySettings()
            };
        }

        public static GuideLaunchAction EvaluateLaunch()
        {
            GuideSnapshot snapshot = Read();
            GuideLaunchAction action = GuideState.Decide(snapshot);
            if (action == GuideLaunchAction.WhatsNew && !snapshot.OnboardingDone)
                Settings.OnboardingDone = true;
            return action;
        }

        public static void CompleteOnboarding()
        {
            Settings.OnboardingDone = true;
            if (Settings.LastSeenGuideBuild < GuideState.CurrentGuideBuild)
                Settings.LastSeenGuideBuild = GuideState.CurrentGuideBuild;
        }

        public static void MarkWhatsNewSeen()
        {
            Settings.OnboardingDone = true;
            if (Settings.LastSeenGuideBuild < GuideState.CurrentGuideBuild)
                Settings.LastSeenGuideBuild = GuideState.CurrentGuideBuild;
        }

        static bool HasLegacySettings()
        {
            string[] keys =
            {
                "welcomed", "appearance.mode", "appearance.accentTheme", "appearance.highContrast",
                "trigger.placement", "trigger.topCenterPct", "edge.enabled", "privacy.feedbackMode",
                "settings.seenUpdateBadges", "sync.outboundEnabled", "sync.syncImages",
                "sync.v3.relayURL", "StickyAutoBurnOnCopy", "pinboard.retention"
            };
            for (int i = 0; i < keys.Length; i++)
                if (Settings.GetString(keys[i]) != null) return true;
            return false;
        }
    }
}
