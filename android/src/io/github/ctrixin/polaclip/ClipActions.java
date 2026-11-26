package io.github.ctrixin.polaclip;

import android.content.ClipData;
import android.content.ClipDescription;
import android.content.ClipboardManager;
import android.content.Context;
import android.content.Intent;
import android.net.Uri;
import android.os.Build;
import android.os.PersistableBundle;
import android.widget.Toast;
import java.io.ByteArrayOutputStream;
import java.io.File;
import java.io.FileInputStream;
import java.io.InputStream;

/** Copy / share / send actions on a {@link ClipItem}, shared by the card, the detail sheet and the quick overlay. */
final class ClipActions {
    private ClipActions() {}

    interface Done { void done(boolean ok); }

    /** How long a copied pairing code / PIN may stay on the clipboard. */
    static final long SENSITIVE_CLEAR_MS = 60_000L;

    /**
     * Plain-text clip; {@code sensitive} sets {@code ClipDescription.EXTRA_IS_SENSITIVE} (API 33+) so the system
     * clipboard preview hides it and well-behaved clipboard readers (including PolaClip's own watcher) skip it.
     */
    static ClipData plainClip(String text, boolean sensitive) {
        ClipData cd = ClipData.newPlainText("PolaClip", text);
        if (sensitive && Build.VERSION.SDK_INT >= 33) {
            PersistableBundle b = new PersistableBundle();
            b.putBoolean(ClipDescription.EXTRA_IS_SENSITIVE, true);
            cd.getDescription().setExtras(b);
        }
        return cd;
    }

    /** Text -> system clipboard. Secrets are ALWAYS tagged sensitive, whatever the caller passes. */
    static void copyText(Context ctx, String text, boolean sensitive) {
        try {
            SyncEngine.get().suppressEcho(text);
            ClipboardManager cm = (ClipboardManager) ctx.getSystemService(Context.CLIPBOARD_SERVICE);
            if (cm == null) return;
            cm.setPrimaryClip(plainClip(text, sensitive || SecretDetector.looksSecret(text)));
        } catch (Exception e) {
            Toast.makeText(ctx, "复制失败", Toast.LENGTH_SHORT).show();
        }
    }

    /**
     * Pairing code / PIN copy: tagged IS_SENSITIVE, put on the never-sync skip list (it can never enter history or be
     * broadcast to the group) and wiped from the clipboard after {@link #SENSITIVE_CLEAR_MS} if still unchanged.
     */
    static void copyPairingSecret(Context ctx, final String text) {
        final Context app = ctx.getApplicationContext();
        try {
            SyncEngine.get().skipLocal(text);
            final ClipboardManager cm = (ClipboardManager) app.getSystemService(Context.CLIPBOARD_SERVICE);
            if (cm == null) return;
            cm.setPrimaryClip(plainClip(text, true));
            new android.os.Handler(android.os.Looper.getMainLooper()).postDelayed(() -> {
                try {
                    if (!cm.hasPrimaryClip()) return;
                    ClipData cur = cm.getPrimaryClip();
                    CharSequence cs = (cur != null && cur.getItemCount() > 0) ? cur.getItemAt(0).getText() : null;
                    if (cs == null || !text.contentEquals(cs)) return;      // the user copied something else since
                    if (Build.VERSION.SDK_INT >= 28) cm.clearPrimaryClip();
                    else cm.setPrimaryClip(ClipData.newPlainText("", ""));
                } catch (Exception ignored) {}
            }, SENSITIVE_CLEAR_MS);
        } catch (Exception e) {
            Toast.makeText(ctx, "复制失败", Toast.LENGTH_SHORT).show();
        }
    }

    /**
     * 一键复制 for confidential pins: the value goes straight to the clipboard — never through the app's own
     * recapture path ({@link SyncEngine#skipLocal}, so it can never be pushed out), tagged IS_SENSITIVE
     * ({@code ClipDescription.EXTRA_IS_SENSITIVE} on API 33+), and auto-cleared after {@link #SENSITIVE_CLEAR_MS}
     * only while it is still unchanged. The toast shows the 备注名, never the secret itself.
     */
    static void copyConcealed(Context ctx, final String text, String remark) {
        final Context app = ctx.getApplicationContext();
        try {
            SyncEngine.get().skipLocal(text);
            final ClipboardManager cm = (ClipboardManager) app.getSystemService(Context.CLIPBOARD_SERVICE);
            if (cm == null) return;
            cm.setPrimaryClip(plainClip(text, true));
            new android.os.Handler(android.os.Looper.getMainLooper()).postDelayed(() -> {
                try {
                    if (!cm.hasPrimaryClip()) return;
                    ClipData cur = cm.getPrimaryClip();
                    CharSequence cs = (cur != null && cur.getItemCount() > 0) ? cur.getItemAt(0).getText() : null;
                    if (cs == null || !text.contentEquals(cs)) return;
                    if (Build.VERSION.SDK_INT >= 28) cm.clearPrimaryClip();
                    else cm.setPrimaryClip(ClipData.newPlainText("", ""));
                } catch (Exception ignored) {}
            }, SENSITIVE_CLEAR_MS);
            String name = remark == null || remark.trim().isEmpty() ? "机密内容" : remark.trim();
            Toast.makeText(ctx, "已复制「" + name + "」· 60 秒后清除", Toast.LENGTH_SHORT).show();
        } catch (Exception e) {
            Toast.makeText(ctx, "复制失败", Toast.LENGTH_SHORT).show();
        }
    }

    interface RemarkCb { void onRemark(String title); }

    /**
     * The 备注名 (title) dialog shown when pinning a secret into 密钥 (or any detected secret). Pre-filled with a
     * safe suggestion, warns that the remark displays in plaintext, and refuses to dismiss while the title
     * equals / contains the secret value ({@link PinboardStore#remarkSafe}).
     */
    static void promptSecretRemark(final android.app.Activity act, final ClipItem item, String currentTitle,
                                   final RemarkCb cb) {
        Ui ui = new Ui(act);
        android.widget.LinearLayout box = new android.widget.LinearLayout(act);
        box.setOrientation(android.widget.LinearLayout.VERTICAL);
        int pad = ui.dp(4);
        box.setPadding(pad, 0, pad, 0);
        final android.widget.EditText title = new android.widget.EditText(act);
        String pre = currentTitle != null ? currentTitle.trim() : "";
        title.setText(pre.isEmpty() ? PinboardStore.suggestRemark(item) : pre);
        title.setHint("备注名");
        title.setSingleLine(true);
        title.setSelectAllOnFocus(true);
        android.widget.TextView warn = new android.widget.TextView(act);
        warn.setText("备注名会明文显示在卡片顶部，请勿包含密钥原文");
        warn.setTextColor(Ui.DANGER);
        warn.setTextSize(11.5f);
        warn.setPadding(0, ui.dp(6), 0, 0);
        box.addView(title, new android.widget.LinearLayout.LayoutParams(-1, -2));
        box.addView(warn);
        final android.app.AlertDialog dlg = new android.app.AlertDialog.Builder(act)
                .setTitle("收藏到「密钥」· 设置备注名")
                .setView(box)
                .setPositiveButton("收藏", null)
                .setNegativeButton("取消", null)
                .create();
        dlg.show();
        dlg.getButton(android.app.AlertDialog.BUTTON_POSITIVE).setOnClickListener(v -> {
            String t = title.getText().toString().trim();
            if (!PinboardStore.remarkSafe(t, item)) {
                Toast.makeText(act, "备注名不能包含密钥原文", Toast.LENGTH_SHORT).show();
                return;
            }
            dlg.dismiss();
            cb.onRemark(t);
        });
    }

    /** Text: copy now (auto-stripping Markdown when enabled). Image: fetch then copy via FileProvider. */
    static void copyItem(Context ctx, ClipItem it, Done cb) {
        if (!it.isImage()) {
            String out = it.text;
            if (!it.isSecret() && !it.isLink()
                    && SyncPrefs.isAutoStripMarkdown(ctx)
                    && MarkdownStripper.containsMarkdown(it.text)) {
                String cleaned = MarkdownStripper.strip(it.text);
                if (!cleaned.trim().isEmpty()) out = cleaned;
            }
            copyText(ctx, out, it.isSecret());
            if (cb != null) cb.done(true);
            return;
        }
        Toast.makeText(ctx, "正在取图…", Toast.LENGTH_SHORT).show();
        SyncEngine.get().fetchImage(ctx, it, uri -> {
            if (uri == null) {
                Toast.makeText(ctx, "取图失败（Hub 已清理或无法连接）", Toast.LENGTH_SHORT).show();
                if (cb != null) cb.done(false);
                return;
            }
            SyncEngine.get().writeClipboardImage(ctx, uri);
            Toast.makeText(ctx, "图片已复制，可直接粘贴", Toast.LENGTH_SHORT).show();
            if (cb != null) cb.done(true);
        });
    }

    /** Android share sheet (ACTION_SEND): text, or the image through the app's read-only FileProvider. */
    static void share(Context ctx, ClipItem it) {
        if (!it.isImage()) {
            Intent send = new Intent(Intent.ACTION_SEND).setType("text/plain").putExtra(Intent.EXTRA_TEXT, it.text);
            launchChooser(ctx, send);
            return;
        }
        SyncEngine.get().fetchImage(ctx, it, uri -> {
            if (uri == null) {
                Toast.makeText(ctx, "图片暂时无法获取，无法分享", Toast.LENGTH_SHORT).show();
                return;
            }
            String type = ctx.getContentResolver().getType(uri);
            Intent send = new Intent(Intent.ACTION_SEND).setType(type == null ? "image/png" : type)
                    .putExtra(Intent.EXTRA_STREAM, uri)
                    .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION);
            send.setClipData(ClipData.newUri(ctx.getContentResolver(), "PolaClip", uri));
            launchChooser(ctx, send);
        });
    }

    private static void launchChooser(Context ctx, Intent send) {
        Intent chooser = Intent.createChooser(send, "分享");
        if (!(ctx instanceof android.app.Activity)) chooser.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK);
        try { ctx.startActivity(chooser); } catch (Exception e) { Toast.makeText(ctx, "没有可用的分享目标", Toast.LENGTH_SHORT).show(); }
    }

    /** {@code target == null}: everyone. Always an explicit action, so the echo guard is bypassed. */
    static void sendTo(Context ctx, ClipItem it, SyncEngine.DeviceInfo target, Done cb) {
        final String tid = target == null ? "" : target.id;
        final String tname = target == null ? "" : target.name;
        final String where = target == null ? "所有设备" : target.name;
        if (!SyncPrefs.isEnabled(ctx)) {
            Toast.makeText(ctx, "同步未开启，请先在设置里配对", Toast.LENGTH_SHORT).show();
            if (cb != null) cb.done(false);
            return;
        }
        if (!it.isImage()) {
            if (SyncEngine.isSecretBlocked(ctx, it.text)) {
                Toast.makeText(ctx, "密钥类内容默认不同步（可在 设置 → 同步密钥 中开启）", Toast.LENGTH_LONG).show();
                if (cb != null) cb.done(false);
                return;
            }
            boolean ok = SyncEngine.get().pushText(ctx, it.text, tid, tname, true);
            Toast.makeText(ctx, ok ? "已发送给 " + where : "无法发送", Toast.LENGTH_SHORT).show();
            if (cb != null) cb.done(ok);
            return;
        }
        Toast.makeText(ctx, "正在准备图片…", Toast.LENGTH_SHORT).show();
        SyncEngine.get().fetchImage(ctx, it, uri -> {
            File f = uri == null ? null : SyncEngine.get().cachedImageFile(ctx, it);
            if (f == null && uri != null && it.clipId > 0) {   // freshly downloaded: now in the cache by content hash
                f = SyncEngine.get().cachedImageFile(ctx, it);
            }
            if (f == null) {
                Toast.makeText(ctx, "图片暂时无法获取，无法转发", Toast.LENGTH_SHORT).show();
                if (cb != null) cb.done(false);
                return;
            }
            byte[] bytes = readAll(f);
            String mime = f.getName().endsWith(".jpg") ? "image/jpeg" : "image/png";
            boolean ok = bytes != null && SyncEngine.get().pushImage(ctx, bytes, mime, tid, tname, true);
            Toast.makeText(ctx, ok ? "图片已发送给 " + where : "无法发送图片", Toast.LENGTH_SHORT).show();
            if (cb != null) cb.done(ok);
        });
    }

    static byte[] readAll(File f) {
        if (f == null || f.length() > 10L * 1024 * 1024) return null;
        try (InputStream in = new FileInputStream(f)) {
            ByteArrayOutputStream bos = new ByteArrayOutputStream();
            byte[] buf = new byte[16 * 1024];
            int n;
            while ((n = in.read(buf)) > 0) bos.write(buf, 0, n);
            return bos.toByteArray();
        } catch (Exception e) {
            return null;
        }
    }
}
