package io.github.ctrixin.polaclip;

import android.security.keystore.KeyGenParameterSpec;
import android.security.keystore.KeyProperties;
import java.security.KeyStore;
import javax.crypto.KeyGenerator;
import javax.crypto.SecretKey;

/**
 * Non-exportable AES-256 keys in the Android Keystore ({@code AndroidKeyStore}).
 *
 * <p>Two deliberately separate entry points:
 * <ul>
 *   <li>{@link #getExisting} — returns the key only when it already exists, NEVER generates one. Used
 *       when decrypting existing ciphertext: if the ciphertext file is on disk but its Keystore alias
 *       is gone (key rotation, restore, keystore wipe), the caller must LOCK instead of silently
 *       minting a new key whose first save would overwrite the still-good ciphertext forever.</li>
 *   <li>{@link #create} — get-or-generate. Used only when writing brand-new data that has no
 *       existing ciphertext to protect.</li>
 * </ul>
 */
final class KeystoreKeys {
    private KeystoreKeys() {}

    static final String ALIAS_STORE = "polaclip.board.v1";
    static final String ALIAS_TOKEN = "polaclip.token.v1";
    static final String ALIAS_E2EE_KEY = "polaclip.e2ee.v1";
    /** Protocol v3 group credentials (§12). The two aliases above are v2 leftovers, deleted by the v3 upgrade. */
    static final String ALIAS_V3_GROUP = "polaclip.v3.group";

    /** Removes a Keystore entry (no-op when absent). */
    static synchronized void delete(String alias) {
        try {
            KeyStore ks = KeyStore.getInstance("AndroidKeyStore");
            ks.load(null);
            if (ks.containsAlias(alias)) ks.deleteEntry(alias);
        } catch (Exception ignored) {}
    }

    /** The existing key, or null when the alias is absent. Never generates. */
    static synchronized SecretKey getExisting(String alias) throws Exception {
        KeyStore ks = KeyStore.getInstance("AndroidKeyStore");
        ks.load(null);
        KeyStore.Entry e = ks.getEntry(alias, null);
        if (e instanceof KeyStore.SecretKeyEntry) return ((KeyStore.SecretKeyEntry) e).getSecretKey();
        return null;
    }

    /** Get-or-generate: the existing key, or a freshly generated non-exportable AES-256 key. */
    static synchronized SecretKey create(String alias) throws Exception {
        SecretKey k = getExisting(alias);
        if (k != null) return k;
        KeyGenerator kg = KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, "AndroidKeyStore");
        kg.init(new KeyGenParameterSpec.Builder(alias, KeyProperties.PURPOSE_ENCRYPT | KeyProperties.PURPOSE_DECRYPT)
                .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
                .setKeySize(256)
                .setRandomizedEncryptionRequired(true)
                .build());
        return kg.generateKey();
    }

    static synchronized SecretKey notSecretKey() throws Exception {
        String alias = "polaclip.not-secret.v1";
        SecretKey key = getExisting(alias);
        if (key != null) return key;
        KeyGenerator generator = KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_HMAC_SHA256, "AndroidKeyStore");
        generator.init(new KeyGenParameterSpec.Builder(alias, KeyProperties.PURPOSE_SIGN)
                .setKeySize(256)
                .build());
        return generator.generateKey();
    }

    /** Read-only box: fails when the alias is missing — never silently re-keys existing ciphertext. */
    static SecretBox boxExisting(final String alias) {
        return new SecretBox(() -> {
            SecretKey k = getExisting(alias);
            if (k == null) throw new IllegalStateException("keystore alias missing: " + alias);
            return k;
        });
    }

    /**
     * Box for the pinboard / group store: when ciphertext already exists on disk ({@code ciphertextExists})
     * a missing alias must surface as a decrypt failure (caller locks) — never as a silent new key.
     * When nothing sealed exists yet the box may create the key on first write (first run / migration).
     */
    static SecretBox boxGuarded(final String alias, final boolean ciphertextExists) {
        return new SecretBox(() -> ciphertextExists ? getExisting(alias) : create(alias));
    }

    /** Legacy get-or-create box (key generated on first use). Prefer {@link #boxExisting}/{@link #boxGuarded}. */
    static SecretBox box(final String alias) {
        return new SecretBox(() -> create(alias));
    }
}
