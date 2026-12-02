package io.github.ctrixin.polaclip;

import android.app.Activity;
import android.content.Context;
import android.content.res.ColorStateList;
import android.content.res.Configuration;
import android.graphics.Canvas;
import android.graphics.Color;
import android.graphics.DashPathEffect;
import android.graphics.LinearGradient;
import android.graphics.Paint;
import android.graphics.Path;
import android.graphics.PorterDuff;
import android.graphics.RectF;
import android.graphics.Shader;
import android.graphics.Typeface;
import android.graphics.drawable.GradientDrawable;
import java.nio.charset.StandardCharsets;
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

    // ------------------------------------------------------------------ 4 Gallery Photo Paper Styles

    static boolean isDarkPaper(String style) {
        return SyncPrefs.PHOTO_PAPER_DARKROOM_FILM.equals(SyncPrefs.normalizePhotoPaperStyle(style));
    }

    static String photoPaperTitle(String style) {
        String s = SyncPrefs.normalizePhotoPaperStyle(style);
        if (SyncPrefs.PHOTO_PAPER_DARKROOM_FILM.equals(s)) return "暗房胶片黑";
        if (SyncPrefs.PHOTO_PAPER_VINTAGE_POLAROID.equals(s)) return "复古拍立得";
        if (SyncPrefs.PHOTO_PAPER_PASTEL_DREAM.equals(s)) return "柔彩相纸";
        return "徕卡画廊白";
    }

    static String photoPaperSubtitle(String style) {
        String s = SyncPrefs.normalizePhotoPaperStyle(style);
        if (SyncPrefs.PHOTO_PAPER_DARKROOM_FILM.equals(s)) return "哑光炭黑 · 胶片微孔";
        if (SyncPrefs.PHOTO_PAPER_VINTAGE_POLAROID.equals(s)) return "暖象牙纸 · 经典留白";
        if (SyncPrefs.PHOTO_PAPER_PASTEL_DREAM.equals(s)) return "轻透淡虹 · 彩边相纸";
        return "纯白装裱 · 红标竖线";
    }

    static int paperPrimaryInk(String style) {
        return isDarkPaper(style) ? Color.parseColor("#F0EDE6") : Color.parseColor("#1C1C1E");
    }

    static int paperMutedInk(String style) {
        String s = SyncPrefs.normalizePhotoPaperStyle(style);
        if (SyncPrefs.PHOTO_PAPER_DARKROOM_FILM.equals(s)) return Color.parseColor("#ADA89E");
        if (SyncPrefs.PHOTO_PAPER_VINTAGE_POLAROID.equals(s)) return Color.parseColor("#7D7366");
        return Color.parseColor("#75757D");
    }

    static int paperSpecInk(String style) {
        return isDarkPaper(style) ? Color.parseColor("#DEB86B") : withAlpha(Color.parseColor("#1C1C1E"), 214);
    }

    static int paperDivider(String style) {
        String s = SyncPrefs.normalizePhotoPaperStyle(style);
        if (SyncPrefs.PHOTO_PAPER_DARKROOM_FILM.equals(s)) return Color.parseColor("#29FFFFFF");
        if (SyncPrefs.PHOTO_PAPER_VINTAGE_POLAROID.equals(s)) return Color.parseColor("#52877D6E");
        if (SyncPrefs.PHOTO_PAPER_PASTEL_DREAM.equals(s)) return Color.parseColor("#336B758F");
        return Color.parseColor("#1F000000");
    }

    static int paperSleeveTint(String style) {
        String s = SyncPrefs.normalizePhotoPaperStyle(style);
        if (SyncPrefs.PHOTO_PAPER_DARKROOM_FILM.equals(s)) return Color.parseColor("#0DFFFFFF");
        if (SyncPrefs.PHOTO_PAPER_VINTAGE_POLAROID.equals(s)) return Color.parseColor("#FFF4EFE6");
        if (SyncPrefs.PHOTO_PAPER_PASTEL_DREAM.equals(s)) return Color.parseColor("#8CFFFFFF");
        return Color.parseColor("#FFF8F8F7");
    }

    static int paperBarcodeInk(String style) {
        String s = SyncPrefs.normalizePhotoPaperStyle(style);
        if (SyncPrefs.PHOTO_PAPER_DARKROOM_FILM.equals(s)) return Color.parseColor("#94DEB86B");
        if (SyncPrefs.PHOTO_PAPER_VINTAGE_POLAROID.equals(s)) return Color.parseColor("#57574A3D");
        if (SyncPrefs.PHOTO_PAPER_PASTEL_DREAM.equals(s)) return Color.parseColor("#473D455C");
        return Color.parseColor("#42000000");
    }

    /** Ultra-restrained 35mm darkroom sprocket perforations along the top edge of darkroomFilm cards. */
    View filmSprocketRow(int count) {
        LinearLayout row = new LinearLayout(ctx);
        row.setOrientation(LinearLayout.HORIZONTAL);
        row.setGravity(Gravity.CENTER_VERTICAL);
        int fill = Color.parseColor("#29FFFFFF");
        for (int i = 0; i < count; i++) {
            View hole = new View(ctx);
            hole.setBackground(round(fill, 1f, 0, 0));
            row.addView(hole, new LinearLayout.LayoutParams(dp(9f), dp(4.5f)));
            if (i < count - 1) {
                row.addView(new View(ctx), new LinearLayout.LayoutParams(0, 1, 1f));
            }
        }
        return row;
    }

    /** Delicate single-pixel dashed tear hairline for photo-sleeve text cards. */
    View dashedHairline(final int color) {
        View line = new View(ctx) {
            private final Paint paint = new Paint(Paint.ANTI_ALIAS_FLAG);
            {
                paint.setStyle(Paint.Style.STROKE);
                paint.setColor(color);
                paint.setStrokeWidth(Math.max(1f, density * 0.8f));
                paint.setPathEffect(new DashPathEffect(new float[]{density * 3.2f, density * 2.6f}, 0f));
            }
            @Override
            protected void onDraw(Canvas canvas) {
                float y = getHeight() * 0.5f;
                canvas.drawLine(0f, y, getWidth(), y, paint);
            }
        };
        line.setLayerType(View.LAYER_TYPE_SOFTWARE, null);
        line.setLayoutParams(new LinearLayout.LayoutParams(-1, Math.max(2, dp(1.5f))));
        return line;
    }

    /** Minimalist deterministic vector micro-barcode for photo-sleeve text cards. */
    View microBarcodeView(String seed, final int color, final int barCount, final float heightDp) {
        final float[] widths = new float[barCount];
        long h = 1469598103934665603L;
        byte[] bytes = (seed == null ? "polaclip" : seed).getBytes(StandardCharsets.UTF_8);
        for (byte b : bytes) {
            h ^= (b & 0xFFL);
            h *= 1099511628211L;
        }
        float totalDp = 0f;
        for (int i = 0; i < barCount; i++) {
            float w;
            if (i == 0 || i == barCount - 1) {
                w = 1.6f;
            } else {
                h ^= (h >>> 12);
                h ^= (h << 25);
                h ^= (h >>> 27);
                long v = ((h * 2685821657736338717L) >>> 60) & 3L;
                if (v == 0L) w = 0.8f;
                else if (v == 1L) w = 1.4f;
                else if (v == 2L) w = 2.1f;
                else w = 1.0f;
            }
            widths[i] = w;
            totalDp += w + (i < barCount - 1 ? 1.4f : 0f);
        }
        final int wPx = Math.max(dp(24), dp(totalDp));
        final int hPx = Math.max(dp(8), dp(heightDp));
        View v = new View(ctx) {
            private final Paint paint = new Paint(Paint.ANTI_ALIAS_FLAG);
            private final RectF rect = new RectF();
            {
                paint.setStyle(Paint.Style.FILL);
                paint.setColor(color);
            }
            @Override
            protected void onDraw(Canvas canvas) {
                float x = 0f;
                float hFull = getHeight();
                float gap = 1.4f * density;
                float rad = 0.4f * density;
                for (int i = 0; i < widths.length; i++) {
                    float bw = widths[i] * density;
                    float bh = (i % 5 == 0) ? hFull : (hFull * 0.82f);
                    float top = (hFull - bh) * 0.5f;
                    rect.set(x, top, x + bw, top + bh);
                    canvas.drawRoundRect(rect, rad, rad, paint);
                    x += bw + gap;
                }
            }
        };
        v.setLayoutParams(new LinearLayout.LayoutParams(wPx, hPx));
        return v;
    }

    /** Miniature framed gallery photo print for the Settings 4-in-1 visual picker. */
    View photoPaperMiniPreview(final String styleRaw) {
        final String style = SyncPrefs.normalizePhotoPaperStyle(styleRaw);
        final boolean darkPaper = isDarkPaper(style);
        View v = new View(ctx) {
            private final Paint fill = new Paint(Paint.ANTI_ALIAS_FLAG);
            private final Paint stroke = new Paint(Paint.ANTI_ALIAS_FLAG);
            private final RectF r = new RectF();
            private final Path cliff = new Path();
            {
                stroke.setStyle(Paint.Style.STROKE);
            }
            @Override
            protected void onDraw(Canvas c) {
                float w = getWidth();
                float h = getHeight();
                if (w <= 0 || h <= 0) return;

                // Display mat backdrop
                fill.setShader(null);
                fill.setColor(dark ? Color.parseColor("#24252A") : Color.parseColor("#EAEBF0"));
                r.set(0, 0, w, h);
                c.drawRoundRect(r, 9 * density, 9 * density, fill);

                // Miniature framed print centered inside mat
                float pw = Math.min(w - 16 * density, 66 * density);
                float ph = Math.min(h - 10 * density, 60 * density);
                float px = (w - pw) * 0.5f;
                float py = (h - ph) * 0.5f;

                // Soft shadow under print
                fill.setShader(null);
                fill.setColor(dark ? Color.parseColor("#55000000") : Color.parseColor("#24000000"));
                r.set(px + 0.5f * density, py + 1.8f * density, px + pw + 0.5f * density, py + ph + 1.8f * density);
                c.drawRoundRect(r, 2.5f * density, 2.5f * density, fill);

                // Paper gradient fill
                if (SyncPrefs.PHOTO_PAPER_DARKROOM_FILM.equals(style)) {
                    fill.setShader(new LinearGradient(px, py, px, py + ph,
                            Color.parseColor("#242529"), Color.parseColor("#141518"), Shader.TileMode.CLAMP));
                } else if (SyncPrefs.PHOTO_PAPER_VINTAGE_POLAROID.equals(style)) {
                    fill.setShader(new LinearGradient(px, py, px, py + ph,
                            Color.parseColor("#FBF8F1"), Color.parseColor("#F1EDE4"), Shader.TileMode.CLAMP));
                } else if (SyncPrefs.PHOTO_PAPER_PASTEL_DREAM.equals(style)) {
                    fill.setShader(new LinearGradient(px, py, px + pw, py + ph,
                            new int[]{Color.parseColor("#FCECF2"), Color.parseColor("#FCF7EB"), Color.parseColor("#E6F3FD")},
                            null, Shader.TileMode.CLAMP));
                } else {
                    fill.setShader(null);
                    fill.setColor(Color.WHITE);
                }
                r.set(px, py, px + pw, py + ph);
                c.drawRoundRect(r, 2.2f * density, 2.2f * density, fill);
                fill.setShader(null);

                // Top 35mm sprocket holes for darkroomFilm
                if (darkPaper) {
                    fill.setColor(Color.parseColor("#33FFFFFF"));
                    int holes = 8;
                    float margin = 4 * density;
                    float span = pw - margin * 2;
                    float hw = 3.5f * density;
                    float step = (span - hw) / Math.max(1, holes - 1);
                    for (int i = 0; i < holes; i++) {
                        float hx = px + margin + i * step;
                        r.set(hx, py + 1.8f * density, hx + hw, py + 3.6f * density);
                        c.drawRoundRect(r, 0.5f * density, 0.5f * density, fill);
                    }
                }

                // Miniature scenic seascape aperture
                float aw = pw - 8 * density;
                float ah = ph * 0.64f;
                float ax = px + 4 * density;
                float ay = py + (darkPaper ? 5.2f : 3.8f) * density;
                fill.setShader(new LinearGradient(ax, ay, ax, ay + ah,
                        new int[]{Color.parseColor("#B8CADE"), Color.parseColor("#7399B5"), Color.parseColor("#2B4F69")},
                        null, Shader.TileMode.CLAMP));
                c.drawRect(ax, ay, ax + aw, ay + ah, fill);
                fill.setShader(null);

                // Cliff silhouette + surf line
                cliff.reset();
                cliff.moveTo(ax, ay + ah * 0.78f);
                cliff.lineTo(ax + aw * 0.34f, ay + ah * 0.64f);
                cliff.lineTo(ax + aw * 0.58f, ay + ah * 0.74f);
                cliff.lineTo(ax + aw * 0.58f, ay + ah);
                cliff.lineTo(ax, ay + ah);
                cliff.close();
                fill.setColor(Color.parseColor("#A6384757"));
                c.drawPath(cliff, fill);
                fill.setColor(Color.parseColor("#8CFFFFFF"));
                c.drawRect(ax, ay + ah - 6 * density, ax + aw, ay + ah - 4.8f * density, fill);

                // Aperture subtle hairline
                stroke.setColor(darkPaper ? Color.parseColor("#20FFFFFF") : Color.parseColor("#16000000"));
                stroke.setStrokeWidth(Math.max(1f, 0.5f * density));
                c.drawRect(ax, ay, ax + aw, ay + ah, stroke);

                // Miniature chin: title bars | red dot + divider + spec bars
                float cy = ay + ah + (py + ph - (ay + ah)) * 0.5f;
                fill.setColor(darkPaper ? Color.parseColor("#D9FFFFFF") : Color.parseColor("#B8000000"));
                r.set(ax, cy - 2.2f * density, ax + 15 * density, cy - 0.4f * density);
                c.drawRoundRect(r, 0.5f * density, 0.5f * density, fill);
                fill.setColor(darkPaper ? Color.parseColor("#59FFFFFF") : Color.parseColor("#47000000"));
                r.set(ax, cy + 0.8f * density, ax + 10 * density, cy + 2.0f * density);
                c.drawRoundRect(r, 0.5f * density, 0.5f * density, fill);

                float rightX = ax + aw;
                // Spec bars on right
                fill.setColor(darkPaper ? Color.parseColor("#DEB86B") : Color.parseColor("#9E000000"));
                r.set(rightX - 12 * density, cy - 2.0f * density, rightX, cy - 0.5f * density);
                c.drawRoundRect(r, 0.5f * density, 0.5f * density, fill);
                fill.setColor(darkPaper ? Color.parseColor("#4DFFFFFF") : Color.parseColor("#42000000"));
                r.set(rightX - 12 * density, cy + 0.8f * density, rightX - 3 * density, cy + 2.0f * density);
                c.drawRoundRect(r, 0.5f * density, 0.5f * density, fill);

                // Vertical divider
                float divX = rightX - 14.5f * density;
                fill.setColor(darkPaper ? Color.parseColor("#38FFFFFF") : Color.parseColor("#2E000000"));
                c.drawRect(divX, cy - 3.2f * density, divX + 0.6f * density, cy + 3.2f * density, fill);

                // Vermilion Leica-style red dot
                fill.setColor(CORAL);
                c.drawCircle(divX - 4.2f * density, cy, 2.4f * density, fill);

                // Outer print hairline
                stroke.setColor(darkPaper ? Color.parseColor("#2EFFFFFF") : Color.parseColor("#1F000000"));
                stroke.setStrokeWidth(Math.max(1f, 0.6f * density));
                r.set(px, py, px + pw, py + ph);
                c.drawRoundRect(r, 2.2f * density, 2.2f * density, stroke);
            }
        };
        v.setLayoutParams(new LinearLayout.LayoutParams(-1, dp(72)));
        return v;
    }
}
