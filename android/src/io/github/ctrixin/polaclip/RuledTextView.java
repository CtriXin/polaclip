package io.github.ctrixin.polaclip;

import android.content.Context;
import android.graphics.Canvas;
import android.graphics.Color;
import android.graphics.Paint;
import android.graphics.Rect;
import android.widget.TextView;

/**
 * Warm archival index-card ruled paper (mirrors macOS Polaroid text cards):
 * draws delicate warm-sepia horizontal lines across both populated and trailing blank lines.
 */
public final class RuledTextView extends TextView {
    private final Paint line = new Paint(Paint.ANTI_ALIAS_FLAG);
    private final Rect r = new Rect();
    private final float dp;

    public RuledTextView(Context ctx, boolean dark) {
        super(ctx);
        dp = ctx.getResources().getDisplayMetrics().density;
        line.setColor(dark ? Color.parseColor("#323746") : Color.parseColor("#ECE2D4"));
        line.setStrokeWidth(Math.max(1f, dp * 0.85f));
    }

    @Override
    protected void onDraw(Canvas canvas) {
        int padL = getPaddingLeft();
        int padR = getWidth() - getPaddingRight();
        int lineHeight = getLineHeight();
        int n = getLineCount();
        int lastY = getPaddingTop();
        if (n > 0) {
            for (int i = 0; i < n; i++) {
                int base = getLineBounds(i, r);
                float y = base + 3.5f * dp;
                canvas.drawLine(padL, y, padR, y, line);
                lastY = (int) y;
            }
        }
        // Continue subtle ruled lines down through the remaining paper viewport height
        if (lineHeight > 0) {
            int maxY = getHeight() - getPaddingBottom() - Math.round(2 * dp);
            int y = lastY + lineHeight;
            while (y < maxY) {
                canvas.drawLine(padL, y, padR, y, line);
                y += lineHeight;
            }
        }
        super.onDraw(canvas);
    }
}
