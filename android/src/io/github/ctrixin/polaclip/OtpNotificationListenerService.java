package io.github.ctrixin.polaclip;

import android.app.Notification;
import android.content.ComponentName;
import android.content.Context;
import android.content.Intent;
import android.net.Uri;
import android.os.Build;
import android.os.Bundle;
import android.os.Handler;
import android.os.Looper;
import android.provider.Settings;
import android.service.notification.NotificationListenerService;
import android.service.notification.StatusBarNotification;
import android.widget.Toast;

/**
 * P0 — Android verification code → desktop. Watches incoming SMS / app notifications,
 * extracts the 4-8 digit code and pushes it as kind="otp" (ttl 60s). The code is held only
 * in local variables: never logged, never added to history, never queued for retry.
 */
public final class OtpNotificationListenerService extends NotificationListenerService {
    private static final Handler main = new Handler(Looper.getMainLooper());
    private String lastCode = "";
    private long lastAt = 0;

    @Override
    public void onNotificationPosted(StatusBarNotification sbn) {
        try {
            if (sbn == null || getPackageName().equals(sbn.getPackageName())) return;
            if (!SyncPrefs.isEnabled(this) || !SyncPrefs.isOtpPushEnabled(this)) return;
            Notification n = sbn.getNotification();
            if (n == null || n.extras == null) return;
            if ((n.flags & Notification.FLAG_GROUP_SUMMARY) != 0) return;

            Bundle ex = n.extras;
            StringBuilder sb = new StringBuilder();
            append(sb, ex.getCharSequence(Notification.EXTRA_TITLE));
            append(sb, ex.getCharSequence(Notification.EXTRA_TEXT));
            append(sb, ex.getCharSequence(Notification.EXTRA_BIG_TEXT));
            append(sb, ex.getCharSequence(Notification.EXTRA_SUB_TEXT));
            CharSequence[] lines = ex.getCharSequenceArray(Notification.EXTRA_TEXT_LINES);
            if (lines != null) for (CharSequence l : lines) append(sb, l);

            String code = OtpExtractor.extract(sb);
            if (code == null) return;

            long now = System.currentTimeMillis();
            if (code.equals(lastCode) && now - lastAt < 30_000L) return; // notification updates / re-posts
            lastCode = code;
            lastAt = now;

            SyncEngine.get().pushOtp(this, code);
            main.post(() -> Toast.makeText(getApplicationContext(),
                    "✓ 验证码已推送到电脑（60 秒后自动焚毁）", Toast.LENGTH_SHORT).show());
        } catch (Throwable ignored) {
            // never surface notification content in logs
        }
    }

    private static void append(StringBuilder sb, CharSequence cs) {
        if (cs != null && cs.length() > 0) sb.append(cs).append('\n');
    }

    // ---- helpers used by MainActivity ----

    public static boolean isAccessGranted(Context ctx) {
        String flat = Settings.Secure.getString(ctx.getContentResolver(), "enabled_notification_listeners");
        if (flat == null || flat.isEmpty()) return false;
        String me = new ComponentName(ctx, OtpNotificationListenerService.class).flattenToString();
        for (String part : flat.split(":")) {
            if (me.equalsIgnoreCase(part)) return true;
        }
        return false;
    }

    /** One tap → the system "Notification access" page (detail page on Android 11+). */
    public static Intent accessSettingsIntent(Context ctx) {
        if (Build.VERSION.SDK_INT >= 30) {
            Intent i = new Intent(Settings.ACTION_NOTIFICATION_LISTENER_DETAIL_SETTINGS);
            i.putExtra(Settings.EXTRA_NOTIFICATION_LISTENER_COMPONENT_NAME,
                    new ComponentName(ctx, OtpNotificationListenerService.class).flattenToString());
            if (i.resolveActivity(ctx.getPackageManager()) != null) return i;
        }
        return new Intent(Settings.ACTION_NOTIFICATION_LISTENER_SETTINGS);
    }
}
