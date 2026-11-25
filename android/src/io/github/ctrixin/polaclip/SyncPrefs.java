package io.github.ctrixin.polaclip;

import android.content.Context;
import android.content.SharedPreferences;
import android.os.Build;
import java.util.UUID;

public final class SyncPrefs {
    private static final String NAME = "polaclip_sync";

    private static SharedPreferences prefs(Context ctx) {
        return ctx.getApplicationContext().getSharedPreferences(NAME, Context.MODE_PRIVATE);
    }

    public static boolean isEnabled(Context ctx) {
        return prefs(ctx).getBoolean("enabled", false);
    }

    public static void setEnabled(Context ctx, boolean v) {
        SharedPreferences.Editor e = prefs(ctx).edit().putBoolean("enabled", v);
        if (v) e.putString("revoked_note", "");
        e.apply();
    }

    public static String getHubUrl(Context ctx) {
        return prefs(ctx).getString("hub_url", "").trim();
    }

    public static void setHubUrl(Context ctx, String v) {
        prefs(ctx).edit().putString("hub_url", v == null ? "" : v.trim()).apply();
    }

    /**
     * The sync token is stored AES-GCM sealed with a non-exportable Android Keystore key ({@code token_enc});
     * a legacy plaintext {@code token} preference is migrated (and erased) on first read.
     */
    /** {sealed, plain} of the last decrypt, so the hot path does not hit the Keystore on every request. */
    private static volatile String[] tokenCache;

    public static String getToken(Context ctx) {
        SharedPreferences p = prefs(ctx);
        String enc = p.getString("token_enc", "");
        if (enc != null && !enc.isEmpty()) {
            String[] c = tokenCache;
            if (c != null && c[0].equals(enc)) return c[1];
            try {
                String t = KeystoreKeys.box(KeystoreKeys.ALIAS_TOKEN).openFromBase64(enc).trim();
                tokenCache = new String[]{enc, t};
                return t;
            } catch (Exception e) {
                return "";       // key gone / tampered: never fall back to anything else
            }
        }
        String legacy = p.getString("token", "");
        legacy = legacy == null ? "" : legacy.trim();
        if (!legacy.isEmpty()) setToken(ctx, legacy);
        return legacy;
    }

    public static void setToken(Context ctx, String v) {
        String t = v == null ? "" : v.trim();
        tokenCache = null;
        SharedPreferences.Editor e = prefs(ctx).edit();
        if (t.isEmpty()) {
            e.remove("token_enc").remove("token");
        } else {
            try {
                e.putString("token_enc", KeystoreKeys.box(KeystoreKeys.ALIAS_TOKEN).sealToBase64(t)).remove("token");
            } catch (Exception ex) {
                // Keystore unavailable (very rare, broken ROMs): keep sync working in private prefs rather than lose it.
                e.putString("token", t).remove("token_enc");
            }
        }
        e.commit();
    }

    /** True when the token is stored Keystore-sealed (diagnostics). */
    public static boolean isTokenSealed(Context ctx) {
        String enc = prefs(ctx).getString("token_enc", "");
        return enc != null && !enc.isEmpty();
    }

    public static String getDeviceName(Context ctx) {
        String def = Build.MODEL == null ? "android" : Build.MODEL.toLowerCase().replace(" ", "-");
        String v = prefs(ctx).getString("device_name", def);
        return (v == null || v.trim().isEmpty()) ? def : v.trim();
    }

    public static void setDeviceName(Context ctx, String v) {
        prefs(ctx).edit().putString("device_name", v == null ? "" : v.trim()).apply();
    }

    public static String getDeviceId(Context ctx) {
        String v = prefs(ctx).getString("device_id", "");
        if (v == null || v.trim().isEmpty()) {
            v = UUID.randomUUID().toString();
            prefs(ctx).edit().putString("device_id", v).apply();
        }
        return v;
    }

    public static String getLastWorkingHub(Context ctx) {
        return prefs(ctx).getString("last_working_hub", "").trim();
    }

    public static void setLastWorkingHub(Context ctx, String v) {
        prefs(ctx).edit().putString("last_working_hub", v == null ? "" : v.trim()).apply();
    }

    /** P0: remote clips only land in the drawer; the local clipboard is NOT overwritten unless enabled. */
    public static boolean isRemoteOverwrite(Context ctx) {
        return prefs(ctx).getBoolean("remote_overwrite", false);
    }

    public static void setRemoteOverwrite(Context ctx, boolean v) {
        prefs(ctx).edit().putBoolean("remote_overwrite", v).apply();
    }

    /** P0: SMS / app verification codes are pushed to the other devices (never stored locally). */
    public static boolean isOtpPushEnabled(Context ctx) {
        return prefs(ctx).getBoolean("otp_push", true);
    }

    public static void setOtpPushEnabled(Context ctx, boolean v) {
        prefs(ctx).edit().putBoolean("otp_push", v).apply();
    }

    /**
     * Detected secrets (passwords / API keys / tokens) are pushed to the other devices ONLY when this is on.
     * Default OFF, matching macOS {@code syncSecrets}: a secret stays on this phone unless the user opts in.
     */
    public static boolean isSyncSecrets(Context ctx) {
        return prefs(ctx).getBoolean("sync_secrets", false);
    }

    public static void setSyncSecrets(Context ctx, boolean v) {
        prefs(ctx).edit().putBoolean("sync_secrets", v).apply();
    }

    /** {@code instance_id} of the hub this phone last saw in a {@code ready} event (hub restart detection). */
    public static String getHubInstance(Context ctx) { return prefs(ctx).getString("hub_instance", ""); }

    public static void setHubInstance(Context ctx, String v) {
        prefs(ctx).edit().putString("hub_instance", v == null ? "" : v).apply();
    }

    /** Sticky targeted-send device (long-press a port chip). Empty id = broadcast to everyone. */
    public static String getTargetId(Context ctx) { return prefs(ctx).getString("target_id", ""); }
    public static String getTargetName(Context ctx) { return prefs(ctx).getString("target_name", ""); }

    public static void setTarget(Context ctx, String id, String name) {
        prefs(ctx).edit().putString("target_id", id == null ? "" : id)
                .putString("target_name", name == null ? "" : name).apply();
    }

    /** {hub, token} for any supported pairing format, or null. Pure parsing — nothing is applied or stored here. */
    public static String[] parsePairing(String raw) {
        return PairingParser.parse(raw);
    }

    /**
     * Applies a pairing payload. UI code must only call this AFTER the user confirmed the target hub in an
     * AlertDialog (see MainActivity#confirmPairing): a hostile link must never silently re-point the clipboard.
     */
    public static boolean importPairing(Context ctx, String raw) {
        String[] parsed = parsePairing(raw);
        if (parsed == null) return false;
        applyPairing(ctx, parsed[0], parsed[1]);
        return true;
    }

    /** Stores a hub list + token the user has confirmed (deep link / QR / paste dialog, or the LAN PIN exchange). */
    public static void applyPairing(Context ctx, String hubs, String token) {
        // A different hub: nothing of the old one may leak into it (active hub, queued clips, clip ids, instance).
        SyncEngine.get().resetForNewPairing();
        setHubUrl(ctx, hubs);
        setToken(ctx, token);
        setLastWorkingHub(ctx, "");       // a different hub: forget the old hub's address and sticky target
        setHubInstance(ctx, "");
        setTarget(ctx, "", "");
        setRevokedNote(ctx, "");
        setEnabled(ctx, true);
    }

    /** 「退出同步并清除配对」: no hub, no token, sync off. */
    public static void clearPairing(Context ctx) {
        SyncEngine.get().resetForNewPairing();
        setHubInstance(ctx, "");
        setEnabled(ctx, false);
        setHubUrl(ctx, "");
        setToken(ctx, "");
        setLastWorkingHub(ctx, "");
        setTarget(ctx, "", "");
        setRevokedNote(ctx, "");
    }

    /** Why sync was switched off by the hub ("已被主机断开连接"); empty when it was not. */
    public static String getRevokedNote(Context ctx) { return prefs(ctx).getString("revoked_note", ""); }

    public static void setRevokedNote(Context ctx, String v) {
        prefs(ctx).edit().putString("revoked_note", v == null ? "" : v).apply();
    }

    public static boolean isPaired(Context ctx) { return !getHubUrl(ctx).isEmpty() && !getToken(ctx).isEmpty(); }
}
