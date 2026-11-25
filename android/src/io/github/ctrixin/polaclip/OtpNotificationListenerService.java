package io.github.ctrixin.polaclip;

import android.app.Notification;
import android.content.ComponentName;
import android.content.Context;
import android.content.Intent;
import android.content.pm.ApplicationInfo;
import android.content.pm.PackageManager;
import android.os.Build;
import android.os.Bundle;
import android.os.Handler;
import android.os.Looper;
import android.provider.Settings;
import android.service.notification.NotificationListenerService;
import android.service.notification.StatusBarNotification;
import android.widget.Toast;

/**
 * Android verification code extractor: watches incoming SMS / app notifications,
 * extracts 4-8 digit codes via {@link OtpExtractor}, surfaces them on the home top banner
 * (in RAM only, never written to disk / history), and immediately pushes them to paired desktops.
 */
public final class OtpNotificationListenerService extends NotificationListenerService {
    private static final Handler main = new Handler(Looper.getMainLooper());
    private String lastCode = "";
    private long lastAt = 0;

    @Override
    public void onNotificationPosted(StatusBarNotification sbn) {
        try {
            if (sbn == null || getPackageName().equals(sbn.getPackageName())) return;
            if (!SyncPrefs.isOtpPushEnabled(this)) return;
            Notification n = sbn.getNotification();
            if (n == null || n.extras == null) return;
            if ((n.flags & Notification.FLAG_GROUP_SUMMARY) != 0) return;

            Bundle ex = n.extras;
            StringBuilder sb = new StringBuilder();
            CharSequence titleCs = ex.getCharSequence(Notification.EXTRA_TITLE);
            append(sb, titleCs);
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

            String source = resolveSource(sbn.getPackageName(), titleCs);
            boolean push = SyncPrefs.isEnabled(this);
            SyncEngine.get().recordDetectedOtp(this, code, source, push);
            final String toast = push ? "验证码已拾取并直达电脑" : "已拾取验证码";
            main.post(() -> Toast.makeText(getApplicationContext(), toast, Toast.LENGTH_SHORT).show());
        } catch (Throwable ignored) {
            // never surface notification content in logs
        }
    }

    private String resolveSource(String pkg, CharSequence titleCs) {
        if (titleCs != null) {
            String t = titleCs.toString().trim();
            if (!t.isEmpty() && t.length() <= 14 && !t.matches(".*\\d{4,}.*")) return t;
        }
        try {
            PackageManager pm = getPackageManager();
            ApplicationInfo ai = pm.getApplicationInfo(pkg, 0);
            CharSequence label = pm.getApplicationLabel(ai);
            if (label != null && label.length() > 0) return label.toString();
        } catch (Exception ignored) {}
        return "短信通知";
    }

    private static void append(StringBuilder sb, CharSequence cs) {
        if (cs != null && cs.length() > 0) sb.append(cs).append('\n');
    }

    // ---- helpers used by Settings / MainActivity ----

    public static boolean isAccessGranted(Context ctx) {
        String flat = Settings.Secure.getString(ctx.getContentResolver(), "enabled_notification_listeners");
        if (flat == null || flat.isEmpty()) return false;
        String me = new ComponentName(ctx, OtpNotificationListenerService.class).flattenToString();
        for (String part : flat.split(":")) {
            if (me.equalsIgnoreCase(part)) return true;
        }
        return false;
    }

    /** One tap -> the system "Notification access" page (detail page on Android 11+). */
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
