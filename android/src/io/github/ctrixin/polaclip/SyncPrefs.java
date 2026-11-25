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

    public static String getToken(Context ctx) {
        return prefs(ctx).getString("token", "").trim();
    }

    public static void setToken(Context ctx, String v) {
        prefs(ctx).edit().putString("token", v == null ? "" : v.trim()).apply();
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
        setHubUrl(ctx, hubs);
        setToken(ctx, token);
        setLastWorkingHub(ctx, "");       // a different hub: forget the old hub's address and sticky target
        setTarget(ctx, "", "");
        setRevokedNote(ctx, "");
        setEnabled(ctx, true);
    }

    /** 「退出同步并清除配对」: no hub, no token, sync off. */
    public static void clearPairing(Context ctx) {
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
