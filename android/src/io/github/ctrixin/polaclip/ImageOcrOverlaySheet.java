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
        LinearLayout root = new LinearLayout(act); root.setOrientation(LinearLayout.VERTICAL); root.setPadding(ui.dp(12), ui.dp(10), ui.dp(12), ui.dp(16));
        root.setBackground(ui.round(ui.sheet(), 20, 0, 0));
        root.addView(ui.label("识别文字（原位框选）", 18, ui.text(), true));
        root.addView(ui.label(blocks.isEmpty() ? "未发现文字，可尝试更清晰的截图" : "点按切换选区，或拖出矩形框选文字", 12, ui.muted(), false));
        OcrOverlayImageView image = new OcrOverlayImageView(act, bitmap, blocks, ui);
        root.addView(image, new LinearLayout.LayoutParams(-1, 0, 1));
        LinearLayout controls = new LinearLayout(act);
        button(controls, "全选", () -> image.selectAll(true)); button(controls, "清空", () -> image.selectAll(false));
        button(controls, "关闭", dialog::dismiss); root.addView(controls);
        LinearLayout actions = new LinearLayout(act);
        button(actions, "💥 分词炸开", () -> BigBangSheet.show(act, image.selectedText()));
        button(actions, "📋 复制选区", () -> {
            String selected = image.selectedText();
            if (selected.isEmpty()) Toast.makeText(act, "请先选择文字", Toast.LENGTH_SHORT).show();
            else { ClipActions.copyText(act, selected, false); Toast.makeText(act, "已复制选区", 0).show(); }
        });
        button(actions, "🔊 拍立播朗读", () -> PolaCastBridge.speak(act, image.selectedText())); root.addView(actions);
        dialog.setContentView(root); dialog.show();
        dialog.getWindow().setBackgroundDrawable(new ColorDrawable(Color.TRANSPARENT)); dialog.getWindow().setGravity(Gravity.BOTTOM);
        dialog.getWindow().setLayout(-1, (int)(act.getResources().getDisplayMetrics().heightPixels * .9f));
        dialog.setOnDismissListener(d -> bitmap.recycle());
    }
    static void button(LinearLayout row, String text, Runnable action) {
        Button b = new Button(row.getContext()); b.setText(text); b.setTextSize(11); b.setOnClickListener(v -> action.run()); row.addView(b, new LinearLayout.LayoutParams(0, -2, 1));
    }
    static void ensureAndRun(Activity act, java.io.File imageFile) {
        if (OcrModelManager.isInstalled(act)) { run(act, imageFile); return; }
        downloadDialog(act, imageFile);
    }
    static void downloadOnly(Activity act) { downloadDialog(act, null); }
    private static void downloadDialog(Activity act, java.io.File imageFile) {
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
                        if (imageFile != null) run(act, imageFile);
                        else Toast.makeText(act, "离线 OCR 模型已安装", Toast.LENGTH_SHORT).show();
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
