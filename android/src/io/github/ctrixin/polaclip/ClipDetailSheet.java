package io.github.ctrixin.polaclip;

import android.app.Activity;
import android.app.AlertDialog;
import android.app.Dialog;
import android.content.Intent;
import android.graphics.Bitmap;
import android.graphics.Color;
import android.graphics.Typeface;
import android.graphics.drawable.ColorDrawable;
import android.graphics.drawable.GradientDrawable;
import android.net.Uri;
import android.os.Handler;
import android.os.Looper;
import android.text.InputType;
import android.util.DisplayMetrics;
import android.view.Gravity;
import android.view.View;
import android.view.Window;
import android.view.WindowManager;
import android.widget.EditText;
import android.widget.FrameLayout;
import android.widget.ImageView;
import android.widget.LinearLayout;
import android.widget.RadioButton;
import android.widget.RadioGroup;
import android.widget.ScrollView;
import android.widget.TextView;
import android.widget.Toast;
import java.io.File;
import java.util.ArrayList;
import java.util.List;

/**
 * Tap a card -> this bottom sheet: full preview (scrollable text / lazy full-res image /
 * CONFIDENTIAL 3-second reveal with FLAG_SECURE) and Dieter Rams vector actions.
 */
final class ClipDetailSheet {
    private final Activity act;
    private final Ui ui;
    private final ClipItem it;
    private final PinboardStore.Pin pin;
    private final Runnable onChanged;
    private final Handler h = new Handler(Looper.getMainLooper());
    private Dialog dialog;
    private View actionsView;
    private TextView secretText;
    private LinearLayout revealBtn;
    private final Runnable remask = this::mask;

    private boolean effectiveSecret() {
        if (pin != null && PinboardStore.GROUP_SECRET.equals(pin.groupId)) return true;
        return SyncEngine.isEffectiveSecret(act, it);
    }

    private ClipDetailSheet(Activity act, ClipItem it, PinboardStore.Pin pin, Runnable onChanged) {
        this.act = act;
        this.ui = new Ui(act);
        this.it = it;
        this.pin = pin;
        this.onChanged = onChanged;
    }

    static void show(Activity act, ClipItem it, PinboardStore.Pin pin, Runnable onChanged) {
        new ClipDetailSheet(act, it, pin, onChanged).open();
    }

    static void showAndReveal(Activity act, ClipItem it, PinboardStore.Pin pin) {
        ClipDetailSheet sheet = new ClipDetailSheet(act, it, pin, null);
        sheet.open(); sheet.reveal();
    }

    private static final class CappedScroll extends ScrollView {
        private final int maxPx;
        CappedScroll(android.content.Context c, int maxPx) { super(c); this.maxPx = maxPx; }
        @Override protected void onMeasure(int w, int hh) {
            super.onMeasure(w, MeasureSpec.makeMeasureSpec(maxPx, MeasureSpec.AT_MOST));
        }
    }

    private void open() {
        dialog = new Dialog(act, R.style.PolaSheet);
        DisplayMetrics dm = act.getResources().getDisplayMetrics();

        LinearLayout root = new LinearLayout(act);
        root.setOrientation(LinearLayout.VERTICAL);
        root.setPadding(ui.dp(18), ui.dp(10), ui.dp(18), ui.dp(20));
        float r = ui.dp(22);
        GradientDrawable bg = new GradientDrawable();
        bg.setColor(ui.sheet());
        bg.setCornerRadii(new float[]{r, r, r, r, 0, 0, 0, 0});
        root.setBackground(bg);

        View grab = new View(act);
        grab.setBackground(ui.round(ui.border(), 3, 0, 0));
        LinearLayout.LayoutParams glp = new LinearLayout.LayoutParams(ui.dp(38), ui.dp(4));
        glp.gravity = Gravity.CENTER_HORIZONTAL;
        glp.bottomMargin = ui.dp(12);
        root.addView(grab, glp);

        root.addView(header());

        int previewMax = (int) (dm.heightPixels * 0.42f);
        CappedScroll scroll = new CappedScroll(act, previewMax);
        scroll.setVerticalScrollBarEnabled(true);
        scroll.addView(preview());
        LinearLayout.LayoutParams slp = new LinearLayout.LayoutParams(-1, -2);
        slp.topMargin = ui.dp(12);
        root.addView(scroll, slp);

        actionsView = actions();
        root.addView(actionsView, ui.fullWidth(16));

        CappedScroll outer = new CappedScroll(act, (int) (dm.heightPixels * 0.9f));
        outer.addView(root);
        dialog.setContentView(outer);
        Window w = dialog.getWindow();
        if (w != null) {
            w.setBackgroundDrawable(new ColorDrawable(Color.TRANSPARENT));
            w.setGravity(Gravity.BOTTOM);
            w.setLayout(Math.min(dm.widthPixels, ui.dp(620)), WindowManager.LayoutParams.WRAP_CONTENT);
            w.setDimAmount(0.45f);
            w.addFlags(WindowManager.LayoutParams.FLAG_DIM_BEHIND);
            // A secret's sheet (masked or revealed) is never captured: no screenshot, recording, cast or recents thumb.
            if (effectiveSecret()) w.addFlags(WindowManager.LayoutParams.FLAG_SECURE);
        }
        dialog.setOnDismissListener(d -> h.removeCallbacksAndMessages(null));
        dialog.show();
        outer.setTranslationY(ui.dp(60));
        outer.setAlpha(0f);
        outer.animate().translationY(0).alpha(1f).setDuration(180).start();
    }

    private View header() {
        LinearLayout row = new LinearLayout(act);
        row.setOrientation(LinearLayout.HORIZONTAL);
        row.setGravity(Gravity.CENTER_VERTICAL);

        ImageView devIc = ui.icon(Ui.platformIconRes(it.platform), 18, ui.muted());
        ((LinearLayout.LayoutParams) devIc.getLayoutParams()).rightMargin = ui.dp(10);
        row.addView(devIc);

        LinearLayout col = new LinearLayout(act);
        col.setOrientation(LinearLayout.VERTICAL);
        String plat = Ui.platformName(it.platform);
        TextView who = ui.label((it.device.isEmpty() ? "本机" : it.device)
                + (plat.isEmpty() ? "" : " · " + plat), 15, ui.text(), true);
        who.setSingleLine(true);
        col.addView(who);
        String when = new java.text.SimpleDateFormat("M月d日 HH:mm", java.util.Locale.CHINA).format(new java.util.Date(it.timeMs));
        TextView sub = ui.label(when + (effectiveSecret() ? " · 密钥保护" : " · " + ClipFormat.sizeLabel(it)), 12, ui.muted(), false);
        col.addView(sub);
        row.addView(col, new LinearLayout.LayoutParams(0, -2, 1f));

        LinearLayout close = ui.iconBtn(R.drawable.ic_close, 34, 16, ui.muted(), ui.subtleFill(), 0, "关闭");
        close.setOnClickListener(v -> dialog.dismiss());
        row.addView(close);
        return row;
    }

    private View preview() {
        FrameLayout holder = new FrameLayout(act);
        holder.setBackground(ui.round(ui.paper(), 10, ui.paperEdge(), 1));
        holder.setPadding(ui.dp(14), ui.dp(14), ui.dp(14), ui.dp(14));

        if (it.isImage()) {
            final ImageView iv = new ImageView(act);
            iv.setAdjustViewBounds(true);
            iv.setScaleType(ImageView.ScaleType.FIT_CENTER);
            iv.setMaxHeight(ui.dp(360));
            final TextView status = ui.label("正在取图…", 13, ui.muted(), false);
            status.setGravity(Gravity.CENTER);
            status.setMinHeight(ui.dp(90));
            holder.addView(status, new FrameLayout.LayoutParams(-1, -2, Gravity.CENTER));
            holder.addView(iv, new FrameLayout.LayoutParams(-1, -2, Gravity.CENTER));
            File direct = SyncEngine.get().cachedImageFile(act, it);
            if (direct == null) {
                status.setText("这张图片已超出本机缓存上限（保留最近 24 张 / 30 MB），已自动移出列表");
                if (actionsView != null) actionsView.setVisibility(View.GONE);
                SyncEngine.get().store().removeHistory(it);
                SyncEngine.get().scheduleSave();
                h.postDelayed(() -> {
                    if (dialog != null && dialog.isShowing()) dialog.dismiss();
                    if (onChanged != null) onChanged.run();
                }, 1800);
                return holder;
            }
            final File file = direct;
            new Thread(() -> {
                final Bitmap b = ClipCards.decodeScaled(file, 1600);
                act.runOnUiThread(() -> {
                    if (b == null) { status.setText("图片无法解码"); return; }
                    status.setVisibility(View.GONE);
                    iv.setImageBitmap(b);
                });
            }, "PolaClipDecode").start();
            return holder;
        }

        if (effectiveSecret()) {
            LinearLayout col = new LinearLayout(act);
            col.setOrientation(LinearLayout.VERTICAL);
            TextView stamp = ui.label("CONFIDENTIAL", 12, Ui.DANGER, true);
            stamp.setTypeface(Typeface.create(Typeface.MONOSPACE, Typeface.BOLD));
            stamp.setLetterSpacing(0.14f);
            stamp.setPadding(ui.dp(8), ui.dp(3), ui.dp(8), ui.dp(3));
            stamp.setBackground(ui.round(0, 4, Ui.DANGER, 1.5f));
            stamp.setRotation(-3f);
            col.addView(stamp, new LinearLayout.LayoutParams(-2, -2));
            TextView body = ui.label("", 15, ui.text(), false);
            body.setTypeface(Typeface.MONOSPACE);
            body.setPadding(0, ui.dp(14), 0, ui.dp(4));
            col.addView(body);
            holder.addView(col);
            secretText = body;
            mask();
            return holder;
        }

        TextView body = ui.label(it.text, 14.5f, it.isLink() ? Ui.VERMILION : ui.text(), false);
        body.setLineSpacing(ui.dp(4), 1f);
        body.setTextIsSelectable(true);
        holder.addView(body);
        return holder;
    }

    private void mask() {
        if (secretText == null) return;
        secretText.setText(ClipCards.maskOf(it.text));
        secretText.setTextIsSelectable(false);
        int seconds = SyncPrefs.getSecretRevealSeconds(act);
        Ui.setActionText(revealBtn, seconds == 0 ? "显示原文（永久）" : "显示 " + seconds + " 秒");
    }

    private void reveal() {
        if (secretText == null) return;
        SecretCopyGate.authorize(act, () -> {
            secretText.setText(it.text);
            h.removeCallbacks(remask);
            int seconds = SyncPrefs.getSecretRevealSeconds(act);
            if (seconds == 0) Ui.setActionText(revealBtn, "隐藏原文");
            else {
                h.postDelayed(remask, seconds * 1000L);
                Ui.setActionText(revealBtn, seconds + " 秒后自动隐藏…");
            }
        });
    }

    private View actions() {
        LinearLayout col = new LinearLayout(act);
        col.setOrientation(LinearLayout.VERTICAL);
        List<LinearLayout> btns = new ArrayList<>();

        final boolean sec = effectiveSecret();
        if (sec) {
            int seconds = SyncPrefs.getSecretRevealSeconds(act);
            revealBtn = ui.actionButton(R.drawable.ic_eye, seconds == 0 ? "显示原文（永久）" : "显示 " + seconds + " 秒", 0);
            revealBtn.setOnClickListener(v -> {
                if (seconds == 0 && secretText != null && secretText.getText().toString().equals(it.text)) mask(); else reveal();
            });
            btns.add(revealBtn);

            if (it.isSecret() && !SyncPrefs.isUnhiddenSecret(act, it.text)
                    && (pin == null || !PinboardStore.GROUP_SECRET.equals(pin.groupId))) {
                LinearLayout notSecret = ui.actionButton(R.drawable.ic_eye, "这不是密码（显示原文）", 0);
                notSecret.setOnClickListener(v -> {
                    if (!SyncPrefs.markNotSecret(act, it.text)) {
                        Toast.makeText(act, "无法保存解除隐藏设置", Toast.LENGTH_SHORT).show();
                        return;
                    }
                    Toast.makeText(act, "已解除密码隐藏，将显示原文", Toast.LENGTH_SHORT).show();
                    dialog.dismiss();
                    if (onChanged != null) onChanged.run();
                });
                btns.add(notSecret);
            }
        }

        if (it.isImage()) {
            LinearLayout ocr = ui.actionButton(R.drawable.ic_search, "识别文字（原位框选）", 0);
            ocr.setOnClickListener(v -> {
                File file = SyncEngine.get().cachedImageFile(act, it);
                if (file == null) Toast.makeText(act, "图片缓存已失效", Toast.LENGTH_SHORT).show();
                else ImageOcrOverlaySheet.ensureAndRun(act, file);
            });
            btns.add(ocr);
            if (PolaCastBridge.installed(act)) {
                LinearLayout castImage = ui.actionButton(R.drawable.ic_send, "发送图片到拍立播", 0);
                castImage.setOnClickListener(v -> {
                    File file = SyncEngine.get().cachedImageFile(act, it);
                    if (file != null) PolaCastBridge.sendImage(act, file);
                });
                btns.add(castImage);
            }
        }

        if (it.isText() && !sec) {
            LinearLayout bang = ui.actionButton(0, "💥 分词炸开", 0);
            bang.setOnClickListener(v -> BigBangSheet.show(act, it.text));
            btns.add(bang);
            LinearLayout speak = ui.actionButton(0, "🔊 拍立播朗读", 0);
            speak.setOnClickListener(v -> PolaCastBridge.speak(act, it.text));
            btns.add(speak);
        }

        String otp = it.isText() ? OtpExtractor.extract(it.text) : null;
        String secretValue = it.isText() ? SecretDetector.extractSecretValue(it.text) : null;
        if (otp != null) {
            LinearLayout copyOtp = ui.actionButton(R.drawable.ic_copy, "复制验证码", 0);
            copyOtp.setOnClickListener(v -> { ClipActions.copyPairingSecret(act, otp); flash(copyOtp, "已复制验证码", "复制验证码"); });
            btns.add(copyOtp);
        } else if (secretValue != null) {
            LinearLayout copySecret = ui.actionButton(R.drawable.ic_copy, "仅复制密文", 0);
            copySecret.setOnClickListener(v -> SecretCopyGate.authorize(act, () -> { ClipActions.copyConcealed(act, secretValue, pin == null ? "" : pin.title); flash(copySecret, "已复制密文", "仅复制密文"); }));
            btns.add(copySecret);
        }

        boolean hasMd = it.isText() && !sec && !it.isLink() && MarkdownStripper.containsMarkdown(it.text);
        boolean autoStrip = SyncPrefs.isAutoStripMarkdown(act);
        final String copyLabel = it.isImage() ? "复制图片" : (sec ? "一键复制（自动清除）" : (hasMd && autoStrip ? "复制纯文本" : "复制原文"));
        final LinearLayout copy = ui.actionButton(R.drawable.ic_copy, copyLabel, 2);
        copy.setOnClickListener(v -> {
            if (sec) {
                final String remark = pin != null ? pin.title : "";
                SecretCopyGate.authorize(act, () -> ClipActions.copyConcealed(act, it.text, remark));
            } else {
                ClipActions.copyItem(act, it, ok -> { if (ok) flash(copy, "已复制", copyLabel); });
            }
        });
        btns.add(copy);

        if (hasMd) {
            final String altLabel = autoStrip ? "复制原始 Markdown" : "去 Markdown 复制";
            final LinearLayout md = ui.actionButton(R.drawable.ic_copy, altLabel, 4);
            md.setOnClickListener(v -> {
                String payload = autoStrip ? it.text : MarkdownStripper.strip(it.text);
                ClipActions.copyText(act, payload, sec);
                flash(md, autoStrip ? "已复制原文" : "已复制纯文本", altLabel);
            });
            btns.add(md);
        }

        LinearLayout send = ui.actionButton(R.drawable.ic_send, "定向发给设备", 0);
        send.setOnClickListener(v -> pickDevice());
        btns.add(send);

        LinearLayout fav = ui.actionButton(R.drawable.ic_pin, isPinned() ? "已收藏 · 管理" : "收藏到分组", 0);
        fav.setOnClickListener(v -> pinDialog());
        btns.add(fav);

        if (it.isLink()) {
            LinearLayout open = ui.actionButton(R.drawable.ic_link, "打开链接", 0);
            open.setOnClickListener(v -> {
                try {
                    act.startActivity(new Intent(Intent.ACTION_VIEW, Uri.parse(it.text.trim())));
                } catch (Exception e) {
                    Toast.makeText(act, "无法打开链接", Toast.LENGTH_SHORT).show();
                }
            });
            btns.add(open);
        }

        LinearLayout share = ui.actionButton(0, "系统分享", 0);
        share.setOnClickListener(v -> ClipActions.share(act, it));
        btns.add(share);

        LinearLayout del = ui.actionButton(0, pin != null ? "移出分组" : "删除", 3);
        del.setOnClickListener(v -> {
            PinboardStore st = SyncEngine.get().store();
            if (pin != null) st.unpin(pin.id); else st.removeHistory(it);
            SyncEngine.get().scheduleSave();
            Toast.makeText(act, pin != null ? "已移出分组" : "已删除", Toast.LENGTH_SHORT).show();
            dialog.dismiss();
            if (onChanged != null) onChanged.run();
        });
        btns.add(del);

        for (int i = 0; i < btns.size(); i += 2) {
            LinearLayout row = new LinearLayout(act);
            row.setOrientation(LinearLayout.HORIZONTAL);
            LinearLayout.LayoutParams a = new LinearLayout.LayoutParams(0, -2, 1f);
            a.rightMargin = ui.dp(4);
            row.addView(btns.get(i), a);
            if (i + 1 < btns.size()) {
                LinearLayout.LayoutParams b = new LinearLayout.LayoutParams(0, -2, 1f);
                b.leftMargin = ui.dp(4);
                row.addView(btns.get(i + 1), b);
            } else {
                a.rightMargin = 0;
            }
            LinearLayout.LayoutParams rlp = new LinearLayout.LayoutParams(-1, -2);
            rlp.topMargin = i == 0 ? 0 : ui.dp(8);
            col.addView(row, rlp);
        }
        return col;
    }

    private boolean isPinned() { return !SyncEngine.get().store().groupsOf(it).isEmpty(); }

    private void flash(final LinearLayout b, String done, final String normal) {
        Ui.setActionText(b, done);
        h.postDelayed(() -> Ui.setActionText(b, normal), 1300);
    }

    private void pickDevice() {
        final List<SyncEngine.DeviceInfo> remotes = SyncEngine.get().getRemoteDevices(act);
        if (remotes.isEmpty()) {
            Toast.makeText(act, "暂无其他在线设备（需先加入同步组）", Toast.LENGTH_SHORT).show();
            return;
        }
        String[] labels = new String[remotes.size() + 1];
        labels[0] = "发送给所有设备";
        for (int i = 0; i < remotes.size(); i++) {
            SyncEngine.DeviceInfo d = remotes.get(i);
            String plat = Ui.platformName(d.platform);
            labels[i + 1] = d.name + (plat.isEmpty() ? "" : " · " + plat);
        }
        new AlertDialog.Builder(act)
                .setTitle("定向发给设备")
                .setItems(labels, (dlg, which) -> ClipActions.sendTo(act, it, which == 0 ? null : remotes.get(which - 1), null))
                .setNegativeButton("取消", null)
                .show();
    }

    private void pinDialog() {
        final PinboardStore st = SyncEngine.get().store();
        final List<PinboardStore.Group> groups = st.groups();
        LinearLayout box = new LinearLayout(act);
        box.setOrientation(LinearLayout.VERTICAL);
        box.setPadding(ui.dp(22), ui.dp(8), ui.dp(22), 0);

        final EditText title = new EditText(act);
        title.setHint("标题标签（可选），如「公司 Wi-Fi」");
        title.setSingleLine(true);
        title.setInputType(InputType.TYPE_CLASS_TEXT);
        title.setMaxLines(1);
        final boolean sec = effectiveSecret();
        String prefill = pin != null ? pin.title
                : (sec ? PinboardStore.suggestRemark(it) : (it.isLink() ? ClipFormat.host(it.text) : ""));
        title.setText(prefill);
        box.addView(title);

        final TextView secretWarn = new TextView(act);
        secretWarn.setText("备注名会明文显示在卡片顶部，请勿包含密钥原文");
        secretWarn.setTextColor(Ui.DANGER);
        secretWarn.setTextSize(11.5f);
        secretWarn.setPadding(0, ui.dp(6), 0, 0);
        box.addView(secretWarn);

        final RadioGroup rg = new RadioGroup(act);
        rg.setPadding(0, ui.dp(10), 0, 0);
        String preselect = pin != null ? pin.groupId : (sec ? PinboardStore.GROUP_SECRET : PinboardStore.GROUP_FAV);
        for (int i = 0; i < groups.size(); i++) {
            PinboardStore.Group g = groups.get(i);
            RadioButton rb = new RadioButton(act);
            boolean already = st.findPin(it, g.id) != null;
            rb.setText(g.name + (already ? " · 已收藏" : ""));
            rb.setTextColor(ui.text());
            rb.setId(1000 + i);
            rb.setTextSize(15);
            rg.addView(rb);
            if (g.id.equals(preselect)) rb.setChecked(true);
        }
        if (rg.getCheckedRadioButtonId() == -1 && rg.getChildCount() > 0) ((RadioButton) rg.getChildAt(0)).setChecked(true);
        box.addView(rg);

        final Runnable refreshWarn = () -> {
            int idx = rg.getCheckedRadioButtonId() - 1000;
            boolean secretTarget = sec
                    || (idx >= 0 && idx < groups.size() && PinboardStore.GROUP_SECRET.equals(groups.get(idx).id));
            secretWarn.setVisibility(secretTarget ? View.VISIBLE : View.GONE);
        };
        rg.setOnCheckedChangeListener((g2, id2) -> refreshWarn.run());
        refreshWarn.run();

        AlertDialog.Builder b = new AlertDialog.Builder(act)
                .setTitle("收藏到常驻分组")
                .setView(box)
                .setPositiveButton("收藏", null)
                .setNegativeButton("取消", null);
        if (isPinned()) {
            b.setNeutralButton("取消收藏", (d, w) -> {
                int idx = rg.getCheckedRadioButtonId() - 1000;
                if (idx < 0 || idx >= groups.size()) return;
                PinboardStore.Pin p = st.findPin(it, groups.get(idx).id);
                if (p == null) {
                    Toast.makeText(act, "该分组里没有这条", Toast.LENGTH_SHORT).show();
                    return;
                }
                st.unpin(p.id);
                SyncEngine.get().scheduleSave();
                Toast.makeText(act, "已取消收藏", Toast.LENGTH_SHORT).show();
                dialog.dismiss();
                if (onChanged != null) onChanged.run();
            });
        }
        final AlertDialog dlg = b.create();
        dlg.show();
        // Validated manually so the dialog stays open on an unsafe 备注名.
        dlg.getButton(AlertDialog.BUTTON_POSITIVE).setOnClickListener(v -> {
            int idx = rg.getCheckedRadioButtonId() - 1000;
            if (idx < 0 || idx >= groups.size()) return;
            PinboardStore.Group g = groups.get(idx);
            String t = title.getText().toString();
            if ((sec || PinboardStore.GROUP_SECRET.equals(g.id)) && !PinboardStore.remarkSafe(t, it)) {
                Toast.makeText(act, "备注名不能包含密钥原文", Toast.LENGTH_SHORT).show();
                return;
            }
            PinboardStore.Pin p = st.pin(it, g.id, t);
            if (p == null) {
                Toast.makeText(act, "收藏失败（常驻区已满？）", Toast.LENGTH_SHORT).show();
                return;
            }
            SyncEngine.get().scheduleSave();
            Toast.makeText(act, "已收藏到「" + g.name + "」", Toast.LENGTH_SHORT).show();
            dlg.dismiss();
            dialog.dismiss();
            if (onChanged != null) onChanged.run();
        });
    }
}
