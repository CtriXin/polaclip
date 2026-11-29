package io.github.ctrixin.polaclip;

import android.content.ClipData;
import android.content.ClipDescription;
import android.content.ClipboardManager;
import android.content.Context;
import android.graphics.PixelFormat;
import android.net.Uri;
import android.os.Build;
import android.os.Handler;
import android.os.Looper;
import android.os.PersistableBundle;
import android.provider.Settings;
import android.view.Gravity;
import android.view.View;
import android.view.WindowManager;
import java.util.ArrayList;
import java.util.List;

/**
 * 1x1-pixel invisible overlay window that briefly acquires window focus (~60ms)
 * to read the system clipboard on Android 10+ when a copy event is detected in
 * WeChat or any other app, then releases focus immediately with zero visual flash.
 */
public final class OverlayClipboardReader {
    private static final Handler main = new Handler(Looper.getMainLooper());
    private static long lastTriggerAt = 0;

    public static void triggerReadAndPush(Context ctx) {
        Context app = ctx.getApplicationContext();
        if (!SyncPrefs.isEnabled(app)) return;
        long now = System.currentTimeMillis();
        if (now - lastTriggerAt < 350) return;
        lastTriggerAt = now;

        main.postDelayed(() -> {
            // Fast path: if app currently has focus or permission allows direct read
            if (tryReadDirectly(app)) return;

            // Android 10+ background path: 1x1 invisible focusable overlay for ~60ms
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M && !Settings.canDrawOverlays(app)) {
                return;
            }
            WindowManager wm = (WindowManager) app.getSystemService(Context.WINDOW_SERVICE);
            if (wm == null) return;

            final View tiny = new View(app);
            tiny.setAlpha(0f);
            int type = Build.VERSION.SDK_INT >= Build.VERSION_CODES.O
                    ? WindowManager.LayoutParams.TYPE_APPLICATION_OVERLAY
                    : WindowManager.LayoutParams.TYPE_PHONE;
            WindowManager.LayoutParams lp = new WindowManager.LayoutParams(
                    1, 1, type,
                    WindowManager.LayoutParams.FLAG_NOT_TOUCH_MODAL
                            | WindowManager.LayoutParams.FLAG_WATCH_OUTSIDE_TOUCH
                            | WindowManager.LayoutParams.FLAG_ALT_FOCUSABLE_IM,
                    PixelFormat.TRANSLUCENT);
            lp.gravity = Gravity.TOP | Gravity.START;
            lp.x = 0;
            lp.y = 0;

            try {
                wm.addView(tiny, lp);
            } catch (Exception ignored) {
                return;
            }

            tiny.postDelayed(() -> {
                try {
                    tryReadDirectly(app);
                } finally {
                    try { wm.removeViewImmediate(tiny); } catch (Exception ignored) {}
                }
            }, 65);
        }, 120);
    }

    private static boolean tryReadDirectly(Context ctx) {
        try {
            ClipboardManager cm = (ClipboardManager) ctx.getSystemService(Context.CLIPBOARD_SERVICE);
            if (cm == null || !cm.hasPrimaryClip()) return false;
            ClipData clip = cm.getPrimaryClip();
            if (clip == null || clip.getItemCount() == 0) return false;
            ClipDescription desc = clip.getDescription();
            if (desc != null) {
                PersistableBundle extras = desc.getExtras();
                if (extras != null && ClipPrivacy.shouldSkip(
                        extras.get(ClipPrivacy.EXTRA_IS_SENSITIVE), extras.get(ClipPrivacy.EXTRA_IS_REMOTE_DEVICE))) {
                    // Password managers (IS_SENSITIVE) and clips that came from another device (IS_REMOTE_DEVICE)
                    // are never read: returning true also stops the overlay fallback from retrying.
                    return true;
                }
                // Collect image content:// URIs (e.g. Samsung Gallery "复制至剪贴板") instead of dropping them.
                final List<Uri> imageUris = new ArrayList<>();
                boolean descIsImage = false;
                for (int m = 0; m < desc.getMimeTypeCount(); m++) {
                    String mt = desc.getMimeType(m);
                    if (mt != null && mt.startsWith("image/")) { descIsImage = true; break; }
                }
                for (int i = 0; i < clip.getItemCount(); i++) {
                    Uri u = clip.getItemAt(i).getUri();
                    if (u == null) continue;
                    if (ImageSendHelper.isOwnFileProviderUri(u)) return true; // never echo our own clipboard image
                    String resolved = null;
                    try { resolved = ctx.getContentResolver().getType(u); } catch (Exception ignored) {}
                    if (descIsImage || (resolved != null && resolved.startsWith("image/"))) {
                        imageUris.add(u);
                    }
                }
                if (!imageUris.isEmpty()) {
                    final Context app = ctx.getApplicationContext();
                    final String hinted = desc.getMimeTypeCount() > 0 ? desc.getMimeType(0) : null;
                    new Thread(() -> {
                        for (Uri u : imageUris) {
                            ImageSendHelper.EncodedImage enc = ImageSendHelper.readAndFit(app, u, hinted);
                            if (enc != null) {
                                SyncEngine.get().pushImage(app, enc.bytes, enc.mime);
                            }
                        }
                    }, "PolaClipClipImg").start();
                    return true;
                }
                if (descIsImage && clip.getItemAt(0).getText() == null) {
                    return true;
                }
            }
            CharSequence cs = clip.getItemAt(0).coerceToText(ctx);
            if (cs == null) return false;
            String text = cs.toString();
            if (text.trim().isEmpty()) return false;
            SyncEngine.get().pushText(ctx, text);
            return true;
        } catch (Exception ignored) {
            return false;
        }
    }
}
