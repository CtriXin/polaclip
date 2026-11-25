package io.github.ctrixin.polaclip;

import android.content.Context;
import android.graphics.Canvas;
import android.graphics.Color;
import android.graphics.Paint;
import android.graphics.Rect;
import android.widget.TextView;

/** Text on index-card ruled lines (the Polaroid text card). */
public final class RuledTextView extends TextView {
    private final Paint line = new Paint();
    private final Rect r = new Rect();

    public RuledTextView(Context ctx, boolean dark) {
        super(ctx);
        line.setColor(dark ? Color.parseColor("#3F4B63") : Color.parseColor("#B8C6DE"));
        line.setStrokeWidth(Math.max(1f, getResources().getDisplayMetrics().density * 0.8f));
    }

    @Override
    protected void onDraw(Canvas canvas) {
        int n = getLineCount();
        for (int i = 0; i < n; i++) {
            int base = getLineBounds(i, r);
            canvas.drawLine(r.left, base + 3, r.right, base + 3, line);
        }
        super.onDraw(canvas);
    }
}
