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
import android.view.HapticFeedbackConstants;
import android.view.MotionEvent;
import android.view.ScaleGestureDetector;
import android.view.View;
import android.widget.FrameLayout;
import android.widget.LinearLayout;
import android.widget.ProgressBar;
import android.widget.TextView;
import android.widget.Toast;
import java.util.List;

final class ImageOcrOverlaySheet {
    static void show(Activity act, Bitmap bitmap, List<OcrBlock> blocks) {
        Ui ui = new Ui(act); Dialog dialog = new Dialog(act, R.style.PolaSheet);
        LinearLayout root = new LinearLayout(act); root.setOrientation(LinearLayout.VERTICAL);
        float r = ui.dp(20);
        android.graphics.drawable.GradientDrawable bg = new android.graphics.drawable.GradientDrawable();
        bg.setColor(ui.sheet());
        bg.setCornerRadii(new float[]{r, r, r, r, 0, 0, 0, 0});
        root.setBackground(bg);

        // Compact top bar: grab bar + title/status + inline 全选 / 清空 / × (maximizes image viewport)
        LinearLayout topWrap = new LinearLayout(act);
        topWrap.setOrientation(LinearLayout.VERTICAL);
        topWrap.setPadding(ui.dp(16), ui.dp(8), ui.dp(16), ui.dp(10));

        View grab = new View(act);
        grab.setBackground(ui.round(ui.border(), 3, 0, 0));
        LinearLayout.LayoutParams glp = new LinearLayout.LayoutParams(ui.dp(36), ui.dp(4));
        glp.gravity = Gravity.CENTER_HORIZONTAL;
        glp.bottomMargin = ui.dp(8);
        topWrap.addView(grab, glp);

        LinearLayout header = new LinearLayout(act);
        header.setOrientation(LinearLayout.HORIZONTAL);
        header.setGravity(Gravity.CENTER_VERTICAL);
        LinearLayout titleCol = new LinearLayout(act);
        titleCol.setOrientation(LinearLayout.VERTICAL);
        titleCol.addView(ui.label("原位框选文字", 16.5f, ui.text(), true));
        final TextView sub = ui.label(blocks.isEmpty() ? "未发现文字，可尝试更清晰的截图" : "点按选块 · 长按拖框 · 单指可移图", 11.5f, ui.muted(), false);
        LinearLayout.LayoutParams subLp = new LinearLayout.LayoutParams(-2, -2);
        subLp.topMargin = ui.dp(2);
        titleCol.addView(sub, subLp);
        header.addView(titleCol, new LinearLayout.LayoutParams(0, -2, 1f));

        TextView selectAllChip = headerChip(act, ui, "全选");
        TextView clearChip = headerChip(act, ui, "清空");
        LinearLayout.LayoutParams chipLp1 = new LinearLayout.LayoutParams(-2, -2);
        chipLp1.rightMargin = ui.dp(6);
        header.addView(selectAllChip, chipLp1);
        LinearLayout.LayoutParams chipLp2 = new LinearLayout.LayoutParams(-2, -2);
        chipLp2.rightMargin = ui.dp(8);
        header.addView(clearChip, chipLp2);

        LinearLayout close = ui.iconBtn(R.drawable.ic_close, 32, 15, ui.muted(), ui.subtleFill(), 0, "关闭");
        close.setOnClickListener(v -> dialog.dismiss());
        header.addView(close);
        topWrap.addView(header);
        root.addView(topWrap);

        // Edge-to-edge full-bleed image viewport with smart pan/select mode + pinch-zoom + floating pills
        FrameLayout viewport = new FrameLayout(act);
        viewport.setBackgroundColor(Color.parseColor("#111113"));
        final TextView[] zoomBadgeRef = {null};
        final TextView[] panModeBtnRef = {null};
        final TextView[] boxModeBtnRef = {null};

        OcrOverlayImageView image = new OcrOverlayImageView(act, bitmap, blocks, ui, (count, scale, panMode) -> {
            if (!blocks.isEmpty()) {
                String modeHint = panMode ? "单指移图 · 点按选块 · 长按拖框" : "单指拖框多选 · 双指缩放移图";
                sub.setText(count > 0 ? "已选 " + count + " 处 · " + modeHint : modeHint);
            }
            if (zoomBadgeRef[0] != null) {
                zoomBadgeRef[0].setText(String.format(java.util.Locale.US, "%.1f×", scale));
            }
            if (panModeBtnRef[0] != null && boxModeBtnRef[0] != null) {
                styleModeSegment(panModeBtnRef[0], ui, panMode);
                styleModeSegment(boxModeBtnRef[0], ui, !panMode);
            }
        });
        viewport.addView(image, new FrameLayout.LayoutParams(-1, -1));

        // Floating mode pill (bottom-left of image): ✋ 移动 | ⬚ 框选
        LinearLayout modeBar = new LinearLayout(act);
        modeBar.setOrientation(LinearLayout.HORIZONTAL);
        modeBar.setGravity(Gravity.CENTER_VERTICAL);
        modeBar.setBackground(ui.round(0xCC1A1A1E, 18, 0x44FFFFFF, 1));
        modeBar.setPadding(ui.dp(3), ui.dp(3), ui.dp(3), ui.dp(3));
        TextView panBtn = modeSegment(act, ui, "✋ 移动");
        TextView boxBtn = modeSegment(act, ui, "⬚ 框选");
        panModeBtnRef[0] = panBtn;
        boxModeBtnRef[0] = boxBtn;
        panBtn.setOnClickListener(v -> image.setPanMode(true, true));
        boxBtn.setOnClickListener(v -> image.setPanMode(false, true));
        modeBar.addView(panBtn);
        LinearLayout.LayoutParams boxLp = new LinearLayout.LayoutParams(-2, -2);
        boxLp.leftMargin = ui.dp(2);
        modeBar.addView(boxBtn, boxLp);
        FrameLayout.LayoutParams mlp = new FrameLayout.LayoutParams(-2, -2, Gravity.BOTTOM | Gravity.START);
        mlp.leftMargin = ui.dp(12);
        mlp.bottomMargin = ui.dp(12);
        viewport.addView(modeBar, mlp);

        // Floating compact zoom capsule (bottom-right of image) for 1-handed zoom & reset
        LinearLayout zoomBar = new LinearLayout(act);
        zoomBar.setOrientation(LinearLayout.HORIZONTAL);
        zoomBar.setGravity(Gravity.CENTER_VERTICAL);
        zoomBar.setBackground(ui.round(0xCC1A1A1E, 18, 0x44FFFFFF, 1));
        zoomBar.setPadding(ui.dp(4), ui.dp(3), ui.dp(4), ui.dp(3));
        TextView zoomOut = zoomBtn(act, ui, "－");
        TextView zoomReset = zoomBtn(act, ui, "1.0×");
        zoomReset.setTextSize(11.5f);
        zoomBadgeRef[0] = zoomReset;
        TextView zoomIn = zoomBtn(act, ui, "＋");
        zoomOut.setOnClickListener(v -> image.stepZoom(-1));
        zoomReset.setOnClickListener(v -> image.resetZoom());
        zoomIn.setOnClickListener(v -> image.stepZoom(1));
        zoomBar.addView(zoomOut);
        zoomBar.addView(zoomReset);
        zoomBar.addView(zoomIn);
        FrameLayout.LayoutParams zlp = new FrameLayout.LayoutParams(-2, -2, Gravity.BOTTOM | Gravity.END);
        zlp.rightMargin = ui.dp(12);
        zlp.bottomMargin = ui.dp(12);
        viewport.addView(zoomBar, zlp);

        root.addView(viewport, new LinearLayout.LayoutParams(-1, 0, 1f));
        image.syncInitialUi();

        selectAllChip.setOnClickListener(v -> image.selectAll(true));
        clearChip.setOnClickListener(v -> image.selectAll(false));

        // Single clean bottom action bar
        LinearLayout actions = new LinearLayout(act);
        actions.setOrientation(LinearLayout.HORIZONTAL);
        actions.setGravity(Gravity.CENTER_VERTICAL);
        actions.setPadding(ui.dp(16), ui.dp(12), ui.dp(16), ui.dp(18));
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
        dialog.getWindow().setLayout(-1, (int)(act.getResources().getDisplayMetrics().heightPixels * .96f));
        dialog.setOnDismissListener(d -> bitmap.recycle());
    }
    private static TextView headerChip(Activity act, Ui ui, String text) {
        TextView tv = ui.label(text, 12f, ui.text(), true);
        tv.setPadding(ui.dp(10), ui.dp(6), ui.dp(10), ui.dp(6));
        tv.setBackground(ui.round(ui.surface(), 12, ui.border(), 1));
        return tv;
    }
    private static TextView modeSegment(Activity act, Ui ui, String text) {
        TextView tv = ui.label(text, 12f, Color.WHITE, true);
        tv.setGravity(Gravity.CENTER);
        tv.setSingleLine(true);
        tv.setPadding(ui.dp(10), ui.dp(6), ui.dp(10), ui.dp(6));
        return tv;
    }
    private static void styleModeSegment(TextView tv, Ui ui, boolean active) {
        tv.setTextColor(active ? Color.WHITE : 0xB8FFFFFF);
        tv.setBackground(active ? ui.round(Ui.CORAL, 15, 0, 0) : null);
    }
    private static TextView zoomBtn(Activity act, Ui ui, String text) {
        TextView tv = ui.label(text, 14f, Color.WHITE, true);
        tv.setGravity(Gravity.CENTER);
        tv.setPadding(ui.dp(9), ui.dp(5), ui.dp(9), ui.dp(5));
        return tv;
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
    private interface StateListener { void onState(int selectedCount, float zoomScale, boolean panMode); }

    private static final class OcrOverlayImageView extends View {
        private static final float MAX_ZOOM = 5f;
        private static final long LONG_PRESS_MARQUEE_MS = 260L;

        private final Bitmap bitmap;
        private final List<OcrBlock> blocks;
        private final boolean[] selected;
        private final Paint paint = new Paint(Paint.ANTI_ALIAS_FLAG | Paint.FILTER_BITMAP_FLAG);
        private final RectF drawn = new RectF();
        private final RectF lasso = new RectF();
        private final Ui ui;
        private final StateListener listener;
        private final ScaleGestureDetector scaleDetector;
        private float zoomScale = 1f;
        private float panX = 0f, panY = 0f;
        private float downX, downY;
        private float lastSingleX, lastSingleY;
        private float lastFocusX, lastFocusY;
        private boolean panMode = false;
        private boolean userPinnedMode = false;
        private boolean initializedLayout = false;
        private boolean draggingLasso = false;
        private boolean draggingPan = false;
        private boolean longPressLassoArmed = false;
        private boolean multiTouchGesture = false;
        private final Runnable armLongPressLasso = new Runnable() {
            @Override public void run() {
                if (!multiTouchGesture && !draggingPan && !draggingLasso && panMode) {
                    longPressLassoArmed = true;
                    draggingLasso = true;
                    lasso.set(downX, downY, downX, downY);
                    performHapticFeedback(HapticFeedbackConstants.LONG_PRESS);
                    invalidate();
                }
            }
        };

        OcrOverlayImageView(Activity context, Bitmap bitmap, List<OcrBlock> blocks, Ui ui, StateListener listener) {
            super(context);
            this.bitmap = bitmap; this.blocks = blocks; this.ui = ui; this.listener = listener;
            selected = new boolean[blocks.size()]; setBackgroundColor(Color.parseColor("#111113"));
            setContentDescription("OCR 图片选区：移动模式可单指滚图与点选、长按拖框；框选模式可单指拖框多选");
            scaleDetector = new ScaleGestureDetector(context, new ScaleGestureDetector.SimpleOnScaleGestureListener() {
                @Override public boolean onScale(ScaleGestureDetector d) {
                    float prev = zoomScale;
                    zoomScale = Math.max(1f, Math.min(MAX_ZOOM, zoomScale * d.getScaleFactor()));
                    float ratio = zoomScale / prev;
                    float cx = getWidth() / 2f + panX;
                    float cy = getHeight() / 2f + panY;
                    panX += (d.getFocusX() - cx) * (1f - ratio);
                    panY += (d.getFocusY() - cy) * (1f - ratio);
                    if (zoomScale > 1.05f && !panMode && !userPinnedMode) {
                        panMode = true;
                    } else if (zoomScale <= 1.02f && !userPinnedMode) {
                        panMode = false;
                    }
                    clampPan();
                    notifyState();
                    invalidate();
                    return true;
                }
            });
        }
        void syncInitialUi() { notifyState(); }
        void setPanMode(boolean enablePan, boolean fromUser) {
            panMode = enablePan;
            if (fromUser) userPinnedMode = true;
            notifyState();
            invalidate();
        }
        void stepZoom(int delta) {
            float[] stops = {1f, 1.6f, 2.4f, 3.5f, 5f};
            int idx = 0;
            for (int i = 0; i < stops.length; i++) if (zoomScale >= stops[i] - 0.1f) idx = i;
            int next = Math.max(0, Math.min(stops.length - 1, idx + delta));
            zoomScale = stops[next];
            if (zoomScale <= 1.01f) {
                zoomScale = 1f; panX = 0f; panY = 0f;
                userPinnedMode = false;
                panMode = false;
            } else {
                // Auto-enable single-finger pan when zoomed in so user can immediately scroll/pan!
                if (!userPinnedMode) panMode = true;
                clampPan();
            }
            notifyState();
            invalidate();
        }
        void resetZoom() {
            zoomScale = 1f; panX = 0f; panY = 0f;
            userPinnedMode = false;
            panMode = false;
            notifyState();
            invalidate();
        }
        private void initLongImageFitIfNeeded() {
            if (initializedLayout || getWidth() <= 0 || getHeight() <= 0 || bitmap.isRecycled()) return;
            initializedLayout = true;
            float imgAspect = (float) bitmap.getHeight() / Math.max(1, bitmap.getWidth());
            float viewAspect = (float) getHeight() / Math.max(1, getWidth());
            // Long vertical screenshots: auto-fit to screen width aligned at top in single-finger Pan mode!
            if (imgAspect > Math.max(2.1f, viewAspect * 1.35f)) {
                float fitWidthZoom = Math.min(MAX_ZOOM, imgAspect / Math.max(0.5f, viewAspect));
                if (fitWidthZoom > 1.15f) {
                    zoomScale = fitWidthZoom;
                    float base = Math.min(getWidth() / (float) bitmap.getWidth(), getHeight() / (float) bitmap.getHeight());
                    float h = bitmap.getHeight() * base * zoomScale;
                    panX = 0f;
                    panY = Math.max(0f, (h - getHeight()) / 2f); // align top of long image to top of viewport
                    panMode = true;
                    post(this::notifyState);
                }
            }
        }
        private void clampPan() {
            if (getWidth() <= 0 || getHeight() <= 0 || bitmap.isRecycled()) return;
            float base = Math.min(getWidth() / (float) bitmap.getWidth(), getHeight() / (float) bitmap.getHeight());
            float w = bitmap.getWidth() * base * zoomScale;
            float h = bitmap.getHeight() * base * zoomScale;
            float maxX = Math.max(0f, (w - getWidth()) / 2f);
            float maxY = Math.max(0f, (h - getHeight()) / 2f);
            panX = Math.max(-maxX, Math.min(maxX, panX));
            panY = Math.max(-maxY, Math.min(maxY, panY));
        }
        private void notifyState() {
            if (listener == null) return;
            int count = 0;
            for (boolean s : selected) if (s) count++;
            listener.onState(count, zoomScale, panMode);
        }
        void selectAll(boolean value) { java.util.Arrays.fill(selected, value); notifyState(); invalidate(); }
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
            float padX = ui.dp(2), padY = ui.dp(1.5f);
            return new RectF(
                    drawn.left + b.left * drawn.width() - padX,
                    drawn.top + b.top * drawn.height() - padY,
                    drawn.left + b.right * drawn.width() + padX,
                    drawn.top + b.bottom * drawn.height() + padY);
        }
        @Override protected void onDraw(Canvas canvas) {
            super.onDraw(canvas);
            if (bitmap.isRecycled() || getWidth() <= 0 || getHeight() <= 0) return;
            initLongImageFitIfNeeded();
            clampPan();
            float base = Math.min(getWidth() / (float)bitmap.getWidth(), getHeight() / (float)bitmap.getHeight());
            float w = bitmap.getWidth() * base * zoomScale, h = bitmap.getHeight() * base * zoomScale;
            float cx = getWidth() / 2f + panX, cy = getHeight() / 2f + panY;
            drawn.set(cx - w / 2f, cy - h / 2f, cx + w / 2f, cy + h / 2f);
            paint.setAlpha(255); paint.setStyle(Paint.Style.FILL);
            canvas.drawBitmap(bitmap, null, drawn, paint);
            float corner = ui.dp(4);
            for (int i = 0; i < blocks.size(); i++) {
                RectF rect = screenBox(blocks.get(i));
                paint.setStyle(Paint.Style.FILL);
                paint.setColor(selected[i] ? 0x58FF5A36 : 0x2634D399);
                canvas.drawRoundRect(rect, corner, corner, paint);
                paint.setStyle(Paint.Style.STROKE);
                paint.setStrokeWidth(ui.dp(selected[i] ? 2.4f : 1.6f));
                paint.setColor(selected[i] ? 0xFFFF5A36 : 0xFF34D399);
                canvas.drawRoundRect(rect, corner, corner, paint);
            }
            if (draggingLasso) {
                paint.setStyle(Paint.Style.FILL);
                paint.setColor(0x38FF5A36);
                canvas.drawRoundRect(lasso, corner, corner, paint);
                paint.setStyle(Paint.Style.STROKE);
                paint.setStrokeWidth(ui.dp(2f));
                paint.setColor(0xFFFF5A36);
                canvas.drawRoundRect(lasso, corner, corner, paint);
            }
            paint.setStyle(Paint.Style.FILL);
        }
        private static float focusX(MotionEvent e) {
            float sum = 0f; int n = e.getPointerCount();
            for (int i = 0; i < n; i++) sum += e.getX(i);
            return sum / Math.max(1, n);
        }
        private static float focusY(MotionEvent e) {
            float sum = 0f; int n = e.getPointerCount();
            for (int i = 0; i < n; i++) sum += e.getY(i);
            return sum / Math.max(1, n);
        }
        @Override public boolean onTouchEvent(MotionEvent event) {
            scaleDetector.onTouchEvent(event);
            int action = event.getActionMasked();
            if (event.getPointerCount() >= 2) {
                removeCallbacks(armLongPressLasso);
                if (!multiTouchGesture) {
                    multiTouchGesture = true;
                    draggingLasso = false;
                    draggingPan = false;
                    longPressLassoArmed = false;
                    lastFocusX = focusX(event);
                    lastFocusY = focusY(event);
                } else if (action == MotionEvent.ACTION_MOVE) {
                    float fx = focusX(event), fy = focusY(event);
                    panX += (fx - lastFocusX);
                    panY += (fy - lastFocusY);
                    lastFocusX = fx; lastFocusY = fy;
                    clampPan();
                    invalidate();
                } else if (action == MotionEvent.ACTION_POINTER_UP || action == MotionEvent.ACTION_POINTER_DOWN) {
                    lastFocusX = focusX(event);
                    lastFocusY = focusY(event);
                }
                getParent().requestDisallowInterceptTouchEvent(true);
                return true;
            }
            if (multiTouchGesture) {
                if (action == MotionEvent.ACTION_UP || action == MotionEvent.ACTION_CANCEL) {
                    multiTouchGesture = false;
                    getParent().requestDisallowInterceptTouchEvent(false);
                }
                return true;
            }
            float x = event.getX(), y = event.getY();
            switch (action) {
                case MotionEvent.ACTION_DOWN:
                    downX = x; downY = y;
                    lastSingleX = x; lastSingleY = y;
                    draggingLasso = false;
                    draggingPan = false;
                    longPressLassoArmed = false;
                    removeCallbacks(armLongPressLasso);
                    if (panMode) postDelayed(armLongPressLasso, LONG_PRESS_MARQUEE_MS);
                    getParent().requestDisallowInterceptTouchEvent(true);
                    return true;
                case MotionEvent.ACTION_MOVE:
                    float dist = (float) Math.hypot(x - downX, y - downY);
                    if (longPressLassoArmed || !panMode) {
                        if (longPressLassoArmed || dist > ui.dp(8)) {
                            draggingLasso = true;
                            lasso.set(Math.min(downX, x), Math.min(downY, y), Math.max(downX, x), Math.max(downY, y));
                            invalidate();
                        }
                    } else {
                        // In panMode: single-finger drag smoothly pans/scrolls the zoomed or long image!
                        if (draggingPan || dist > ui.dp(8)) {
                            removeCallbacks(armLongPressLasso);
                            draggingPan = true;
                            panX += (x - lastSingleX);
                            panY += (y - lastSingleY);
                            clampPan();
                            invalidate();
                        }
                    }
                    lastSingleX = x; lastSingleY = y;
                    return true;
                case MotionEvent.ACTION_UP:
                    removeCallbacks(armLongPressLasso);
                    if (draggingLasso) {
                        for (int i = 0; i < blocks.size(); i++) if (RectF.intersects(lasso, screenBox(blocks.get(i)))) selected[i] = true;
                    } else if (!draggingPan) {
                        // Single tap always toggles text block selection in BOTH panMode and boxMode!
                        for (int i = 0; i < blocks.size(); i++) if (screenBox(blocks.get(i)).contains(x, y)) {
                            selected[i] = !selected[i]; break;
                        }
                        performClick();
                    }
                    draggingLasso = false;
                    draggingPan = false;
                    longPressLassoArmed = false;
                    getParent().requestDisallowInterceptTouchEvent(false);
                    notifyState();
                    invalidate();
                    return true;
                case MotionEvent.ACTION_CANCEL:
                    removeCallbacks(armLongPressLasso);
                    draggingLasso = false;
                    draggingPan = false;
                    longPressLassoArmed = false;
                    getParent().requestDisallowInterceptTouchEvent(false);
                    invalidate();
                    return true;
                default: return true;
            }
        }
        @Override public boolean performClick() { super.performClick(); return true; }
    }
}
