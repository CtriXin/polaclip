package io.github.ctrixin.polaclip;

import android.content.Context;
import android.graphics.Canvas;
import android.graphics.Color;
import android.graphics.Paint;
import android.graphics.RectF;
import android.graphics.Typeface;
import android.graphics.drawable.GradientDrawable;
import android.view.Gravity;
import android.view.View;
import android.widget.FrameLayout;
import android.widget.TextView;

/**
 * One Polaroid "photo print": warm archival paper (#F7F4EE) / charcoal in dark mode,
 * a color-coded film-sprocket strip on the left edge, and a "✓ COPIED" ink stamp overlay.
 */
public final class PolaroidCard extends FrameLayout {
    public static final int STRIP_W_DP = 15;

    private final Paint stripPaint = new Paint(Paint.ANTI_ALIAS_FLAG);
    private final Paint holePaint = new Paint(Paint.ANTI_ALIAS_FLAG);
    private final Paint edgePaint = new Paint(Paint.ANTI_ALIAS_FLAG);
    private final RectF rect = new RectF();
    private final float dp;
    private final int stripColor;
    private final boolean outlinedStrip;
    private final TextView stamp;

    public PolaroidCard(Context ctx, boolean dark, int stripColor, int tableColor) {
        super(ctx);
        dp = ctx.getResources().getDisplayMetrics().density;
        this.stripColor = stripColor;
        this.outlinedStrip = stripColor == Color.WHITE;
        setWillNotDraw(false);

        GradientDrawable paper = new GradientDrawable();
        paper.setColor(dark ? Color.parseColor("#2B2A28") : Color.parseColor("#F7F4EE"));
        paper.setCornerRadius(3 * dp);
        paper.setStroke(Math.max(1, (int) dp), dark ? Color.parseColor("#3A3835") : Color.parseColor("#E4DDCF"));
        setBackground(paper);
        setElevation(3 * dp);

        stripPaint.setColor(stripColor);
        stripPaint.setAlpha(dark ? 215 : 235);
        holePaint.setColor(tableColor);
        edgePaint.setStyle(Paint.Style.STROKE);
        edgePaint.setStrokeWidth(dp);
        edgePaint.setColor(Color.parseColor("#C9C2B4"));

        stamp = new TextView(ctx);
        stamp.setText("✓ COPIED");
        stamp.setTextSize(15);
        stamp.setTypeface(Typeface.create(Typeface.MONOSPACE, Typeface.BOLD));
        stamp.setLetterSpacing(0.12f);
        stamp.setTextColor(Color.parseColor("#C0392B"));
        stamp.setPadding((int) (10 * dp), (int) (4 * dp), (int) (10 * dp), (int) (4 * dp));
        GradientDrawable ring = new GradientDrawable();
        ring.setColor(dark ? Color.parseColor("#CC2B2A28") : Color.parseColor("#CCF7F4EE"));
        ring.setCornerRadius(4 * dp);
        ring.setStroke((int) (2 * dp), Color.parseColor("#C0392B"));
        stamp.setBackground(ring);
        stamp.setRotation(-9f);
        stamp.setAlpha(0f);
        stamp.setVisibility(View.GONE);
        addView(stamp, new LayoutParams(LayoutParams.WRAP_CONTENT, LayoutParams.WRAP_CONTENT, Gravity.CENTER));
    }

    /** Ink-stamp "✓ COPIED", fades out after ~900ms. */
    public void flashCopied() {
        stamp.animate().cancel();
        stamp.setVisibility(View.VISIBLE);
        stamp.setScaleX(1.5f);
        stamp.setScaleY(1.5f);
        stamp.setAlpha(0f);
        stamp.animate().alpha(1f).scaleX(1f).scaleY(1f).setDuration(120).withEndAction(() ->
                stamp.animate().alpha(0f).setStartDelay(800).setDuration(260)
                        .withEndAction(() -> stamp.setVisibility(View.GONE)).start()).start();
    }

    @Override
    protected void onDraw(Canvas c) {
        super.onDraw(c);
        float w = STRIP_W_DP * dp;
        float h = getHeight();
        // strip body (clipped corners are fine: 3dp radius is below the strip's visual weight)
        c.drawRect(0, 0, w, h, stripPaint);
        if (outlinedStrip) c.drawLine(w, 0, w, h, edgePaint);
        // sprocket holes, evenly spaced, in the table color so they read as punched through
        float hw = 6 * dp, hh = 8 * dp, pitch = 15 * dp;
        float x = (w - hw) / 2f;
        for (float y = 6 * dp; y + hh <= h - 4 * dp; y += pitch) {
            rect.set(x, y, x + hw, y + hh);
            c.drawRoundRect(rect, 1.6f * dp, 1.6f * dp, holePaint);
        }
    }
}
