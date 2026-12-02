package io.github.ctrixin.polaclip;

import android.content.Context;
import android.graphics.Color;
import android.graphics.Typeface;
import android.graphics.drawable.GradientDrawable;
import android.os.Build;
import android.view.Gravity;
import android.view.View;
import android.widget.FrameLayout;
import android.widget.TextView;

/**
 * Tactile Polaroid print card shell — 1:1 aligned with iOS PolaroidFeedView:
 * warm pure-white (#FDFCF8) / warm darkroom (#242421) frame, 16dp continuous corners,
 * ultra-delicate 8% ink hairline (coral highlight when pinned), wide diffuse Polaroid drop shadow,
 * and animated "COPIED" ink stamp feedback.
 */
public final class PolaroidCard extends FrameLayout {
    private static final int CORAL = 0xFFFF5A36;

    private final float dp;
    private final TextView stamp;

    public PolaroidCard(Context ctx, boolean dark) {
        this(ctx, dark, false, null);
    }

    public PolaroidCard(Context ctx, boolean dark, boolean pinned) {
        this(ctx, dark, pinned, null);
    }

    public PolaroidCard(Context ctx, boolean dark, boolean pinned, String paperStyle) {
        super(ctx);
        dp = ctx.getResources().getDisplayMetrics().density;

        GradientDrawable frame = buildFrameDrawable(dark, pinned, paperStyle);
        setBackground(frame);

        boolean darkPaper = SyncPrefs.PHOTO_PAPER_DARKROOM_FILM.equals(paperStyle);
        setElevation(5.5f * dp);
        if (Build.VERSION.SDK_INT >= 28) {
            int shadow = (dark || darkPaper) ? Color.parseColor("#66000000") : Color.parseColor("#22191816");
            setOutlineAmbientShadowColor(shadow);
            setOutlineSpotShadowColor(shadow);
        }

        stamp = new TextView(ctx);
        stamp.setText("已复制");
        stamp.setTextSize(13f);
        stamp.setTypeface(Typeface.create("sans-serif", Typeface.BOLD));
        stamp.setLetterSpacing(0.08f);
        stamp.setTextColor(Color.WHITE);
        stamp.setPadding(Math.round(14 * dp), Math.round(6 * dp), Math.round(14 * dp), Math.round(6 * dp));
        GradientDrawable pill = new GradientDrawable();
        pill.setColor(CORAL);
        pill.setCornerRadius(20 * dp);
        stamp.setBackground(pill);
        stamp.setElevation(8 * dp);
        stamp.setAlpha(0f);
        stamp.setVisibility(View.GONE);
        addView(stamp, new LayoutParams(LayoutParams.WRAP_CONTENT, LayoutParams.WRAP_CONTENT, Gravity.CENTER));
    }

    private GradientDrawable buildFrameDrawable(boolean dark, boolean pinned, String paperStyle) {
        if (paperStyle == null) {
            GradientDrawable frame = new GradientDrawable();
            frame.setColor(dark ? Color.parseColor("#242421") : Color.parseColor("#FDFCF8"));
            frame.setCornerRadius(16 * dp);
            int stroke = pinned
                    ? Color.parseColor("#59FF5A36")
                    : (dark ? Color.parseColor("#1EF7F4EE") : Color.parseColor("#14191816"));
            frame.setStroke(Math.max(1, Math.round((pinned ? 1.3f : 1f) * dp)), stroke);
            return frame;
        }
        String norm = SyncPrefs.normalizePhotoPaperStyle(paperStyle);
        GradientDrawable frame;
        int stroke;
        float radiusDp = SyncPrefs.PHOTO_PAPER_LEICA_WHITE.equals(norm) ? 10f : 12f;
        if (SyncPrefs.PHOTO_PAPER_DARKROOM_FILM.equals(norm)) {
            frame = new GradientDrawable(GradientDrawable.Orientation.TOP_BOTTOM,
                    new int[]{Color.parseColor("#202125"), Color.parseColor("#151618")});
            stroke = pinned ? Color.parseColor("#73FF5A36") : Color.parseColor("#2EFFFFFF");
        } else if (SyncPrefs.PHOTO_PAPER_VINTAGE_POLAROID.equals(norm)) {
            frame = new GradientDrawable(GradientDrawable.Orientation.TOP_BOTTOM,
                    new int[]{Color.parseColor("#FBF8F1"), Color.parseColor("#F1EDE4")});
            stroke = pinned ? Color.parseColor("#66FF5A36")
                    : (dark ? Color.parseColor("#38FFFFFF") : Color.parseColor("#1F191816"));
        } else if (SyncPrefs.PHOTO_PAPER_PASTEL_DREAM.equals(norm)) {
            frame = new GradientDrawable(GradientDrawable.Orientation.TL_BR,
                    new int[]{Color.parseColor("#FCECF2"), Color.parseColor("#FCF7EB"), Color.parseColor("#E6F3FD")});
            stroke = pinned ? Color.parseColor("#66FF5A36")
                    : (dark ? Color.parseColor("#38FFFFFF") : Color.parseColor("#1F191816"));
        } else {
            frame = new GradientDrawable(GradientDrawable.Orientation.TOP_BOTTOM,
                    new int[]{Color.parseColor("#FFFFFF"), Color.parseColor("#FCFCFB")});
            stroke = pinned ? Color.parseColor("#66FF5A36")
                    : (dark ? Color.parseColor("#42000000") : Color.parseColor("#1C191816"));
        }
        frame.setCornerRadius(radiusDp * dp);
        frame.setStroke(Math.max(1, Math.round((pinned ? 1.35f : 0.9f) * dp)), stroke);
        return frame;
    }

    /** Subtle press scale cue. */
    public void setPressedAccent(boolean on) {
        animate().scaleX(on ? 0.985f : 1f).scaleY(on ? 0.985f : 1f).setDuration(on ? 85 : 140).start();
    }

    /** Crisp coral "已复制" feedback badge. */
    public void flashCopied() {
        stamp.animate().cancel();
        stamp.setVisibility(View.VISIBLE);
        stamp.setScaleX(0.85f);
        stamp.setScaleY(0.85f);
        stamp.setAlpha(0f);
        stamp.bringToFront();
        stamp.animate().alpha(1f).scaleX(1f).scaleY(1f).setDuration(120).withEndAction(() ->
                stamp.animate().alpha(0f).setStartDelay(780).setDuration(240)
                        .withEndAction(() -> stamp.setVisibility(View.GONE)).start()).start();
    }
}
