package io.github.ctrixin.polaclip;

import android.content.Context;

/** Android adapter for the pure GuidePolicy state machine. */
final class GuideStateStore implements GuidePolicy.Store {
    private final Context context;

    GuideStateStore(Context context) { this.context = context.getApplicationContext(); }

    @Override public GuidePolicy.State read() {
        return new GuidePolicy.State(SyncPrefs.isOnboardingDone(context), SyncPrefs.getLastSeenGuideBuild(context));
    }

    @Override public void writeOnboardingDone(boolean done) { SyncPrefs.setOnboardingDone(context, done); }

    @Override public void writeLastSeenGuideBuild(int build) { SyncPrefs.setLastSeenGuideBuild(context, build); }
}
