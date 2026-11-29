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
        LinearLayout root = new LinearLayout(act); root.setOrientation(1); root.setPadding(ui.dp(16), ui.dp(16), ui.dp(16), ui.dp(20));
        root.setBackground(ui.round(ui.sheet(), 20, 0, 0));
        root.addView(ui.label("💥 分词炸开 · 滑过文字即可连续选择", 17, ui.text(), true));
        Flow flow = new Flow(act, ui);
        final boolean[] characters = {false};
        Runnable rebuild = () -> { flow.characters = characters[0]; flow.setTokens(TextTokenizer.tokenize(text, characters[0])); };
        LinearLayout choices = new LinearLayout(act);
        button(choices, "词 | 字", () -> { characters[0] = !characters[0]; rebuild.run(); });
        button(choices, "全选", () -> flow.selectAll(true)); button(choices, "清空", () -> flow.selectAll(false));
        button(choices, "关闭", dialog::dismiss); root.addView(choices);
        ScrollView scroll = new ScrollView(act); scroll.addView(flow);
        root.addView(scroll, new LinearLayout.LayoutParams(-1, 0, 1));
        LinearLayout actions = new LinearLayout(act);
        button(actions, "复制已选", () -> {
            String selected = flow.selectedText();
            if (!selected.isEmpty()) { ClipActions.copyText(act, selected, false); Toast.makeText(act, "已复制", 0).show(); }
        });
        button(actions, "🔊 拍立播朗读", () -> PolaCastBridge.speak(act, flow.selectedText())); root.addView(actions);
        rebuild.run(); dialog.setContentView(root); dialog.show();
        dialog.getWindow().setBackgroundDrawable(new ColorDrawable(Color.TRANSPARENT));
        dialog.getWindow().setGravity(Gravity.BOTTOM);
        dialog.getWindow().setLayout(-1, (int) (act.getResources().getDisplayMetrics().heightPixels * .8f));
    }
    static void button(LinearLayout row, String text, Runnable action) {
        Button button = new Button(row.getContext()); button.setText(text); button.setTextSize(12);
        button.setOnClickListener(v -> action.run()); row.addView(button, new LinearLayout.LayoutParams(0, -2, 1));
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
