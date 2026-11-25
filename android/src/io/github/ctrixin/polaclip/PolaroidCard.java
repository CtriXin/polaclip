package io.github.ctrixin.polaclip;

import android.content.Context;
import android.graphics.Canvas;
import android.graphics.Color;
import android.graphics.Paint;
import android.graphics.Path;
import android.graphics.RectF;
import android.graphics.Typeface;
import android.graphics.drawable.GradientDrawable;
import android.view.Gravity;
import android.view.View;
import android.widget.FrameLayout;
import android.widget.TextView;

/**
 * One Polaroid "photo print": warm archival paper (#F7F4EE) / charcoal (#272A32 in dark mode),
 * the R2-01 micro-bar (2dp red · amber · blue) along the top edge, a vermilion folded-corner accent while pressed,
 * and a "✓ COPIED" ink stamp overlay.
 */
public final class PolaroidCard extends FrameLayout {
    private static final int RED = 0xFFD8412F, AMBER = 0xFFE8A33D, BLUE = 0xFF2F6FEB;

    private final Paint barPaint = new Paint(Paint.ANTI_ALIAS_FLAG);
    private final Paint cornerPaint = new Paint(Paint.ANTI_ALIAS_FLAG);
    private final Path corner = new Path();
    private final RectF rect = new RectF();
    private final float dp;
    private final TextView stamp;
    private boolean accent = false;

    public PolaroidCard(Context ctx, boolean dark) {
        super(ctx);
        dp = ctx.getResources().getDisplayMetrics().density;
        setWillNotDraw(false);

        GradientDrawable paper = new GradientDrawable();
        paper.setColor(dark ? Color.parseColor("#272A32") : Color.parseColor("#F7F4EE"));
        paper.setCornerRadius(4 * dp);
        paper.setStroke(Math.max(1, (int) dp), dark ? Color.parseColor("#363A44") : Color.parseColor("#E4DDCF"));
        setBackground(paper);
        setElevation(3 * dp);
        cornerPaint.setColor(RED);

        stamp = new TextView(ctx);
        stamp.setText("✓ COPIED");
        stamp.setTextSize(15);
        stamp.setTypeface(Typeface.create(Typeface.MONOSPACE, Typeface.BOLD));
        stamp.setLetterSpacing(0.12f);
        stamp.setTextColor(Color.parseColor("#C0392B"));
        stamp.setPadding((int) (10 * dp), (int) (4 * dp), (int) (10 * dp), (int) (4 * dp));
        GradientDrawable ring = new GradientDrawable();
        ring.setColor(dark ? Color.parseColor("#E6272A32") : Color.parseColor("#E6F7F4EE"));
        ring.setCornerRadius(4 * dp);
        ring.setStroke((int) (2 * dp), Color.parseColor("#C0392B"));
        stamp.setBackground(ring);
        stamp.setRotation(-9f);
        stamp.setAlpha(0f);
        stamp.setVisibility(View.GONE);
        addView(stamp, new LayoutParams(LayoutParams.WRAP_CONTENT, LayoutParams.WRAP_CONTENT, Gravity.CENTER));
    }

    /** Vermilion folded-corner accent, on while the card is pressed. */
    public void setPressedAccent(boolean on) {
        if (accent == on) return;
        accent = on;
        invalidate();
    }

    /** Ink-stamp "✓ COPIED", fades out after ~900ms. */
    public void flashCopied() {
        stamp.animate().cancel();
        stamp.setVisibility(View.VISIBLE);
        stamp.setScaleX(1.5f);
        stamp.setScaleY(1.5f);
        stamp.setAlpha(0f);
        stamp.bringToFront();
        stamp.animate().alpha(1f).scaleX(1f).scaleY(1f).setDuration(120).withEndAction(() ->
                stamp.animate().alpha(0f).setStartDelay(800).setDuration(260)
                        .withEndAction(() -> stamp.setVisibility(View.GONE)).start()).start();
    }

    @Override
    protected void onDraw(Canvas c) {
        super.onDraw(c);
        float w = getWidth();
        float bar = Math.max(2f, 2 * dp);
        float inset = 4 * dp;   // follow the rounded paper corners
        float seg = (w - 2 * inset) / 3f;
        int[] cols = {RED, AMBER, BLUE};
        for (int i = 0; i < 3; i++) {
            barPaint.setColor(cols[i]);
            rect.set(inset + seg * i, 0, inset + seg * (i + 1), bar);
            c.drawRect(rect, barPaint);
        }
        if (accent) {
            float s = 22 * dp;
            corner.reset();
            corner.moveTo(w - s, 0);
            corner.lineTo(w, 0);
            corner.lineTo(w, s);
            corner.close();
            cornerPaint.setAlpha(230);
            c.drawPath(corner, cornerPaint);
        }
    }
}
