package io.github.ctrixin.polaclip;

import android.app.Activity;
import android.app.Dialog;
import android.content.ClipData;
import android.content.ClipboardManager;
import android.content.Intent;
import android.graphics.Color;
import android.graphics.Rect;
import android.graphics.drawable.ColorDrawable;
import android.provider.Settings;
import android.view.Gravity;
import android.view.MotionEvent;
import android.view.View;
import android.view.ViewGroup;
import android.widget.FrameLayout;
import android.widget.LinearLayout;
import android.widget.ScrollView;
import android.widget.TextView;
import android.widget.Toast;
import java.util.ArrayList;
import java.util.List;

/** Interactive first-launch guide. All cards use local fixtures and are sandboxed. */
final class OnboardingGuideSheet {
    private static final int STEP_COUNT = 4;

    private OnboardingGuideSheet() {}

    static void show(Activity act, int initialStep) {
        final Ui ui = new Ui(act);
        final Dialog dialog = new Dialog(act, R.style.PolaSheet);
        final int[] step = {Math.max(0, Math.min(STEP_COUNT - 1, initialStep))};
        LinearLayout root = new LinearLayout(act);
        root.setOrientation(LinearLayout.VERTICAL);
        root.setPadding(ui.dp(18), ui.dp(10), ui.dp(18), ui.dp(18));
        root.setBackground(ui.round(ui.sheet(), 22, 0, 0));

        View grab = new View(act);
        grab.setBackground(ui.round(ui.border(), 3, 0, 0));
        LinearLayout.LayoutParams grabLp = new LinearLayout.LayoutParams(ui.dp(38), ui.dp(4));
        grabLp.gravity = Gravity.CENTER_HORIZONTAL;
        grabLp.bottomMargin = ui.dp(12);
        root.addView(grab, grabLp);

        LinearLayout header = new LinearLayout(act);
        header.setGravity(Gravity.CENTER_VERTICAL);
        TextView title = ui.label("拍立贴上手指南", 19, ui.text(), true);
        header.addView(title, new LinearLayout.LayoutParams(0, -2, 1));
        TextView skip = ui.label("跳过", 13, Ui.CORAL, true);
        skip.setPadding(ui.dp(10), ui.dp(8), ui.dp(4), ui.dp(8));
        header.addView(skip);
        root.addView(header);

        ScrollView scroll = new ScrollView(act);
        scroll.setVerticalScrollBarEnabled(false);
        LinearLayout body = new LinearLayout(act);
        body.setOrientation(LinearLayout.VERTICAL);
        scroll.addView(body);
        root.addView(scroll, new LinearLayout.LayoutParams(-1, 0, 1));

        LinearLayout dots = new LinearLayout(act);
        dots.setGravity(Gravity.CENTER);
        root.addView(dots, new LinearLayout.LayoutParams(-1, ui.dp(26)));
        LinearLayout actions = new LinearLayout(act);
        actions.setGravity(Gravity.CENTER_VERTICAL);
        root.addView(actions);

        Runnable finish = () -> {
            GuidePolicy.completeOnboarding(new GuideStateStore(act), GuidePolicy.CURRENT_GUIDE_BUILD);
            dialog.dismiss();
        };
        skip.setOnClickListener(v -> finish.run());
        final Runnable[] render = {null};
        render[0] = () -> {
            body.removeAllViews();
            dots.removeAllViews();
            actions.removeAllViews();
            for (int i = 0; i < STEP_COUNT; i++) {
                View dot = new View(act);
                dot.setBackground(ui.oval(i == step[0] ? Ui.CORAL : ui.border(), 0, 0));
                LinearLayout.LayoutParams dlp = new LinearLayout.LayoutParams(ui.dp(i == step[0] ? 18 : 7), ui.dp(7));
                dlp.leftMargin = ui.dp(3); dlp.rightMargin = ui.dp(3);
                dots.addView(dot, dlp);
            }
            addStep(act, ui, body, step[0], () -> render[0].run());
            TextView prev = ui.label("上一步", 13.5f, ui.muted(), true);
            prev.setGravity(Gravity.CENTER);
            prev.setPadding(ui.dp(14), ui.dp(11), ui.dp(14), ui.dp(11));
            prev.setBackground(ui.round(ui.surface(), 14, ui.border(), 1));
            prev.setVisibility(step[0] == 0 ? View.INVISIBLE : View.VISIBLE);
            prev.setOnClickListener(v -> { step[0]--; render[0].run(); });
            actions.addView(prev, new LinearLayout.LayoutParams(0, -2, 1));
            TextView next = ui.label(step[0] == STEP_COUNT - 1 ? "完成" : "下一步", 13.5f, Color.WHITE, true);
            next.setGravity(Gravity.CENTER);
            next.setPadding(ui.dp(14), ui.dp(11), ui.dp(14), ui.dp(11));
            next.setBackground(ui.round(Ui.CORAL, 14, 0, 0));
            next.setOnClickListener(v -> {
                if (step[0] == STEP_COUNT - 1) finish.run(); else { step[0]++; render[0].run(); }
            });
            LinearLayout.LayoutParams nlp = new LinearLayout.LayoutParams(0, -2, 1); nlp.leftMargin = ui.dp(8);
            actions.addView(next, nlp);
        };
        render[0].run();
        dialog.setContentView(root);
        dialog.show();
        if (dialog.getWindow() != null) {
            dialog.getWindow().setBackgroundDrawable(new ColorDrawable(Color.TRANSPARENT));
            dialog.getWindow().setGravity(Gravity.BOTTOM);
            dialog.getWindow().setLayout(-1, (int) (act.getResources().getDisplayMetrics().heightPixels * .88f));
        }
    }

    private static void addStep(Activity act, Ui ui, LinearLayout body, int step, Runnable rerender) {
        String[] titles = {"同步图文，也能多选发图", "原位 OCR，框选后分词大爆炸", "常驻、验证码与拍立播", "跨设备配对与必要权限"};
        String[] subs = {"把文字、截图和相册里的多张图片送到已配对设备。引导里的操作不会写入真实历史。", "在样例卡片上直接拖框，马上用真实 TextTokenizer 看到词块。", "验证码只在演示里复制，常驻库开关也是沙盒状态。", "配对和权限都沿用现有入口，按需开启即可。"};
        body.addView(ui.label("步骤 " + (step + 1) + " / " + STEP_COUNT, 11.5f, Ui.CORAL, true), ui.fullWidth(14));
        TextView title = ui.label(titles[step], 23, ui.text(), true);
        title.setLineSpacing(ui.dp(2), 1f);
        body.addView(title);
        TextView sub = ui.label(subs[step], 13, ui.muted(), false);
        sub.setLineSpacing(ui.dp(3), 1f);
        body.addView(sub, ui.fullWidth(7));
        switch (step) {
            case 0: addSyncStep(act, ui, body); break;
            case 1: addOcrStep(act, ui, body); break;
            case 2: addLibraryStep(act, ui, body); break;
            default: addPairingStep(act, ui, body); break;
        }
    }

    private static void addSyncStep(Activity act, Ui ui, LinearLayout body) {
        LinearLayout card = ui.panel();
        card.addView(ui.label("▣  图文同步预览", 15, ui.text(), true));
        TextView preview = ui.label("今天的灵感\n一张图 + 一段文字，会在设备间保持清晰。", 16, ui.text(), false);
        preview.setPadding(0, ui.dp(14), 0, ui.dp(12));
        card.addView(preview);
        TextView demo = ui.label("模拟同步一条图文", 13.5f, Color.WHITE, true);
        demo.setGravity(Gravity.CENTER); demo.setPadding(ui.dp(12), ui.dp(10), ui.dp(12), ui.dp(10));
        demo.setBackground(ui.round(Ui.CORAL, 13, 0, 0));
        demo.setOnClickListener(v -> Toast.makeText(act, "演示完成 · 没有写入真实剪贴历史", Toast.LENGTH_SHORT).show());
        card.addView(demo);
        body.addView(card, ui.fullWidth(16));
        body.addView(ui.label("相册多选发图：在系统分享面板选中多张图片，或从右下角发送入口打开相册。", 12.5f, ui.muted(), false));
    }

    private static void addOcrStep(Activity act, Ui ui, LinearLayout body) {
        LinearLayout card = ui.panel();
        GuideCardView sample = new GuideCardView(act, ui, () -> showTokens(act, ui, card));
        card.addView(sample, new LinearLayout.LayoutParams(-1, ui.dp(220)));
        TextView demo = ui.label("看演示 · 自动框选", 13, Ui.COBALT, true);
        demo.setGravity(Gravity.CENTER); demo.setPadding(ui.dp(10), ui.dp(9), ui.dp(10), ui.dp(9));
        demo.setOnClickListener(v -> sample.autoSelect());
        card.addView(demo, ui.fullWidth(8));
        TextView hint = ui.label("选中后可复制词块。需要真实图片 OCR 时，可在设置下载 PP-OCRv4 离线模型。", 11.5f, ui.faint(), false);
        hint.setPadding(0, ui.dp(8), 0, 0);
        hint.setOnClickListener(v -> act.startActivity(new Intent(act, SettingsActivity.class)));
        card.addView(hint);
        body.addView(card, ui.fullWidth(16));
    }

    private static void showTokens(Activity act, Ui ui, LinearLayout card) {
        View old = card.findViewWithTag("guide_tokens");
        if (old != null) card.removeView(old);
        old = card.findViewWithTag("guide_copy");
        if (old != null) card.removeView(old);
        GuideTokenFlow flow = new GuideTokenFlow(act, ui, GuideSample.tokensForOcrRegion());
        flow.setTag("guide_tokens");
        card.addView(flow, new LinearLayout.LayoutParams(-1, ui.dp(108)));
        TextView copy = ui.label("复制选中词", 13, Color.WHITE, true);
        copy.setGravity(Gravity.CENTER); copy.setPadding(ui.dp(10), ui.dp(9), ui.dp(10), ui.dp(9));
        copy.setBackground(ui.round(Ui.CORAL, 13, 0, 0));
        copy.setOnClickListener(v -> {
            String text = flow.selectedText();
            if (text.isEmpty()) Toast.makeText(act, "先点按或拖过词块", Toast.LENGTH_SHORT).show();
            else {
                ClipboardManager cm = (ClipboardManager) act.getSystemService(Activity.CLIPBOARD_SERVICE);
                if (cm != null) cm.setPrimaryClip(ClipData.newPlainText("guide", text));
                copy.setText("✓ 已复制 · 演示完成"); copy.setTextColor(Color.WHITE); copy.setBackground(ui.round(Ui.EMERALD, 13, 0, 0));
            }
        });
        copy.setTag("guide_copy");
        card.addView(copy, ui.fullWidth(8));
    }

    private static void addLibraryStep(Activity act, Ui ui, LinearLayout body) {
        LinearLayout card = ui.panel();
        card.addView(ui.label("短信提醒 · Verification code", 14, ui.muted(), true));
        TextView otp = ui.label(GuideSample.OTP, 34, ui.text(), true); otp.setTypeface(android.graphics.Typeface.MONOSPACE); otp.setPadding(0, ui.dp(9), 0, ui.dp(4)); card.addView(otp);
        TextView note = ui.label("验证码只用于本次演示，不会保存到历史。", 12, ui.muted(), false); card.addView(note);
        TextView copy = ui.label("一键复制验证码", 13, Color.WHITE, true); copy.setGravity(Gravity.CENTER); copy.setPadding(ui.dp(10), ui.dp(9), ui.dp(10), ui.dp(9)); copy.setBackground(ui.round(Ui.CORAL, 13, 0, 0));
        copy.setOnClickListener(v -> { ClipboardManager cm = (ClipboardManager) act.getSystemService(Activity.CLIPBOARD_SERVICE); if (cm != null) cm.setPrimaryClip(ClipData.newPlainText("guide otp", GuideSample.OTP)); copy.setText("✓ 已复制 849201"); });
        card.addView(copy, ui.fullWidth(10));
        final boolean[] pinned = {false};
        TextView pin = ui.label("☆ 收藏到常驻库（演示）", 13, ui.text(), true); pin.setPadding(ui.dp(4), ui.dp(9), 0, ui.dp(9)); pin.setOnClickListener(v -> { pinned[0] = !pinned[0]; pin.setText(pinned[0] ? "★ 已收藏 · 仅演示状态" : "☆ 收藏到常驻库（演示）"); }); card.addView(pin);
        TextView cast = ui.label("🔊 拍立播朗读", 13, Ui.COBALT, true); cast.setPadding(ui.dp(4), ui.dp(9), 0, ui.dp(4)); cast.setOnClickListener(v -> PolaCastBridge.speak(act, GuideSample.CAST_SENTENCE)); card.addView(cast);
        body.addView(card, ui.fullWidth(16));
    }

    private static void addPairingStep(Activity act, Ui ui, LinearLayout body) {
        LinearLayout card = ui.panel();
        card.addView(ui.label("E2EE 同步组", 15, ui.text(), true));
        card.addView(ui.label(SyncPrefs.isPaired(act) ? "已配对 · 可继续管理设备" : "尚未配对 · 可扫码加入设备", 13, ui.muted(), false), ui.fullWidth(6));
        TextView pair = ui.label("打开配对 / QR 入口", 13, Color.WHITE, true); pair.setGravity(Gravity.CENTER); pair.setPadding(ui.dp(10), ui.dp(10), ui.dp(10), ui.dp(10)); pair.setBackground(ui.round(Ui.CORAL, 13, 0, 0)); pair.setOnClickListener(v -> act.startActivity(new Intent(act, SettingsActivity.class))); card.addView(pair, ui.fullWidth(10));
        TextView notification = ui.label("通知访问权限  ·  去开启", 13, ui.text(), true); notification.setPadding(ui.dp(4), ui.dp(8), 0, ui.dp(8)); notification.setOnClickListener(v -> { try { act.startActivity(OtpNotificationListenerService.accessSettingsIntent(act)); } catch (Exception e) { act.startActivity(new Intent(Settings.ACTION_NOTIFICATION_LISTENER_SETTINGS)); } }); card.addView(notification);
        TextView accessibility = ui.label("无障碍权限  ·  去开启", 13, ui.text(), true); accessibility.setPadding(ui.dp(4), ui.dp(8), 0, ui.dp(8)); accessibility.setOnClickListener(v -> openSettings(act, Settings.ACTION_ACCESSIBILITY_SETTINGS)); card.addView(accessibility);
        TextView overlay = ui.label("悬浮窗权限  ·  去开启", 13, ui.text(), true); overlay.setPadding(ui.dp(4), ui.dp(8), 0, ui.dp(4)); overlay.setOnClickListener(v -> openSettings(act, Settings.ACTION_MANAGE_OVERLAY_PERMISSION)); card.addView(overlay);
        body.addView(card, ui.fullWidth(16));
    }

    private static void openSettings(Activity act, String action) {
        try { act.startActivity(new Intent(action)); }
        catch (Exception e) { Toast.makeText(act, "请在系统设置中查找权限", Toast.LENGTH_SHORT).show(); }
    }

    private static final class GuideTokenFlow extends ViewGroup {
        private final Ui ui; private final List<String> tokens; private final List<Boolean> selected = new ArrayList<>(); private boolean paint; private float lastX, lastY;
        GuideTokenFlow(Activity act, Ui ui, List<String> tokens) { super(act); this.ui = ui; this.tokens = new ArrayList<>(tokens); for (String token : tokens) { TextView chip = ui.label(token, 16, ui.text(), false); chip.setPadding(ui.dp(9), ui.dp(8), ui.dp(9), ui.dp(8)); addView(chip); selected.add(false); } repaint(); }
        private void repaint() { for (int i = 0; i < getChildCount(); i++) getChildAt(i).setBackground(ui.round(selected.get(i) ? Ui.withAlpha(Ui.COBALT, 65) : ui.subtleFill(), 10, 0, 0)); }
        String selectedText() { List<String> out = new ArrayList<>(); for (int i = 0; i < tokens.size(); i++) if (selected.get(i)) out.add(tokens.get(i)); return TextTokenizer.join(out); }
        @Override protected void onMeasure(int w, int h) { int width = MeasureSpec.getSize(w), x = 0, y = 0, row = 0, gap = ui.dp(5); for (int i = 0; i < getChildCount(); i++) { View c = getChildAt(i); c.measure(MeasureSpec.makeMeasureSpec(width, MeasureSpec.AT_MOST), MeasureSpec.makeMeasureSpec(0, MeasureSpec.UNSPECIFIED)); if (x + c.getMeasuredWidth() > width) { y += row + gap; x = 0; row = 0; } x += c.getMeasuredWidth() + gap; row = Math.max(row, c.getMeasuredHeight()); } setMeasuredDimension(width, y + row); }
        @Override protected void onLayout(boolean c, int l, int t, int r, int b) { int x = 0, y = 0, row = 0, gap = ui.dp(5); for (int i = 0; i < getChildCount(); i++) { View v = getChildAt(i); int w = v.getMeasuredWidth(), h = v.getMeasuredHeight(); if (x + w > getWidth()) { y += row + gap; x = 0; row = 0; } v.layout(x, y, x + w, y + h); x += w + gap; row = Math.max(row, h); } }
        @Override public boolean onTouchEvent(MotionEvent e) { float x = e.getX(), y = e.getY(); if (e.getActionMasked() == MotionEvent.ACTION_DOWN) { paint = true; lastX = x; lastY = y; } if (e.getActionMasked() == MotionEvent.ACTION_DOWN || e.getActionMasked() == MotionEvent.ACTION_MOVE || e.getActionMasked() == MotionEvent.ACTION_UP) { int steps = Math.max(1, (int) Math.ceil(Math.hypot(x - lastX, y - lastY) / ui.dp(3))); for (int s = 0; s <= steps; s++) for (int i = 0; i < getChildCount(); i++) { Rect rect = new Rect(); getChildAt(i).getHitRect(rect); if (rect.contains((int) (lastX + (x - lastX) * s / steps), (int) (lastY + (y - lastY) * s / steps))) selected.set(i, paint); } repaint(); lastX = x; lastY = y; } return true; }
    }
}
