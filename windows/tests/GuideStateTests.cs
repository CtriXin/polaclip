using System;
using System.Collections.Generic;
using System.Linq;
using PolaClip;

static class GuideStateTests
{
    static int failures;

    static void Check(bool ok, string name)
    {
        Console.WriteLine((ok ? "PASS  " : "FAIL  ") + name);
        if (!ok) failures++;
    }

    public static int Run()
    {
        failures = 0;
        TestLaunchDecisions();
        TestSampleOcr();
        TestStickyDemo();
        return failures;
    }

    static void TestLaunchDecisions()
    {
        var fresh = new GuideSnapshot();
        Check(GuideState.Decide(fresh) == GuideLaunchAction.Onboarding, "guide fresh install opens onboarding");
        GuideState.CompleteOnboarding(fresh);
        Check(fresh.OnboardingDone && fresh.LastSeenGuideBuild == GuideState.CurrentGuideBuild, "guide skip or finish marks onboarding and current build");
        Check(GuideState.Decide(fresh) == GuideLaunchAction.None, "guide completion does not stack whats new");

        var legacy = new GuideSnapshot { HasLegacyHistory = true };
        Check(GuideState.Decide(legacy) == GuideLaunchAction.WhatsNew, "guide legacy history opens whats new");
        Check(!legacy.OnboardingDone, "guide decision is pure before persistence write");
        GuideState.MarkWhatsNewSeen(legacy);
        Check(legacy.OnboardingDone && legacy.LastSeenGuideBuild == GuideState.CurrentGuideBuild, "guide legacy upgrade is marked seen");
        Check(GuideState.Decide(legacy) == GuideLaunchAction.None, "guide repeated upgrade launch is silent");

        var completedOld = new GuideSnapshot { OnboardingDone = true };
        Check(GuideState.Decide(completedOld) == GuideLaunchAction.WhatsNew, "guide completed prior user gets whats new");
        GuideState.MarkWhatsNewSeen(completedOld);
        Check(GuideState.Decide(completedOld) == GuideLaunchAction.None, "guide completed prior user sees whats new once");

        var paired = new GuideSnapshot { HasPairedGroup = true, LastSeenGuideBuild = GuideState.CurrentGuideBuild - 1 };
        Check(GuideState.Decide(paired) == GuideLaunchAction.WhatsNew, "guide paired legacy user gets whats new once");
        paired.LastSeenGuideBuild = GuideState.CurrentGuideBuild;
        paired.OnboardingDone = true;
        Check(GuideState.Decide(paired) == GuideLaunchAction.None, "guide current build stays silent");

        int oldBuild = paired.LastSeenGuideBuild;
        GuideState.CompleteOnboarding(paired);
        Check(paired.LastSeenGuideBuild == GuideState.CurrentGuideBuild && paired.LastSeenGuideBuild >= oldBuild, "guide manual replay preserves seen build floor");
        paired.LastSeenGuideBuild = GuideState.CurrentGuideBuild + 2;
        GuideState.CompleteOnboarding(paired);
        Check(paired.LastSeenGuideBuild == GuideState.CurrentGuideBuild + 2, "guide manual replay does not lower a future seen build");
    }

    static void TestSampleOcr()
    {
        IList<GuideOcrRegion> regions = GuideSampleData.Regions();
        IList<int> selected = GuideSampleData.FindIntersecting(regions, new GuideRect(20, 30, 500, 120));
        Check(selected.SequenceEqual(new[] { 0, 1 }), "guide sample OCR selection finds title and code regions");
        string text = GuideSampleData.JoinSelected(regions, selected);
        IList<string> tokens = TextTokenizer.Tokenize(text, false);
        Check(text.Contains("849201") && tokens.Contains("849201"), "guide sample OCR uses TextTokenizer and keeps verification code");
        Check(GuideSampleData.FindIntersecting(regions, new GuideRect(0, 0, 10, 10)).Count == 0, "guide sample OCR misses outside selection");
    }

    static void TestStickyDemo()
    {
        var state = new GuideStickyDemoState(new[] { "first", "second", "third" });
        Check(state.Remaining == 3 && state.Mode == GuideStickyMode.Lines, "guide sticky demo starts in line mode");
        Check(state.CopyLine(1) && state.IsBurned(1) && state.Remaining == 2, "guide sticky line copy burns selected line");
        Check(!state.CopyLine(1) && state.Remaining == 2, "guide sticky burned line cannot be copied twice");
        state.SetMode(GuideStickyMode.Whole);
        Check(!state.CopyLine(0) && state.Remaining == 2, "guide sticky whole mode does not burn line demo state");
        state.Reset();
        state.SetMode(GuideStickyMode.Explode);
        Check(!state.CopyLine(0) && state.Remaining == 3, "guide sticky token mode keeps line state");
        state.Reset();
        Check(state.Remaining == 3 && !state.IsBurned(0), "guide sticky reset restores all lines");
    }
}
