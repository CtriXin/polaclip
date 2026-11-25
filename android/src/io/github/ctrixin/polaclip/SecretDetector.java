package io.github.ctrixin.polaclip;

import java.util.regex.Pattern;

/** Heuristic: does a clip look like a password / API key / token that should be masked ("CONFIDENTIAL")? */
public final class SecretDetector {
    private static final Pattern KNOWN = Pattern.compile(
            "(?s)(-----BEGIN [A-Z ]*PRIVATE KEY-----|\\bAKIA[0-9A-Z]{16}\\b|\\bgh[pousr]_[A-Za-z0-9]{30,}\\b|"
            + "\\bsk-[A-Za-z0-9_-]{16,}|\\bxox[abprs]-[A-Za-z0-9-]{10,}|\\beyJ[A-Za-z0-9_-]{8,}\\.[A-Za-z0-9_-]{8,}\\.[A-Za-z0-9_-]{8,}|"
            + "(?i:bearer\\s+[A-Za-z0-9._~+/=-]{16,})|"
            + "(?i:(?:password|passwd|pwd|secret|token|api[_-]?key|密码|口令|密钥)\\s*[:=：]\\s*\\S{4,}))");

    private SecretDetector() {}

    /**
     * The ONLY thing ever shown in place of a secret (cards, previews, quick overlay, pin titles, notifications):
     * fixed text, so not a single character, prefix / suffix or the exact length of the secret leaks.
     */
    public static final String FULL_MASK = "CONFIDENTIAL · ••••••••";
    /** Dot run under the CONFIDENTIAL stamp; same fixed length for every secret. */
    public static final String DOTS = "••••••••";

    /** Display-safe text: {@link #FULL_MASK} for a secret, the text itself otherwise. */
    public static String displayText(String t) {
        return looksSecret(t) ? FULL_MASK : (t == null ? "" : t);
    }

    public static boolean looksSecret(String t) {
        if (t == null) return false;
        String s = t.trim();
        if (s.isEmpty() || s.length() > 4096) return false;
        if (KNOWN.matcher(s).find()) return true;
        // a single long opaque token: no spaces, mixed letters+digits, 20+ chars
        if (s.length() >= 20 && s.length() <= 256 && s.indexOf(' ') < 0 && s.indexOf('\n') < 0
                && !s.startsWith("http://") && !s.startsWith("https://") && !s.contains("/")) {
            boolean d = false, l = false;
            for (int i = 0; i < s.length(); i++) {
                char c = s.charAt(i);
                if (c >= '0' && c <= '9') d = true;
                else if (Character.isLetter(c)) l = true;
            }
            return d && l;
        }
        return false;
    }
}
