package io.github.ctrixin.polaclip;

/**
 * PROTOCOL_V3 §16.1: the one and only default relay URL on Android. It points at the built-in best-effort public
 * relay (ciphertext-only); Settings, pairing and tests all refer to this constant (no relay domain is hard-coded anywhere
 * else in {@code android/}).
 */
public final class RelayConfig {
    private RelayConfig() {}

    static final String DEFAULT_RELAY_URL = "https://polaclip.evilsngx.ccwu.cc";

    /** Placeholder / example used in UI hints (§9.1). */
    public static final String EXAMPLE_RELAY_URL = "https://relay.example.com";

    /** Copy shown wherever a relay is needed but none is configured (§11.1). */
    public static final String MISSING_RELAY_NOTICE = "需要填写中继地址";

    public static String defaultRelayUrl() { return DEFAULT_RELAY_URL; }

    /** §11.1 precedence: grant / QR {@code relay} > user setting > default constant; "" when none is usable. */
    public static String effectiveRelay(String grant, String user) {
        return effectiveRelay(grant, user, DEFAULT_RELAY_URL);
    }

    /** Same precedence with an explicit fallback (tests pass "" to exercise the no-relay path). */
    public static String effectiveRelay(String grant, String user, String fallback) {
        for (String c : new String[]{grant, user, fallback}) {
            String n = V3Crypto.normalizeBase(c);
            if (n != null) return n;
        }
        return "";
    }
}
