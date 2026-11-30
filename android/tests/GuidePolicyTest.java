import io.github.ctrixin.polaclip.GuidePolicy;
import io.github.ctrixin.polaclip.GuideSample;
import io.github.ctrixin.polaclip.TextTokenizer;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.List;

public class GuidePolicyTest {
    private static final class FakeStore implements GuidePolicy.Store {
        boolean done;
        int seen;
        FakeStore(boolean done, int seen) { this.done = done; this.seen = seen; }
        public GuidePolicy.State read() { return new GuidePolicy.State(done, seen); }
        public void writeOnboardingDone(boolean value) { done = value; }
        public void writeLastSeenGuideBuild(int build) { seen = build; }
    }

    private static void check(boolean value, String name) {
        if (!value) throw new AssertionError(name);
    }

    public static void main(String[] args) {
        int build = GuidePolicy.CURRENT_GUIDE_BUILD;
        check(build == 18, "guide build matches Android manifest");
        check(GuidePolicy.decide(new GuidePolicy.State(false, 0), false, build)
                == GuidePolicy.GuideLaunchAction.ONBOARDING, "fresh install opens onboarding");

        FakeStore fresh = new FakeStore(false, 0);
        check(GuidePolicy.launch(fresh, false, build) == GuidePolicy.GuideLaunchAction.ONBOARDING, "fresh launch");
        GuidePolicy.completeOnboarding(fresh, build);
        check(fresh.done && fresh.seen == build, "skip or finish persists both markers");
        check(GuidePolicy.launch(fresh, false, build) == GuidePolicy.GuideLaunchAction.NONE, "fresh install has no stacked update guide");

        FakeStore legacy = new FakeStore(false, 0);
        check(GuidePolicy.launch(legacy, true, build) == GuidePolicy.GuideLaunchAction.WHATS_NEW, "legacy upgrade opens update guide");
        check(legacy.done, "legacy user is auto-marked onboarded");
        GuidePolicy.dismissWhatsNew(legacy, build);
        check(GuidePolicy.launch(legacy, true, build) == GuidePolicy.GuideLaunchAction.NONE, "update guide is shown once");

        FakeStore oldBuild = new FakeStore(true, 17);
        check(GuidePolicy.launch(oldBuild, true, build) == GuidePolicy.GuideLaunchAction.WHATS_NEW, "build 17 upgrade opens update guide");
        GuidePolicy.dismissWhatsNew(oldBuild, build);
        check(GuidePolicy.launch(oldBuild, true, build) == GuidePolicy.GuideLaunchAction.NONE, "newer build closes silently after seen");
        GuidePolicy.completeOnboarding(oldBuild, build);
        check(oldBuild.seen == build, "manual replay does not regress last seen build");
        GuidePolicy.completeOnboarding(oldBuild, 17);
        check(oldBuild.seen == build, "manual replay at an older build keeps last seen build");

        List<String> tokens = GuideSample.tokensForOcrRegion();
        check(tokens.equals(Arrays.asList("Verification", "code", ":", "849201")), "sample region tokenizes with production tokenizer");
        check(GuideSample.selectedTokenText(new ArrayList<>(tokens.subList(1, 4))).equals("code:849201"), "selected token flow joins expected text");
        check(TextTokenizer.tokenize(GuideSample.OCR_TEXT, false).contains("PolaClip"), "sample stays offline and text-backed");
        System.out.println("ALL PASS");
    }
}
