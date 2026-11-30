package io.github.ctrixin.polaclip;

import android.graphics.Canvas;
import android.graphics.Paint;
import android.graphics.RectF;
import android.view.MotionEvent;
import android.view.View;

/** Canvas-only offline card used by the guide's OCR selection demo. */
final class GuideCardView extends View {
    interface Listener { void onRegionSelected(); }

    private final Ui ui;
    private final Paint paint = new Paint(Paint.ANTI_ALIAS_FLAG);
    private final RectF selection = new RectF();
    private final Listener listener;
    private boolean dragging;
    private float downX;
    private float downY;

    GuideCardView(android.content.Context context, Ui ui, Listener listener) {
        super(context);
        this.ui = ui;
        this.listener = listener;
        setBackgroundColor(ui.paper());
        setContentDescription("离线 OCR 样例卡片，可拖动框选文字");
    }

    void autoSelect() {
        selection.set(getWidth() * .08f, getHeight() * .38f, getWidth() * .92f, getHeight() * .60f);
        invalidate();
        if (listener != null) listener.onRegionSelected();
    }

    @Override protected void onDraw(Canvas canvas) {
        super.onDraw(canvas);
        float w = getWidth(), h = getHeight();
        paint.setStyle(Paint.Style.FILL);
        paint.setColor(ui.surface());
        canvas.drawRoundRect(new RectF(10, 10, w - 10, h - 10), 18, 18, paint);
        paint.setColor(Ui.CORAL);
        canvas.drawRect(26, 30, 72, 36, paint);
        paint.setTypeface(android.graphics.Typeface.create("sans-serif", android.graphics.Typeface.BOLD));
        paint.setTextSize(Math.max(18, w * .055f));
        paint.setColor(ui.text());
        canvas.drawText("PolaClip 试读卡", 26, h * .25f, paint);
        paint.setTypeface(android.graphics.Typeface.create("sans-serif", android.graphics.Typeface.NORMAL));
        paint.setTextSize(Math.max(14, w * .04f));
        canvas.drawText("Verification code: 849201", 26, h * .48f, paint);
        canvas.drawText("Date: 2026-11-30  ·  polaclip.local", 26, h * .67f, paint);
        paint.setColor(ui.muted());
        paint.setTextSize(Math.max(12, w * .033f));
        canvas.drawText("拖动框选这一行，马上试试分词", 26, h * .84f, paint);
        if (!selection.isEmpty()) {
            paint.setStyle(Paint.Style.FILL);
            paint.setColor(Ui.withAlpha(Ui.COBALT, 35));
            canvas.drawRoundRect(selection, 8, 8, paint);
            paint.setStyle(Paint.Style.STROKE);
            paint.setStrokeWidth(3);
            paint.setColor(Ui.COBALT);
            canvas.drawRoundRect(selection, 8, 8, paint);
        }
    }

    @Override public boolean onTouchEvent(MotionEvent event) {
        switch (event.getActionMasked()) {
            case MotionEvent.ACTION_DOWN:
                dragging = true;
                downX = event.getX();
                downY = event.getY();
                selection.set(event.getX(), event.getY(), event.getX(), event.getY());
                invalidate();
                return true;
            case MotionEvent.ACTION_MOVE:
                if (dragging) {
                    selection.set(Math.min(downX, event.getX()), Math.min(downY, event.getY()),
                            Math.max(downX, event.getX()), Math.max(downY, event.getY()));
                    invalidate();
                }
                return true;
            case MotionEvent.ACTION_UP:
                if (dragging) {
                    dragging = false;
                    if (selection.width() > 20 && selection.height() > 12 && listener != null) listener.onRegionSelected();
                }
                return true;
            case MotionEvent.ACTION_CANCEL:
                dragging = false;
                return true;
            default:
                return true;
        }
    }
}
