package io.github.ctrixin.polaclip;

import android.security.keystore.KeyGenParameterSpec;
import android.security.keystore.KeyProperties;
import java.security.KeyStore;
import javax.crypto.KeyGenerator;
import javax.crypto.SecretKey;

/** Non-exportable AES-256 keys in the Android Keystore ({@code AndroidKeyStore}), created on first use. */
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

    static synchronized SecretKey getOrCreate(String alias) throws Exception {
        KeyStore ks = KeyStore.getInstance("AndroidKeyStore");
        ks.load(null);
        KeyStore.Entry e = ks.getEntry(alias, null);
        if (e instanceof KeyStore.SecretKeyEntry) return ((KeyStore.SecretKeyEntry) e).getSecretKey();
        KeyGenerator kg = KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, "AndroidKeyStore");
        kg.init(new KeyGenParameterSpec.Builder(alias, KeyProperties.PURPOSE_ENCRYPT | KeyProperties.PURPOSE_DECRYPT)
                .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
                .setKeySize(256)
                .setRandomizedEncryptionRequired(true)
                .build());
        return kg.generateKey();
    }

    static SecretBox box(final String alias) {
        return new SecretBox(() -> getOrCreate(alias));
    }
}
