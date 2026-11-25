package io.github.ctrixin.polaclip;

import java.net.URI;
import java.nio.charset.StandardCharsets;
import java.util.ArrayList;
import java.util.Base64;
import java.util.List;
import java.util.regex.Matcher;
import java.util.regex.Pattern;

/**
 * Parses every pairing format into {hub, token} without touching any state (pure Java, JVM-testable):
 * <ul>
 *   <li>{@code polaclip://<base64 json {"hub","token"}>} and {@code clipsync://<same>} (hub-generated QR)</li>
 *   <li>{@code http(s)://host[:port][/path]/#pair=<token>} (URL fragment: never sent to a server / access log)</li>
 *   <li>legacy {@code ...?pair=<token>}</li>
 * </ul>
 * Callers must show {@link #parse}'s hub to the user and get an explicit confirmation before applying it.
 */
public final class PairingParser {
    private PairingParser() {}

    private static final Pattern HUB = Pattern.compile("\"hub\"\\s*:\\s*\"((?:[^\"\\\\]|\\\\.)*)\"");
    private static final Pattern TOKEN = Pattern.compile("\"token\"\\s*:\\s*\"((?:[^\"\\\\]|\\\\.)*)\"");

    /** @return {hub, token} or null when {@code raw} is not a well-formed pairing payload. */
    public static String[] parse(String raw) {
        if (raw == null) return null;
        String s = raw.trim();
        if (s.isEmpty() || s.length() > 4096) return null;
        String lower = s.toLowerCase(java.util.Locale.ROOT);
        String scheme = lower.startsWith("polaclip://") ? "polaclip://" : (lower.startsWith("clipsync://") ? "clipsync://" : null);
        String hub = null, token = null;
        if (scheme != null) {
            try {
                byte[] decoded = decodeBase64(s.substring(scheme.length()));
                String json = new String(decoded, StandardCharsets.UTF_8);
                hub = firstGroup(HUB, json);
                token = firstGroup(TOKEN, json);
            } catch (Exception e) {
                return null;
            }
        } else {
            try {
                URI uri = new URI(s);
                String sch = uri.getScheme();
                if (sch == null || !(sch.equalsIgnoreCase("http") || sch.equalsIgnoreCase("https")) || uri.getHost() == null) return null;
                token = param(uri.getRawFragment(), "pair");
                if (token == null) token = param(uri.getRawQuery(), "pair");
                String port = uri.getPort() > 0 ? ":" + uri.getPort() : "";
                String path = uri.getRawPath() == null ? "" : uri.getRawPath();
                hub = sch.toLowerCase(java.util.Locale.ROOT) + "://" + uri.getHost() + port + path;
            } catch (Exception e) {
                return null;
            }
        }
        hub = normalizeHubs(hub);
        token = cleanToken(token);
        if (hub == null || token == null) return null;
        return new String[]{hub, token};
    }

    /** Comma-separated list of http(s) hub URLs, each trimmed and without trailing slashes; null if any is invalid. */
    public static String normalizeHubs(String hubs) {
        if (hubs == null) return null;
        List<String> out = new ArrayList<>();
        for (String part : hubs.split(",")) {
            String h = part.trim().replaceAll("/+$", "");
            if (h.isEmpty()) continue;
            try {
                URI u = new URI(h);
                String sch = u.getScheme();
                if (sch == null || !(sch.equalsIgnoreCase("http") || sch.equalsIgnoreCase("https"))
                        || u.getHost() == null || u.getRawFragment() != null || u.getRawUserInfo() != null) return null;
            } catch (Exception e) {
                return null;
            }
            out.add(h);
        }
        if (out.isEmpty()) return null;
        StringBuilder sb = new StringBuilder();
        for (int i = 0; i < out.size(); i++) {
            if (i > 0) sb.append(',');
            sb.append(out.get(i));
        }
        return sb.toString();
    }

    /** A token is a short opaque string with no whitespace / control characters. */
    public static String cleanToken(String t) {
        if (t == null) return null;
        t = t.trim();
        if (t.isEmpty() || t.length() > 512) return null;
        for (int i = 0; i < t.length(); i++) {
            char c = t.charAt(i);
            if (c <= 0x20 || c == 0x7f) return null;
        }
        return t;
    }

    private static byte[] decodeBase64(String b64) {
        String s = b64.trim().replace('-', '+').replace('_', '/');
        return Base64.getMimeDecoder().decode(s);
    }

    private static String firstGroup(Pattern p, String json) {
        Matcher m = p.matcher(json);
        return m.find() ? unescape(m.group(1)) : null;
    }

    private static String unescape(String s) {
        if (s.indexOf('\\') < 0) return s;
        StringBuilder sb = new StringBuilder(s.length());
        for (int i = 0; i < s.length(); i++) {
            char c = s.charAt(i);
            if (c != '\\' || i + 1 >= s.length()) { sb.append(c); continue; }
            char n = s.charAt(++i);
            switch (n) {
                case 'n': sb.append('\n'); break;
                case 't': sb.append('\t'); break;
                case 'r': sb.append('\r'); break;
                case 'u':
                    if (i + 4 < s.length()) {
                        try { sb.append((char) Integer.parseInt(s.substring(i + 1, i + 5), 16)); i += 4; break; }
                        catch (NumberFormatException ignored) {}
                    }
                    sb.append('u');
                    break;
                default: sb.append(n); // \" \\ \/
            }
        }
        return sb.toString();
    }

    private static String param(String encoded, String key) {
        if (encoded == null || encoded.isEmpty()) return null;
        for (String kv : encoded.split("&")) {
            int eq = kv.indexOf('=');
            if (eq > 0 && kv.substring(0, eq).equals(key)) {
                try { return java.net.URLDecoder.decode(kv.substring(eq + 1), "UTF-8"); }
                catch (Exception e) { return null; }
            }
        }
        return null;
    }
}
