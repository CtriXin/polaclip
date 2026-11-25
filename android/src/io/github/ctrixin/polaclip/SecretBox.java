package io.github.ctrixin.polaclip;

import java.nio.charset.StandardCharsets;
import java.security.SecureRandom;
import java.util.Arrays;
import javax.crypto.Cipher;
import javax.crypto.SecretKey;
import javax.crypto.spec.GCMParameterSpec;

/**
 * Authenticated at-rest encryption, AES/GCM/NoPadding (pure JCA, JVM-testable). On the phone the key lives in the
 * Android Keystore ({@link KeystoreKeys}); tests pass an ordinary in-memory AES key.
 *
 * <p>Sealed format: {@code "PCE1" | 12-byte IV | ciphertext ‖ 16-byte tag}. {@link #isSealed} lets callers migrate
 * a legacy plaintext file / preference on first read.
 */
public final class SecretBox {
    public interface Provider { SecretKey key() throws Exception; }

    public static final byte[] MAGIC = {'P', 'C', 'E', '1'};
    private static final int IV_LEN = 12;
    private static final int TAG_BITS = 128;

    private final Provider provider;
    private final SecureRandom rnd = new SecureRandom();

    public SecretBox(Provider provider) { this.provider = provider; }

    public static SecretBox ofKey(final SecretKey key) { return new SecretBox(() -> key); }

    public static boolean isSealed(byte[] data) {
        if (data == null || data.length < MAGIC.length + IV_LEN + TAG_BITS / 8) return false;
        for (int i = 0; i < MAGIC.length; i++) if (data[i] != MAGIC[i]) return false;
        return true;
    }

    public byte[] seal(byte[] plain) throws Exception {
        SecretKey key = provider.key();
        Cipher c = Cipher.getInstance("AES/GCM/NoPadding");
        // Let the provider pick a fresh random IV (Android Keystore refuses caller-chosen IVs by default).
        c.init(Cipher.ENCRYPT_MODE, key);
        byte[] iv = c.getIV();
        if (iv == null || iv.length != IV_LEN) {
            iv = new byte[IV_LEN];
            rnd.nextBytes(iv);
            c.init(Cipher.ENCRYPT_MODE, key, new GCMParameterSpec(TAG_BITS, iv));
        }
        byte[] ct = c.doFinal(plain);
        byte[] out = new byte[MAGIC.length + IV_LEN + ct.length];
        System.arraycopy(MAGIC, 0, out, 0, MAGIC.length);
        System.arraycopy(iv, 0, out, MAGIC.length, IV_LEN);
        System.arraycopy(ct, 0, out, MAGIC.length + IV_LEN, ct.length);
        return out;
    }

    /** @throws Exception on a wrong key, a tampered byte or a non-sealed input (never returns garbage). */
    public byte[] open(byte[] sealed) throws Exception {
        if (!isSealed(sealed)) throw new IllegalArgumentException("not sealed");
        byte[] iv = Arrays.copyOfRange(sealed, MAGIC.length, MAGIC.length + IV_LEN);
        Cipher c = Cipher.getInstance("AES/GCM/NoPadding");
        c.init(Cipher.DECRYPT_MODE, provider.key(), new GCMParameterSpec(TAG_BITS, iv));
        return c.doFinal(sealed, MAGIC.length + IV_LEN, sealed.length - MAGIC.length - IV_LEN);
    }

    public String sealToBase64(String plain) throws Exception {
        return java.util.Base64.getEncoder().encodeToString(seal(plain.getBytes(StandardCharsets.UTF_8)));
    }

    public String openFromBase64(String b64) throws Exception {
        return new String(open(java.util.Base64.getDecoder().decode(b64)), StandardCharsets.UTF_8);
    }
}
