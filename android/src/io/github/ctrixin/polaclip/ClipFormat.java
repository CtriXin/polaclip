package io.github.ctrixin.polaclip;

import java.util.Calendar;
import java.util.TimeZone;

/** Small pure formatting helpers shared by the cards, the detail sheet and the tests. */
public final class ClipFormat {
    private ClipFormat() {}

    public static boolean isLink(String t) {
        if (t == null) return false;
        String s = t.trim();
        String l = s.toLowerCase(java.util.Locale.ROOT);
        return (l.startsWith("http://") || l.startsWith("https://")) && s.indexOf(' ') < 0 && s.indexOf('\n') < 0
                && s.length() > 8;
    }

    /** "刚刚" / "5 分钟前" / "14:20" / "昨天 14:20" / "11月3日 14:20" / "2025年11月3日". */
    public static String relativeTime(long now, long t) {
        return relativeTime(now, t, TimeZone.getDefault());
    }

    public static String relativeTime(long now, long t, TimeZone tz) {
        if (t <= 0) return "";
        long d = now - t;
        if (d < 45_000L) return "刚刚";
        if (d < 3_600_000L) return Math.max(1, d / 60_000L) + " 分钟前";
        Calendar a = Calendar.getInstance(tz);
        a.setTimeInMillis(now);
        Calendar b = Calendar.getInstance(tz);
        b.setTimeInMillis(t);
        String hm = two(b.get(Calendar.HOUR_OF_DAY)) + ":" + two(b.get(Calendar.MINUTE));
        int dayDiff = dayNumber(a) - dayNumber(b);
        if (dayDiff == 0) return hm;
        if (dayDiff == 1) return "昨天 " + hm;
        if (a.get(Calendar.YEAR) == b.get(Calendar.YEAR)) {
            return (b.get(Calendar.MONTH) + 1) + "月" + b.get(Calendar.DAY_OF_MONTH) + "日 " + hm;
        }
        return b.get(Calendar.YEAR) + "年" + (b.get(Calendar.MONTH) + 1) + "月" + b.get(Calendar.DAY_OF_MONTH) + "日";
    }

    private static int dayNumber(Calendar c) {
        return c.get(Calendar.YEAR) * 400 + c.get(Calendar.DAY_OF_YEAR);
    }

    private static String two(int v) { return v < 10 ? "0" + v : String.valueOf(v); }

    /** ISO-8601 instant / offset date-time (with or without fractional seconds); {@code fallback} when unparsable. */
    public static long parseIso8601(String s, long fallback) {
        if (s == null || s.trim().isEmpty()) return fallback;
        String v = s.trim();
        try {
            return java.time.Instant.parse(v).toEpochMilli();
        } catch (Exception ignored) {}
        try {
            return java.time.OffsetDateTime.parse(v).toInstant().toEpochMilli();
        } catch (Exception ignored) {}
        return fallback;
    }

    public static String host(String url) {
        if (url == null) return "";
        try {
            String h = new java.net.URI(url.trim()).getHost();
            return h == null ? "" : h;
        } catch (Exception e) {
            return "";
        }
    }

    /** "12 字" for text (code points), "340 KB" for images. */
    public static String sizeLabel(ClipItem it) {
        if (it.isImage()) {
            if (it.sizeBytes <= 0) return "图片";
            return it.sizeBytes >= 1024 * 1024
                    ? String.format(java.util.Locale.US, "%.1f MB", it.sizeBytes / 1048576.0)
                    : Math.max(1, it.sizeBytes / 1024) + " KB";
        }
        return it.text.codePointCount(0, it.text.length()) + " 字";
    }
}
