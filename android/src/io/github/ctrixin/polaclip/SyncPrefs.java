package io.github.ctrixin.polaclip;

import android.content.Context;
import android.content.SharedPreferences;
import android.os.Build;
import java.util.UUID;

/**
 * Sync preferences. Protocol v3 credentials ({@code device_secret}, current-epoch {@code group_secret}, roster,
 * {@code owner_device_id}; owner: {@code owner_secret} + member secrets) live ONLY as one AES-GCM blob sealed with a
 * non-exportable AndroidKeyStore key ({@link KeystoreKeys#ALIAS_V3_GROUP}) in private prefs, excluded from cloud
 * backup and device transfer (§12). There is no bearer token, no hub/token pair and no plaintext room key any more.
 */
public final class SyncPrefs {
    private static final String NAME = "polaclip_sync";
    private static final String KEY_GROUP = "v3_group_enc";

    /** v1 / v2 / v2.1 preference keys wiped by the clean v3 upgrade (§15.3). */
    static final String[] LEGACY_KEYS = {"token", "token_enc", "hub_url", "e2ee_relay", "e2ee_room_id", "e2ee_key_enc",
            "e2ee_key_plain", "last_working_hub", "hub_instance"};

    private SyncPrefs() {}

    private static SharedPreferences prefs(Context ctx) {
        return ctx.getApplicationContext().getSharedPreferences(NAME, Context.MODE_PRIVATE);
    }

    public static boolean isEnabled(Context ctx) { return prefs(ctx).getBoolean("enabled", false); }

    // Guide state is deliberately additive and lives beside the existing sync preferences.
    public static boolean isOnboardingDone(Context ctx) { return prefs(ctx).getBoolean("onboarding_done", false); }
    public static void setOnboardingDone(Context ctx, boolean value) {
        prefs(ctx).edit().putBoolean("onboarding_done", value).apply();
    }
    public static int getLastSeenGuideBuild(Context ctx) {
        return prefs(ctx).getInt("last_seen_guide_build", 0);
    }
    public static void setLastSeenGuideBuild(Context ctx, int build) {
        prefs(ctx).edit().putInt("last_seen_guide_build", Math.max(0, build)).apply();
    }

    /** Existing preference evidence used to avoid showing first-launch onboarding to upgraded users. */
    public static boolean hasLegacyInstallEvidence(Context ctx) {
        SharedPreferences p = prefs(ctx);
        return p.contains("enabled") || p.contains("relay_url") || p.contains("device_name")
                || p.contains("device_id") || p.contains("target_id") || p.contains("target_name");
    }

    public static void setEnabled(Context ctx, boolean v) {
        SharedPreferences.Editor e = prefs(ctx).edit().putBoolean("enabled", v);
        if (v) e.putString("revoked_note", "");
        e.apply();
    }

    // ------------------------------------------------------------------ v3 group credentials (sealed)

    private static final GroupCredentialWrite GROUP_WRITE = new GroupCredentialWrite();
    private static volatile String[] groupCache;   // {sealed, json}

    /** The sealed v3 group, or null (not paired / key gone / tampered — never falls back to anything else). */
    public static V3Sync.Group loadGroup(Context ctx) {
        String enc = prefs(ctx).getString(KEY_GROUP, "");
        if (enc == null || enc.isEmpty()) return null;
        String[] c = groupCache;
        String json;
        if (c != null && c[0].equals(enc)) {
            json = c[1];
        } else {
            try {
                // Read-only box: sealed credentials exist but the alias is gone → fail, never re-key.
                json = KeystoreKeys.boxExisting(KeystoreKeys.ALIAS_V3_GROUP).openFromBase64(enc);
                groupCache = new String[]{enc, json};
            } catch (Exception e) {
                return null;
            }
        }
        return V3Sync.Group.fromJson(json);
    }

    /** Seals {@code g} (null = delete). Never stores v3 secrets in plaintext: a Keystore failure means not persisted. */
    public static synchronized boolean saveGroup(Context ctx, V3Sync.Group g) {
        groupCache = null;
        SharedPreferences.Editor e = prefs(ctx).edit();
        String json = g == null ? null : g.toJson();
        return GROUP_WRITE.save(json, value -> KeystoreKeys.box(KeystoreKeys.ALIAS_V3_GROUP).sealToBase64(value), sealed -> {
            if (sealed == null) return e.remove(KEY_GROUP).commit();
            if (!e.putString(KEY_GROUP, sealed).commit()) return false;
            groupCache = new String[]{sealed, json};
            return true;
        });
    }

    public static String getGroupStorageWarning() { return GROUP_WRITE.warning(); }

    public static boolean isPaired(Context ctx) {
        String enc = prefs(ctx).getString(KEY_GROUP, "");
        return enc != null && !enc.isEmpty();
    }

    /** v3 is end-to-end encrypted by construction: any group is an E2EE group. */
    public static boolean isE2eeActive(Context ctx) { return isPaired(ctx); }

    public static boolean isGroupSealed(Context ctx) { return isPaired(ctx); }

    /**
     * §15.3 clean upgrade: an old v2 token / hub / v2.1 room key → wipe them (and their Keystore aliases), switch sync
     * off and show 「PolaClip 已升级为端到端加密，请重新配对」. Returns true when something was migrated.
     */
    public static boolean migrateLegacy(Context ctx) {
        SharedPreferences p = prefs(ctx);
        boolean found = false;
        for (String k : LEGACY_KEYS) if (p.contains(k)) found = true;
        if (!found) return false;
        SharedPreferences.Editor e = p.edit();
        for (String k : LEGACY_KEYS) e.remove(k);
        e.putBoolean("enabled", false).putString("revoked_note", V3Sync.UPGRADE_NOTICE).putString("target_id", "")
                .putString("target_name", "").commit();
        KeystoreKeys.delete(KeystoreKeys.ALIAS_TOKEN);
        KeystoreKeys.delete(KeystoreKeys.ALIAS_E2EE_KEY);
        return true;
    }

    // ------------------------------------------------------------------ relay setting (§11.1, §16.1)

    /** The relay the user typed in Settings ("" = none). Grants / QR codes carry their own relay and win. */
    public static String getRelayUrl(Context ctx) { return prefs(ctx).getString("relay_url", "").trim(); }

    public static void setRelayUrl(Context ctx, String v) {
        String n = V3Crypto.normalizeBase(v == null ? "" : v);
        prefs(ctx).edit().putString("relay_url", n == null ? "" : n).apply();
    }

    /** Settings > {@link RelayConfig#DEFAULT_RELAY_URL}; an empty result means 「需要填写中继地址」. */
    public static String effectiveDefaultRelay(Context ctx) { return RelayConfig.effectiveRelay(null, getRelayUrl(ctx)); }

    // ------------------------------------------------------------------ device & general prefs

    public static String getDeviceName(Context ctx) {
        String def = Build.MODEL == null ? "Android" : Build.MODEL.trim();
        String v = prefs(ctx).getString("device_name", def);
        return (v == null || v.trim().isEmpty()) ? def : v.trim();
    }

    public static void setDeviceName(Context ctx, String v) {
        prefs(ctx).edit().putString("device_name", v == null ? "" : v.trim()).apply();
    }

    /** The v3 {@code device_id} assigned by the owner; a local id (display / history only) before pairing. */
    public static String getDeviceId(Context ctx) {
        V3Sync.Group g = SyncEngine.get().currentGroup();
        if (g != null) return g.deviceId;
        String v = prefs(ctx).getString("device_id", "");
        if (v == null || v.trim().isEmpty()) {
            v = UUID.randomUUID().toString();
            prefs(ctx).edit().putString("device_id", v).apply();
        }
        return v;
    }

    /**
     * Remote clips automatically update this phone's system clipboard so they can be pasted directly
     * in WeChat / any chat app. Default ON; turn off in Settings for drawer-only mode.
     */
    public static boolean isRemoteOverwrite(Context ctx) { return prefs(ctx).getBoolean("remote_overwrite_v2", true); }

    public static void setRemoteOverwrite(Context ctx, boolean v) {
        prefs(ctx).edit().putBoolean("remote_overwrite_v2", v).putBoolean("remote_overwrite", v).apply();
    }

    /** Strip Markdown when writing remote clips / quick-copying cards. Default ON. */
    public static boolean isAutoStripMarkdown(Context ctx) { return prefs(ctx).getBoolean("auto_strip_markdown", true); }

    public static void setAutoStripMarkdown(Context ctx, boolean v) {
        prefs(ctx).edit().putBoolean("auto_strip_markdown", v).apply();
    }

    /** SMS / app verification codes are pushed to the other devices (never stored locally). */
    public static boolean isOtpPushEnabled(Context ctx) { return prefs(ctx).getBoolean("otp_push", true); }

    public static void setOtpPushEnabled(Context ctx, boolean v) { prefs(ctx).edit().putBoolean("otp_push", v).apply(); }

    /** Detected secrets are pushed to the other devices ONLY when this is on (default OFF, like macOS). */
    public static boolean isSyncSecrets(Context ctx) { return prefs(ctx).getBoolean("sync_secrets", false); }

    public static void setSyncSecrets(Context ctx, boolean v) { prefs(ctx).edit().putBoolean("sync_secrets", v).apply(); }

    /** Automatically mask detected passwords / API keys in card lists (default ON, aligned with macOS & iOS). */
    public static boolean isMaskSecrets(Context ctx) { return prefs(ctx).getBoolean("mask_secrets", true); }

    public static void setMaskSecrets(Context ctx, boolean v) { prefs(ctx).edit().putBoolean("mask_secrets", v).apply(); }

    /** Selectable gallery photo paper frame styles (aligned 1:1 with macOS & iOS PhotoPaperStyle). */
    public static final String PHOTO_PAPER_LEICA_WHITE = "leicaWhite";
    public static final String PHOTO_PAPER_DARKROOM_FILM = "darkroomFilm";
    public static final String PHOTO_PAPER_VINTAGE_POLAROID = "vintagePolaroid";
    public static final String PHOTO_PAPER_PASTEL_DREAM = "pastelDream";

    public static String normalizePhotoPaperStyle(String raw) {
        if (PHOTO_PAPER_DARKROOM_FILM.equals(raw)) return PHOTO_PAPER_DARKROOM_FILM;
        if (PHOTO_PAPER_VINTAGE_POLAROID.equals(raw)) return PHOTO_PAPER_VINTAGE_POLAROID;
        if (PHOTO_PAPER_PASTEL_DREAM.equals(raw)) return PHOTO_PAPER_PASTEL_DREAM;
        return PHOTO_PAPER_LEICA_WHITE;
    }

    public static String getPhotoPaperStyle(Context ctx) {
        return normalizePhotoPaperStyle(prefs(ctx).getString("photo_paper_style", PHOTO_PAPER_LEICA_WHITE));
    }

    public static void setPhotoPaperStyle(Context ctx, String style) {
        prefs(ctx).edit().putString("photo_paper_style", normalizePhotoPaperStyle(style)).apply();
    }

    /** PinSync scope {@code k} opt-in (§18.2「同步密钥分组」): secret pins sync only to peers that also opted in. */
    public static boolean isPinSyncSecrets(Context ctx) { return prefs(ctx).getBoolean("sync_pin_secrets", false); }

    public static void setPinSyncSecrets(Context ctx, boolean v) { prefs(ctx).edit().putBoolean("sync_pin_secrets", v).apply(); }

    /** Single-device outbound toggle: when OFF, stops pushing local copies outward without leaving the sync group. */
    public static boolean isOutboundSyncEnabled(Context ctx) { return prefs(ctx).getBoolean("outbound_sync_enabled", true); }

    public static void setOutboundSyncEnabled(Context ctx, boolean v) { prefs(ctx).edit().putBoolean("outbound_sync_enabled", v).apply(); }

    /** Auto-sync newly taken Android screenshots via MediaStore observer (default OFF). */
    public static boolean isAutoSyncScreenshots(Context ctx) { return prefs(ctx).getBoolean("auto_sync_screenshots", false); }

    public static void setAutoSyncScreenshots(Context ctx, boolean v) { prefs(ctx).edit().putBoolean("auto_sync_screenshots", v).apply(); }

    static synchronized void migrateNotSecretOverrides(Context ctx) {
        SharedPreferences p = prefs(ctx);
        if (p.contains(NotSecretOverrides.LEGACY_KEY)) {
            NotSecretOverrides.removeLegacy(key -> p.edit().remove(key).commit());
        }
    }

    /** Explicit “not a password” overrides are indexed by a device-local HMAC of the text. */
    public static boolean isUnhiddenSecret(Context ctx, String text) {
        if (ctx == null || text == null || text.trim().isEmpty()) return false;
        java.util.Set<String> set = prefs(ctx).getStringSet(NotSecretOverrides.STORE_KEY, null);
        if (set == null || set.isEmpty()) return false;
        try {
            return set.contains(NotSecretOverrides.tag(text, KeystoreKeys::notSecretKey));
        } catch (Exception e) { return false; }
    }

    public static synchronized boolean markNotSecret(Context ctx, String text) {
        if (ctx == null || text == null || text.trim().isEmpty()) return false;
        try {
            SharedPreferences p = prefs(ctx);
            java.util.Set<String> next = new java.util.LinkedHashSet<>(
                    p.getStringSet(NotSecretOverrides.STORE_KEY, java.util.Collections.emptySet()));
            next.add(NotSecretOverrides.tag(text, KeystoreKeys::notSecretKey));
            while (next.size() > 200) next.remove(next.iterator().next());
            p.edit().putStringSet(NotSecretOverrides.STORE_KEY, next).apply();
            return true;
        } catch (Exception e) { return false; }
    }

    // ------------------------------------------------------------------ secret copy verification & retention

    public static int getSecretRevealSeconds(Context ctx) {
        int v = prefs(ctx).getInt("secretRevealSeconds", 3);
        return v == 0 || v == 3 || v == 5 || v == 7 ? v : 3;
    }

    public static void setSecretRevealSeconds(Context ctx, int v) {
        if (v != 0 && v != 3 && v != 5 && v != 7) throw new IllegalArgumentException("reveal duration");
        prefs(ctx).edit().putInt("secretRevealSeconds", v).apply();
    }

    /** 每次验证 — every concealed secret copy asks for biometric / device credential. */
    public static final int SECRET_AUTH_ALWAYS = 0;
    /** 5 分钟内免验证（默认）— one successful verification covers the next 5 minutes. */
    public static final int SECRET_AUTH_GRACE5 = 1;
    /** 免验证 — never verify before copying. */
    public static final int SECRET_AUTH_NEVER = 2;

    public static int getSecretCopyAuth(Context ctx) {
        return prefs(ctx).getInt("secret_copy_auth", SECRET_AUTH_GRACE5);
    }

    public static void setSecretCopyAuth(Context ctx, int v) {
        prefs(ctx).edit().putInt("secret_copy_auth", v).apply();
    }

    /** 保留策略（默认：保留）— see {@link PinboardStore#applyRetention}. */
    public static int getRetentionPolicy(Context ctx) {
        return prefs(ctx).getInt("retention_policy", PinboardStore.RETENTION_KEEP);
    }

    public static void setRetentionPolicy(Context ctx, int v) {
        prefs(ctx).edit().putInt("retention_policy", v).apply();
    }

    public static int getCacheRetentionDays(Context ctx) {
        return CacheHealthManager.normalizeRetentionDays(
                prefs(ctx).getInt("cache_retention_days", CacheHealthManager.DEFAULT_RETENTION_DAYS));
    }

    public static void setCacheRetentionDays(Context ctx, int days) {
        prefs(ctx).edit().putInt("cache_retention_days", CacheHealthManager.normalizeRetentionDays(days)).apply();
    }

    /** Sticky targeted-send device (long-press a port chip). Empty id = broadcast to everyone. */
    public static String getTargetId(Context ctx) { return prefs(ctx).getString("target_id", ""); }
    public static String getTargetName(Context ctx) { return prefs(ctx).getString("target_name", ""); }

    public static void setTarget(Context ctx, String id, String name) {
        prefs(ctx).edit().putString("target_id", id == null ? "" : id)
                .putString("target_name", name == null ? "" : name).apply();
    }

    /** Why sync is off (kicked / upgraded / left); empty when it was not switched off for a reason. */
    public static String getRevokedNote(Context ctx) { return prefs(ctx).getString("revoked_note", ""); }

    public static void setRevokedNote(Context ctx, String v) {
        prefs(ctx).edit().putString("revoked_note", v == null ? "" : v).apply();
    }

    /** Short description of the current group for confirmation dialogs. */
    public static String currentTargetSummary(Context ctx) {
        V3Sync.Group g = loadGroup(ctx);
        if (g == null) return "";
        return (g.relay.isEmpty() ? "局域网组" : ClipFormat.host(g.relay)) + "（组 " + g.roomId.substring(0, 8) + "…）";
    }
}
