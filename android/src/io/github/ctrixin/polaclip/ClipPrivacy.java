package io.github.ctrixin.polaclip;

/**
 * Pure rules for which clipboard contents PolaClip must never read into a sync payload.
 * Password managers mark their clips {@code android.content.extra.IS_SENSITIVE}; clips that were themselves
 * synced from another device carry {@code android.content.extra.IS_REMOTE_DEVICE} (echo / loop guard).
 */
public final class ClipPrivacy {
    private ClipPrivacy() {}

    public static final String EXTRA_IS_SENSITIVE = "android.content.extra.IS_SENSITIVE";
    public static final String EXTRA_IS_REMOTE_DEVICE = "android.content.extra.IS_REMOTE_DEVICE";

    /** Treats {@code Boolean.TRUE}, non-zero numbers and "true"/"1" strings as set — any truthy flag blocks. */
    public static boolean isFlagged(Object value) {
        if (value == null) return false;
        if (value instanceof Boolean) return (Boolean) value;
        if (value instanceof Number) return ((Number) value).intValue() != 0;
        String s = String.valueOf(value).trim();
        return s.equalsIgnoreCase("true") || s.equals("1");
    }

    public static boolean shouldSkip(Object isSensitive, Object isRemoteDevice) {
        return isFlagged(isSensitive) || isFlagged(isRemoteDevice);
    }
}
