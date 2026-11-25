package io.github.ctrixin.polaclip;

import android.app.Activity;
import android.content.Context;
import android.content.res.ColorStateList;
import android.content.res.Configuration;
import android.graphics.Color;
import android.graphics.PorterDuff;
import android.graphics.Typeface;
import android.graphics.drawable.GradientDrawable;
import android.os.Build;
import android.view.Gravity;
import android.view.View;
import android.view.Window;
import android.view.WindowInsetsController;
import android.view.WindowManager;
import android.widget.FrameLayout;
import android.widget.ImageView;
import android.widget.LinearLayout;
import android.widget.Switch;
import android.widget.TextView;
import java.util.Locale;

/**
 * PolaClip "拍立得暗袋" Design System — 1:1 aligned with iOS PolaTheme:
 * Warm Archival Paper (#F7F4EE) / Warm Darkroom (#181817), Pure Polaroid Card (#FDFCF8 / #242421),
 * Warm Ink (#191816 / #F7F4EE), Polaroid Coral (#FF5A36), ultra-delicate 8% ink hairlines, soft wide shadows.
 */
final class Ui {
    final Context ctx;
    final boolean dark;
    final float density;

    /** Unique brand primary color: Polaroid Coral / Vermilion (#FF5A36). */
    static final int VERMILION = Color.parseColor("#FF5A36");
    static final int CORAL = VERMILION;
    static final int OCHRE = Color.parseColor("#F5C233");
    static final int COBALT = Color.parseColor("#3373D9");
    static final int EMERALD = Color.parseColor("#29AD70");
    static final int VIOLET = Color.parseColor("#8C66D9");
    static final int DANGER = Color.parseColor("#DC2626");

    static final int VERMILION_SOFT_LIGHT = Color.parseColor("#FFF0EB");
    static final int VERMILION_SOFT_DARK = Color.parseColor("#38211C");

    Ui(Context ctx) {
        this.ctx = ctx;
        int night = ctx.getResources().getConfiguration().uiMode & Configuration.UI_MODE_NIGHT_MASK;
        this.dark = night == Configuration.UI_MODE_NIGHT_YES;
        this.density = ctx.getResources().getDisplayMetrics().density;
    }

    int dp(float v) { return Math.round(v * density); }

    /** Warm Polaroid archival paper canvas: #F7F4EE (light) / #181817 (dark). */
    int bg() { return dark ? Color.parseColor("#181817") : Color.parseColor("#F7F4EE"); }

    /** Floating Polaroid card surface: #FDFCF8 (light) / #242421 (dark). */
    int surface() { return dark ? Color.parseColor("#242421") : Color.parseColor("#FDFCF8"); }

    /** Inner photo print well inside a Polaroid card (soft archival tint). */
    int paper() { return dark ? Color.parseColor("#1C1C1A") : Color.parseColor("#F5F1E9"); }

    /** Inner photo viewport subtle edge. */
    int paperEdge() { return dark ? Color.parseColor("#2E2D29") : Color.parseColor("#EAE4D9"); }

    /** Ultra-delicate 8% ink hairline (never harsh grey Android wireframe borders). */
    int border() { return dark ? Color.parseColor("#1EF7F4EE") : Color.parseColor("#14191816"); }

    /** Rich warm ink: #191816 (light) / #F7F4EE (dark). */
    int text() { return dark ? Color.parseColor("#F7F4EE") : Color.parseColor("#191816"); }

    /** Warm secondary ink. */
    int muted() { return dark ? Color.parseColor("#A39E95") : Color.parseColor("#6E6A63"); }

    /** Subtle tertiary ink. */
    int faint() { return dark ? Color.parseColor("#757068") : Color.parseColor("#9B958C"); }

    /** Subtle inset fill inside white cards. */
    int subtleFill() { return dark ? Color.parseColor("#1D1D1A") : Color.parseColor("#F4F0E8"); }

    /** Modal / bottom sheet surface. */
    int sheet() { return dark ? Color.parseColor("#20201D") : Color.parseColor("#FDFCF8"); }

    int green() { return EMERALD; }

    int inkPill() { return dark ? Color.parseColor("#F7F4EE") : Color.parseColor("#191816"); }
    int inkPillText() { return dark ? Color.parseColor("#181817") : Color.parseColor("#FDFCF8"); }

    /** Blends status bar & navigation bar seamlessly into the warm archival paper canvas. */
    void applySystemBars(Activity act) {
        Window w = act.getWindow();
        if (w == null) return;
        View decor = w.getDecorView();
        if (decor == null) return;
        w.addFlags(WindowManager.LayoutParams.FLAG_DRAWS_SYSTEM_BAR_BACKGROUNDS);
        w.clearFlags(WindowManager.LayoutParams.FLAG_TRANSLUCENT_STATUS);
        w.setStatusBarColor(bg());
        w.setNavigationBarColor(bg());
        if (Build.VERSION.SDK_INT >= 30) {
            WindowInsetsController ctrl = w.getInsetsController();
            if (ctrl != null) {
                int mask = WindowInsetsController.APPEARANCE_LIGHT_STATUS_BARS
                        | WindowInsetsController.APPEARANCE_LIGHT_NAVIGATION_BARS;
                ctrl.setSystemBarsAppearance(dark ? 0 : mask, mask);
                return;
            }
        }
        int flags = decor.getSystemUiVisibility();
        int lightFlags = View.SYSTEM_UI_FLAG_LIGHT_STATUS_BAR | View.SYSTEM_UI_FLAG_LIGHT_NAVIGATION_BAR;
        if (dark) flags &= ~lightFlags;
        else flags |= lightFlags;
        decor.setSystemUiVisibility(flags);
    }

    /** Soft diffuse Polaroid shadow (avoids harsh muddy Android default shadows). */
    void softShadow(View v, float elevDp, int tintColor) {
        v.setElevation(dp(elevDp));
        if (Build.VERSION.SDK_INT >= 28) {
            v.setOutlineAmbientShadowColor(tintColor);
            v.setOutlineSpotShadowColor(tintColor);
        }
    }

    void softCardShadow(View v, float elevDp) {
        int shadow = dark ? Color.parseColor("#55000000") : Color.parseColor("#24191816");
        softShadow(v, elevDp, shadow);
    }

    static int withAlpha(int color, int alpha) {
        return (alpha << 24) | (color & 0x00FFFFFF);
    }

    static int platformColor(String platform) {
        String p = platform == null ? "" : platform.toLowerCase(Locale.ROOT);
        if (p.contains("mac") || p.contains("darwin")) return Color.parseColor("#7D7972");
        if (p.contains("win")) return COBALT;
        if (p.contains("ios") || p.contains("iphone") || p.contains("ipad")) return CORAL;
        if (p.contains("android")) return VIOLET;
        return Color.parseColor("#8A857D");
    }

    static int platformIconRes(String platform) {
        String p = platform == null ? "" : platform.toLowerCase(Locale.ROOT);
        if (p.contains("mac") || p.contains("darwin")) return R.drawable.ic_laptop;
        if (p.contains("win")) return R.drawable.ic_desktop;
        return R.drawable.ic_phone;
    }

    static String platformName(String platform) {
        String p = platform == null ? "" : platform.toLowerCase(Locale.ROOT);
        if (p.contains("mac") || p.contains("darwin")) return "macOS";
        if (p.contains("win")) return "Windows";
        if (p.contains("ios") || p.contains("iphone") || p.contains("ipad")) return "iOS";
        if (p.contains("android")) return "Android";
        return p.isEmpty() ? "" : p;
    }

    GradientDrawable round(int fill, float radiusDp, int stroke, float strokeDp) {
        GradientDrawable gd = new GradientDrawable();
        gd.setColor(fill);
        gd.setCornerRadius(dp(radiusDp));
        if (stroke != 0 && strokeDp > 0) gd.setStroke(Math.max(1, dp(strokeDp)), stroke);
        return gd;
    }

    GradientDrawable oval(int fill, int stroke, float strokeDp) {
        GradientDrawable gd = new GradientDrawable();
        gd.setShape(GradientDrawable.OVAL);
        gd.setColor(fill);
        if (stroke != 0 && strokeDp > 0) gd.setStroke(Math.max(1, dp(strokeDp)), stroke);
        return gd;
    }

    GradientDrawable dot(int color) {
        return oval(color, 0, 0);
    }

    View dotView(int color, float sizeDp) {
        View v = new View(ctx);
        v.setBackground(dot(color));
        LinearLayout.LayoutParams lp = new LinearLayout.LayoutParams(dp(sizeDp), dp(sizeDp));
        lp.gravity = Gravity.CENTER_VERTICAL;
        v.setLayoutParams(lp);
        return v;
    }

    ImageView icon(int resId, float sizeDp, int tint) {
        ImageView iv = new ImageView(ctx);
        iv.setImageResource(resId);
        iv.setScaleType(ImageView.ScaleType.FIT_CENTER);
        iv.setColorFilter(tint, PorterDuff.Mode.SRC_IN);
        LinearLayout.LayoutParams lp = new LinearLayout.LayoutParams(dp(sizeDp), dp(sizeDp));
        lp.gravity = Gravity.CENTER_VERTICAL;
        iv.setLayoutParams(lp);
        return iv;
    }

    /** Clean squircle vector icon button. */
    LinearLayout iconBtn(int resId, float boxDp, float iconDp, int tint, int fill, int stroke, String desc) {
        LinearLayout box = new LinearLayout(ctx);
        box.setGravity(Gravity.CENTER);
        box.setBackground(round(fill, boxDp / 2f, stroke, stroke == 0 ? 0 : 1));
        box.setContentDescription(desc);
        box.setClickable(true);
        box.setFocusable(true);
        box.addView(icon(resId, iconDp, tint));
        box.setLayoutParams(new LinearLayout.LayoutParams(dp(boxDp), dp(boxDp)));
        return box;
    }

    /**
     * Floating circular button with soft shadow and optional top-right live status dot (iOS header signature).
     * Tag holds {ImageView icon, View dot}.
     */
    FrameLayout floatingCircleBtn(int resId, float boxDp, float iconDp, int iconTint, int dotColor, String desc) {
        FrameLayout wrap = new FrameLayout(ctx);
        wrap.setClipChildren(false);
        wrap.setClipToPadding(false);
        wrap.setContentDescription(desc);
        wrap.setClickable(true);
        wrap.setFocusable(true);

        FrameLayout circle = new FrameLayout(ctx);
        circle.setBackground(oval(surface(), border(), 1));
        softCardShadow(circle, 5);
        ImageView iv = icon(resId, iconDp, iconTint);
        FrameLayout.LayoutParams ilp = new FrameLayout.LayoutParams(dp(iconDp), dp(iconDp), Gravity.CENTER);
        circle.addView(iv, ilp);
        wrap.addView(circle, new FrameLayout.LayoutParams(dp(boxDp), dp(boxDp), Gravity.CENTER));

        View badge = new View(ctx);
        badge.setBackground(oval(dotColor, bg(), 2));
        badge.setVisibility(dotColor == 0 ? View.GONE : View.VISIBLE);
        FrameLayout.LayoutParams blp = new FrameLayout.LayoutParams(dp(11), dp(11), Gravity.TOP | Gravity.END);
        // Nest the dot centered on the circle rim (45°) so it reads as part of the button, not detached
        int rimInset = Math.max(0, dp((boxDp + 4f) / 2f - boxDp * 0.3536f - 5.5f));
        blp.topMargin = rimInset;
        blp.rightMargin = rimInset;
        badge.setElevation(dp(6));
        wrap.addView(badge, blp);

        wrap.setTag(new Object[]{iv, badge});
        wrap.setLayoutParams(new LinearLayout.LayoutParams(dp(boxDp + 4), dp(boxDp + 4)));
        return wrap;
    }

    TextView label(String text, float sp, int color, boolean bold) {
        TextView t = new TextView(ctx);
        t.setText(text);
        t.setTextSize(sp);
        t.setTextColor(color);
        t.setTypeface(Typeface.create("sans-serif", bold ? Typeface.BOLD : Typeface.NORMAL));
        return t;
    }

    /**
     * Tactile full-rounded button matching iOS PolaTheme CTAs.
     * kind: 0 = pure white card + hairline, 1/2 = solid Polaroid Coral #FF5A36 with glow,
     *       3 = soft danger, 4 = soft coral tint.
     */
    LinearLayout actionButton(int iconRes, String text, int kind) {
        int fill, fg, stroke = 0;
        switch (kind) {
            case 1:
            case 2:
                fill = CORAL;
                fg = Color.WHITE;
                break;
            case 3:
                fill = dark ? Color.parseColor("#2E1919") : Color.parseColor("#FEF2F2");
                fg = DANGER;
                stroke = dark ? Color.parseColor("#5C2526") : Color.parseColor("#FECACA");
                break;
            case 4:
                fill = dark ? VERMILION_SOFT_DARK : VERMILION_SOFT_LIGHT;
                fg = CORAL;
                stroke = dark ? Color.parseColor("#592B20") : Color.parseColor("#FFD9CE");
                break;
            default:
                fill = surface();
                fg = text();
                stroke = border();
                break;
        }
        LinearLayout btn = new LinearLayout(ctx);
        btn.setOrientation(LinearLayout.HORIZONTAL);
        btn.setGravity(Gravity.CENTER);
        btn.setClickable(true);
        btn.setFocusable(true);
        btn.setMinimumHeight(dp(46));
        btn.setPadding(dp(16), dp(12), dp(16), dp(12));
        btn.setBackground(round(fill, 14, stroke, stroke == 0 ? 0 : 1));
        if (kind == 1 || kind == 2) {
            softShadow(btn, 5, Color.parseColor("#4D5A36".length() == 0 ? "#4DFF5A36" : "#4DFF5A36"));
        } else if (kind == 0) {
            softCardShadow(btn, 2);
        }
        if (iconRes != 0) {
            ImageView iv = icon(iconRes, 17, fg);
            ((LinearLayout.LayoutParams) iv.getLayoutParams()).rightMargin = dp(8);
            btn.addView(iv);
        }
        TextView tv = label(text, 14.5f, fg, true);
        tv.setSingleLine(true);
        btn.addView(tv);
        btn.setTag(tv);
        return btn;
    }

    static void setActionText(LinearLayout btn, String text) {
        if (btn != null && btn.getTag() instanceof TextView) {
            ((TextView) btn.getTag()).setText(text);
        }
    }

    /** Soft floating warm-white Polaroid section card (16dp radius, 8% hairline, soft elevation). */
    LinearLayout panel() {
        LinearLayout card = new LinearLayout(ctx);
        card.setOrientation(LinearLayout.VERTICAL);
        card.setPadding(dp(16), dp(16), dp(16), dp(16));
        card.setBackground(round(surface(), 16, border(), 1));
        softCardShadow(card, 3.5f);
        LinearLayout.LayoutParams lp = new LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT);
        lp.bottomMargin = dp(14);
        card.setLayoutParams(lp);
        return card;
    }

    LinearLayout.LayoutParams fullWidth(int topDp) {
        LinearLayout.LayoutParams lp = new LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT);
        lp.topMargin = dp(topDp);
        return lp;
    }

    /** Clean capsule filter chip with optional icon and translucent count badge (mirrors iOS filterShelf). */
    LinearLayout filterPill(int iconRes, String text, int count, boolean selected) {
        LinearLayout pill = new LinearLayout(ctx);
        pill.setOrientation(LinearLayout.HORIZONTAL);
        pill.setGravity(Gravity.CENTER_VERTICAL);
        pill.setClickable(true);
        pill.setFocusable(true);
        pill.setPadding(dp(13), dp(8), dp(13), dp(8));
        int bg = selected ? CORAL : surface();
        int fg = selected ? Color.WHITE : text();
        pill.setBackground(round(bg, 20, selected ? 0 : border(), selected ? 0 : 1));
        if (!selected) softCardShadow(pill, 1.5f);

        if (iconRes != 0) {
            ImageView iv = icon(iconRes, 13.5f, fg);
            ((LinearLayout.LayoutParams) iv.getLayoutParams()).rightMargin = dp(5);
            pill.addView(iv);
        }
        TextView tv = label(text, 13f, fg, true);
        tv.setSingleLine(true);
        pill.addView(tv);

        if (count > 0) {
            TextView badge = label(String.valueOf(count), 11f, fg, true);
            badge.setPadding(dp(6), dp(1), dp(6), dp(1));
            int badgeBg = selected ? Color.parseColor("#3DFFFFFF") : withAlpha(text(), 18);
            badge.setBackground(round(badgeBg, 10, 0, 0));
            LinearLayout.LayoutParams blp = new LinearLayout.LayoutParams(-2, -2);
            blp.leftMargin = dp(6);
            pill.addView(badge, blp);
        }

        LinearLayout.LayoutParams lp = new LinearLayout.LayoutParams(-2, -2);
        lp.rightMargin = dp(8);
        pill.setLayoutParams(lp);
        return pill;
    }

    /** Pill chip for QuickHistoryActivity compatibility. */
    LinearLayout pillChip(int iconRes, int dotColor, String text, boolean selected, int selectedBg, int selectedFg, int outlineColor) {
        LinearLayout pill = new LinearLayout(ctx);
        pill.setOrientation(LinearLayout.HORIZONTAL);
        pill.setGravity(Gravity.CENTER_VERTICAL);
        pill.setClickable(true);
        pill.setFocusable(true);
        pill.setPadding(dp(12), dp(7), dp(13), dp(7));
        int bg = selected ? selectedBg : surface();
        int fg = selected ? selectedFg : text();
        int stroke = outlineColor != 0 ? outlineColor : (selected ? 0 : border());
        float strokeW = outlineColor != 0 ? 1.5f : 1f;
        pill.setBackground(round(bg, 18, stroke, stroke == 0 ? 0 : strokeW));

        if (iconRes != 0) {
            int tint = selected ? selectedFg : (dotColor != 0 ? dotColor : muted());
            ImageView iv = icon(iconRes, 14, tint);
            ((LinearLayout.LayoutParams) iv.getLayoutParams()).rightMargin = dp(5);
            pill.addView(iv);
        } else if (dotColor != 0) {
            View d = dotView(selected ? selectedFg : dotColor, 7);
            ((LinearLayout.LayoutParams) d.getLayoutParams()).rightMargin = dp(6);
            pill.addView(d);
        }
        TextView tv = label(text, 13f, fg, selected);
        tv.setSingleLine(true);
        pill.addView(tv);

        LinearLayout.LayoutParams lp = new LinearLayout.LayoutParams(-2, -2);
        lp.rightMargin = dp(8);
        pill.setLayoutParams(lp);
        return pill;
    }

    /** Tints native Switch in Polaroid Coral. */
    void styleSwitch(Switch sw) {
        int[][] states = new int[][]{
                new int[]{android.R.attr.state_checked},
                new int[]{-android.R.attr.state_checked}
        };
        int thumbOff = dark ? Color.parseColor("#9A958C") : Color.parseColor("#FFFFFF");
        int trackOff = dark ? Color.parseColor("#353430") : Color.parseColor("#DBD5CA");
        int trackOn = dark ? Color.parseColor("#7A3122") : Color.parseColor("#FFB5A3");
        sw.setThumbTintList(new ColorStateList(states, new int[]{CORAL, thumbOff}));
        sw.setTrackTintList(new ColorStateList(states, new int[]{trackOn, trackOff}));
    }

    /** Iconic single Polaroid Vermilion (#FF5A36) capsule dash (new unified brand mark). */
    View vermilionDash(float widthDp, float heightDp) {
        View dash = new View(ctx);
        dash.setBackground(round(CORAL, heightDp / 2f, 0, 0));
        LinearLayout.LayoutParams lp = new LinearLayout.LayoutParams(dp(widthDp), Math.max(2, dp(heightDp)));
        lp.gravity = Gravity.CENTER_VERTICAL;
        dash.setLayoutParams(lp);
        return dash;
    }

    /** Tactile Polaroid film sprocket perforations along the left edge of a print well (matches iOS FilmPerforations). */
    View filmPerforations(int color, int count) {
        LinearLayout col = new LinearLayout(ctx);
        col.setOrientation(LinearLayout.VERTICAL);
        col.setGravity(Gravity.CENTER_HORIZONTAL);
        int fill = withAlpha(color, 166); // 65% opacity
        for (int i = 0; i < count; i++) {
            View dot = new View(ctx);
            dot.setBackground(round(fill, 1.5f, 0, 0));
            LinearLayout.LayoutParams lp = new LinearLayout.LayoutParams(dp(4.5f), dp(6.5f));
            if (i < count - 1) lp.bottomMargin = dp(5.5f);
            col.addView(dot, lp);
        }
        return col;
    }
}
