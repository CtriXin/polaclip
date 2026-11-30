using System;
using System.Collections.Generic;

namespace PolaClip
{
    enum GuideLaunchAction
    {
        None,
        Onboarding,
        WhatsNew
    }

    sealed class GuideSnapshot
    {
        public bool OnboardingDone;
        public int LastSeenGuideBuild;
        public bool HasLegacyHistory;
        public bool HasPairedGroup;
        public bool HasExistingSettings;
    }

    static class GuideState
    {
        public const int CurrentGuideBuild = 6;

        public static GuideLaunchAction Decide(GuideSnapshot snapshot)
        {
            if (snapshot == null) throw new ArgumentNullException("snapshot");
            bool legacyUser = snapshot.HasLegacyHistory || snapshot.HasPairedGroup || snapshot.HasExistingSettings;
            if (!snapshot.OnboardingDone && !legacyUser) return GuideLaunchAction.Onboarding;
            if (snapshot.LastSeenGuideBuild < CurrentGuideBuild) return GuideLaunchAction.WhatsNew;
            return GuideLaunchAction.None;
        }

        public static void CompleteOnboarding(GuideSnapshot snapshot)
        {
            if (snapshot == null) throw new ArgumentNullException("snapshot");
            snapshot.OnboardingDone = true;
            if (snapshot.LastSeenGuideBuild < CurrentGuideBuild)
                snapshot.LastSeenGuideBuild = CurrentGuideBuild;
        }

        public static void MarkWhatsNewSeen(GuideSnapshot snapshot)
        {
            if (snapshot == null) throw new ArgumentNullException("snapshot");
            snapshot.OnboardingDone = true;
            if (snapshot.LastSeenGuideBuild < CurrentGuideBuild)
                snapshot.LastSeenGuideBuild = CurrentGuideBuild;
        }
    }

    struct GuideRect
    {
        public double X;
        public double Y;
        public double Width;
        public double Height;

        public GuideRect(double x, double y, double width, double height)
        {
            X = x;
            Y = y;
            Width = width;
            Height = height;
        }

        public bool Intersects(GuideRect other)
        {
            return X < other.X + other.Width && X + Width > other.X &&
                   Y < other.Y + other.Height && Y + Height > other.Y;
        }
    }

    sealed class GuideOcrRegion
    {
        public GuideRect Bounds;
        public string Text;

        public GuideOcrRegion(GuideRect bounds, string text)
        {
            Bounds = bounds;
            Text = text;
        }
    }

    static class GuideSampleData
    {
        public static IList<GuideOcrRegion> Regions()
        {
            return new List<GuideOcrRegion>
            {
                new GuideOcrRegion(new GuideRect(38, 44, 470, 40), "原位 OCR 框选 · PolaClip"),
                new GuideOcrRegion(new GuideRect(38, 99, 250, 34), "验证代码 849201"),
                new GuideOcrRegion(new GuideRect(38, 145, 470, 32), "2026-11-30  polaclip.app/guide")
            };
        }

        public static IList<int> FindIntersecting(IList<GuideOcrRegion> regions, GuideRect selection)
        {
            var result = new List<int>();
            if (regions == null) return result;
            for (int i = 0; i < regions.Count; i++)
                if (regions[i] != null && regions[i].Bounds.Intersects(selection)) result.Add(i);
            return result;
        }

        public static string JoinSelected(IList<GuideOcrRegion> regions, IList<int> selected)
        {
            if (regions == null || selected == null) return "";
            var parts = new List<string>();
            for (int i = 0; i < selected.Count; i++)
            {
                int index = selected[i];
                if (index >= 0 && index < regions.Count && regions[index] != null) parts.Add(regions[index].Text);
            }
            return TextTokenizer.SmartJoin(parts);
        }
    }

    enum GuideStickyMode
    {
        Lines,
        Whole,
        Explode
    }

    sealed class GuideStickyDemoState
    {
        readonly List<string> sourceLines = new List<string>();
        readonly List<bool> burnedLines = new List<bool>();

        public GuideStickyMode Mode { get; private set; }
        public IList<string> Lines { get { return sourceLines.AsReadOnly(); } }

        public GuideStickyDemoState(IEnumerable<string> lines)
        {
            if (lines != null)
                foreach (string line in lines) sourceLines.Add(line ?? "");
            if (sourceLines.Count == 0) sourceLines.Add("");
            Reset();
        }

        public bool IsBurned(int index)
        {
            return index >= 0 && index < burnedLines.Count && burnedLines[index];
        }

        public int Remaining
        {
            get
            {
                int count = 0;
                for (int i = 0; i < burnedLines.Count; i++) if (!burnedLines[i]) count++;
                return count;
            }
        }

        public void SetMode(GuideStickyMode mode)
        {
            Mode = mode;
            if (mode == GuideStickyMode.Whole)
                for (int i = 0; i < burnedLines.Count; i++) burnedLines[i] = false;
        }

        public bool CopyLine(int index)
        {
            if (index < 0 || index >= sourceLines.Count || IsBurned(index)) return false;
            if (Mode == GuideStickyMode.Lines)
            {
                burnedLines[index] = true;
                return true;
            }
            return false;
        }

        public void Reset()
        {
            burnedLines.Clear();
            for (int i = 0; i < sourceLines.Count; i++) burnedLines.Add(false);
            Mode = GuideStickyMode.Lines;
        }
    }
}
