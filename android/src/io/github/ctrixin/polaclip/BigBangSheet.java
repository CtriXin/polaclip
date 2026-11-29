package io.github.ctrixin.polaclip;

import android.app.Activity;
import android.app.Dialog;
import android.graphics.Color;
import android.graphics.Rect;
import android.graphics.drawable.ColorDrawable;
import android.view.Gravity;
import android.view.MotionEvent;
import android.view.View;
import android.view.ViewGroup;
import android.widget.Button;
import android.widget.LinearLayout;
import android.widget.ScrollView;
import android.widget.TextView;
import android.widget.Toast;
import java.util.ArrayList;
import java.util.List;

final class BigBangSheet {
    static void show(Activity act, String text) {
        Ui ui = new Ui(act); Dialog dialog = new Dialog(act, R.style.PolaSheet);
        LinearLayout root = new LinearLayout(act); root.setOrientation(LinearLayout.VERTICAL);
        root.setPadding(ui.dp(18), ui.dp(10), ui.dp(18), ui.dp(22));
        float r = ui.dp(22);
        android.graphics.drawable.GradientDrawable bg = new android.graphics.drawable.GradientDrawable();
        bg.setColor(ui.sheet());
        bg.setCornerRadii(new float[]{r, r, r, r, 0, 0, 0, 0});
        root.setBackground(bg);

        View grab = new View(act);
        grab.setBackground(ui.round(ui.border(), 3, 0, 0));
        LinearLayout.LayoutParams glp = new LinearLayout.LayoutParams(ui.dp(38), ui.dp(4));
        glp.gravity = Gravity.CENTER_HORIZONTAL;
        glp.bottomMargin = ui.dp(12);
        root.addView(grab, glp);

        LinearLayout header = new LinearLayout(act);
        header.setOrientation(LinearLayout.HORIZONTAL);
        header.setGravity(Gravity.CENTER_VERTICAL);
        LinearLayout titleCol = new LinearLayout(act);
        titleCol.setOrientation(LinearLayout.VERTICAL);
        titleCol.addView(ui.label("💥 分词炸开", 17.5f, ui.text(), true));
        TextView sub = ui.label("手指滑过词块即可连续涂抹选择", 12.5f, ui.muted(), false);
        LinearLayout.LayoutParams subLp = new LinearLayout.LayoutParams(-2, -2);
        subLp.topMargin = ui.dp(3);
        titleCol.addView(sub, subLp);
        header.addView(titleCol, new LinearLayout.LayoutParams(0, -2, 1f));
        LinearLayout close = ui.iconBtn(R.drawable.ic_close, 34, 16, ui.muted(), ui.subtleFill(), 0, "关闭");
        close.setOnClickListener(v -> dialog.dismiss());
        header.addView(close);
        root.addView(header);

        Flow flow = new Flow(act, ui);
        final boolean[] characters = {false};
        final TextView[] modeBtnRef = {null};
        Runnable rebuild = () -> {
            flow.characters = characters[0];
            flow.setTokens(TextTokenizer.tokenize(text, characters[0]));
            if (modeBtnRef[0] != null) modeBtnRef[0].setText(characters[0] ? "当前：按字拆" : "当前：按词拆");
        };

        LinearLayout choices = new LinearLayout(act);
        choices.setOrientation(LinearLayout.HORIZONTAL);
        choices.setGravity(Gravity.CENTER_VERTICAL);
        modeBtnRef[0] = pillButton(choices, ui, "当前：按词拆", false, 0, () -> { characters[0] = !characters[0]; rebuild.run(); });
        pillButton(choices, ui, "全选", false, 10, () -> flow.selectAll(true));
        pillButton(choices, ui, "清空", false, 10, () -> flow.selectAll(false));
        LinearLayout.LayoutParams choiceLp = new LinearLayout.LayoutParams(-1, -2);
        choiceLp.topMargin = ui.dp(14);
        choiceLp.bottomMargin = ui.dp(12);
        root.addView(choices, choiceLp);

        ScrollView scroll = new ScrollView(act);
        scroll.setBackground(ui.round(ui.paper(), 14, ui.paperEdge(), 1));
        scroll.setPadding(ui.dp(12), ui.dp(12), ui.dp(12), ui.dp(12));
        scroll.setClipToPadding(false);
        scroll.addView(flow);
        LinearLayout.LayoutParams scrollLp = new LinearLayout.LayoutParams(-1, 0, 1f);
        scrollLp.bottomMargin = ui.dp(14);
        root.addView(scroll, scrollLp);

        LinearLayout actions = new LinearLayout(act);
        actions.setOrientation(LinearLayout.HORIZONTAL);
        actions.setGravity(Gravity.CENTER_VERTICAL);
        pillButton(actions, ui, "📋 复制已选", true, 0, () -> {
            String selected = flow.selectedText();
            if (selected.isEmpty()) Toast.makeText(act, "请先滑动选择词块", Toast.LENGTH_SHORT).show();
            else { ClipActions.copyText(act, selected, false); Toast.makeText(act, "已复制所选内容", Toast.LENGTH_SHORT).show(); }
        });
        pillButton(actions, ui, "🔊 拍立播朗读", false, 10, () -> {
            String selected = flow.selectedText();
            String payload = selected.isEmpty() ? text : selected;
            if (payload == null || payload.trim().isEmpty()) Toast.makeText(act, "没有可朗读的文字", Toast.LENGTH_SHORT).show();
            else PolaCastBridge.speak(act, payload);
        });
        root.addView(actions, new LinearLayout.LayoutParams(-1, -2));

        rebuild.run(); dialog.setContentView(root); dialog.show();
        dialog.getWindow().setBackgroundDrawable(new ColorDrawable(Color.TRANSPARENT));
        dialog.getWindow().setGravity(Gravity.BOTTOM);
        dialog.getWindow().setLayout(-1, (int) (act.getResources().getDisplayMetrics().heightPixels * .82f));
    }
    static TextView pillButton(LinearLayout row, Ui ui, String text, boolean primary, int leftMarginDp, Runnable action) {
        TextView button = ui.label(text, primary ? 13.5f : 13f, primary ? Color.WHITE : ui.text(), true);
        button.setGravity(Gravity.CENTER);
        button.setSingleLine(true);
        button.setPadding(ui.dp(10), ui.dp(12), ui.dp(10), ui.dp(12));
        button.setBackground(primary ? ui.round(Ui.CORAL, 14, 0, 0) : ui.round(ui.surface(), 14, ui.border(), 1));
        button.setOnClickListener(v -> action.run());
        LinearLayout.LayoutParams lp = new LinearLayout.LayoutParams(0, -2, 1f);
        if (leftMarginDp > 0) lp.leftMargin = ui.dp(leftMarginDp);
        row.addView(button, lp);
        return button;
    }
    private static final class Flow extends ViewGroup {
        final Ui ui; final List<String> tokens = new ArrayList<>(); final List<Boolean> selected = new ArrayList<>();
        boolean paint, characters; float lastX, lastY; final java.util.Set<Integer> visited = new java.util.HashSet<>();
        Flow(Activity act, Ui ui) { super(act); this.ui = ui; }
        void setTokens(List<String> input) {
            removeAllViews(); tokens.clear(); tokens.addAll(input); selected.clear();
            for (String token : tokens) {
                TextView chip = ui.label(token, 18, ui.text(), false);
                chip.setPadding(ui.dp(12), ui.dp(12), ui.dp(12), ui.dp(12));
                addView(chip); selected.add(false);
            }
            repaint();
        }
        void selectAll(boolean value) { for (int i = 0; i < selected.size(); i++) selected.set(i, value); repaint(); }
        void repaint() {
            for (int i = 0; i < getChildCount(); i++) getChildAt(i).setBackground(ui.round(selected.get(i) ? Ui.withAlpha(Ui.COBALT, 65) : ui.subtleFill(), 10, 0, 0));
        }
        String selectedText() {
            List<String> out = new ArrayList<>();
            for (int i = 0; i < tokens.size(); i++) if (selected.get(i)) out.add(tokens.get(i));
            return TextTokenizer.join(out, characters);
        }
        @Override protected void onMeasure(int w, int h) {
            int width = MeasureSpec.getSize(w), x = 0, y = 0, row = 0, gap = ui.dp(6);
            for (int i = 0; i < getChildCount(); i++) {
                View child = getChildAt(i); child.measure(MeasureSpec.makeMeasureSpec(width, MeasureSpec.AT_MOST), MeasureSpec.makeMeasureSpec(0, MeasureSpec.UNSPECIFIED));
                if (x + child.getMeasuredWidth() > width) { y += row + gap; x = 0; row = 0; }
                x += child.getMeasuredWidth() + gap; row = Math.max(row, child.getMeasuredHeight());
            }
            setMeasuredDimension(width, y + row);
        }
        @Override protected void onLayout(boolean changed, int l, int t, int r, int b) {
            int x = 0, y = 0, row = 0, gap = ui.dp(6);
            for (int i = 0; i < getChildCount(); i++) {
                View child = getChildAt(i); int w = child.getMeasuredWidth(), h = child.getMeasuredHeight();
                if (x + w > getWidth()) { y += row + gap; x = 0; row = 0; }
                child.layout(x, y, x + w, y + h); x += w + gap; row = Math.max(row, h);
            }
        }
        @Override public boolean onTouchEvent(MotionEvent event) {
            float x = event.getX(), y = event.getY(); int action = event.getActionMasked();
            if (action == MotionEvent.ACTION_DOWN) {
                visited.clear(); paint = true;
                for (int i = 0; i < getChildCount(); i++) { Rect rect = new Rect(); getChildAt(i).getHitRect(rect); if (rect.contains((int)x, (int)y)) paint = !selected.get(i); }
                lastX = x; lastY = y; getParent().requestDisallowInterceptTouchEvent(true);
            }
            if (action == MotionEvent.ACTION_DOWN || action == MotionEvent.ACTION_MOVE || action == MotionEvent.ACTION_UP) {
                // Sample the whole segment, so fast finger movements do not skip chips.
                int steps = Math.max(1, (int) Math.ceil(Math.hypot(x - lastX, y - lastY) / ui.dp(3)));
                for (int s = 0; s <= steps; s++) for (int i = 0; i < getChildCount(); i++) {
                    Rect rect = new Rect(); getChildAt(i).getHitRect(rect);
                    if (rect.contains((int)(lastX + (x-lastX)*s/steps), (int)(lastY + (y-lastY)*s/steps)) && visited.add(i)) selected.set(i, paint);
                }
                repaint(); lastX = x; lastY = y;
            }
            if (action == MotionEvent.ACTION_UP || action == MotionEvent.ACTION_CANCEL) getParent().requestDisallowInterceptTouchEvent(false);
            return true;
        }
    }
}
