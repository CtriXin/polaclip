package io.github.ctrixin.polaclip;

import java.util.LinkedHashMap;
import java.util.Locale;
import java.util.Map;

/**
 * One Polaroid print: an immutable record of a text or image clip (pure Java, JVM-testable).
 * Image bytes are never part of the record — only metadata; the picture is fetched lazily
 * ({@code GET /api/history/{clipId}/raw}) or found in the bounded local cache.
 */
public final class ClipItem {
    public static final String KIND_TEXT = "text";
    public static final String KIND_IMAGE = "image";
    public static final String KIND_OTP = "otp";

    public final String kind;
    public final String text;
    public final String device;
    public final String deviceId;
    public final String platform;
    /** SHA-256 of {@code kind \0 raw}, identical on every PolaClip / Clipline host and client. */
    public final String hash;
    public final long timeMs;
    /** Hub-side id (0 = unknown / never reached the hub). */
    public final long clipId;
    public final int sizeBytes;

    public ClipItem(String kind, String text, String device, String deviceId, String platform,
                    String hash, long timeMs, long clipId, int sizeBytes) {
        this.kind = kind == null ? KIND_TEXT : kind;
        this.text = text == null ? "" : text;
        this.device = device == null ? "" : device;
        this.deviceId = deviceId == null ? "" : deviceId;
        this.platform = platform == null ? "" : platform;
        this.hash = hash == null ? "" : hash;
        this.timeMs = timeMs;
        this.clipId = clipId;
        this.sizeBytes = Math.max(0, sizeBytes);
    }

    public static String imagePlaceholder(int sizeBytes) {
        if (sizeBytes <= 0) return "[图片]";
        return "[图片 " + Math.max(1, sizeBytes / 1024) + "KB，点按取图]";
    }

    public boolean isImage() { return KIND_IMAGE.equals(kind); }
    public boolean isOtp() { return KIND_OTP.equals(kind); }
    public boolean isText() { return KIND_TEXT.equals(kind); }
    public boolean isSecret() { return isText() && !ClipFormat.isLink(text) && SecretDetector.looksSecret(text); }
    public boolean isLink() { return isText() && ClipFormat.isLink(text); }

    /** Filter key of the source device: its id, or its name when the hub gave none. */
    public String deviceKey() { return deviceId.isEmpty() ? device : deviceId; }

    /** Identity used for de-duplication: the content hash when known, else kind + sender + text. */
    public String key() {
        if (!hash.isEmpty()) return kind + "#" + hash;
        return kind + "@" + deviceKey() + "|" + text;
    }

    public ClipItem withClipId(long id) {
        return new ClipItem(kind, text, device, deviceId, platform, hash, timeMs, id, sizeBytes);
    }

    public ClipItem withTime(long t) {
        return new ClipItem(kind, text, device, deviceId, platform, hash, t, clipId, sizeBytes);
    }

    public ClipItem withHash(String h) {
        return new ClipItem(kind, text, device, deviceId, platform, h, timeMs, clipId, sizeBytes);
    }

    public Map<String, Object> toMap() {
        Map<String, Object> m = new LinkedHashMap<>();
        m.put("kind", kind);
        m.put("text", text);
        m.put("device", device);
        m.put("device_id", deviceId);
        m.put("platform", platform);
        m.put("hash", hash);
        m.put("time", timeMs);
        m.put("clip_id", clipId);
        m.put("size", (long) sizeBytes);
        return m;
    }

    /** @return the item, or null when the map is not a usable record (unknown kind, OTP, no text). */
    public static ClipItem fromMap(Map<String, Object> m) {
        if (m == null) return null;
        String kind = MiniJson.str(m, "kind", KIND_TEXT);
        if (!KIND_TEXT.equals(kind) && !KIND_IMAGE.equals(kind)) return null;
        String text = MiniJson.str(m, "text", "");
        if (KIND_TEXT.equals(kind) && text.isEmpty()) return null;
        return new ClipItem(kind, text, MiniJson.str(m, "device", ""), MiniJson.str(m, "device_id", ""),
                MiniJson.str(m, "platform", "").toLowerCase(Locale.ROOT), MiniJson.str(m, "hash", ""),
                MiniJson.lng(m, "time", 0), MiniJson.lng(m, "clip_id", 0), (int) MiniJson.lng(m, "size", 0));
    }
}
