namespace PolaClip
{
    /// PROTOCOL_V3 §16.1 (D8): the one and only default relay URL on Windows.
    /// It points at the built-in best-effort public relay (ciphertext-only); every
    /// other piece of code (Settings, pairing, tests) refers to this constant.
    static class RelayConfig
    {
        public const string DefaultRelayUrl = "https://polaclip.evilsngx.ccwu.cc";

        /// Placeholder shown in the relay field and used in examples (§9.1).
        public const string ExampleRelayUrl = "https://relay.example.com";

        /// Copy shown wherever a relay is needed but none is configured (§11.1).
        public const string MissingRelayNotice = "需要填写中继地址";

        /// §11.1 precedence: grant / QR relay > user setting > default constant.
        /// Returns a normalized base (no trailing slash) or "" when none is usable.
        public static string EffectiveRelay(string grant, string user)
        {
            return EffectiveRelay(grant, user, DefaultRelayUrl);
        }

        public static string EffectiveRelay(string grant, string user, string fallback)
        {
            foreach (var c in new[] { grant, user, fallback })
            {
                string n = string.IsNullOrWhiteSpace(c) ? null : V3.NormalizeBase(c);
                if (n != null) return n;
            }
            return "";
        }
    }
}
