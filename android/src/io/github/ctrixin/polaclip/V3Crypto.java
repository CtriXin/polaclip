package io.github.ctrixin.polaclip;

import java.math.BigInteger;
import java.net.URI;
import java.nio.charset.StandardCharsets;
import java.security.KeyFactory;
import java.security.KeyPair;
import java.security.KeyPairGenerator;
import java.security.MessageDigest;
import java.security.PrivateKey;
import java.security.PublicKey;
import java.security.SecureRandom;
import java.security.interfaces.ECPublicKey;
import java.security.spec.ECGenParameterSpec;
import java.security.spec.ECParameterSpec;
import java.security.spec.ECPoint;
import java.security.spec.ECPublicKeySpec;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.HashMap;
import java.util.HashSet;
import java.util.Iterator;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.Set;
import javax.crypto.Cipher;
import javax.crypto.KeyAgreement;
import javax.crypto.Mac;
import javax.crypto.spec.GCMParameterSpec;
import javax.crypto.spec.SecretKeySpec;

/**
 * PolaClip Sync Protocol v3 (PROTOCOL_V3.md v3.0-rc3) primitives and wire formats. Pure Java JCA, zero
 * dependencies, no Android classes (runs unchanged on Android API 26+ and on a plain JDK 17 for the §14 vectors).
 *
 * <p>AES-256-GCM with AAD, HKDF-SHA256 (hand-written, RFC 5869), HMAC-SHA256 request signing, binary inner framing,
 * 11-line envelope AAD, encrypted mailbox / grant / lan_hint, P-256 ECDH with explicit on-curve validation of the
 * 65-byte uncompressed peer key (§7.2, §13), 6-digit SAS, {@code polaclip://v3/pair} URI, replay window.
 */
public final class V3Crypto {
    private V3Crypto() {}

    public static final int VERSION = 3;
    public static final int MAX_BODY = 16_777_216;
    public static final int MAX_HEADER = 4096;
    public static final int MAX_RAW_BYTES = 12_574_720;
    public static final int ENVELOPE_OVERHEAD = 4 + 4096 + 16;
    public static final long MAX_SEQ = (1L << 53) - 1;
    public static final int MAX_TTL_SECONDS = 3600;
    public static final int MAX_LAN_HINT = 256;
    public static final long SKEW_SECONDS = 60;
    public static final int PAIR_WINDOW_SECONDS = 120;
    public static final int COMMIT_QUOTA_PER_MODE = 3;
    public static final int SAS_ATTEMPTS = 3;
    public static final int MAX_PAIR_NAME = 64;
    public static final Set<String> PLATFORMS = set("macos", "windows", "android", "ios");
    public static final Set<String> IMAGE_MIMES = set("image/png", "image/jpeg", "image/gif", "image/webp", "image/heic", "image/tiff");
    public static final List<String> ENVELOPE_FIELDS = Arrays.asList("v", "kind", "alg", "room_id", "key_epoch",
            "sender_device_id", "instance_id", "seq", "ts", "meta_kind", "ephemeral", "ttl_seconds", "target_device_id",
            "nonce", "ciphertext");

    /** Any v3 format / authentication failure (never carries content). */
    public static final class V3Exception extends Exception {
        private static final long serialVersionUID = 3L;
        public V3Exception(String m) { super(m); }
    }

    private static final SecureRandom RNG = new SecureRandom();

    private static Set<String> set(String... s) { return new HashSet<>(Arrays.asList(s)); }

    // ------------------------------------------------------------------ bytes / encodings (§2)

    public static byte[] random(int n) {
        byte[] b = new byte[n];
        RNG.nextBytes(b);
        return b;
    }

    public static byte[] utf8(String s) { return s.getBytes(StandardCharsets.UTF_8); }

    public static String str(byte[] b) { return new String(b, StandardCharsets.UTF_8); }

    public static byte[] concat(byte[]... parts) {
        int n = 0;
        for (byte[] p : parts) n += p.length;
        byte[] out = new byte[n];
        int o = 0;
        for (byte[] p : parts) { System.arraycopy(p, 0, out, o, p.length); o += p.length; }
        return out;
    }

    public static String b64u(byte[] b) { return java.util.Base64.getUrlEncoder().withoutPadding().encodeToString(b); }

    /** Strict base64url without padding: rejects '=', '+', '/', whitespace, non-canonical tails; {@code len} -1 = any. */
    public static byte[] b64uDecode(String s, int len) {
        if (s == null) return null;
        for (int i = 0; i < s.length(); i++) {
            char c = s.charAt(i);
            boolean ok = (c >= 'A' && c <= 'Z') || (c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') || c == '-' || c == '_';
            if (!ok) return null;
        }
        if (s.length() % 4 == 1) return null;
        byte[] out;
        try { out = java.util.Base64.getUrlDecoder().decode(s); } catch (IllegalArgumentException e) { return null; }
        if (!b64u(out).equals(s)) return null;      // non-zero trailing bits (Go RawURLEncoding.Strict)
        if (len >= 0 && out.length != len) return null;
        return out;
    }

    public static byte[] b64uDecode(String s) { return b64uDecode(s, -1); }

    private static final char[] HEX = "0123456789abcdef".toCharArray();

    public static String hex(byte[] b) {
        char[] c = new char[b.length * 2];
        for (int i = 0; i < b.length; i++) { c[2 * i] = HEX[(b[i] >> 4) & 15]; c[2 * i + 1] = HEX[b[i] & 15]; }
        return new String(c);
    }

    public static byte[] hexDecode(String s) {
        if (s == null || s.length() % 2 != 0) return null;
        byte[] out = new byte[s.length() / 2];
        for (int i = 0; i < out.length; i++) {
            int hi = Character.digit(s.charAt(2 * i), 16), lo = Character.digit(s.charAt(2 * i + 1), 16);
            if (hi < 0 || lo < 0) return null;
            out[i] = (byte) ((hi << 4) | lo);
        }
        return out;
    }

    /** {@code ^[0-9a-f]{32}$} (room_id / device_id, §2). */
    public static boolean isHex32(String s) {
        if (s == null || s.length() != 32) return false;
        for (int i = 0; i < 32; i++) {
            char c = s.charAt(i);
            if (!((c >= '0' && c <= '9') || (c >= 'a' && c <= 'f'))) return false;
        }
        return true;
    }

    public static String randomHex32() { return hex(random(16)); }

    public static byte[] u32be(long v) {
        return new byte[]{(byte) (v >>> 24), (byte) (v >>> 16), (byte) (v >>> 8), (byte) v};
    }

    /** {@code LP(x) = u16be(len(x)) ‖ x}. */
    public static byte[] lp(byte[] x) {
        return concat(new byte[]{(byte) (x.length >>> 8), (byte) x.length}, x);
    }

    /** Joins with '\n', no trailing newline. */
    public static byte[] lines(String... parts) { return utf8(String.join("\n", parts)); }

    public static boolean equal(byte[] a, byte[] b) { return a != null && b != null && MessageDigest.isEqual(a, b); }

    /** Exact JSON string literal (same escaping as Go encoding/json with SetEscapeHTML(false) for our inputs). */
    public static String jsonString(String s) {
        StringBuilder sb = new StringBuilder(s.length() + 2).append('"');
        for (int i = 0; i < s.length(); i++) {
            char c = s.charAt(i);
            switch (c) {
                case '"': sb.append("\\\""); break;
                case '\\': sb.append("\\\\"); break;
                case '\n': sb.append("\\n"); break;
                case '\r': sb.append("\\r"); break;
                case '\t': sb.append("\\t"); break;
                default:
                    if (c < 0x20 || c == 0x2028 || c == 0x2029) sb.append(String.format(Locale.ROOT, "\\u%04x", (int) c));
                    else sb.append(c);
            }
        }
        return sb.append('"').toString();
    }

    /** JSON object or null (never throws). */
    public static Map<String, Object> parseObject(byte[] b) {
        if (b == null) return null;
        Object o = MiniJson.tryParse(str(b));
        return o instanceof Map ? MiniJson.asObject(o) : null;
    }

    public static Map<String, Object> parseObject(String s) { return s == null ? null : parseObject(utf8(s)); }

    /** Integral JSON number or null. */
    public static Long jlong(Object o) {
        if (o instanceof Long || o instanceof Integer) return ((Number) o).longValue();
        if (o instanceof Double) {
            double d = (Double) o;
            if (d == Math.rint(d) && Math.abs(d) < 9.007199254740992E15) return (long) d;
        }
        return null;
    }

    // ------------------------------------------------------------------ SHA-256 / HMAC / HKDF / GCM

    public static byte[] sha256(byte[]... parts) {
        try {
            MessageDigest md = MessageDigest.getInstance("SHA-256");
            for (byte[] p : parts) md.update(p);
            return md.digest();
        } catch (Exception e) { throw new IllegalStateException(e); }
    }

    public static byte[] hmac(byte[] key, byte[]... parts) {
        try {
            Mac m = Mac.getInstance("HmacSHA256");
            // SecretKeySpec rejects an empty key; RFC 2104 zero-pads keys to the block size, so 64 zero bytes is identical.
            m.init(new SecretKeySpec(key.length == 0 ? new byte[64] : key, "HmacSHA256"));
            for (byte[] p : parts) m.update(p);
            return m.doFinal();
        } catch (Exception e) { throw new IllegalStateException(e); }
    }

    public static String leaveProof(byte[] wrapKey, String roomId, String deviceId, long epoch) {
        return b64u(hmac(wrapKey, lines("POLA3-LEAVE", roomId, deviceId, Long.toString(epoch))));
    }

    public static byte[] hkdfExtract(byte[] salt, byte[] ikm) { return hmac(salt, ikm); }

    public static byte[] hkdfExpand(byte[] prk, byte[] info, int len) {
        byte[] out = new byte[len];
        byte[] t = new byte[0];
        int off = 0;
        for (int i = 1; off < len; i++) {
            t = hmac(prk, t, info, new byte[]{(byte) i});
            int n = Math.min(t.length, len - off);
            System.arraycopy(t, 0, out, off, n);
            off += n;
        }
        return out;
    }

    public static byte[] gcmSeal(byte[] key, byte[] nonce, byte[] plaintext, byte[] aad) throws V3Exception {
        try {
            Cipher c = Cipher.getInstance("AES/GCM/NoPadding");
            c.init(Cipher.ENCRYPT_MODE, new SecretKeySpec(key, "AES"), new GCMParameterSpec(128, nonce));
            c.updateAAD(aad);
            return c.doFinal(plaintext);
        } catch (Exception e) { throw new V3Exception("seal"); }
    }

    public static byte[] gcmOpen(byte[] key, byte[] nonce, byte[] sealed, byte[] aad) throws V3Exception {
        if (key == null || key.length != 32 || nonce == null || nonce.length != 12 || sealed == null || sealed.length < 16) {
            throw new V3Exception("format");
        }
        try {
            Cipher c = Cipher.getInstance("AES/GCM/NoPadding");
            c.init(Cipher.DECRYPT_MODE, new SecretKeySpec(key, "AES"), new GCMParameterSpec(128, nonce));
            c.updateAAD(aad);
            return c.doFinal(sealed);
        } catch (Exception e) { throw new V3Exception("auth"); }
    }

    // ------------------------------------------------------------------ key hierarchy (§3.2)

    public static final class GroupKeys {
        public final byte[] prk, content, groupMac;
        GroupKeys(byte[] prk, byte[] c, byte[] g) { this.prk = prk; content = c; groupMac = g; }
    }

    public static final class OwnerKeys {
        public final byte[] prk, authRelay, authLan;
        OwnerKeys(byte[] prk, byte[] r, byte[] l) { this.prk = prk; authRelay = r; authLan = l; }
    }

    public static final class DeviceKeys {
        public final byte[] prk, relayAuth, lanAuth, wrap;
        DeviceKeys(byte[] prk, byte[] r, byte[] l, byte[] w) { this.prk = prk; relayAuth = r; lanAuth = l; wrap = w; }
    }

    public static GroupKeys groupKeys(String roomId, byte[] groupSecret, long epoch) {
        byte[] prk = hkdfExtract(hexDecode(roomId), groupSecret);
        return new GroupKeys(prk, hkdfExpand(prk, concat(utf8("polaclip/v3/content"), u32be(epoch)), 32),
                hkdfExpand(prk, concat(utf8("polaclip/v3/group-mac"), u32be(epoch)), 32));
    }

    public static OwnerKeys ownerKeys(String roomId, byte[] ownerSecret) {
        byte[] prk = hkdfExtract(hexDecode(roomId), ownerSecret);
        return new OwnerKeys(prk, hkdfExpand(prk, utf8("polaclip/v3/owner-auth/relay"), 32),
                hkdfExpand(prk, utf8("polaclip/v3/owner-auth/lan"), 32));
    }

    public static DeviceKeys deviceKeys(String roomId, String deviceId, byte[] deviceSecret) {
        byte[] prk = hkdfExtract(concat(hexDecode(roomId), hexDecode(deviceId)), deviceSecret);
        return new DeviceKeys(prk, hkdfExpand(prk, utf8("polaclip/v3/device/relay-auth"), 32),
                hkdfExpand(prk, utf8("polaclip/v3/device/lan-auth"), 32),
                hkdfExpand(prk, utf8("polaclip/v3/device/wrap"), 32));
    }

    public static String deviceSecretHash(byte[] deviceSecret) { return b64u(sha256(deviceSecret)); }

    // ------------------------------------------------------------------ envelope (§4.1, §4.2)

    public static final class Envelope {
        public String roomId = "";
        public long keyEpoch;
        public String senderDeviceId = "";
        public String instanceId = "";
        public long seq;
        public long ts;
        public String metaKind = "text";
        public boolean ephemeral;
        public int ttlSeconds;
        public String targetDeviceId = "";
        public String nonce = "";
        public String ciphertext = "";
        /** relay-added, untrusted (ordering only, S11). */
        public String relayId;

        public byte[] aad() {
            return lines("POLA3-AAD", roomId, Long.toString(keyEpoch), senderDeviceId, instanceId, Long.toString(seq),
                    Long.toString(ts), metaKind, ephemeral ? "1" : "0", Integer.toString(ttlSeconds), targetDeviceId);
        }

        /** §4.1 field order; reproduces §14 E8 byte for byte. */
        public String toJson() {
            return "{\"v\":3,\"kind\":\"e2ee\",\"alg\":\"A256GCM\",\"room_id\":" + jsonString(roomId)
                    + ",\"key_epoch\":" + keyEpoch + ",\"sender_device_id\":" + jsonString(senderDeviceId)
                    + ",\"instance_id\":" + jsonString(instanceId) + ",\"seq\":" + seq + ",\"ts\":" + ts
                    + ",\"meta_kind\":" + jsonString(metaKind) + ",\"ephemeral\":" + ephemeral
                    + ",\"ttl_seconds\":" + ttlSeconds + ",\"target_device_id\":" + jsonString(targetDeviceId)
                    + ",\"nonce\":" + jsonString(nonce) + ",\"ciphertext\":" + jsonString(ciphertext) + "}";
        }

        public byte[] toBytes() { return utf8(toJson()); }

        /** Charset / range checks of §4.1 (receivers MUST run these before building the AAD). */
        public boolean validate() {
            if (!isHex32(roomId) || keyEpoch < 1 || keyEpoch > 0xFFFFFFFFL || !isHex32(senderDeviceId)) return false;
            if (seq < 1 || seq > MAX_SEQ || ts < 0) return false;
            if (!"text".equals(metaKind) && !"image".equals(metaKind)) return false;
            if (!targetDeviceId.isEmpty() && !isHex32(targetDeviceId)) return false;
            if (ephemeral ? (ttlSeconds < 1 || ttlSeconds > MAX_TTL_SECONDS) : ttlSeconds != 0) return false;
            if (b64uDecode(instanceId, 8) == null || b64uDecode(nonce, 12) == null) return false;
            byte[] ct = b64uDecode(ciphertext);
            return ct != null && ct.length >= 16;
        }

        public void seal(byte[] contentKey, byte[] nonce12, byte[] inner) throws V3Exception {
            nonce = b64u(nonce12);
            ciphertext = b64u(gcmSeal(contentKey, nonce12, inner, aad()));
        }

        public byte[] open(byte[] contentKey) throws V3Exception {
            if (!validate()) throw new V3Exception("format");
            return gcmOpen(contentKey, b64uDecode(nonce, 12), b64uDecode(ciphertext), aad());
        }

        public int ciphertextDecodedLength() { return ciphertext.length() * 3 / 4; }

        /** Receiver-side parse (§4.6-1): unknown fields ignored, only AAD-bound fields trusted. */
        public static Envelope fromMap(Map<String, Object> o) {
            if (o == null) return null;
            Long v = jlong(o.get("v")), ep = jlong(o.get("key_epoch")), seq = jlong(o.get("seq")), ts = jlong(o.get("ts")),
                    ttl = jlong(o.get("ttl_seconds"));
            Object eph = o.get("ephemeral");
            if (v == null || v != 3 || !"e2ee".equals(o.get("kind")) || !"A256GCM".equals(o.get("alg"))
                    || ep == null || seq == null || ts == null || ttl == null || !(eph instanceof Boolean)) return null;
            Envelope e = new Envelope();
            e.roomId = s(o, "room_id");
            e.keyEpoch = ep;
            e.senderDeviceId = s(o, "sender_device_id");
            e.instanceId = s(o, "instance_id");
            e.seq = seq;
            e.ts = ts;
            e.metaKind = s(o, "meta_kind");
            e.ephemeral = (Boolean) eph;
            if (ttl < 0 || ttl > MAX_TTL_SECONDS) return null;
            e.ttlSeconds = (int) (long) ttl;
            e.targetDeviceId = s(o, "target_device_id");
            e.nonce = s(o, "nonce");
            e.ciphertext = s(o, "ciphertext");
            Object id = o.get("id");
            e.relayId = id instanceof String ? (String) id : null;
            if (e.roomId == null || e.senderDeviceId == null || e.instanceId == null || e.metaKind == null
                    || e.targetDeviceId == null || e.nonce == null || e.ciphertext == null) return null;
            return e.validate() ? e : null;
        }

        public static Envelope parse(byte[] body) { return fromMap(parseObject(body)); }

        private static String s(Map<String, Object> o, String k) {
            Object x = o.get(k);
            return x instanceof String ? (String) x : null;
        }
    }

    /** Server-side strict classification (§4.5 rules 2–4, S11): "ok" | "bad_request" | "unknown_field" | "e2ee_required". */
    public static String classifyEnvelopeStrict(byte[] body) {
        Map<String, Object> o = parseObject(body);
        if (o == null || !(o.get("kind") instanceof String)) return "bad_request";
        if (!"e2ee".equals(o.get("kind"))) return "e2ee_required";
        for (String k : o.keySet()) if (!ENVELOPE_FIELDS.contains(k)) return "unknown_field";
        for (String k : ENVELOPE_FIELDS) if (!o.containsKey(k)) return "bad_request";
        return Envelope.fromMap(o) == null ? "bad_request" : "ok";
    }

    // ------------------------------------------------------------------ inner framing (§4.3)

    public static final class Inner {
        public final String kind, mime, sha256;
        public final byte[] raw;
        Inner(String kind, String mime, String sha256, byte[] raw) { this.kind = kind; this.mime = mime; this.sha256 = sha256; this.raw = raw; }
    }

    public static String innerHeaderJson(String kind, String mime, byte[] raw) {
        StringBuilder s = new StringBuilder("{\"v\":3,\"kind\":").append(jsonString(kind)).append(',');
        if (mime != null) s.append("\"mime\":").append(jsonString(mime)).append(',');
        return s.append("\"len\":").append(raw.length).append(",\"sha256\":").append(jsonString(b64u(sha256(raw)))).append('}').toString();
    }

    /** {@code u32be(len(header)) ‖ header ‖ raw ‖ 0x00 pad}; padTo 0 = none. */
    public static byte[] buildInner(String kind, String mime, byte[] raw, int padTo) throws V3Exception {
        if (raw.length > MAX_RAW_BYTES) throw new V3Exception("too_large");
        byte[] header = utf8(innerHeaderJson(kind, mime, raw));
        if (header.length > MAX_HEADER) throw new V3Exception("header");
        int n = 4 + header.length + raw.length;
        if (padTo > 0 && padTo < n) throw new V3Exception("pad");
        byte[] out = new byte[Math.max(n, padTo)];
        System.arraycopy(u32be(header.length), 0, out, 0, 4);
        System.arraycopy(header, 0, out, 4, header.length);
        System.arraycopy(raw, 0, out, 4 + header.length, raw.length);
        return out;
    }

    /** §4.3 SHOULD: 256 B / 1 KiB / 4 KiB / 16 KiB … buckets, capped (§4.7) to {@code cap + ENVELOPE_OVERHEAD - 16}. */
    public static int paddedLength(int innerLength, long relayTextCap) {
        long bucket = 256;
        while (bucket < innerLength) bucket *= 4;
        if (relayTextCap > 0) bucket = Math.min(bucket, relayTextCap + ENVELOPE_OVERHEAD - 16);
        return (int) Math.max(bucket, innerLength);
    }

    /** Strict receiver parse incl. zero padding and the inner/outer consistency table (§4.3, §4.6-7). */
    public static Inner parseInner(byte[] b, String metaKind, boolean ephemeral) throws V3Exception {
        if (b == null || b.length < 4) throw new V3Exception("inner");
        long hl = ((b[0] & 0xFFL) << 24) | ((b[1] & 0xFFL) << 16) | ((b[2] & 0xFFL) << 8) | (b[3] & 0xFFL);
        if (hl < 2 || hl > MAX_HEADER || 4 + hl > b.length) throw new V3Exception("inner");
        int h = (int) hl;
        Map<String, Object> o = parseObject(Arrays.copyOfRange(b, 4, 4 + h));
        if (o == null) throw new V3Exception("inner");
        Long v = jlong(o.get("v")), len = jlong(o.get("len"));
        Object kindO = o.get("kind"), shaO = o.get("sha256"), mimeO = o.get("mime");
        if (v == null || v != 3 || !(kindO instanceof String) || len == null || len < 0 || len > MAX_RAW_BYTES
                || !(shaO instanceof String)) throw new V3Exception("inner");
        if (mimeO != null && !(mimeO instanceof String)) throw new V3Exception("inner");
        int start = 4 + h;
        if (len > b.length - start) throw new V3Exception("inner");
        int end = start + (int) (long) len;
        for (int i = end; i < b.length; i++) if (b[i] != 0) throw new V3Exception("pad");
        byte[] raw = Arrays.copyOfRange(b, start, end);
        String sha = (String) shaO;
        if (!sha.equals(b64u(sha256(raw)))) throw new V3Exception("sha256");
        String kind = (String) kindO, mime = (String) mimeO;
        switch (kind) {
            case "text":
                if (!"text".equals(metaKind) || mime != null) throw new V3Exception("consistency");
                break;
            case "otp":
                if (!"text".equals(metaKind) || !ephemeral || mime != null) throw new V3Exception("consistency");
                break;
            case "leave":
                if (o.containsKey("mime")) throw new V3Exception("consistency");
                // Same outer framing as PinSync.
            case "pin":
                if (!"text".equals(metaKind) || !ephemeral || mime != null) throw new V3Exception("consistency");
                break;
            case "image":
                if (!"image".equals(metaKind) || mime == null || !IMAGE_MIMES.contains(mime)) throw new V3Exception("consistency");
                break;
            default:
                throw new V3Exception("kind");
        }
        return new Inner(kind, mime, sha, raw);
    }

    // ------------------------------------------------------------------ request signing (§5)

    public static final String LABEL_REQ = "POLA3-REQ", LABEL_OWNER = "POLA3-OWNER", LABEL_ADMIN = "POLA3-ADMIN";

    public static byte[] canonical(String label, String method, String path, String rawQuery, String deviceId, long ts,
                                   String nonce, byte[] body) {
        return lines(label, method, path, rawQuery == null ? "" : rawQuery, deviceId == null ? "" : deviceId,
                Long.toString(ts), nonce, hex(sha256(body == null ? new byte[0] : body)));
    }

    public static String sign(byte[] key, byte[] canonical) { return b64u(hmac(key, canonical)); }

    /** §5.1 S6: request path with the base's path prefix removed (percent-encoded wire form). */
    public static String signedPath(String base, String fullUrl) {
        try {
            String prefix = new URI(base).getRawPath();
            if (prefix == null) prefix = "";
            while (prefix.endsWith("/")) prefix = prefix.substring(0, prefix.length() - 1);
            String p = new URI(fullUrl).getRawPath();
            if (p == null || !p.startsWith(prefix + "/")) return null;
            return p.substring(prefix.length());
        } catch (Exception e) {
            return null;
        }
    }

    public static boolean skewOk(long ts, long now) { return Math.abs(now - ts) <= SKEW_SECONDS; }

    /** The §5 header set. deviceKey null → no X-Pola-Sig. */
    public static Map<String, String> signHeaders(String method, String path, String rawQuery, byte[] body, String deviceId,
                                                  byte[] deviceKey, byte[] ownerKey, byte[] adminKey, boolean grp, long ts,
                                                  byte[] nonce16) {
        String n = b64u(nonce16 == null ? random(16) : nonce16);
        Map<String, String> h = new LinkedHashMap<>();
        h.put("X-Pola-Ver", "3");
        if (deviceId != null && !deviceId.isEmpty()) h.put("X-Pola-Device", deviceId);
        h.put("X-Pola-Ts", Long.toString(ts));
        h.put("X-Pola-Nonce", n);
        if (deviceKey != null) h.put("X-Pola-Sig", sign(deviceKey, canonical(LABEL_REQ, method, path, rawQuery, deviceId, ts, n, body)));
        if (ownerKey != null) h.put("X-Pola-Owner-Sig", sign(ownerKey, canonical(LABEL_OWNER, method, path, rawQuery, deviceId, ts, n, body)));
        if (adminKey != null) h.put("X-Pola-Admin-Sig", sign(adminKey, canonical(LABEL_ADMIN, method, path, rawQuery, deviceId, ts, n, body)));
        if (grp) h.put("X-Pola-Auth", "grp");
        return h;
    }

    // ------------------------------------------------------------------ roster / mailbox (§6.1, §6.5)

    public static final class RosterEntry {
        public final String deviceId, name, platform, role;
        public RosterEntry(String deviceId, String name, String platform, String role) {
            this.deviceId = deviceId; this.name = name; this.platform = platform; this.role = role;
        }

        public String json() {
            return "{\"device_id\":" + jsonString(deviceId) + ",\"name\":" + jsonString(name) + ",\"platform\":"
                    + jsonString(platform) + ",\"role\":" + jsonString(role) + "}";
        }

        public static RosterEntry from(Object v) {
            if (!(v instanceof Map)) return null;
            Map<String, Object> o = MiniJson.asObject(v);
            Object id = o.get("device_id"), n = o.get("name"), p = o.get("platform"), r = o.get("role");
            if (!(id instanceof String) || !isHex32((String) id) || !(n instanceof String) || !(p instanceof String)
                    || !(r instanceof String)) return null;
            return new RosterEntry((String) id, (String) n, (String) p, (String) r);
        }
    }

    public static String rosterJson(List<RosterEntry> r) {
        StringBuilder sb = new StringBuilder("[");
        for (int i = 0; i < r.size(); i++) { if (i > 0) sb.append(','); sb.append(r.get(i).json()); }
        return sb.append(']').toString();
    }

    public static List<RosterEntry> rosterFrom(Object arr) {
        if (!(arr instanceof List)) return null;
        List<RosterEntry> out = new ArrayList<>();
        for (Object x : MiniJson.asArray(arr)) {
            RosterEntry e = RosterEntry.from(x);
            if (e == null) return null;
            out.add(e);
        }
        return out;
    }

    /** Exactly one owner (== ownerId), others member, no duplicates, contains selfId. */
    public static boolean validRoster(List<RosterEntry> roster, String ownerId, String selfId) {
        if (roster == null) return false;
        int owners = 0;
        boolean me = false;
        Set<String> seen = new HashSet<>();
        for (RosterEntry r : roster) {
            if (!seen.add(r.deviceId)) return false;
            if ("owner".equals(r.role)) { owners++; if (!r.deviceId.equals(ownerId)) return false; }
            else if (!"member".equals(r.role)) return false;
            if (r.deviceId.equals(selfId)) me = true;
        }
        return owners == 1 && me;
    }

    public static byte[] mailboxAad(String kind, String roomId, String deviceId, long epoch, long rev) {
        return lines("POLA3-MBOX", kind, roomId, deviceId, Long.toString(epoch), Long.toString(rev));
    }

    public static final class MailboxMsg {
        public String kind, roomId, deviceId;
        public long keyEpoch, rosterRev;
        public String nonce = "", ciphertext = "";

        public MailboxMsg(String kind, String roomId, String deviceId, long keyEpoch, long rosterRev) {
            this.kind = kind; this.roomId = roomId; this.deviceId = deviceId; this.keyEpoch = keyEpoch; this.rosterRev = rosterRev;
        }

        public byte[] aad() { return mailboxAad(kind, roomId, deviceId, keyEpoch, rosterRev); }

        public String json() {
            return "{\"v\":3,\"kind\":" + jsonString(kind) + ",\"room_id\":" + jsonString(roomId) + ",\"device_id\":"
                    + jsonString(deviceId) + ",\"key_epoch\":" + keyEpoch + ",\"roster_rev\":" + rosterRev
                    + ",\"nonce\":" + jsonString(nonce) + ",\"ciphertext\":" + jsonString(ciphertext) + "}";
        }

        public void seal(byte[] wrapKey, byte[] nonce12, byte[] plaintext) throws V3Exception {
            nonce = b64u(nonce12);
            ciphertext = b64u(gcmSeal(wrapKey, nonce12, plaintext, aad()));
        }

        public byte[] open(byte[] wrapKey) throws V3Exception {
            byte[] n = b64uDecode(nonce, 12), ct = b64uDecode(ciphertext);
            if (n == null || ct == null) throw new V3Exception("format");
            return gcmOpen(wrapKey, n, ct, aad());
        }

        public static MailboxMsg from(Object v) {
            if (!(v instanceof Map)) return null;
            Map<String, Object> o = MiniJson.asObject(v);
            Long ver = jlong(o.get("v")), ep = jlong(o.get("key_epoch")), rev = jlong(o.get("roster_rev"));
            Object k = o.get("kind"), room = o.get("room_id"), dev = o.get("device_id"), n = o.get("nonce"), ct = o.get("ciphertext");
            if (ver == null || ver != 3 || !("rekey".equals(k) || "roster".equals(k)) || !(room instanceof String)
                    || !isHex32((String) room) || !(dev instanceof String) || !isHex32((String) dev) || ep == null || ep < 1
                    || ep > 0xFFFFFFFFL || rev == null || rev < 1 || !(n instanceof String) || !(ct instanceof String)) return null;
            MailboxMsg m = new MailboxMsg((String) k, (String) room, (String) dev, ep, rev);
            m.nonce = (String) n;
            m.ciphertext = (String) ct;
            return m;
        }
    }

    /** Exact §14 X2 / X5 layout; groupSecret null for {@code roster}. */
    public static byte[] mailboxPlaintext(String kind, long epoch, long rev, byte[] groupSecret, List<RosterEntry> roster,
                                          String issuedBy, long ts) {
        StringBuilder s = new StringBuilder("{\"v\":3,\"kind\":").append(jsonString(kind)).append(",\"key_epoch\":").append(epoch)
                .append(",\"roster_rev\":").append(rev).append(',');
        if (groupSecret != null) s.append("\"group_secret\":").append(jsonString(b64u(groupSecret))).append(',');
        s.append("\"roster\":").append(rosterJson(roster)).append(",\"issued_by\":").append(jsonString(issuedBy))
                .append(",\"ts\":").append(ts).append('}');
        return utf8(s.toString());
    }

    public static final class MailboxPlain {
        public final String kind;
        public final long keyEpoch, rosterRev;
        public final byte[] groupSecret;
        public final List<RosterEntry> roster;
        MailboxPlain(String kind, long e, long r, byte[] gs, List<RosterEntry> roster) {
            this.kind = kind; keyEpoch = e; rosterRev = r; groupSecret = gs; this.roster = roster;
        }
    }

    /** §6.5 receiver checks; null = drop. */
    public static MailboxPlain checkMailboxPlain(MailboxMsg m, byte[] plaintext, String ownerId, String selfId) {
        Map<String, Object> o = parseObject(plaintext);
        if (o == null || o.containsKey("owner_secret") || o.containsKey("registry")) return null;
        Long v = jlong(o.get("v")), ep = jlong(o.get("key_epoch")), rev = jlong(o.get("roster_rev"));
        if (v == null || v != 3 || !m.kind.equals(o.get("kind")) || ep == null || ep != m.keyEpoch || rev == null
                || rev != m.rosterRev || !ownerId.equals(o.get("issued_by"))) return null;
        byte[] gs = null;
        if ("rekey".equals(m.kind)) {
            Object g = o.get("group_secret");
            gs = g instanceof String ? b64uDecode((String) g, 32) : null;
            if (gs == null) return null;
        } else if (o.containsKey("group_secret")) return null;
        List<RosterEntry> roster = rosterFrom(o.get("roster"));
        if (!validRoster(roster, ownerId, selfId)) return null;
        return new MailboxPlain(m.kind, m.keyEpoch, m.rosterRev, gs, roster);
    }

    // ------------------------------------------------------------------ LAN (§9)

    public static byte[] lanHintAad(String roomId, long epoch, String deviceId) {
        return lines("POLA3-LANHINT", roomId, Long.toString(epoch), deviceId);
    }

    public static String sealLanHint(byte[] contentKey, String roomId, long epoch, String deviceId, String lanUrl, byte[] nonce12)
            throws V3Exception {
        byte[] n = nonce12 == null ? random(12) : nonce12;
        return b64u(n) + "." + b64u(gcmSeal(contentKey, n, utf8(lanUrl), lanHintAad(roomId, epoch, deviceId)));
    }

    public static String openLanHint(byte[] contentKey, String roomId, long epoch, String deviceId, String hint) throws V3Exception {
        if (hint == null || hint.length() > MAX_LAN_HINT) throw new V3Exception("format");
        int dot = hint.indexOf('.');
        if (dot < 0 || hint.indexOf('.', dot + 1) >= 0) throw new V3Exception("format");
        byte[] n = b64uDecode(hint.substring(0, dot), 12), ct = b64uDecode(hint.substring(dot + 1));
        if (n == null || ct == null) throw new V3Exception("format");
        return str(gcmOpen(contentKey, n, ct, lanHintAad(roomId, epoch, deviceId)));
    }

    /** §9.3: {@code n} is the b64u ASCII as sent (not decoded bytes). */
    public static String lanHelloProof(byte[] groupMac, String roomId, String deviceId, String n) {
        return b64u(hmac(groupMac, lines("POLA3-LAN-HELLO", roomId, deviceId, n)));
    }

    public static String mdnsTag(byte[] groupMac, String roomId, long unix) {
        return b64u(Arrays.copyOf(hmac(groupMac, lines("POLA3-MDNS", roomId, Long.toString(Math.floorDiv(unix, 86400L)))), 8));
    }

    /** §9.2 address rules (client-side after decrypting a lan_hint). */
    public static String sanitizeLanUrl(String raw) {
        if (raw == null || raw.contains("@")) return null;
        try {
            URI u = new URI(raw);
            String scheme = u.getScheme() == null ? "" : u.getScheme().toLowerCase(Locale.ROOT);
            if (!scheme.equals("http") && !scheme.equals("https")) return null;
            if (u.getRawUserInfo() != null || u.getRawQuery() != null || u.getRawFragment() != null) return null;
            String path = u.getRawPath();
            if (path != null && !path.isEmpty() && !path.equals("/")) return null;
            String host = u.getHost();
            if (host == null || host.isEmpty()) return null;
            host = host.toLowerCase(Locale.ROOT);
            if (!lanHostOk(host)) return null;
            String h = host.contains(":") && !host.startsWith("[") ? "[" + host + "]" : host;
            return scheme + "://" + h + (u.getPort() > 0 ? ":" + u.getPort() : "");
        } catch (Exception e) {
            return null;
        }
    }

    public static boolean lanHostOk(String host) {
        if (host == null) return false;
        host = host.toLowerCase(Locale.ROOT);
        if (host.endsWith(".local") || host.endsWith(".ts.net")) return true;
        String[] p = host.split("\\.", -1);
        if (p.length == 4) {
            int[] n = new int[4];
            boolean num = true;
            for (int i = 0; i < 4; i++) {
                if (p[i].isEmpty() || p[i].length() > 3 || !p[i].chars().allMatch(Character::isDigit)) { num = false; break; }
                n[i] = Integer.parseInt(p[i]);
                if (n[i] > 255) { num = false; break; }
            }
            if (num) {
                return n[0] == 10 || (n[0] == 172 && n[1] >= 16 && n[1] <= 31) || (n[0] == 192 && n[1] == 168)
                        || (n[0] == 100 && n[1] >= 64 && n[1] <= 127) || (n[0] == 169 && n[1] == 254);
            }
        }
        String h = host.replace("[", "").replace("]", "");
        if (h.contains(":")) {
            String first = h.split(":", -1)[0];
            try {
                int v = Integer.parseInt(first, 16);
                if (v < 0 || v > 0xFFFF) return false;
                return (v & 0xffc0) == 0xfe80 || (v & 0xfe00) == 0xfc00;
            } catch (NumberFormatException e) {
                return false;
            }
        }
        return false;
    }

    // ------------------------------------------------------------------ P-256 (§7.2, §13)

    /** secp256r1: p, b (a = -3). */
    public static final BigInteger P256_P = new BigInteger("FFFFFFFF00000001000000000000000000000000FFFFFFFFFFFFFFFFFFFFFFFF", 16);
    public static final BigInteger P256_B = new BigInteger("5AC635D8AA3A93E7B3EBBD55769886BC651D06B0CC53B0F63BCE3C3E27D2604B", 16);

    private static volatile ECParameterSpec p256Params;

    public static ECParameterSpec p256() {
        ECParameterSpec ps = p256Params;
        if (ps == null) {
            ps = ((ECPublicKey) generateEcKeyPair().getPublic()).getParams();
            p256Params = ps;
        }
        return ps;
    }

    public static KeyPair generateEcKeyPair() {
        try {
            KeyPairGenerator g = KeyPairGenerator.getInstance("EC");
            g.initialize(new ECGenParameterSpec("secp256r1"), RNG);
            return g.generateKeyPair();
        } catch (Exception e) { throw new IllegalStateException(e); }
    }

    /** Unsigned big-endian, left-padded to 32 bytes. */
    public static byte[] to32(BigInteger v) {
        byte[] b = v.toByteArray();
        if (b.length == 32) return b;
        byte[] out = new byte[32];
        if (b.length > 32) System.arraycopy(b, b.length - 32, out, 0, 32);
        else System.arraycopy(b, 0, out, 32 - b.length, b.length);
        return out;
    }

    /** SEC1 uncompressed {@code 0x04 ‖ X32 ‖ Y32}. */
    public static byte[] publicBytes(PublicKey pub) {
        ECPoint w = ((ECPublicKey) pub).getW();
        return concat(new byte[]{4}, to32(w.getAffineX()), to32(w.getAffineY()));
    }

    /** Explicit on-curve validation: {@code 0x04}, 65 bytes, {@code 0 ≤ x,y < p}, {@code y² ≡ x³ − 3x + b (mod p)}. */
    public static boolean isValidP256Point(byte[] pub) {
        if (pub == null || pub.length != 65 || pub[0] != 4) return false;
        BigInteger x = new BigInteger(1, Arrays.copyOfRange(pub, 1, 33));
        BigInteger y = new BigInteger(1, Arrays.copyOfRange(pub, 33, 65));
        if (x.compareTo(P256_P) >= 0 || y.compareTo(P256_P) >= 0) return false;
        if (x.signum() == 0 && y.signum() == 0) return false;
        BigInteger lhs = y.multiply(y).mod(P256_P);
        BigInteger rhs = x.pow(3).subtract(x.multiply(BigInteger.valueOf(3))).add(P256_B).mod(P256_P);
        return lhs.equals(rhs);
    }

    public static PublicKey decodeP256(byte[] pub) throws V3Exception {
        if (!isValidP256Point(pub)) throw new V3Exception("off_curve");
        try {
            BigInteger x = new BigInteger(1, Arrays.copyOfRange(pub, 1, 33));
            BigInteger y = new BigInteger(1, Arrays.copyOfRange(pub, 33, 65));
            return KeyFactory.getInstance("EC").generatePublic(new ECPublicKeySpec(new ECPoint(x, y), p256()));
        } catch (Exception e) {
            throw new V3Exception("pubkey");
        }
    }

    /** {z, dh = SHA-256(z)}; the peer key is validated before import. */
    public static byte[][] ecdh(PrivateKey priv, byte[] peer) throws V3Exception {
        PublicKey pk = decodeP256(peer);
        try {
            KeyAgreement ka = KeyAgreement.getInstance("ECDH");
            ka.init(priv);
            ka.doPhase(pk, true);
            byte[] z = ka.generateSecret();
            if (z.length != 32) z = to32(new BigInteger(1, z));
            return new byte[][]{z, sha256(z)};
        } catch (Exception e) {
            throw new V3Exception("ecdh");
        }
    }

    // ------------------------------------------------------------------ pairing (§7)

    public static byte[] pairCommit(byte[] ej, byte[] nj) { return sha256(utf8("POLA3-COMMIT"), lp(ej), lp(nj)); }

    public static byte[] transcript(byte[] sid, byte[] eh, byte[] nh, byte[] ej, byte[] nj, String name, String platform, String mode) {
        return sha256(utf8("POLA3-PAIR"), lp(sid), lp(eh), lp(nh), lp(ej), lp(nj), lp(utf8(name)), lp(utf8(platform)), lp(utf8(mode)));
    }

    /** {k_seal, k_confirm}. */
    public static byte[][] pairKeys(byte[] th, byte[] dh, byte[] s) {
        byte[] okm = hkdfExpand(hkdfExtract(th, concat(dh, s == null ? new byte[0] : s)), utf8("polaclip/v3/pair/keys"), 64);
        return new byte[][]{Arrays.copyOfRange(okm, 0, 32), Arrays.copyOfRange(okm, 32, 64)};
    }

    public static byte[] proofJ(byte[] kConfirm, byte[] th) { return hmac(kConfirm, utf8("POLA3-J"), th); }

    public static byte[] proofH(byte[] kConfirm, byte[] th) { return hmac(kConfirm, utf8("POLA3-H"), th); }

    public static String sas(byte[] th, byte[] dh) {
        byte[] b = hkdfExpand(hkdfExtract(th, dh), utf8("polaclip/v3/pair/sas6"), 8);
        long v = java.nio.ByteBuffer.wrap(b).getLong();
        return String.format(Locale.ROOT, "%06d", Long.remainderUnsigned(v, 1_000_000L));
    }

    public static String formatSas(String s) { return s != null && s.length() == 6 ? s.substring(0, 3) + " " + s.substring(3) : s; }

    public static String normalizeSas(String s) {
        if (s == null) return null;
        StringBuilder d = new StringBuilder();
        for (int i = 0; i < s.length(); i++) {
            char c = s.charAt(i);
            if (Character.isWhitespace(c)) continue;
            if (c < '0' || c > '9') return null;
            d.append(c);
        }
        return d.length() == 6 ? d.toString() : null;
    }

    public static byte[] slotToken(byte[] inviteToken) { return hmac(inviteToken, utf8("POLA3-SLOT-TOKEN")); }

    public static String slotTokenHash(byte[] slot) { return b64u(sha256(slot)); }

    public static byte[] grantAad(byte[] th) { return concat(utf8("POLA3-GRANT"), th); }

    public static byte[] sealGrant(byte[] kSeal, byte[] th, byte[] nonce, byte[] grant) throws V3Exception {
        return gcmSeal(kSeal, nonce, grant, grantAad(th));
    }

    public static byte[] openGrant(byte[] kSeal, byte[] th, byte[] nonce, byte[] sealed) throws V3Exception {
        return gcmOpen(kSeal, nonce, sealed, grantAad(th));
    }

    // ------------------------------------------------------------------ grant (§7.4)

    public static final class Grant {
        public String roomId, relay = "", hub = "", deviceId, ownerDeviceId;
        public byte[] deviceSecret, groupSecret;
        public long keyEpoch, rosterRev, issuedAt;
        public List<RosterEntry> roster = new ArrayList<>();

        public byte[] json() {
            return utf8("{\"v\":3,\"room_id\":" + jsonString(roomId) + ",\"relay\":" + jsonString(relay) + ",\"hub\":" + jsonString(hub)
                    + ",\"device_id\":" + jsonString(deviceId) + ",\"device_secret\":" + jsonString(b64u(deviceSecret))
                    + ",\"key_epoch\":" + keyEpoch + ",\"roster_rev\":" + rosterRev + ",\"group_secret\":" + jsonString(b64u(groupSecret))
                    + ",\"roster\":" + rosterJson(roster) + ",\"owner_device_id\":" + jsonString(ownerDeviceId)
                    + ",\"issued_at\":" + issuedAt + "}");
        }

        /** Rejects grants carrying {@code owner_secret}, {@code registry} or {@code role} (N1). */
        public static Grant parse(byte[] d) {
            Map<String, Object> o = parseObject(d);
            if (o == null || o.containsKey("owner_secret") || o.containsKey("registry") || o.containsKey("role")) return null;
            Long v = jlong(o.get("v")), ep = jlong(o.get("key_epoch")), rev = jlong(o.get("roster_rev")), issued = jlong(o.get("issued_at"));
            Object room = o.get("room_id"), relay = o.get("relay"), hub = o.get("hub"), dev = o.get("device_id"),
                    ds = o.get("device_secret"), gs = o.get("group_secret"), owner = o.get("owner_device_id");
            if (v == null || v != 3 || !(room instanceof String) || !isHex32((String) room) || !(relay instanceof String)
                    || !(hub instanceof String) || !(dev instanceof String) || !isHex32((String) dev) || !(ds instanceof String)
                    || ep == null || ep < 1 || ep > 0xFFFFFFFFL || rev == null || rev < 1 || !(gs instanceof String)
                    || !(owner instanceof String) || !isHex32((String) owner) || issued == null) return null;
            Grant g = new Grant();
            g.roomId = (String) room;
            g.relay = (String) relay;
            g.hub = (String) hub;
            g.deviceId = (String) dev;
            g.deviceSecret = b64uDecode((String) ds, 32);
            g.groupSecret = b64uDecode((String) gs, 32);
            g.keyEpoch = ep;
            g.rosterRev = rev;
            g.ownerDeviceId = (String) owner;
            g.issuedAt = issued;
            g.roster = rosterFrom(o.get("roster"));
            if (g.deviceSecret == null || g.groupSecret == null || !validRoster(g.roster, g.ownerDeviceId, g.deviceId)) return null;
            for (RosterEntry r : g.roster) if (r.deviceId.equals(g.deviceId) && !"member".equals(r.role)) return null;
            if (!g.relay.isEmpty() && normalizeBase(g.relay) == null) return null;
            if (!g.hub.isEmpty() && normalizeBase(g.hub) == null) return null;
            return g;
        }
    }

    // ------------------------------------------------------------------ service base URLs (§5.1)

    /** {@code http(s)://host[:port][/prefix]}, no userinfo / query / fragment, no trailing slash; null if unusable. */
    public static String normalizeBase(String raw) {
        if (raw == null) return null;
        String s = raw.trim();
        while (s.endsWith("/")) s = s.substring(0, s.length() - 1);
        if (s.isEmpty()) return null;
        try {
            URI u = new URI(s);
            String scheme = u.getScheme() == null ? "" : u.getScheme().toLowerCase(Locale.ROOT);
            if (!scheme.equals("http") && !scheme.equals("https")) return null;
            if (u.getHost() == null || u.getHost().isEmpty() || u.getRawUserInfo() != null || u.getRawQuery() != null
                    || u.getRawFragment() != null) return null;
            String rest = s.substring(scheme.length() + 3);
            int slash = rest.indexOf('/');
            String authority = slash < 0 ? rest : rest.substring(0, slash);
            if (authority.contains("@")) return null;
            if (scheme.equals("http") && !isLoopbackHost(u.getHost()) && !isPrivateLanHost(u.getHost())) return null;
            return s;
        } catch (Exception e) {
            return null;
        }
    }

    public static boolean isLoopbackHost(String host) {
        if (host == null) return false;
        String h = host.toLowerCase(Locale.ROOT);
        if (h.equals("localhost") || h.equals("::1") || h.equals("[::1]")) return true;
        int[] ip = ipv4(h);
        return ip != null && ip[0] == 127;
    }

    /** Plain HTTP is restricted to loopback and RFC1918 LAN endpoints (strict dotted-quad, so a
     *  {@code 192.168.evil.com} hostname never slips through). */
    public static boolean isPrivateLanHost(String host) {
        if (host == null) return false;
        int[] ip = ipv4(host.toLowerCase(Locale.ROOT));
        if (ip == null) return false;
        if (ip[0] == 10) return true;
        if (ip[0] == 192 && ip[1] == 168) return true;
        return ip[0] == 172 && ip[1] >= 16 && ip[1] <= 31;
    }

    /** {@code a.b.c.d} → int[4], or null for anything else (hostnames, v6, malformed). */
    private static int[] ipv4(String h) {
        String[] p = h.split("\\.", -1);
        if (p.length != 4) return null;
        int[] out = new int[4];
        for (int i = 0; i < 4; i++) {
            if (p[i].isEmpty() || p[i].length() > 3) return null;
            for (int j = 0; j < p[i].length(); j++) if (!Character.isDigit(p[i].charAt(j))) return null;
            out[i] = Integer.parseInt(p[i]);
            if (out[i] > 255) return null;
        }
        return out;
    }

    static String hostOf(String base) {
        try { return new URI(base).getHost(); } catch (Exception e) { return null; }
    }

    // ------------------------------------------------------------------ pairing URI (§8.1)

    public static final class PairUri {
        public String via;          // "lan" | "relay"
        public String hub = "", relay = "", room = "";
        public byte[] sid, inviteToken;
        public long exp;
        public String name = "";

        private static final char[] UHEX = "0123456789ABCDEF".toCharArray();

        /** RFC 3986 percent-encoding of everything outside the unreserved set. */
        static String pct(String s) {
            StringBuilder sb = new StringBuilder();
            for (byte b : utf8(s)) {
                int c = b & 0xFF;
                boolean ok = (c >= 'A' && c <= 'Z') || (c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') || c == '-' || c == '.' || c == '_' || c == '~';
                if (ok) sb.append((char) c); else sb.append('%').append(UHEX[c >> 4]).append(UHEX[c & 15]);
            }
            return sb.toString();
        }

        private static String unpct(String s) {
            java.io.ByteArrayOutputStream bos = new java.io.ByteArrayOutputStream();
            for (int i = 0; i < s.length(); i++) {
                char c = s.charAt(i);
                if (c == '%') {
                    if (i + 2 >= s.length()) return null;
                    int hi = Character.digit(s.charAt(i + 1), 16), lo = Character.digit(s.charAt(i + 2), 16);
                    if (hi < 0 || lo < 0) return null;
                    bos.write((hi << 4) | lo);
                    i += 2;
                } else if (c > 0x7e || c < 0x21) {
                    return null;
                } else {
                    bos.write(c);
                }
            }
            return str(bos.toByteArray());
        }

        @Override public String toString() {
            StringBuilder q = new StringBuilder("via=").append(via);
            if ("lan".equals(via)) q.append("&hub=").append(pct(hub));
            else q.append("&relay=").append(pct(relay)).append("&room=").append(room);
            q.append("&sid=").append(b64u(sid)).append("&it=").append(b64u(inviteToken)).append("&exp=").append(exp)
                    .append("&n=").append(pct(name));
            return "polaclip://v3/pair?" + q;
        }

        /** Strict: exact parameter set, no duplicates, ≤ 512 chars; relay MUST be https (loopback tolerated for tests). */
        public static PairUri parse(String raw) {
            if (raw == null) return null;
            String s = raw.trim();
            int qi = s.indexOf('?');
            if (s.length() > 512 || qi < 0) return null;
            String head = s.substring(0, qi);
            if (!head.toLowerCase(Locale.ROOT).startsWith("polaclip://") || !head.substring("polaclip://".length()).equals("v3/pair")) return null;
            Map<String, String> params = new HashMap<>();
            for (String pair : s.substring(qi + 1).split("&", -1)) {
                int eq = pair.indexOf('=');
                if (eq < 0) return null;
                String k = pair.substring(0, eq), v = unpct(pair.substring(eq + 1));
                if (v == null || params.containsKey(k)) return null;
                params.put(k, v);
            }
            PairUri u = new PairUri();
            u.via = params.get("via");
            u.sid = b64uDecode(params.get("sid"), 16);
            u.inviteToken = b64uDecode(params.get("it"), 32);
            String expS = params.get("exp");
            u.name = params.get("n");
            if (u.sid == null || u.inviteToken == null || expS == null || u.name == null || utf8(u.name).length > MAX_PAIR_NAME) return null;
            try { u.exp = Long.parseLong(expS); } catch (NumberFormatException e) { return null; }
            if (u.exp <= 0 || !Long.toString(u.exp).equals(expS)) return null;
            if ("lan".equals(u.via)) {
                if (!params.keySet().equals(set("via", "hub", "sid", "it", "exp", "n"))) return null;
                String norm = normalizeBase(params.get("hub"));
                if (norm == null) return null;
                try {
                    URI c = new URI(norm);
                    if (c.getRawPath() != null && !c.getRawPath().isEmpty()) return null;
                    if (!lanHostOk(c.getHost()) && !isLoopbackHost(c.getHost())) return null;
                } catch (Exception e) { return null; }
                u.hub = norm;
            } else if ("relay".equals(u.via)) {
                if (!params.keySet().equals(set("via", "relay", "room", "sid", "it", "exp", "n"))) return null;
                String norm = normalizeBase(params.get("relay"));
                String room = params.get("room");
                if (norm == null || !isHex32(room)) return null;
                try {
                    URI c = new URI(norm);
                    if (!"https".equalsIgnoreCase(c.getScheme()) && !isLoopbackHost(c.getHost())) return null;
                } catch (Exception e) { return null; }
                u.relay = norm;
                u.room = room;
            } else {
                return null;
            }
            return u;
        }

        /** v2 / v2.1 / rc1 shapes: 「该配对码来自旧版本」. */
        public static boolean isLegacy(String raw) {
            if (raw == null) return false;
            String s = raw.trim().toLowerCase(Locale.ROOT);
            if (s.startsWith("polaclip://v3/")) return false;
            return s.startsWith("polaclip://") || s.startsWith("clipsync://");
        }
    }

    // ------------------------------------------------------------------ receiver state (§4.4, §4.6-4, §5.3)

    /** 64-bit sliding replay window per (sender, instance); 8 instances per sender (LRU). Thread-safe. */
    public static final class ReplayGuard {
        private static final class Win { long top; long bits; }
        private final Map<String, LinkedHashMap<String, Win>> windows = new HashMap<>();

        public synchronized boolean accept(String sender, String instance, long seq) {
            LinkedHashMap<String, Win> list = windows.get(sender);
            if (list == null) { list = new LinkedHashMap<>(); windows.put(sender, list); }
            Win w = list.remove(instance);
            if (w == null) w = new Win();
            list.put(instance, w);
            while (list.size() > 8) { Iterator<String> it = list.keySet().iterator(); it.next(); it.remove(); }
            if (seq > w.top) {
                long shift = seq - w.top;
                w.bits = shift >= 64 ? 1L : (w.bits << shift) | 1L;
                w.top = seq;
                return true;
            }
            long back = w.top - seq;
            if (back >= 64) return false;
            long mask = 1L << back;
            if ((w.bits & mask) != 0) return false;
            w.bits |= mask;
            return true;
        }
    }

    /**
     * Consecutive {@code (kind, sha256)} content dedup: suppresses an identical
     * back-to-back delivery within 15 s (§4.4) while allowing {@code A -> B -> A}
     * and intentional re-copies after 15 s to reach this device live.
     * Dual-path (LAN + relay) duplicates of the same send are already dropped
     * by {@link ReplayWindow} ({@code (sender, instance, seq)}). Thread-safe.
     */
    public static final class ContentDedup {
        public static final long WINDOW_MS = 15_000L;
        private String lastKey;
        private long lastAtMs = Long.MIN_VALUE;

        public synchronized boolean seen(String kind, String sha, long nowMs) {
            String k = ("otp".equals(kind) ? "otp:" : "image".equals(kind) ? "image:" : "text:") + sha;
            if (k.equals(lastKey) && lastAtMs != Long.MIN_VALUE && nowMs - lastAtMs <= WINDOW_MS) {
                return true;
            }
            lastKey = k;
            lastAtMs = nowMs;
            return false;
        }
    }

    /** §5.3 server clock offset: {@code now_corr = local_now + offset}. */
    public static final class Clock {
        /** Server timestamps are advisory: clamp the learned offset so a rogue / buggy `server_ts`
         *  cannot push the corrected clock (and therefore every signed request) arbitrarily far. */
        public static final long MAX_OFFSET_SECONDS = 86400;
        private volatile long offset;

        public long now() { return System.currentTimeMillis() / 1000L + offset; }
        public long offset() { return offset; }

        public void update(long serverTs, long sentMs, long recvMs) {
            long o = serverTs - Math.round((sentMs + recvMs) / 2000.0);
            offset = Math.max(-MAX_OFFSET_SECONDS, Math.min(MAX_OFFSET_SECONDS, o));
        }
    }
}
