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
import android.widget.Button;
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
 * Tap a card -> this bottom sheet: the full preview (scrollable text / full-resolution image fetched lazily /
 * CONFIDENTIAL 3-second reveal for secrets) and the actions: copy, copy without Markdown, send to a device,
 * pin into a group, system share, delete.
 */
final class ClipDetailSheet {
    private static final long REVEAL_MS = 3000L;

    private final Activity act;
    private final Ui ui;
    private final ClipItem it;
    private final PinboardStore.Pin pin;
    private final Runnable onChanged;
    private final Handler h = new Handler(Looper.getMainLooper());
    private Dialog dialog;
    private TextView secretText;
    private Button revealBtn;
    private final Runnable remask = this::mask;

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

    /** ScrollView that never grows past {@code maxPx}. */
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
        root.setPadding(ui.dp(16), ui.dp(10), ui.dp(16), ui.dp(16));
        float r = ui.dp(22);
        GradientDrawable bg = new GradientDrawable();
        bg.setColor(ui.sheet());
        bg.setCornerRadii(new float[]{r, r, r, r, 0, 0, 0, 0});
        root.setBackground(bg);

        View grab = new View(act);
        grab.setBackground(ui.round(ui.border(), 3, 0, 0));
        LinearLayout.LayoutParams glp = new LinearLayout.LayoutParams(ui.dp(40), ui.dp(4));
        glp.gravity = Gravity.CENTER_HORIZONTAL;
        glp.bottomMargin = ui.dp(10);
        root.addView(grab, glp);

        root.addView(header());

        int previewMax = (int) (dm.heightPixels * 0.42f);
        CappedScroll scroll = new CappedScroll(act, previewMax);
        scroll.setVerticalScrollBarEnabled(true);
        scroll.addView(preview());
        LinearLayout.LayoutParams slp = new LinearLayout.LayoutParams(-1, -2);
        slp.topMargin = ui.dp(10);
        root.addView(scroll, slp);

        root.addView(actions(), ui.fullWidth(14));

        CappedScroll outer = new CappedScroll(act, (int) (dm.heightPixels * 0.9f));
        outer.addView(root);
        dialog.setContentView(outer);
        Window w = dialog.getWindow();
        if (w != null) {
            w.setBackgroundDrawable(new ColorDrawable(Color.TRANSPARENT));
            w.setGravity(Gravity.BOTTOM);
            w.setLayout(Math.min(dm.widthPixels, ui.dp(620)), WindowManager.LayoutParams.WRAP_CONTENT);
            w.setDimAmount(0.5f);
            w.addFlags(WindowManager.LayoutParams.FLAG_DIM_BEHIND);
            // A secret's sheet (masked or revealed) is never captured: no screenshot, recording, cast or recents thumb.
            if (it.isSecret()) w.addFlags(WindowManager.LayoutParams.FLAG_SECURE);
        }
        dialog.setOnDismissListener(d -> h.removeCallbacksAndMessages(null));
        dialog.show();
        outer.setTranslationY(ui.dp(70));
        outer.setAlpha(0f);
        outer.animate().translationY(0).alpha(1f).setDuration(180).start();
    }

    // ------------------------------------------------------------------ header + preview

    private View header() {
        LinearLayout row = new LinearLayout(act);
        row.setOrientation(LinearLayout.HORIZONTAL);
        row.setGravity(Gravity.CENTER_VERTICAL);
        View dot = ui.dotView(Ui.platformColor(it.platform), 10);
        ((LinearLayout.LayoutParams) dot.getLayoutParams()).rightMargin = ui.dp(8);
        row.addView(dot);

        LinearLayout col = new LinearLayout(act);
        col.setOrientation(LinearLayout.VERTICAL);
        String plat = Ui.platformName(it.platform);
        TextView who = ui.label(Ui.platformGlyph(it.platform, it.device) + " " + (it.device.isEmpty() ? "未知设备" : it.device)
                + (plat.isEmpty() ? "" : " · " + plat), 15, ui.text(), true);
        who.setSingleLine(true);
        col.addView(who);
        String when = new java.text.SimpleDateFormat("M月d日 HH:mm", java.util.Locale.CHINA).format(new java.util.Date(it.timeMs));
        TextView sub = ui.label(when + (it.isSecret() ? "" : " · " + ClipFormat.sizeLabel(it)), 12, ui.muted(), false);
        col.addView(sub);
        row.addView(col, new LinearLayout.LayoutParams(0, -2, 1f));

        TextView close = ui.label("✕", 18, ui.muted(), false);
        close.setPadding(ui.dp(12), ui.dp(6), ui.dp(4), ui.dp(6));
        close.setOnClickListener(v -> dialog.dismiss());
        row.addView(close);
        return row;
    }

    private View preview() {
        FrameLayout holder = new FrameLayout(act);
        holder.setBackground(ui.round(ui.paper(), 8, ui.paperEdge(), 1));
        holder.setPadding(ui.dp(12), ui.dp(12), ui.dp(12), ui.dp(12));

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
            SyncEngine.get().fetchImage(act, it, uri -> {
                File f = uri == null ? null : SyncEngine.get().cachedImageFile(act, it);
                if (f == null) {
                    status.setText(it.clipId > 0 ? "图片无法获取（Hub 已清理或无法连接）" : "这张图片无法再次获取");
                    return;
                }
                final File file = f;
                new Thread(() -> {
                    final Bitmap b = ClipCards.decodeScaled(file, 1600);
                    act.runOnUiThread(() -> {
                        if (b == null) { status.setText("图片无法解码"); return; }
                        status.setVisibility(View.GONE);
                        iv.setImageBitmap(b);
                    });
                }, "PolaClipDecode").start();
            });
            return holder;
        }

        TextView body;
        if (it.isSecret()) {
            LinearLayout col = new LinearLayout(act);
            col.setOrientation(LinearLayout.VERTICAL);
            TextView stamp = ui.label("CONFIDENTIAL", 13, Ui.DANGER, true);
            stamp.setTypeface(Typeface.create(Typeface.MONOSPACE, Typeface.BOLD));
            stamp.setLetterSpacing(0.14f);
            stamp.setPadding(ui.dp(8), ui.dp(3), ui.dp(8), ui.dp(3));
            stamp.setBackground(ui.round(0, 3, Ui.DANGER, 2));
            stamp.setRotation(-3f);
            col.addView(stamp, new LinearLayout.LayoutParams(-2, -2));
            body = ui.label("", 15, ui.text(), false);
            body.setTypeface(Typeface.MONOSPACE);
            body.setPadding(0, ui.dp(12), 0, ui.dp(4));
            col.addView(body);
            holder.addView(col);
            secretText = body;
            mask();
            return holder;
        }
        body = ui.label(it.text, 15, ui.text(), false);
        body.setLineSpacing(ui.dp(3), 1f);
        body.setTextIsSelectable(true);
        if (it.isLink()) body.setTextColor(Ui.BLUE);
        holder.addView(body);
        return holder;
    }

    private void mask() {
        if (secretText == null) return;
        secretText.setText(ClipCards.maskOf(it.text));
        secretText.setTextIsSelectable(false);
        if (revealBtn != null) revealBtn.setText("👁 显示 3 秒");
    }

    private void reveal() {
        if (secretText == null) return;
        secretText.setText(it.text);
        h.removeCallbacks(remask);
        h.postDelayed(remask, REVEAL_MS);
        if (revealBtn != null) revealBtn.setText("3 秒后自动隐藏…");
    }

    // ------------------------------------------------------------------ actions

    private View actions() {
        LinearLayout col = new LinearLayout(act);
        col.setOrientation(LinearLayout.VERTICAL);
        List<Button> btns = new ArrayList<>();

        if (it.isSecret()) {
            revealBtn = ui.button("👁 显示 3 秒", 0);
            revealBtn.setOnClickListener(v -> reveal());
            btns.add(revealBtn);
        }

        final Button copy = ui.button(it.isImage() ? "复制图片" : "复制原文", 2);
        copy.setOnClickListener(v -> ClipActions.copyItem(act, it, ok -> { if (ok) flash(copy, "✓ 已复制", it.isImage() ? "复制图片" : "复制原文"); }));
        btns.add(copy);

        if (it.isText() && MarkdownStripper.containsMarkdown(it.text)) {
            final Button md = ui.button("去 Markdown 复制", 1);
            md.setOnClickListener(v -> {
                ClipActions.copyText(act, MarkdownStripper.strip(it.text), it.isSecret());
                flash(md, "✓ 已复制纯文本", "去 Markdown 复制");
            });
            btns.add(md);
        }

        Button send = ui.button("定向发给设备 ›", 0);
        send.setOnClickListener(v -> pickDevice());
        btns.add(send);

        Button fav = ui.button(isPinned() ? "已收藏 · 管理 ›" : "收藏到常驻分组 ›", 0);
        fav.setOnClickListener(v -> pinDialog());
        btns.add(fav);

        if (it.isLink()) {
            Button open = ui.button("打开链接", 0);
            open.setOnClickListener(v -> {
                try {
                    act.startActivity(new Intent(Intent.ACTION_VIEW, Uri.parse(it.text.trim())));
                } catch (Exception e) {
                    Toast.makeText(act, "无法打开链接", Toast.LENGTH_SHORT).show();
                }
            });
            btns.add(open);
        }

        Button share = ui.button("系统分享", 0);
        share.setOnClickListener(v -> ClipActions.share(act, it));
        btns.add(share);

        Button del = ui.button(pin != null ? "移出分组" : "删除", 3);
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
                ((LinearLayout.LayoutParams) btns.get(i).getLayoutParams()).rightMargin = 0;
            }
            LinearLayout.LayoutParams rlp = new LinearLayout.LayoutParams(-1, -2);
            rlp.topMargin = i == 0 ? 0 : ui.dp(8);
            col.addView(row, rlp);
        }
        return col;
    }

    private boolean isPinned() { return !SyncEngine.get().store().groupsOf(it).isEmpty(); }

    private void flash(final Button b, String done, final String normal) {
        b.setText(done);
        h.postDelayed(() -> b.setText(normal), 1300);
    }

    private void pickDevice() {
        final List<SyncEngine.DeviceInfo> remotes = SyncEngine.get().getRemoteDevices(act);
        if (remotes.isEmpty()) {
            Toast.makeText(act, "暂无其他在线设备（需先配对并保持连接）", Toast.LENGTH_SHORT).show();
            return;
        }
        String[] labels = new String[remotes.size() + 1];
        labels[0] = "发送给所有设备";
        for (int i = 0; i < remotes.size(); i++) {
            SyncEngine.DeviceInfo d = remotes.get(i);
            labels[i + 1] = "➤ " + Ui.platformGlyph(d.platform, d.name) + " " + d.name;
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
        String prefill = pin != null ? pin.title : (it.isLink() ? ClipFormat.host(it.text) : "");
        title.setText(prefill);
        box.addView(title);

        final RadioGroup rg = new RadioGroup(act);
        rg.setPadding(0, ui.dp(10), 0, 0);
        String preselect = pin != null ? pin.groupId : (it.isSecret() ? PinboardStore.GROUP_SECRET : PinboardStore.GROUP_FAV);
        for (int i = 0; i < groups.size(); i++) {
            PinboardStore.Group g = groups.get(i);
            RadioButton rb = new RadioButton(act);
            boolean already = st.findPin(it, g.id) != null;
            rb.setText("● " + g.name + (already ? "  ✓ 已收藏" : ""));
            rb.setTextColor(g.color);
            rb.setId(1000 + i);
            rb.setTextSize(15);
            rg.addView(rb);
            if (g.id.equals(preselect)) rb.setChecked(true);
        }
        if (rg.getCheckedRadioButtonId() == -1 && rg.getChildCount() > 0) ((RadioButton) rg.getChildAt(0)).setChecked(true);
        box.addView(rg);

        AlertDialog.Builder b = new AlertDialog.Builder(act)
                .setTitle("收藏到常驻分组")
                .setView(box)
                .setPositiveButton("收藏", (d, w) -> {
                    int idx = rg.getCheckedRadioButtonId() - 1000;
                    if (idx < 0 || idx >= groups.size()) return;
                    PinboardStore.Group g = groups.get(idx);
                    PinboardStore.Pin p = st.pin(it, g.id, title.getText().toString());
                    if (p == null) {
                        Toast.makeText(act, "收藏失败（常驻区已满？）", Toast.LENGTH_SHORT).show();
                        return;
                    }
                    SyncEngine.get().scheduleSave();
                    Toast.makeText(act, "已收藏到「" + g.name + "」", Toast.LENGTH_SHORT).show();
                    dialog.dismiss();
                    if (onChanged != null) onChanged.run();
                })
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
        b.show();
    }
}
