package io.github.ctrixin.polaclip;

import java.net.URI;
import java.net.URLDecoder;
import java.nio.charset.StandardCharsets;
import java.security.PrivateKey;
import java.util.LinkedHashMap;
import java.util.Locale;
import java.util.Map;

/** Pure Java crypto and URI helpers for the cross-platform temporary session protocol. */
public final class TempCrypto {
    private TempCrypto() {}

    public static final class Invite {
        public final String relay;
        public final String sessionId;
        public final byte[] roomKey;

        Invite(String relay, String sessionId, byte[] roomKey) {
            this.relay = relay;
            this.sessionId = sessionId;
            this.roomKey = roomKey;
        }
    }

    public static final class Sealed {
        public final String nonce;
        public final String sealed;

        Sealed(String nonce, String sealed) {
            this.nonce = nonce;
            this.sealed = sealed;
        }
    }

    public static byte[] deriveWrapKey(byte[] sharedSecret, String sessionId) {
        return V3Crypto.hkdfExpand(V3Crypto.hkdfExtract(V3Crypto.utf8(sessionId), sharedSecret),
                V3Crypto.utf8("polaclip-temp-v1-wrap"), 32);
    }

    public static byte[] deriveClipKey(byte[] roomKey, String sessionId) {
        return V3Crypto.hkdfExpand(V3Crypto.hkdfExtract(V3Crypto.utf8(sessionId), roomKey),
                V3Crypto.utf8("polaclip-temp-v1-clip"), 32);
    }

    public static Sealed sealRoomKey(byte[] roomKey, byte[] sharedSecret, String sessionId,
                                     String targetMemberId) throws V3Crypto.V3Exception {
        if (roomKey == null || roomKey.length != 32 || sharedSecret == null || sharedSecret.length != 32) {
            throw new V3Crypto.V3Exception("format");
        }
        byte[] nonce = V3Crypto.random(12);
        byte[] aad = V3Crypto.utf8("grant|" + sessionId + "|" + targetMemberId);
        return new Sealed(V3Crypto.b64u(nonce), V3Crypto.b64u(V3Crypto.gcmSeal(deriveWrapKey(sharedSecret, sessionId),
                nonce, roomKey, aad)));
    }

    public static byte[] openRoomKey(String nonce, String sealed, byte[] sharedSecret, String sessionId,
                                     String targetMemberId) throws V3Crypto.V3Exception {
        byte[] n = V3Crypto.b64uDecode(nonce, 12);
        byte[] box = V3Crypto.b64uDecode(sealed);
        if (n == null || box == null || box.length < 16 || sharedSecret == null || sharedSecret.length != 32) {
            throw new V3Crypto.V3Exception("format");
        }
        return V3Crypto.gcmOpen(deriveWrapKey(sharedSecret, sessionId), n, box,
                V3Crypto.utf8("grant|" + sessionId + "|" + targetMemberId));
    }

    public static Sealed sealClip(byte[] innerJson, byte[] roomKey, String sessionId, String senderId,
                                   String metaKind) throws V3Crypto.V3Exception {
        if (roomKey == null || roomKey.length != 32 || innerJson == null) throw new V3Crypto.V3Exception("format");
        byte[] nonce = V3Crypto.random(12);
        byte[] box = V3Crypto.gcmSeal(deriveClipKey(roomKey, sessionId), nonce, innerJson,
                V3Crypto.utf8("clip|" + sessionId + "|" + senderId + "|" + metaKind));
        return new Sealed(V3Crypto.b64u(nonce), V3Crypto.b64u(box));
    }

    public static byte[] openClip(String nonce, String ciphertext, byte[] roomKey, String sessionId,
                                  String senderId, String metaKind) throws V3Crypto.V3Exception {
        byte[] n = V3Crypto.b64uDecode(nonce, 12);
        byte[] box = V3Crypto.b64uDecode(ciphertext);
        if (n == null || box == null || box.length < 16 || roomKey == null || roomKey.length != 32) {
            throw new V3Crypto.V3Exception("format");
        }
        return V3Crypto.gcmOpen(deriveClipKey(roomKey, sessionId), n, box,
                V3Crypto.utf8("clip|" + sessionId + "|" + senderId + "|" + metaKind));
    }

    public static Invite parseInviteLink(String raw) {
        if (raw == null) return null;
        try {
            URI uri = URI.create(raw.trim());
            if (!"polaclip".equalsIgnoreCase(uri.getScheme()) || !"temp".equalsIgnoreCase(uri.getHost())) return null;
            Map<String, String> q = query(uri.getRawQuery());
            String relay = q.get("r"), sid = q.get("s"), key = q.get("k");
            byte[] roomKey = V3Crypto.b64uDecode(key, 32);
            String base = V3Crypto.normalizeBase(relay);
            if (base == null || !V3Crypto.isHex32(sid) || roomKey == null) return null;
            return new Invite(base, sid, roomKey);
        } catch (RuntimeException e) {
            return null;
        }
    }

    public static String buildInviteLink(String relay, String sessionId, byte[] roomKey) {
        String base = V3Crypto.normalizeBase(relay);
        if (base == null || !V3Crypto.isHex32(sessionId) || roomKey == null || roomKey.length != 32) return "";
        return "polaclip://temp?r=" + pct(base) + "&s=" + sessionId + "&k=" + pct(V3Crypto.b64u(roomKey));
    }

    public static String normalizeCode(String raw) {
        if (raw == null) return "";
        StringBuilder b = new StringBuilder();
        for (char c : raw.toUpperCase(Locale.ROOT).toCharArray()) {
            if (c != '-' && c != ' ' && c != '_') b.append(c);
        }
        return b.toString();
    }

    public static String formatCode(String raw) {
        String n = normalizeCode(raw);
        return n.length() == 6 ? n.substring(0, 3) + "-" + n.substring(3) : n;
    }

    private static Map<String, String> query(String raw) {
        Map<String, String> out = new LinkedHashMap<>();
        if (raw == null) return out;
        for (String part : raw.split("&", -1)) {
            int at = part.indexOf('=');
            if (at <= 0) continue;
            String k = URLDecoder.decode(part.substring(0, at), StandardCharsets.UTF_8);
            String v = URLDecoder.decode(part.substring(at + 1), StandardCharsets.UTF_8);
            if (!out.containsKey(k)) out.put(k, v);
        }
        return out;
    }

    private static String pct(String value) {
        return java.net.URLEncoder.encode(value, StandardCharsets.UTF_8).replace("+", "%20").replace("%2F", "%2F");
    }
}
