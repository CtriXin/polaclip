package io.github.ctrixin.polaclip;

import android.app.Activity;
import android.app.AlertDialog;
import android.app.Dialog;
import android.graphics.Bitmap;
import android.graphics.Canvas;
import android.graphics.Color;
import android.graphics.Paint;
import android.graphics.RectF;
import android.graphics.drawable.ColorDrawable;
import android.view.Gravity;
import android.view.MotionEvent;
import android.view.View;
import android.widget.Button;
import android.widget.LinearLayout;
import android.widget.ProgressBar;
import android.widget.TextView;
import android.widget.Toast;
import java.util.List;

final class ImageOcrOverlaySheet {
    static void show(Activity act, Bitmap bitmap, List<OcrBlock> blocks) {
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
        titleCol.addView(ui.label("识别文字 · 原位框选", 17.5f, ui.text(), true));
        TextView sub = ui.label(blocks.isEmpty() ? "未发现文字，可尝试更清晰的截图" : "点按文字块或拖拽框选局部区域", 12.5f, ui.muted(), false);
        LinearLayout.LayoutParams subLp = new LinearLayout.LayoutParams(-2, -2);
        subLp.topMargin = ui.dp(3);
        titleCol.addView(sub, subLp);
        header.addView(titleCol, new LinearLayout.LayoutParams(0, -2, 1f));
        LinearLayout close = ui.iconBtn(R.drawable.ic_close, 34, 16, ui.muted(), ui.subtleFill(), 0, "关闭");
        close.setOnClickListener(v -> dialog.dismiss());
        header.addView(close);
        root.addView(header);

        OcrOverlayImageView image = new OcrOverlayImageView(act, bitmap, blocks, ui);
        LinearLayout.LayoutParams imgLp = new LinearLayout.LayoutParams(-1, 0, 1f);
        imgLp.topMargin = ui.dp(14);
        imgLp.bottomMargin = ui.dp(14);
        root.addView(image, imgLp);

        LinearLayout controls = new LinearLayout(act);
        controls.setOrientation(LinearLayout.HORIZONTAL);
        controls.setGravity(Gravity.CENTER_VERTICAL);
        pillButton(controls, ui, "全选全部", false, 0, () -> image.selectAll(true));
        pillButton(controls, ui, "清空选区", false, 10, () -> image.selectAll(false));
        LinearLayout.LayoutParams ctrlLp = new LinearLayout.LayoutParams(-1, -2);
        ctrlLp.bottomMargin = ui.dp(10);
        root.addView(controls, ctrlLp);

        LinearLayout actions = new LinearLayout(act);
        actions.setOrientation(LinearLayout.HORIZONTAL);
        actions.setGravity(Gravity.CENTER_VERTICAL);
        pillButton(actions, ui, "💥 分词炸开", true, 0, () -> {
            String selected = image.selectedText();
            String payload = selected.isEmpty() ? image.allText() : selected;
            if (payload.isEmpty()) Toast.makeText(act, "未识别到可炸开的文字", Toast.LENGTH_SHORT).show();
            else BigBangSheet.show(act, payload);
        });
        pillButton(actions, ui, "📋 复制选区", false, 10, () -> {
            String selected = image.selectedText();
            if (selected.isEmpty()) Toast.makeText(act, "请先点按或拖框选择文字", Toast.LENGTH_SHORT).show();
            else { ClipActions.copyText(act, selected, false); Toast.makeText(act, "已复制选区", Toast.LENGTH_SHORT).show(); }
        });
        pillButton(actions, ui, "🔊 朗读", false, 10, () -> {
            String selected = image.selectedText();
            String payload = selected.isEmpty() ? image.allText() : selected;
            if (payload.isEmpty()) Toast.makeText(act, "请先选择要朗读的文字", Toast.LENGTH_SHORT).show();
            else PolaCastBridge.speak(act, payload);
        });
        root.addView(actions, new LinearLayout.LayoutParams(-1, -2));

        dialog.setContentView(root); dialog.show();
        dialog.getWindow().setBackgroundDrawable(new ColorDrawable(Color.TRANSPARENT)); dialog.getWindow().setGravity(Gravity.BOTTOM);
        dialog.getWindow().setLayout(-1, (int)(act.getResources().getDisplayMetrics().heightPixels * .9f));
        dialog.setOnDismissListener(d -> bitmap.recycle());
    }
    static void pillButton(LinearLayout row, Ui ui, String text, boolean primary, int leftMarginDp, Runnable action) {
        TextView b = ui.label(text, primary ? 13.5f : 13f, primary ? Color.WHITE : ui.text(), true);
        b.setGravity(Gravity.CENTER);
        b.setSingleLine(true);
        b.setPadding(ui.dp(10), ui.dp(12), ui.dp(10), ui.dp(12));
        b.setBackground(primary ? ui.round(Ui.CORAL, 14, 0, 0) : ui.round(ui.surface(), 14, ui.border(), 1));
        b.setOnClickListener(v -> action.run());
        LinearLayout.LayoutParams lp = new LinearLayout.LayoutParams(0, -2, 1f);
        if (leftMarginDp > 0) lp.leftMargin = ui.dp(leftMarginDp);
        row.addView(b, lp);
    }
    static void ensureAndRun(Activity act, java.io.File imageFile) {
        if (OcrModelManager.isInstalled(act)) { run(act, imageFile); return; }
        downloadDialog(act, imageFile, null);
    }
    static void downloadOnly(Activity act) { downloadDialog(act, null, null); }
    static void downloadOnly(Activity act, Runnable onInstalled) { downloadDialog(act, null, onInstalled); }
    private static void downloadDialog(Activity act, java.io.File imageFile, Runnable onInstalled) {
        Ui ui = new Ui(act);
        LinearLayout box = new LinearLayout(act); box.setOrientation(LinearLayout.VERTICAL);
        box.setPadding(ui.dp(22), ui.dp(8), ui.dp(22), ui.dp(8));
        TextView status = ui.label("离线中英文 OCR 模型包（PaddleOCR PP-OCRv4 · Apache-2.0 开源 · 约 14 MB · 下载一次永久离线使用）", 14, ui.text(), false);
        box.addView(status);
        ProgressBar progress = new ProgressBar(act, null, android.R.attr.progressBarStyleHorizontal);
        progress.setMax(100); box.addView(progress);
        if (imageFile != null && PolaCastBridge.installed(act)) {
            TextView cast = ui.label("也可发送图片到拍立播", 12, ui.muted(), false);
            cast.setPadding(0, ui.dp(10), 0, ui.dp(10));
            cast.setOnClickListener(v -> PolaCastBridge.sendImage(act, imageFile)); box.addView(cast);
        }
        AlertDialog dialog = new AlertDialog.Builder(act).setTitle("首次使用离线 OCR")
                .setView(box).setPositiveButton("一键下载", null).setNegativeButton("取消", null).create();
        OcrModelManager.Download[] download = {null};
        dialog.setOnDismissListener(d -> { if (download[0] != null) download[0].cancel(); });
        dialog.setOnShowListener(d -> dialog.getButton(AlertDialog.BUTTON_POSITIVE).setOnClickListener(v -> {
            dialog.getButton(AlertDialog.BUTTON_POSITIVE).setEnabled(false);
            download[0] = OcrModelManager.download(act, new OcrModelManager.Callback() {
                public void onProgress(long done, long total) {
                    progress.setProgress((int)(done * 100 / total));
                    status.setText("正在下载离线模型… " + String.format(java.util.Locale.CHINA, "%.1f / %.1f MB", done / 1000000.0, total / 1000000.0));
                }
                public void onComplete(java.io.File dir) {
                    download[0] = null; dialog.dismiss();
                    if (!act.isFinishing() && !act.isDestroyed()) {
                        if (onInstalled != null) onInstalled.run();
                        if (imageFile != null) run(act, imageFile);
                        else Toast.makeText(act, "离线 OCR 模型已就绪", Toast.LENGTH_SHORT).show();
                    }
                }
                public void onError(Exception e) {
                    download[0] = null;
                    status.setText("下载失败：" + e.getMessage()); dialog.getButton(AlertDialog.BUTTON_POSITIVE).setEnabled(true);
                }
            });
        }));
        dialog.show();
    }
    private static void run(Activity act, java.io.File imageFile) {
        if (act.isFinishing() || act.isDestroyed()) return;
        Toast.makeText(act, "正在本机离线识别…", Toast.LENGTH_SHORT).show();
        new Thread(() -> {
            try {
                Bitmap bitmap = ClipCards.decodeScaled(imageFile, 1800); if (bitmap == null) throw new java.io.IOException("图片无法解码");
                try (PaddleOcrEngine engine = new PaddleOcrEngine(OcrModelManager.dir(act))) {
                    List<OcrBlock> blocks = engine.recognize(bitmap);
                    act.runOnUiThread(() -> {
                        if (act.isFinishing() || act.isDestroyed()) bitmap.recycle();
                        else show(act, bitmap, blocks);
                    });
                }
            } catch (Exception e) { act.runOnUiThread(() -> Toast.makeText(act, "OCR 失败：" + e.getMessage(), Toast.LENGTH_LONG).show()); }
        }, "PolaOcrInference").start();
    }
    private static final class OcrOverlayImageView extends View {
        private final Bitmap bitmap;
        private final List<OcrBlock> blocks;
        private final boolean[] selected;
        private final Paint paint = new Paint(Paint.ANTI_ALIAS_FLAG | Paint.FILTER_BITMAP_FLAG);
        private final RectF drawn = new RectF();
        private final RectF lasso = new RectF();
        private final Ui ui;
        private float downX, downY;
        private boolean dragging;

        OcrOverlayImageView(Activity context, Bitmap bitmap, List<OcrBlock> blocks, Ui ui) {
            super(context);
            this.bitmap = bitmap; this.blocks = blocks; this.ui = ui;
            selected = new boolean[blocks.size()]; setBackgroundColor(Color.BLACK);
            setContentDescription("OCR 图片选区：点按文字，或拖动矩形选择");
        }
        void selectAll(boolean value) { java.util.Arrays.fill(selected, value); invalidate(); }
        String selectedText() {
            StringBuilder text = new StringBuilder();
            for (int i = 0; i < blocks.size(); i++) if (selected[i]) {
                if (text.length() > 0) text.append('\n'); text.append(blocks.get(i).text);
            }
            return text.toString();
        }
        String allText() {
            StringBuilder text = new StringBuilder();
            for (int i = 0; i < blocks.size(); i++) {
                if (text.length() > 0) text.append('\n'); text.append(blocks.get(i).text);
            }
            return text.toString();
        }
        private RectF screenBox(OcrBlock block) {
            RectF b = block.normalizedBox;
            return new RectF(drawn.left + b.left * drawn.width(), drawn.top + b.top * drawn.height(),
                    drawn.left + b.right * drawn.width(), drawn.top + b.bottom * drawn.height());
        }
        @Override protected void onDraw(Canvas canvas) {
            super.onDraw(canvas);
            if (bitmap.isRecycled()) return;
            float scale = Math.min(getWidth() / (float)bitmap.getWidth(), getHeight() / (float)bitmap.getHeight());
            float w = bitmap.getWidth() * scale, h = bitmap.getHeight() * scale;
            drawn.set((getWidth() - w) / 2, (getHeight() - h) / 2, (getWidth() + w) / 2, (getHeight() + h) / 2);
            paint.setAlpha(255); paint.setStyle(Paint.Style.FILL);
            canvas.drawBitmap(bitmap, null, drawn, paint);
            for (int i = 0; i < blocks.size(); i++) {
                RectF rect = screenBox(blocks.get(i));
                paint.setColor(selected[i] ? 0x8892C5FF : 0x3345D6A0); canvas.drawRect(rect, paint);
                paint.setStyle(Paint.Style.STROKE); paint.setStrokeWidth(ui.dp(1));
                paint.setColor(selected[i] ? 0xFF2D72FF : 0xFF45D6A0); canvas.drawRect(rect, paint);
                paint.setStyle(Paint.Style.FILL);
            }
            if (dragging) { paint.setColor(0x553D8BFF); canvas.drawRect(lasso, paint); }
        }
        @Override public boolean onTouchEvent(MotionEvent event) {
            float x = event.getX(), y = event.getY();
            switch (event.getActionMasked()) {
                case MotionEvent.ACTION_DOWN:
                    downX = x; downY = y; dragging = false;
                    getParent().requestDisallowInterceptTouchEvent(true); return true;
                case MotionEvent.ACTION_MOVE:
                    if (Math.hypot(x - downX, y - downY) > ui.dp(8)) {
                        dragging = true;
                        lasso.set(Math.min(downX, x), Math.min(downY, y), Math.max(downX, x), Math.max(downY, y));
                        invalidate();
                    }
                    return true;
                case MotionEvent.ACTION_UP:
                    if (dragging) {
                        for (int i = 0; i < blocks.size(); i++) if (RectF.intersects(lasso, screenBox(blocks.get(i)))) selected[i] = true;
                    } else {
                        for (int i = 0; i < blocks.size(); i++) if (screenBox(blocks.get(i)).contains(x, y)) {
                            selected[i] = !selected[i]; break;
                        }
                        performClick();
                    }
                    dragging = false; getParent().requestDisallowInterceptTouchEvent(false); invalidate(); return true;
                case MotionEvent.ACTION_CANCEL:
                    dragging = false; getParent().requestDisallowInterceptTouchEvent(false); invalidate(); return true;
                default: return true;
            }
        }
        @Override public boolean performClick() { super.performClick(); return true; }
    }
}
