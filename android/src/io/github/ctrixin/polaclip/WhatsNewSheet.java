package io.github.ctrixin.polaclip;

import android.app.Activity;
import android.app.Dialog;
import android.graphics.Color;
import android.graphics.drawable.ColorDrawable;
import android.view.Gravity;
import android.view.View;
import android.widget.LinearLayout;
import android.widget.TextView;

/** Compact one-card update guide. */
final class WhatsNewSheet {
    private WhatsNewSheet() {}

    static void show(Activity act) {
        Ui ui = new Ui(act);
        Dialog dialog = new Dialog(act, R.style.PolaSheet);
        LinearLayout root = new LinearLayout(act);
        root.setOrientation(LinearLayout.VERTICAL);
        root.setPadding(ui.dp(20), ui.dp(16), ui.dp(20), ui.dp(20));
        root.setBackground(ui.round(ui.sheet(), 22, 0, 0));

        LinearLayout header = new LinearLayout(act);
        header.setGravity(Gravity.CENTER_VERTICAL);
        TextView pill = ui.label("PolaClip 1.0.0 · Build " + GuidePolicy.CURRENT_GUIDE_BUILD, 12, Ui.CORAL, true);
        pill.setPadding(ui.dp(10), ui.dp(6), ui.dp(10), ui.dp(6));
        pill.setBackground(ui.round(Ui.withAlpha(Ui.CORAL, 24), 12, 0, 0));
        header.addView(pill, new LinearLayout.LayoutParams(0, -2, 1));
        TextView close = ui.label("×", 26, ui.muted(), false);
        close.setGravity(Gravity.CENTER);
        close.setContentDescription("关闭更新亮点");
        close.setPadding(ui.dp(10), 0, 0, 0);
        header.addView(close, new LinearLayout.LayoutParams(ui.dp(34), ui.dp(34)));
        root.addView(header);

        TextView title = ui.label("这一版，马上上手", 23, ui.text(), true);
        root.addView(title, ui.fullWidth(18));
        addHighlight(act, ui, root, "↻", "缓存健康与自动清理", "默认保留 7 天，可在「高级与存储」调整", null, null);
        addHighlight(act, ui, root, "✦", "交互式上手指南", "四步了解同步、OCR、常驻库和配对", "试一下", () -> {
            GuidePolicy.dismissWhatsNew(new GuideStateStore(act), GuidePolicy.CURRENT_GUIDE_BUILD);
            dialog.dismiss();
            OnboardingGuideSheet.show(act, 0);
        });
        addHighlight(act, ui, root, "⌁", "原位 OCR + 分词", "框选样例文字后，直接点选或拖过词块", "试一下", () -> {
            GuidePolicy.dismissWhatsNew(new GuideStateStore(act), GuidePolicy.CURRENT_GUIDE_BUILD);
            dialog.dismiss();
            OnboardingGuideSheet.show(act, 1);
        });
        addHighlight(act, ui, root, "↗", "验证码与拍立播", "复制验证码、演示常驻状态并朗读句子", "试一下", () -> {
            GuidePolicy.dismissWhatsNew(new GuideStateStore(act), GuidePolicy.CURRENT_GUIDE_BUILD);
            dialog.dismiss();
            OnboardingGuideSheet.show(act, 2);
        });

        TextView understood = ui.label("知道了", 13.5f, Color.WHITE, true);
        understood.setGravity(Gravity.CENTER);
        understood.setPadding(ui.dp(12), ui.dp(12), ui.dp(12), ui.dp(12));
        understood.setBackground(ui.round(Ui.CORAL, 14, 0, 0));
        understood.setOnClickListener(v -> { GuidePolicy.dismissWhatsNew(new GuideStateStore(act), GuidePolicy.CURRENT_GUIDE_BUILD); dialog.dismiss(); });
        root.addView(understood, ui.fullWidth(18));
        close.setOnClickListener(v -> { GuidePolicy.dismissWhatsNew(new GuideStateStore(act), GuidePolicy.CURRENT_GUIDE_BUILD); dialog.dismiss(); });
        dialog.setContentView(root);
        dialog.setOnCancelListener(d -> GuidePolicy.dismissWhatsNew(new GuideStateStore(act), GuidePolicy.CURRENT_GUIDE_BUILD));
        dialog.show();
        if (dialog.getWindow() != null) {
            dialog.getWindow().setBackgroundDrawable(new ColorDrawable(Color.TRANSPARENT));
            dialog.getWindow().setGravity(Gravity.BOTTOM);
            dialog.getWindow().setLayout(-1, -2);
        }
    }

    private static void addHighlight(Activity act, Ui ui, LinearLayout root, String icon, String title, String body,
                                     String action, Runnable onClick) {
        LinearLayout row = new LinearLayout(act);
        row.setGravity(Gravity.CENTER_VERTICAL);
        TextView mark = ui.label(icon, 20, Ui.CORAL, true);
        row.addView(mark, new LinearLayout.LayoutParams(ui.dp(30), ui.dp(30)));
        LinearLayout text = new LinearLayout(act);
        text.setOrientation(LinearLayout.VERTICAL);
        text.addView(ui.label(title, 14, ui.text(), true));
        text.addView(ui.label(body, 12, ui.muted(), false), ui.fullWidth(3));
        row.addView(text, new LinearLayout.LayoutParams(0, -2, 1));
        if (onClick != null) {
            TextView button = ui.label(action, 12, Ui.COBALT, true);
            button.setPadding(ui.dp(8), ui.dp(6), 0, ui.dp(6));
            button.setOnClickListener(v -> onClick.run());
            row.addView(button);
        }
        root.addView(row, ui.fullWidth(13));
    }
}
