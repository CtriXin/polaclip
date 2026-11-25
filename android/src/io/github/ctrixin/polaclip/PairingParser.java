package io.github.ctrixin.polaclip;

import java.net.URI;
import java.nio.charset.StandardCharsets;
import java.util.ArrayList;
import java.util.Base64;
import java.util.List;
import java.util.Locale;
import java.util.regex.Matcher;
import java.util.regex.Pattern;

/**
 * Parses every pairing format into {hub, token} without touching any state (pure Java, JVM-testable).
 * The same canonical vectors are checked on every platform ({@code android/tests/PairingVectorsTest}):
 * <ul>
 *   <li>{@code polaclip://pair?hub=<url-encoded>&token=<token>} — what the macOS QR / copy button generates</li>
 *   <li>{@code polaclip://pair?data=<base64 json>} and {@code polaclip://<base64 json {"hub","token"}>},
 *       {@code clipsync://<same>} (Clipline-era hubs)</li>
 *   <li>{@code http(s)://host[:port][/path]/#pair=<token>} (URL fragment: never sent to a server / access log)
 *       and legacy {@code ...?pair=<token>}</li>
 *   <li>raw JSON {@code {"hub":"…","token":"…"}}</li>
 *   <li>a bare hub URL followed by the token on the next line / after whitespace ("http://h:8765 TOKEN")</li>
 * </ul>
 * {@code polaclip://e2ee?relay=…&room=…&auth=…&key=…} (E2EE relay invite) is recognised by {@link #isE2eeInvite}
 * but is NOT a hub pairing: {@link #parse} returns null for it so it can never half-configure sync.
 * Callers must show {@link #parse}'s hub to the user and get an explicit confirmation before applying it.
 */
public final class PairingParser {
    private PairingParser() {}

    private static final Pattern HUB = Pattern.compile("\"hub\"\\s*:\\s*\"((?:[^\"\\\\]|\\\\.)*)\"");
    private static final Pattern TOKEN = Pattern.compile("\"token\"\\s*:\\s*\"((?:[^\"\\\\]|\\\\.)*)\"");
    private static final String TRIM_CHARS = "\"'<>`";

    /** True for a {@code polaclip://e2ee?…} relay invite (not a classic hub pairing). */
    public static boolean isE2eeInvite(String raw) {
        if (raw == null) return false;
        String s = strip(raw).toLowerCase(Locale.ROOT);
        return s.startsWith("polaclip://e2ee?") || s.startsWith("polaclip://e2ee/?") || s.equals("polaclip://e2ee");
    }

    /** Parses a {@code polaclip://e2ee?relay=…&room=…&auth=…&key=…} invite, or null if malformed. */
    public static RelayCrypto.RoomConfig parseE2ee(String raw) {
        return RelayCrypto.parsePairingUri(raw);
    }

    /** Confirmation dialog text for joining an E2EE relay room (pure, JVM-testable). */
    public static String confirmE2eeMessage(RelayCrypto.RoomConfig cfg, String currentSummary, boolean currentlyPaired) {
        StringBuilder sb = new StringBuilder();
        sb.append("中继服务器（完整地址）：\n").append(cfg.relay).append("\n");
        sb.append("加密房间：").append(cfg.roomPrefix()).append("…（AES-256-GCM 端到端加密）\n\n");
        if (isPlainHttp(cfg.relay)) {
            sb.append("注意：此中继地址使用明文 HTTP 传输，请仅在可信网络内使用。\n\n");
        }
        if (currentlyPaired) {
            sb.append("注意：将替换现有配对");
            if (currentSummary != null && !currentSummary.isEmpty()) {
                sb.append("（当前：").append(currentSummary.replace(",", "、")).append("）");
            }
            sb.append("。\n\n");
        }
        sb.append(RelayCrypto.DISCLAIMER).append("\n\n");
        sb.append("确认后，本机的剪贴板内容将在本地加密后同步到此房间。若非您本人发起，请点取消。");
        return sb.toString();
    }

    /** @return {hub, token} or null when {@code raw} is not a well-formed pairing payload. */
    public static String[] parse(String raw) {
        if (raw == null) return null;
        String s = strip(raw);
        if (s.isEmpty() || s.length() > 4096) return null;
        if (isE2eeInvite(s)) return null;
        String lower = s.toLowerCase(Locale.ROOT);
        String hub = null, token = null;
        String scheme = lower.startsWith("polaclip://") ? "polaclip://" : (lower.startsWith("clipsync://") ? "clipsync://" : null);
        try {
            if (scheme != null) {
                String rest = s.substring(scheme.length());
                String restLower = rest.toLowerCase(Locale.ROOT);
                if (restLower.startsWith("pair?") || restLower.startsWith("pair/?")) {
                    String query = rest.substring(rest.indexOf('?') + 1);
                    int hash = query.indexOf('#');
                    if (hash >= 0) query = query.substring(0, hash);
                    hub = param(query, "hub");
                    token = param(query, "token");
                    if (hub == null || token == null) {
                        String data = param(query, "data");
                        if (data == null) return null;
                        String json = new String(decodeBase64(data), StandardCharsets.UTF_8);
                        hub = firstGroup(HUB, json);
                        token = firstGroup(TOKEN, json);
                    }
                } else {
                    String json = new String(decodeBase64(rest.replaceAll("/+$", "")), StandardCharsets.UTF_8);
                    hub = firstGroup(HUB, json);
                    token = firstGroup(TOKEN, json);
                }
            } else if (s.startsWith("{")) {
                hub = firstGroup(HUB, s);
                token = firstGroup(TOKEN, s);
            } else {
                String[] parts = s.split("\\s+");
                if (parts.length == 2 && (parts[0].toLowerCase(Locale.ROOT).startsWith("http://")
                        || parts[0].toLowerCase(Locale.ROOT).startsWith("https://"))) {
                    // "http://host:8765 TOKEN" / two lines: a bare hub URL plus its token.
                    hub = parts[0];
                    token = parts[1];
                } else if (parts.length == 1) {
                    URI uri = new URI(s);
                    String sch = uri.getScheme();
                    if (sch == null || !(sch.equalsIgnoreCase("http") || sch.equalsIgnoreCase("https")) || uri.getHost() == null) return null;
                    token = param(uri.getRawFragment(), "pair");
                    if (token == null) token = param(uri.getRawQuery(), "pair");
                    String port = uri.getPort() > 0 ? ":" + uri.getPort() : "";
                    String path = uri.getRawPath() == null ? "" : uri.getRawPath();
                    hub = sch.toLowerCase(Locale.ROOT) + "://" + uri.getHost() + port + path;
                } else {
                    return null;
                }
            }
        } catch (Exception e) {
            return null;
        }
        hub = normalizeHubs(hub);
        token = cleanToken(token);
        if (hub == null || token == null) return null;
        return new String[]{hub, token};
    }

    /** True when any hub of a (comma-separated) list is plaintext {@code http://}. */
    public static boolean isPlainHttp(String hubs) {
        if (hubs == null) return false;
        for (String h : hubs.split(",")) if (h.trim().toLowerCase(Locale.ROOT).startsWith("http://")) return true;
        return false;
    }

    /** The confirmation text every pairing entry point shows (pure, so the wording is the same everywhere). */
    public static String confirmMessage(String hubs, String currentHubs, boolean currentlyPaired) {
        StringBuilder sb = new StringBuilder();
        sb.append("目标 Hub 地址（完整）：\n").append(hubs.replace(",", "\n")).append("\n\n");
        if (PairingParser.isPlainHttp(hubs)) {
            sb.append("⚠ 此地址是明文 HTTP（未加密）：同一网络上的其他人可能看到剪贴板内容和 Token。仅在可信的局域网 / Tailscale 内确认。\n\n");
        }
        if (currentlyPaired) {
            sb.append("⚠ 将替换现有配对");
            if (currentHubs != null && !currentHubs.isEmpty() && !currentHubs.equals(hubs)) {
                sb.append("（当前：").append(currentHubs.replace(",", "、")).append("）");
            }
            sb.append("。\n\n");
        }
        sb.append("确认后，本机的剪贴板内容将同步到此服务器。若非您本人发起，请点取消。");
        return sb.toString();
    }

    /** The canonical {@code polaclip://pair?hub=…&token=…} code (same as macOS {@code CrossSync.pairingCode}). */
    public static String buildPairingCode(String hubs, String token) {
        if (hubs == null || token == null || hubs.isEmpty() || token.isEmpty()) return "";
        try {
            return "polaclip://pair?hub=" + java.net.URLEncoder.encode(hubs, "UTF-8")
                    + "&token=" + java.net.URLEncoder.encode(token, "UTF-8");
        } catch (Exception e) {
            return "";
        }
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

    private static String strip(String raw) {
        String s = raw.trim();
        while (!s.isEmpty() && TRIM_CHARS.indexOf(s.charAt(0)) >= 0) s = s.substring(1).trim();
        while (!s.isEmpty() && TRIM_CHARS.indexOf(s.charAt(s.length() - 1)) >= 0) s = s.substring(0, s.length() - 1).trim();
        return s;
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
                try {
                    // URLDecoder turns '+' into ' '; in a token '+' is literal unless percent-encoded.
                    return java.net.URLDecoder.decode(kv.substring(eq + 1).replace("+", "%2B"), "UTF-8");
                } catch (Exception e) {
                    return null;
                }
            }
        }
        return null;
    }
}
