package io.github.ctrixin.polaclip;

import java.nio.charset.StandardCharsets;
import java.util.Base64;
import java.util.function.Consumer;
import javax.crypto.Mac;
import javax.crypto.SecretKey;

/** Device-local identifiers for explicit clipboard masking overrides. */
final class NotSecretOverrides {
    static final String STORE_KEY = "not_secret_hmacs";
    static final String LEGACY_KEY = "not_secret_hashes";

    interface KeyProvider { SecretKey key() throws Exception; }

    static String tag(String text, KeyProvider keys) throws Exception {
        Mac mac = Mac.getInstance("HmacSHA256");
        mac.init(keys.key());
        return Base64.getUrlEncoder().withoutPadding().encodeToString(mac.doFinal(
                ("POLACLIP-NOT-SECRET\n" + text.trim()).getBytes(StandardCharsets.UTF_8)));
    }

    static void removeLegacy(Consumer<String> remove) { remove.accept(LEGACY_KEY); }

    private NotSecretOverrides() {}
}
