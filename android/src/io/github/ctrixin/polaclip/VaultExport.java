package io.github.ctrixin.polaclip;

import java.nio.charset.StandardCharsets;
import java.security.SecureRandom;
import java.util.Arrays;
import javax.crypto.Cipher;
import javax.crypto.SecretKey;
import javax.crypto.SecretKeyFactory;
import javax.crypto.spec.GCMParameterSpec;
import javax.crypto.spec.PBEKeySpec;
import javax.crypto.spec.SecretKeySpec;

/**
 * {@code .pcvault} — password-protected export of the pinboard vault, shareable across devices and backups
 * (pure JCA, JVM-testable).
 *
 * <p>Layout: {@code "PCV1" | salt(16) | iterations(u32 BE) | iv(12) | AES-256-GCM ciphertext ‖ tag}.
 * Key = PBKDF2-HMAC-SHA256(passphrase, salt, {@value #PBKDF2_ITERATIONS}, 256-bit). Every export gets a fresh
 * salt + IV; a wrong password or a tampered byte fails the GCM tag and never returns garbage.
 */
public final class VaultExport {
    public static final byte[] MAGIC = {'P', 'C', 'V', '1'};
    public static final int PBKDF2_ITERATIONS = 600_000;
    private static final int SALT_LEN = 16;
    private static final int IV_LEN = 12;
    private static final int TAG_BITS = 128;
    private static final int KEY_BITS = 256;
    private static final int HEADER_LEN = MAGIC.length + SALT_LEN + 4 + IV_LEN;
    private static final SecureRandom RND = new SecureRandom();

    private VaultExport() {}

    public static boolean isVault(byte[] b) {
        if (b == null || b.length < HEADER_LEN + TAG_BITS / 8) return false;
        for (int i = 0; i < MAGIC.length; i++) if (b[i] != MAGIC[i]) return false;
        return true;
    }

    static SecretKey derive(char[] pw, byte[] salt, int iters) throws Exception {
        PBEKeySpec spec = new PBEKeySpec(pw, salt, iters, KEY_BITS);
        try {
            byte[] enc = SecretKeyFactory.getInstance("PBKDF2WithHmacSHA256").generateSecret(spec).getEncoded();
            return new SecretKeySpec(enc, "AES");
        } finally {
            spec.clearPassword();
        }
    }

    /** Vault JSON → sealed {@code .pcvault} bytes. */
    public static byte[] seal(String json, char[] password) throws Exception {
        byte[] salt = new byte[SALT_LEN];
        byte[] iv = new byte[IV_LEN];
        RND.nextBytes(salt);
        RND.nextBytes(iv);
        Cipher c = Cipher.getInstance("AES/GCM/NoPadding");
        c.init(Cipher.ENCRYPT_MODE, derive(password, salt, PBKDF2_ITERATIONS), new GCMParameterSpec(TAG_BITS, iv));
        byte[] ct = c.doFinal(json.getBytes(StandardCharsets.UTF_8));
        byte[] out = new byte[HEADER_LEN + ct.length];
        System.arraycopy(MAGIC, 0, out, 0, MAGIC.length);
        System.arraycopy(salt, 0, out, MAGIC.length, SALT_LEN);
        int it = PBKDF2_ITERATIONS;
        out[MAGIC.length + SALT_LEN] = (byte) (it >>> 24);
        out[MAGIC.length + SALT_LEN + 1] = (byte) (it >>> 16);
        out[MAGIC.length + SALT_LEN + 2] = (byte) (it >>> 8);
        out[MAGIC.length + SALT_LEN + 3] = (byte) it;
        System.arraycopy(iv, 0, out, MAGIC.length + SALT_LEN + 4, IV_LEN);
        System.arraycopy(ct, 0, out, HEADER_LEN, ct.length);
        return out;
    }

    /** @throws Exception on a wrong password, a tampered byte or a non-{@code .pcvault} input. */
    public static String open(byte[] blob, char[] password) throws Exception {
        if (!isVault(blob)) throw new IllegalArgumentException("not a .pcvault file");
        int o = MAGIC.length + SALT_LEN;
        long iters = ((long) (blob[o] & 0xff) << 24) | ((long) (blob[o + 1] & 0xff) << 16)
                | ((long) (blob[o + 2] & 0xff) << 8) | (blob[o + 3] & 0xff);
        if (iters <= 0 || iters > 10_000_000) throw new IllegalArgumentException("bad kdf iteration count");
        byte[] salt = Arrays.copyOfRange(blob, MAGIC.length, MAGIC.length + SALT_LEN);
        byte[] iv = Arrays.copyOfRange(blob, o + 4, o + 4 + IV_LEN);
        Cipher c = Cipher.getInstance("AES/GCM/NoPadding");
        c.init(Cipher.DECRYPT_MODE, derive(password, salt, (int) iters), new GCMParameterSpec(TAG_BITS, iv));
        byte[] pt = c.doFinal(blob, HEADER_LEN, blob.length - HEADER_LEN);
        return new String(pt, StandardCharsets.UTF_8);
    }
}
