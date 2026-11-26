package io.github.ctrixin.polaclip;

import java.io.ByteArrayOutputStream;
import java.io.IOException;
import java.io.InputStream;
import java.nio.charset.StandardCharsets;
import java.security.SecureRandom;
import java.text.Normalizer;
import java.util.Arrays;
import java.util.Base64;
import java.util.LinkedHashMap;
import java.util.Map;
import java.util.Set;
import javax.crypto.Cipher;
import javax.crypto.SecretKey;
import javax.crypto.SecretKeyFactory;
import javax.crypto.spec.GCMParameterSpec;
import javax.crypto.spec.PBEKeySpec;
import javax.crypto.spec.SecretKeySpec;

/** Canonical Protocol v3 §18.13 JSON .pcvault container. */
public final class VaultExport {
    public static final int VAULT_ITER = 600_000;
    public static final int VAULT_MAX_ITER = 2_000_000;
    public static final int VAULT_MIN_PASSPHRASE_LEN = 8;
    public static final int VAULT_MAX_FILE_BYTES = 64 * 1024 * 1024;
    private static final int SALT_LEN = 16, NONCE_LEN = 12, TAG_BITS = 128, KEY_BITS = 256;
    private static final byte[] AAD = "PCVAULT1".getBytes(StandardCharsets.US_ASCII);
    private static final SecureRandom RND = new SecureRandom();
    private static final Set<String> MEMBERS = new java.util.HashSet<>(Arrays.asList(
            "format", "v", "kdf", "iterations", "salt", "nonce", "payload"));

    private VaultExport() {}

    public static boolean validExportPassphrase(CharSequence password) {
        return password != null && Character.codePointCount(password, 0, password.length()) >= VAULT_MIN_PASSPHRASE_LEN;
    }

    public static final class SizeException extends IOException {
        SizeException() { super(".pcvault exceeds 64 MiB"); }
    }

    /** The provider's length can be unknown (-1) or incorrect. Read at most one byte beyond the cap. */
    public static byte[] readBounded(InputStream in, long declaredSize) throws IOException {
        if (declaredSize > VAULT_MAX_FILE_BYTES) throw new SizeException();
        if (in == null) throw new IOException("missing vault stream");
        ByteArrayOutputStream out = new ByteArrayOutputStream();
        byte[] buffer = new byte[16 * 1024];
        while (out.size() < VAULT_MAX_FILE_BYTES) {
            int n = in.read(buffer, 0, Math.min(buffer.length, VAULT_MAX_FILE_BYTES - out.size()));
            if (n < 0) return out.toByteArray();
            if (n == 0) {
                int one = in.read();
                if (one < 0) return out.toByteArray();
                out.write(one);
            } else {
                out.write(buffer, 0, n);
            }
        }
        if (in.read() != -1) throw new SizeException();
        return out.toByteArray();
    }

    private static SecretKey derive(byte[] passwordUtf8, byte[] salt, int iterations) throws Exception {
        char[] chars = new String(passwordUtf8, StandardCharsets.UTF_8).toCharArray();
        PBEKeySpec spec = new PBEKeySpec(chars, salt, iterations, KEY_BITS);
        Arrays.fill(chars, '\0');
        try {
            return new SecretKeySpec(SecretKeyFactory.getInstance("PBKDF2WithHmacSHA256")
                    .generateSecret(spec).getEncoded(), "AES");
        } finally {
            spec.clearPassword();
        }
    }

    private static byte[] nfc(char[] password) {
        return Normalizer.normalize(password == null ? "" : new String(password), Normalizer.Form.NFC)
                .getBytes(StandardCharsets.UTF_8);
    }

    private static String encode(byte[] bytes) {
        return Base64.getUrlEncoder().withoutPadding().encodeToString(bytes);
    }

    private static byte[] decode(Object value) {
        if (!(value instanceof String) || ((String) value).indexOf('=') >= 0)
            throw new IllegalArgumentException("bad b64u");
        return Base64.getUrlDecoder().decode((String) value);
    }

    private static Cipher cipher(int mode, byte[] password, byte[] salt, byte[] nonce, int iterations) throws Exception {
        Cipher cipher = Cipher.getInstance("AES/GCM/NoPadding");
        cipher.init(mode, derive(password, salt, iterations), new GCMParameterSpec(TAG_BITS, nonce));
        cipher.updateAAD(AAD);
        return cipher;
    }

    public static byte[] seal(String plaintext, char[] password) throws Exception {
        if (password == null || Character.codePointCount(password, 0, password.length) < VAULT_MIN_PASSPHRASE_LEN)
            throw new IllegalArgumentException("passphrase too short");
        byte[] salt = new byte[SALT_LEN], nonce = new byte[NONCE_LEN];
        RND.nextBytes(salt);
        RND.nextBytes(nonce);
        byte[] normalized = nfc(password);
        byte[] encrypted;
        try {
            encrypted = cipher(Cipher.ENCRYPT_MODE, normalized, salt, nonce, VAULT_ITER)
                    .doFinal((plaintext == null ? "" : plaintext).getBytes(StandardCharsets.UTF_8));
        } finally {
            Arrays.fill(normalized, (byte) 0);
        }
        Map<String, Object> envelope = new LinkedHashMap<>();
        envelope.put("format", "pcvault");
        envelope.put("v", 1L);
        envelope.put("kdf", "PBKDF2-SHA256");
        envelope.put("iterations", (long) VAULT_ITER);
        envelope.put("salt", encode(salt));
        envelope.put("nonce", encode(nonce));
        envelope.put("payload", encode(encrypted));
        byte[] blob = MiniJson.stringify(envelope).getBytes(StandardCharsets.UTF_8);
        if (blob.length > VAULT_MAX_FILE_BYTES) throw new SizeException();
        return blob;
    }

    private static final class Envelope {
        final int iterations;
        final byte[] salt, nonce, payload;

        Envelope(byte[] blob) {
            if (blob == null || blob.length > VAULT_MAX_FILE_BYTES) throw new IllegalArgumentException("bad vault size");
            String json = new String(blob, StandardCharsets.UTF_8);
            if (json.startsWith("\ufeff")) throw new IllegalArgumentException("BOM");
            Map<String, Object> m = MiniJson.asObject(MiniJson.parse(json));
            if (m == null || !MEMBERS.equals(m.keySet())) throw new IllegalArgumentException("vault members");
            if (!"pcvault".equals(m.get("format")) || !Long.valueOf(1).equals(m.get("v"))
                    || !"PBKDF2-SHA256".equals(m.get("kdf"))) throw new IllegalArgumentException("vault header");
            if (!(m.get("iterations") instanceof Long)) throw new IllegalArgumentException("iterations");
            long count = (Long) m.get("iterations");
            if (count < VAULT_ITER || count > VAULT_MAX_ITER) throw new IllegalArgumentException("iterations");
            iterations = (int) count;
            salt = decode(m.get("salt"));
            nonce = decode(m.get("nonce"));
            payload = decode(m.get("payload"));
            if (salt.length != SALT_LEN || nonce.length != NONCE_LEN || payload.length < TAG_BITS / 8)
                throw new IllegalArgumentException("vault lengths");
        }
    }

    public static boolean isVault(byte[] blob) {
        try {
            new Envelope(blob);
            return true;
        } catch (IllegalArgumentException e) { return false; }
    }

    /** Decrypts raw UTF-8 passphrase bytes for protocol vector replay. */
    public static byte[] openRaw(byte[] blob, byte[] passwordUtf8) throws Exception {
        Envelope envelope = new Envelope(blob);
        return cipher(Cipher.DECRYPT_MODE, passwordUtf8, envelope.salt, envelope.nonce, envelope.iterations)
                .doFinal(envelope.payload);
    }

    public static String open(byte[] blob, char[] password) throws Exception {
        byte[] normalized = nfc(password);
        try {
            return new String(openRaw(blob, normalized), StandardCharsets.UTF_8);
        } finally {
            Arrays.fill(normalized, (byte) 0);
        }
    }
}
