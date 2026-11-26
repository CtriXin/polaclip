package io.github.ctrixin.polaclip;

/** Pure-Java share-intake policy (kept Android-free so the JVM test suite can cover it, Audit #4). */
public final class ShareIntake {

    /** ACTION_SEND EXTRA_STREAM accepts content:// URIs only — never file:// / http(s):// which would
     *  let a hostile app point PolaClip at a path or URL it has no rights to. */
    public static boolean acceptsUriScheme(String scheme) {
        return "content".equalsIgnoreCase(scheme);
    }

    /** Pre-send cap identical to the wire cap — a shared payload that cannot fit an envelope is refused. */
    public static boolean acceptsRawSize(long size) {
        return size > 0 && size <= V3Crypto.MAX_RAW_BYTES;
    }

    static boolean confirmText(String text, java.util.function.Consumer<Runnable> confirm,
                               java.util.function.Consumer<String> send) {
        if (text == null || text.trim().isEmpty()) return false;
        confirm.accept(() -> send.accept(text));
        return true;
    }

    private ShareIntake() {}
}
