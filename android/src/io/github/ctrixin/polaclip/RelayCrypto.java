package io.github.ctrixin.polaclip;

import java.io.OutputStream;
import java.net.HttpURLConnection;
import java.net.URI;
import java.net.URL;
import java.net.URLDecoder;
import java.nio.charset.StandardCharsets;
import java.security.GeneralSecurityException;
import java.security.MessageDigest;
import java.security.SecureRandom;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.Base64;
import java.util.Collections;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import javax.crypto.Cipher;
import javax.crypto.spec.GCMParameterSpec;
import javax.crypto.spec.SecretKeySpec;

/**
 * End-to-end encryption for the public multi-room blind relay ({@code polaclip-relay}, protocol v2.1),
 * plus the CrossDesk-style LAN fast path. Pure JDK (zero Android imports) so JVM tests verify byte-for-byte
 * interoperability with macOS ({@code RelayCrypto.swift}) and Windows ({@code SyncProtocol.cs}).
 *
 * <p>Pairing URI: {@code polaclip://e2ee?relay=<url-encoded-base>&room=<room_id>&auth=<room_auth>&key=<e2ee_key>}
 * <ul>
 *   <li>{@code room_id}: 32 lowercase hex chars (16 random bytes)</li>
 *   <li>{@code room_auth}: 32 random bytes, base64url without {@code =} (43 chars); sent to relay as Bearer token</li>
 *   <li>{@code e2ee_key}: 32 random bytes, base64url without {@code =} (43 chars); NEVER sent to relay</li>
 * </ul>
 *
 * <p>Envelope: RFC 5116 AES-256-GCM, no AAD, 12-byte random nonce (standard base64),
 * {@code ciphertext || 16-byte tag} (standard base64).
 */
public final class RelayCrypto {
    private RelayCrypto() {}

    public static final String DEFAULT_PUBLIC_RELAY = "https://polaclip.evilsngx.ccwu.cc";
    public static final String PAIRING_HOST = "e2ee";
    public static final String ALGORITHM = "aes-256-gcm";
    public static final int NONCE_LENGTH = 12;
    public static final int TAG_LENGTH = 16;
    public static final int TAG_BITS = 128;
    public static final int KEY_LENGTH = 32;
    public static final int LAN_FAST_TIMEOUT_MS = 250;

    public static final String DISCLAIMER =
            "公共中继服务器（polaclip.evilsngx.ccwu.cc）仅做加密密文转发，不存储、不解密、不拦截任何数据；"
            + "端到端加密密钥仅保存在你的设备本地，同局域网设备自动优先直连。";

    private static final SecureRandom RNG = new SecureRandom();
    private static final String TRIM_CHARS = "\"'<>`";

    // ------------------------------------------------------------------ Room configuration

    public static final class RoomConfig {
        /** {@code https://polaclip.evilsngx.ccwu.cc} (no trailing slash). */
        public final String relay;
        public final String roomId;
        public final String roomAuth;
        public final String e2eeKey;

        public RoomConfig(String relay, String roomId, String roomAuth, String e2eeKey) {
            this.relay = relay == null ? "" : relay;
            this.roomId = roomId == null ? "" : roomId;
            this.roomAuth = roomAuth == null ? "" : roomAuth;
            this.e2eeKey = e2eeKey == null ? "" : e2eeKey;
        }

        /** {@code <relay>/r/<room_id>}: the base every {@code /api/*} path hangs off. */
        public String roomBaseUrl() {
            return relay + "/r/" + roomId;
        }

        public String pairingUri() {
            return "polaclip://" + PAIRING_HOST
                    + "?relay=" + pctEncode(relay)
                    + "&room=" + pctEncode(roomId)
                    + "&auth=" + pctEncode(roomAuth)
                    + "&key=" + pctEncode(e2eeKey);
        }

        public boolean isValid() {
            return normalizeRelay(relay) != null
                    && isValidRoomId(roomId)
                    && isValidSecret(roomAuth)
                    && isValidSecret(e2eeKey);
        }

        public String roomPrefix() {
            return roomId.length() >= 8 ? roomId.substring(0, 8) : roomId;
        }

        @Override
        public boolean equals(Object o) {
            if (this == o) return true;
            if (!(o instanceof RoomConfig)) return false;
            RoomConfig r = (RoomConfig) o;
            return relay.equals(r.relay) && roomId.equals(r.roomId)
                    && roomAuth.equals(r.roomAuth) && e2eeKey.equals(r.e2eeKey);
        }

        @Override
        public int hashCode() {
            return Arrays.hashCode(new Object[]{relay, roomId, roomAuth, e2eeKey});
        }
    }

    public static RoomConfig generateRoom() {
        return generateRoom(DEFAULT_PUBLIC_RELAY);
    }

    public static RoomConfig generateRoom(String relay) {
        String norm = normalizeRelay(relay);
        if (norm == null) norm = DEFAULT_PUBLIC_RELAY;
        return new RoomConfig(norm, hex(randomBytes(16)), base64url(randomBytes(KEY_LENGTH)),
                base64url(randomBytes(KEY_LENGTH)));
    }

    public static byte[] randomBytes(int n) {
        byte[] b = new byte[n];
        RNG.nextBytes(b);
        return b;
    }

    public static boolean isValidRoomId(String s) {
        if (s == null || s.length() != 32) return false;
        for (int i = 0; i < s.length(); i++) {
            char c = s.charAt(i);
            if (!((c >= '0' && c <= '9') || (c >= 'a' && c <= 'f'))) return false;
        }
        return true;
    }

    /** {@code room_auth} and {@code e2ee_key}: base64url (no padding) of exactly 32 bytes (43 chars). */
    public static boolean isValidSecret(String s) {
        if (s == null || s.length() != 43) return false;
        for (int i = 0; i < s.length(); i++) {
            if (!isBase64UrlChar(s.charAt(i))) return false;
        }
        byte[] raw = base64urlDecode(s);
        return raw != null && raw.length == KEY_LENGTH;
    }

    private static boolean isBase64UrlChar(char c) {
        return (c >= 'A' && c <= 'Z') || (c >= 'a' && c <= 'z')
                || (c >= '0' && c <= '9') || c == '-' || c == '_';
    }

    /** {@code http(s)://host[:port][/path]}, without trailing slash, query, fragment, or userinfo. */
    public static String normalizeRelay(String raw) {
        if (raw == null) return null;
        String t = raw.trim();
        if (t.isEmpty()) return null;
        try {
            URI u = new URI(t);
            String sch = u.getScheme();
            if (sch == null) return null;
            String lowSch = sch.toLowerCase(Locale.ROOT);
            if (!"https".equals(lowSch) && !"http".equals(lowSch)) return null;
            String host = u.getHost();
            if (host == null || host.isEmpty()) return null;
            String port = u.getPort() > 0 ? ":" + u.getPort() : "";
            String path = u.getRawPath() == null ? "" : u.getRawPath();
            String s = lowSch + "://" + host + port + path;
            while (s.endsWith("/")) s = s.substring(0, s.length() - 1);
            return s;
        } catch (Exception e) {
            return null;
        }
    }

    /** Parses {@code polaclip://e2ee?relay=…&room=…&auth=…&key=…}. Null for anything malformed. */
    public static RoomConfig parsePairingUri(String raw) {
        if (raw == null) return null;
        String s = stripQuotes(raw);
        if (s.isEmpty() || s.length() > 4096) return null;
        String low = s.toLowerCase(Locale.ROOT);
        String rest;
        if (low.startsWith("polaclip://e2ee?")) {
            rest = s.substring("polaclip://e2ee?".length());
        } else if (low.startsWith("polaclip://e2ee/?")) {
            rest = s.substring("polaclip://e2ee/?".length());
        } else {
            return null;
        }
        int frag = rest.indexOf('#');
        if (frag >= 0) rest = rest.substring(0, frag);
        String relayRaw = queryParam(rest, "relay");
        String roomRaw = queryParam(rest, "room");
        String authRaw = queryParam(rest, "auth");
        String keyRaw = queryParam(rest, "key");
        String relay = normalizeRelay(relayRaw);
        if (relay == null || roomRaw == null || authRaw == null || keyRaw == null) return null;
        RoomConfig cfg = new RoomConfig(relay, roomRaw.trim().toLowerCase(Locale.ROOT),
                authRaw.trim(), keyRaw.trim());
        return cfg.isValid() ? cfg : null;
    }

    // ------------------------------------------------------------------ base64url / hex / RFC 3986

    public static String base64url(byte[] data) {
        return Base64.getUrlEncoder().withoutPadding().encodeToString(data);
    }

    public static byte[] base64urlDecode(String s) {
        if (s == null) return null;
        String t = s.trim();
        if (t.isEmpty() || (t.length() % 4) == 1) return null;
        try {
            return Base64.getUrlDecoder().decode(t);
        } catch (IllegalArgumentException e) {
            return null;
        }
    }

    private static String hex(byte[] bytes) {
        StringBuilder sb = new StringBuilder(bytes.length * 2);
        for (byte b : bytes) sb.append(String.format(Locale.US, "%02x", b & 0xFF));
        return sb.toString();
    }

    /** RFC 3986 unreserved characters: A-Z a-z 0-9 - . _ ~; everything else is percent-encoded. */
    private static String pctEncode(String s) {
        byte[] bytes = s.getBytes(StandardCharsets.UTF_8);
        StringBuilder sb = new StringBuilder(bytes.length + 16);
        for (byte b : bytes) {
            int c = b & 0xFF;
            if ((c >= 'A' && c <= 'Z') || (c >= 'a' && c <= 'z') || (c >= '0' && c <= '9')
                    || c == '-' || c == '.' || c == '_' || c == '~') {
                sb.append((char) c);
            } else {
                sb.append(String.format(Locale.US, "%%%02X", c));
            }
        }
        return sb.toString();
    }

    private static String stripQuotes(String raw) {
        String s = raw.trim();
        while (!s.isEmpty() && TRIM_CHARS.indexOf(s.charAt(0)) >= 0) s = s.substring(1).trim();
        while (!s.isEmpty() && TRIM_CHARS.indexOf(s.charAt(s.length() - 1)) >= 0) {
            s = s.substring(0, s.length() - 1).trim();
        }
        return s;
    }

    private static String queryParam(String query, String key) {
        if (query == null || query.isEmpty()) return null;
        for (String kv : query.split("&")) {
            int eq = kv.indexOf('=');
            if (eq > 0 && kv.substring(0, eq).equals(key)) {
                try {
                    return URLDecoder.decode(kv.substring(eq + 1).replace("+", "%2B"), "UTF-8");
                } catch (Exception e) {
                    return null;
                }
            }
        }
        return null;
    }

    // ------------------------------------------------------------------ AES-256-GCM

    public static final class Sealed {
        public final String nonce;
        public final String ciphertext;
        public Sealed(String nonce, String ciphertext) {
            this.nonce = nonce;
            this.ciphertext = ciphertext;
        }
    }

    private static SecretKeySpec keySpec(String keyB64url) {
        byte[] raw = keyB64url == null ? null : base64urlDecode(keyB64url.trim());
        if (raw == null || raw.length != KEY_LENGTH) {
            throw new IllegalArgumentException("invalid E2EE key");
        }
        return new SecretKeySpec(raw, "AES");
    }

    /** Seals {@code plaintext} with a fresh random 12-byte nonce (RFC 5116 AES-256-GCM, no AAD). */
    public static Sealed seal(byte[] plaintext, String keyB64url) throws GeneralSecurityException {
        SecretKeySpec key = keySpec(keyB64url);
        byte[] nonce = randomBytes(NONCE_LENGTH);
        Cipher cipher = Cipher.getInstance("AES/GCM/NoPadding");
        cipher.init(Cipher.ENCRYPT_MODE, key, new GCMParameterSpec(TAG_BITS, nonce));
        byte[] ctAndTag = cipher.doFinal(plaintext);
        return new Sealed(
                Base64.getEncoder().encodeToString(nonce),
                Base64.getEncoder().encodeToString(ctAndTag));
    }

    /** Opens a sealed blob ({@code ciphertext || 16-byte tag}, standard base64). */
    public static byte[] open(String nonceB64, String ciphertextB64, String keyB64url)
            throws GeneralSecurityException {
        SecretKeySpec key = keySpec(keyB64url);
        byte[] nonce;
        byte[] ctAndTag;
        try {
            nonce = Base64.getDecoder().decode(nonceB64 == null ? "" : nonceB64.trim());
            ctAndTag = Base64.getDecoder().decode(ciphertextB64 == null ? "" : ciphertextB64.trim());
        } catch (IllegalArgumentException e) {
            throw new GeneralSecurityException("invalid base64", e);
        }
        if (nonce.length != NONCE_LENGTH) throw new GeneralSecurityException("invalid nonce length");
        if (ctAndTag.length < TAG_LENGTH) throw new GeneralSecurityException("ciphertext too short");
        Cipher cipher = Cipher.getInstance("AES/GCM/NoPadding");
        cipher.init(Cipher.DECRYPT_MODE, key, new GCMParameterSpec(TAG_BITS, nonce));
        return cipher.doFinal(ctAndTag);
    }

    // ------------------------------------------------------------------ Inner payload & Envelope

    public static final class InnerPayload {
        public final String kind;         // "text" | "image" | "otp"
        public final String text;
        public final String mime;
        public final String dataBase64;
        public final Double ttlSeconds;

        public InnerPayload(String kind, String text, String mime, String dataBase64, Double ttlSeconds) {
            this.kind = kind;
            this.text = text;
            this.mime = mime;
            this.dataBase64 = dataBase64;
            this.ttlSeconds = ttlSeconds;
        }

        public static InnerPayload text(String s) {
            return new InnerPayload("text", s, null, null, null);
        }

        public static InnerPayload image(byte[] bytes, String mime) {
            String m = (mime == null || mime.isEmpty()) ? "image/png" : mime;
            return new InnerPayload("image", null, m, Base64.getEncoder().encodeToString(bytes), null);
        }

        public static InnerPayload otp(String code, double ttl) {
            return new InnerPayload("otp", code, null, null, ttl);
        }

        public byte[] contentBytes() {
            if ("image".equals(kind)) {
                if (dataBase64 == null || dataBase64.isEmpty()) return null;
                try { return Base64.getDecoder().decode(dataBase64); } catch (IllegalArgumentException e) { return null; }
            }
            return text == null ? null : text.getBytes(StandardCharsets.UTF_8);
        }
    }

    public static byte[] encodeInner(InnerPayload inner) {
        Map<String, Object> m = new LinkedHashMap<>();
        if (inner.dataBase64 != null) m.put("data_base64", inner.dataBase64);
        m.put("kind", inner.kind);
        if (inner.mime != null) m.put("mime", inner.mime);
        if (inner.text != null) m.put("text", inner.text);
        if (inner.ttlSeconds != null) {
            double v = inner.ttlSeconds;
            if (v == Math.floor(v) && !Double.isInfinite(v)) m.put("ttl_seconds", (long) v);
            else m.put("ttl_seconds", v);
        }
        return MiniJson.stringify(m).getBytes(StandardCharsets.UTF_8);
    }

    public static InnerPayload decryptInner(String nonceB64, String ciphertextB64, String keyB64url)
            throws GeneralSecurityException {
        byte[] plain = open(nonceB64, ciphertextB64, keyB64url);
        Object parsed = MiniJson.tryParse(new String(plain, StandardCharsets.UTF_8));
        Map<String, Object> m = MiniJson.asObject(parsed);
        String kind = MiniJson.str(m, "kind", "");
        if (!"text".equals(kind) && !"image".equals(kind) && !"otp".equals(kind)) {
            throw new GeneralSecurityException("invalid inner payload kind");
        }
        String text = m.get("text") instanceof String ? (String) m.get("text") : null;
        String mime = m.get("mime") instanceof String ? (String) m.get("mime") : null;
        String dataB64 = m.get("data_base64") instanceof String ? (String) m.get("data_base64") : null;
        Double ttl = m.get("ttl_seconds") instanceof Number ? ((Number) m.get("ttl_seconds")).doubleValue() : null;
        return new InnerPayload(kind, text, mime, dataB64, ttl);
    }

    /** {@code sha256(room_id + ':' + plaintext)} (lowercase hex), matching macOS {@code RelayCrypto.contentHash}. */
    public static String contentHash(String roomId, byte[] plaintext) {
        try {
            MessageDigest md = MessageDigest.getInstance("SHA-256");
            md.update((roomId + ":").getBytes(StandardCharsets.UTF_8));
            if (plaintext != null) md.update(plaintext);
            return hex(md.digest());
        } catch (Exception e) {
            return "";
        }
    }

    public static final class EnvelopeResult {
        public final byte[] jsonBytes;
        public final String nonce;
        public final String ciphertext;
        public final String hash;
        public final int sizeBytes;
        public EnvelopeResult(byte[] jsonBytes, String nonce, String ciphertext, String hash, int sizeBytes) {
            this.jsonBytes = jsonBytes;
            this.nonce = nonce;
            this.ciphertext = ciphertext;
            this.hash = hash;
            this.sizeBytes = sizeBytes;
        }
    }

    /** Encrypts once: the exact same JSON envelope goes to LAN peers and to the relay. */
    public static EnvelopeResult makeEnvelope(InnerPayload inner, String roomId, String keyB64url,
                                              String device, String deviceId,
                                              String targetId, String targetName) throws GeneralSecurityException {
        byte[] plain = encodeInner(inner);
        Sealed sealed = seal(plain, keyB64url);
        byte[] content = inner.contentBytes();
        if (content == null) content = new byte[0];
        boolean isOtp = "otp".equals(inner.kind);
        String hash = isOtp
                ? contentHash(roomId, (sealed.nonce + sealed.ciphertext).getBytes(StandardCharsets.UTF_8))
                : contentHash(roomId, content);

        Map<String, Object> env = new LinkedHashMap<>();
        env.put("alg", ALGORITHM);
        env.put("ciphertext", sealed.ciphertext);
        env.put("device", device == null ? "" : device);
        env.put("device_id", deviceId == null ? "" : deviceId);
        if (isOtp) env.put("ephemeral", true);
        env.put("hash", hash);
        env.put("kind", "e2ee");
        env.put("meta_kind", inner.kind);
        env.put("nonce", sealed.nonce);
        env.put("platform", "android");
        env.put("size_bytes", content.length);
        if (targetName != null && !targetName.isEmpty()) env.put("target_device", targetName);
        if (targetId != null && !targetId.isEmpty()) env.put("target_device_id", targetId);
        if (isOtp) {
            double ttl = inner.ttlSeconds != null ? inner.ttlSeconds : 60.0;
            env.put("ttl_seconds", (long) ttl);
        }
        byte[] bytes = MiniJson.stringify(env).getBytes(StandardCharsets.UTF_8);
        return new EnvelopeResult(bytes, sealed.nonce, sealed.ciphertext, hash, content.length);
    }

    // ------------------------------------------------------------------ LAN fast path (CrossDesk-style)

    public static final class PeerLan {
        public final String id;
        public final String name;
        public final String lanUrl;
        public PeerLan(String id, String name, String lanUrl) {
            this.id = id == null ? "" : id;
            this.name = name == null ? "" : name;
            this.lanUrl = lanUrl == null ? "" : lanUrl;
        }
    }

    /** True for RFC 1918 private IPs, CGNAT/Tailscale (100.64/10), link-local (169.254/16), loopback, .local, .ts.net. */
    public static boolean isDirectLanOrTailscale(String rawUrl) {
        if (rawUrl == null || rawUrl.trim().isEmpty()) return false;
        try {
            URI u = new URI(rawUrl.trim());
            String host = u.getHost();
            if (host == null || host.isEmpty()) return false;
            String h = host.toLowerCase(Locale.ROOT);
            if (h.startsWith("[") && h.endsWith("]")) h = h.substring(1, h.length() - 1);
            if ("localhost".equals(h) || "::1".equals(h) || h.endsWith(".local") || h.endsWith(".ts.net")) return true;
            if (h.startsWith("fc") || h.startsWith("fd") || h.startsWith("fe80:")) return true;
            String[] parts = h.split("\\.");
            if (parts.length == 4) {
                int a = Integer.parseInt(parts[0]);
                int b = Integer.parseInt(parts[1]);
                int c = Integer.parseInt(parts[2]);
                int d = Integer.parseInt(parts[3]);
                if (a < 0 || a > 255 || b < 0 || b > 255 || c < 0 || c > 255 || d < 0 || d > 255) return false;
                if (a == 10 || a == 127) return true;
                if (a == 192 && b == 168) return true;
                if (a == 172 && b >= 16 && b <= 31) return true;
                if (a == 100 && b >= 64 && b <= 127) return true; // Tailscale / CGNAT
                if (a == 169 && b == 254) return true;            // link-local
            }
            return false;
        } catch (Exception e) {
            return false;
        }
    }

    /** Normalizes a {@code lan_url} we are willing to post room auth to, or null if untrusted / own. */
    public static String usableLanUrl(String raw, String ownLanUrl) {
        String norm = normalizeRelay(raw);
        if (norm == null || !isDirectLanOrTailscale(norm)) return null;
        if (ownLanUrl != null && !ownLanUrl.isEmpty() && norm.equals(ownLanUrl)) return null;
        return norm;
    }

    /**
     * Computes LAN direct targets; empty list means use the E2EE relay directly.
     * - Targeted: that peer's usable {@code lan_url}, else relay.
     * - Broadcast: LAN only when EVERY online peer has a usable {@code lan_url} (so nobody misses the clip).
     */
    public static List<String> planLanUrls(String targetId, String targetName, List<PeerLan> peers, String ownLanUrl) {
        if (peers == null || peers.isEmpty()) return Collections.emptyList();
        boolean targeted = (targetId != null && !targetId.isEmpty()) || (targetName != null && !targetName.isEmpty());
        if (targeted) {
            for (PeerLan p : peers) {
                boolean match = (targetId != null && !targetId.isEmpty() && targetId.equalsIgnoreCase(p.id))
                        || ((targetId == null || targetId.isEmpty()) && targetName != null && targetName.equalsIgnoreCase(p.name));
                if (match) {
                    String u = usableLanUrl(p.lanUrl, ownLanUrl);
                    return u != null ? Collections.singletonList(u) : Collections.emptyList();
                }
            }
            return Collections.emptyList();
        }
        List<String> urls = new ArrayList<>();
        for (PeerLan p : peers) {
            String u = usableLanUrl(p.lanUrl, ownLanUrl);
            if (u == null) return Collections.emptyList();
            if (!urls.contains(u)) urls.add(u);
        }
        return urls;
    }

    /** One {@code POST <lanUrl>/api/clip} with 250ms timeout; true on 2xx. */
    public static boolean postLanDirect(String lanUrl, byte[] body, String auth,
                                        String deviceName, String deviceId, int timeoutMs) {
        HttpURLConnection conn = null;
        try {
            conn = (HttpURLConnection) new URL(lanUrl + "/api/clip").openConnection();
            conn.setRequestMethod("POST");
            conn.setConnectTimeout(timeoutMs);
            conn.setReadTimeout(timeoutMs);
            conn.setDoOutput(true);
            conn.setFixedLengthStreamingMode(body.length);
            conn.setRequestProperty("Authorization", "Bearer " + auth);
            conn.setRequestProperty("Content-Type", "application/json");
            if (deviceName != null && !deviceName.isEmpty()) conn.setRequestProperty("X-Device", deviceName);
            if (deviceId != null && !deviceId.isEmpty()) conn.setRequestProperty("X-Device-Id", deviceId);
            conn.setRequestProperty("X-Platform", "android");
            try (OutputStream os = conn.getOutputStream()) {
                os.write(body);
            }
            int code = conn.getResponseCode();
            return code >= 200 && code < 300;
        } catch (Exception e) {
            return false;
        } finally {
            if (conn != null) conn.disconnect();
        }
    }
}
