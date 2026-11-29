package io.github.ctrixin.polaclip;

import java.util.HashMap;
import java.util.Map;
import java.util.regex.Pattern;
import java.util.regex.Matcher;

/**
 * Heuristic: does a clip look like a password / API key / token that should be masked ("CONFIDENTIAL")?
 * Aligned with macOS {@code Secrets.swift}: catches known tokens, PEM keys, keyed credentials, and
 * high-entropy random strings while leaving ordinary identifiers / kebab-case slugs (like
 * {@code fold8-keystore-check}), UUIDs, and git hashes untouched.
 */
public final class SecretDetector {
    private static final Pattern KNOWN = Pattern.compile(
            "(?s)(-----BEGIN [A-Z ]*PRIVATE KEY-----|\\bAKIA[0-9A-Z]{16}\\b|\\bgh[pousr]_[A-Za-z0-9]{20,}\\b|"
            + "\\bgithub_pat_[A-Za-z0-9_]{20,}\\b|\\bglpat-[A-Za-z0-9_-]{20,}\\b|\\bAIza[A-Za-z0-9_-]{30,}\\b|"
            + "\\bsk-[A-Za-z0-9_-]{16,}|\\bsk_(?:live|test)_[A-Za-z0-9]{16,}|\\bxox[abprs]-[A-Za-z0-9-]{10,}|"
            + "\\beyJ[A-Za-z0-9_-]{8,}\\.[A-Za-z0-9_-]{8,}\\.[A-Za-z0-9_-]{8,}|"
            + "(?i:bearer\\s+[A-Za-z0-9._~+/=-]{16,})|"
            + "(?i:(?:password|passwd|pwd|secret|token|api[_-]?key|access[_-]?key|private[_-]?key|密码|口令|密钥)\\s*[:=：]\\s*\\S{4,}))");

    private SecretDetector() {}

    private static final Pattern VALUE = Pattern.compile(
            "(?i)(?:password|passwd|pwd|secret|token|api[_-]?key|access[_-]?key|private[_-]?key|密码|口令|密钥)\\s*[:=：]\\s*(?:\"([^\"\\r\\n]+)\"|'([^'\\r\\n]+)'|([^\\s,;，；]+))");
    private static final Pattern TOKEN_VALUE = Pattern.compile(
            "(?i:Bearer\\s+)([A-Za-z0-9._~+/=-]+)|(?:sk-[A-Za-z0-9_-]{16,}|gh[pousr]_[A-Za-z0-9]{20,}|github_pat_[A-Za-z0-9_]{20,}|AKIA[0-9A-Z]{16}|eyJ[A-Za-z0-9_-]+\\.[A-Za-z0-9_-]+\\.[A-Za-z0-9_-]+)");

    public static String extractSecretValue(String text) {
        if (text == null || text.length() > 16384) return null;
        Matcher m = VALUE.matcher(text);
        if (m.find()) {
            for (int i = 1; i <= 3; i++) if (m.group(i) != null) return m.group(i);
        }
        m = TOKEN_VALUE.matcher(text);
        if (m.find()) return m.group(1) != null ? m.group(1) : m.group();
        return null;
    }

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
        if (s.isEmpty() || s.length() > 16 * 1024) return false;
        if (KNOWN.matcher(s).find()) return true;
        if (s.length() > 256 || s.length() < 8) return false;
        return looksRandom(s);
    }

    /**
     * High-entropy single opaque token: no spaces/newlines/URLs/slashes, not pure hex or UUID,
     * not an ordinary lowercase kebab-case/snake-case slug (like {@code fold8-keystore-check}),
     * and passes Shannon entropy + character-class complexity checks.
     */
    static boolean looksRandom(String s) {
        for (int i = 0; i < s.length(); i++) if (s.charAt(i) > 127) return false;
        if (s.matches("(?i).*:[0-9a-f-]{8,}")) return false;
        Matcher uuid = Pattern.compile("(?i)[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}").matcher(s);
        if (uuid.find() && uuid.end() - uuid.start() >= s.length() / 2) return false;
        if (s.contains("://") || s.contains("/") || s.contains("\\")) return false;
        if (s.matches("(?i).+\\.(txt|pdf|png|jpe?g|gif|webp|zip|tar|gz|json|xml|html?|java|js|ts|exe|apk)")) return false;
        int len = s.length();
        int digits = 0, uppers = 0, lowers = 0, symbols = 0, hyphens = 0;
        boolean allHexOrDash = true;
        for (int i = 0; i < len; i++) {
            char c = s.charAt(i);
            if (Character.isWhitespace(c)) return false;
            boolean isHex = (c >= '0' && c <= '9') || (c >= 'a' && c <= 'f') || (c >= 'A' && c <= 'F');
            if (!isHex && c != '-') allHexOrDash = false;
            if (c >= '0' && c <= '9') digits++;
            else if (c >= 'A' && c <= 'Z') uppers++;
            else if (c >= 'a' && c <= 'z') lowers++;
            else if (c == '-') { hyphens++; symbols++; }
            else symbols++;
        }
        if (allHexOrDash) return false;                       // git SHA / UUID / pure hex
        if (digits == 0 || (uppers + lowers) == 0) return false;

        // Ordinary lowercase kebab-case / dot-case identifiers like "fold8-keystore-check" or "polaclip-v2-release":
        // no uppercase, no special symbols, contains '-', and very few digits.
        if (uppers == 0 && symbols == hyphens && hyphens > 0 && digits <= 2) return false;

        // Require at least 20 chars unless mixed-case + digits + symbols (strong generated password)
        boolean strongShort = len <= 32 && uppers > 0 && lowers > 0 && digits > 0 && symbols > 0;
        if (len < 20 && !strongShort) return false;

        // Shannon entropy
        Map<Character, Integer> freq = new HashMap<>();
        for (int i = 0; i < len; i++) {
            char c = s.charAt(i);
            Integer prev = freq.get(c);
            freq.put(c, prev == null ? 1 : prev + 1);
        }
        double entropy = 0.0;
        for (int count : freq.values()) {
            double p = (double) count / len;
            entropy -= p * (Math.log(p) / Math.log(2.0));
        }
        double minEntropy = strongShort ? 3.2 : (len >= 24 ? 3.6 : 3.4);
        if (entropy < minEntropy) return false;

        // If purely lowercase + digits (no upper, no symbol), require >= 24 chars and >= 4 digits
        if (uppers == 0 && symbols == 0) {
            return len >= 24 && digits >= 4;
        }
        return true;
    }
}
