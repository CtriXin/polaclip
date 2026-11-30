package io.github.ctrixin.polaclip;

/** Pure-JVM state machine for first-launch and version update guides. */
public final class GuidePolicy {
    public static final int CURRENT_GUIDE_BUILD = 18;

    public enum GuideLaunchAction { NONE, ONBOARDING, WHATS_NEW }

    public static final class State {
        public final boolean onboardingDone;
        public final int lastSeenGuideBuild;

        public State(boolean onboardingDone, int lastSeenGuideBuild) {
            this.onboardingDone = onboardingDone;
            this.lastSeenGuideBuild = lastSeenGuideBuild;
        }
    }

    public interface Store {
        State read();
        void writeOnboardingDone(boolean done);
        void writeLastSeenGuideBuild(int build);
    }

    private GuidePolicy() {}

    public static GuideLaunchAction decide(State state, boolean hasLegacyInstallEvidence, int currentBuild) {
        if (state == null) throw new IllegalArgumentException("state");
        if (!state.onboardingDone && !hasLegacyInstallEvidence) return GuideLaunchAction.ONBOARDING;
        if (!state.onboardingDone && hasLegacyInstallEvidence) {
            return state.lastSeenGuideBuild < currentBuild ? GuideLaunchAction.WHATS_NEW : GuideLaunchAction.NONE;
        }
        return state.lastSeenGuideBuild < currentBuild ? GuideLaunchAction.WHATS_NEW : GuideLaunchAction.NONE;
    }

    public static GuideLaunchAction launch(Store store, boolean hasLegacyInstallEvidence, int currentBuild) {
        State state = store.read();
        GuideLaunchAction action = decide(state, hasLegacyInstallEvidence, currentBuild);
        if (!state.onboardingDone && hasLegacyInstallEvidence) store.writeOnboardingDone(true);
        return action;
    }

    public static void completeOnboarding(Store store, int currentBuild) {
        State state = store.read();
        store.writeOnboardingDone(true);
        store.writeLastSeenGuideBuild(Math.max(state.lastSeenGuideBuild, currentBuild));
    }

    public static void dismissWhatsNew(Store store, int currentBuild) {
        store.writeLastSeenGuideBuild(Math.max(store.read().lastSeenGuideBuild, currentBuild));
    }
}
