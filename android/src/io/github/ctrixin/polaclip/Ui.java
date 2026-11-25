package io.github.ctrixin.polaclip;

import android.content.Context;
import android.content.res.Configuration;
import android.graphics.Color;
import android.graphics.Typeface;
import android.graphics.drawable.GradientDrawable;
import android.view.Gravity;
import android.view.View;
import android.widget.Button;
import android.widget.LinearLayout;
import android.widget.TextView;
import java.util.Locale;

/** Palette + small view builders shared by every PolaClip screen (programmatic UI, zero-AndroidX build). */
final class Ui {
    final Context ctx;
    final boolean dark;
    final float density;

    static final int GREEN = Color.parseColor("#2EA043");
    static final int VERMILION = Color.parseColor("#D8412F");
    static final int AMBER = Color.parseColor("#E8A33D");
    static final int BLUE = Color.parseColor("#2F6FEB");
    static final int DANGER = Color.parseColor("#C0392B");

    Ui(Context ctx) {
        this.ctx = ctx;
        int night = ctx.getResources().getConfiguration().uiMode & Configuration.UI_MODE_NIGHT_MASK;
        this.dark = night == Configuration.UI_MODE_NIGHT_YES;
        this.density = ctx.getResources().getDisplayMetrics().density;
    }

    int dp(float v) { return Math.round(v * density); }

    int bg() { return dark ? Color.parseColor("#1B1D23") : Color.parseColor("#E8E2D6"); }
    /** Polaroid paper: #F7F4EE warm archival (light) / #272A32 charcoal (dark). */
    int paper() { return dark ? Color.parseColor("#272A32") : Color.parseColor("#F7F4EE"); }
    int paperEdge() { return dark ? Color.parseColor("#363A44") : Color.parseColor("#E4DDCF"); }
    int border() { return dark ? Color.parseColor("#3A3E49") : Color.parseColor("#DDD5C4"); }
    int text() { return dark ? Color.parseColor("#ECE8DF") : Color.parseColor("#2A2723"); }
    int muted() { return dark ? Color.parseColor("#9DA1AD") : Color.parseColor("#7A7365"); }
    int chipBg() { return dark ? Color.parseColor("#2F333D") : Color.parseColor("#EFEAE0"); }
    int sheet() { return dark ? Color.parseColor("#22252C") : Color.parseColor("#FBF9F4"); }

    static int platformColor(String platform) {
        String p = platform == null ? "" : platform.toLowerCase(Locale.ROOT);
        if (p.contains("mac") || p.contains("darwin")) return Color.parseColor("#B8BEC6");
        if (p.contains("win")) return Color.parseColor("#22B8B0");
        if (p.contains("ios") || p.contains("iphone") || p.contains("ipad")) return Color.parseColor("#F2F2F7");
        return Color.parseColor("#8B5CF6");
    }

    static String platformGlyph(String platform, String name) {
        String p = platform == null ? "" : platform.toLowerCase(Locale.ROOT);
        String n = name == null ? "" : name.toLowerCase(Locale.ROOT);
        if (p.contains("mac") || p.contains("darwin")) return "💻";
        if (p.contains("win")) return "🖥";
        if (p.contains("ios") || p.contains("iphone") || p.contains("ipad")) return "📱";
        if (n.contains("fold")) return "📖";
        return "📱";
    }

    static String platformName(String platform) {
        String p = platform == null ? "" : platform.toLowerCase(Locale.ROOT);
        if (p.contains("mac") || p.contains("darwin")) return "macOS";
        if (p.contains("win")) return "Windows";
        if (p.contains("ios") || p.contains("iphone") || p.contains("ipad")) return "iOS";
        if (p.contains("android")) return "Android";
        return p.isEmpty() ? "" : p;
    }

    static int darken(int c) {
        float[] hsv = new float[3];
        Color.colorToHSV(c, hsv);
        hsv[2] = Math.min(hsv[2], 0.62f);
        return Color.HSVToColor(hsv);
    }

    GradientDrawable round(int fill, float radiusDp, int stroke, float strokeDp) {
        GradientDrawable gd = new GradientDrawable();
        gd.setColor(fill);
        gd.setCornerRadius(dp(radiusDp));
        if (stroke != 0 && strokeDp > 0) gd.setStroke(Math.max(1, dp(strokeDp)), stroke);
        return gd;
    }

    GradientDrawable dot(int color) {
        GradientDrawable gd = new GradientDrawable();
        gd.setShape(GradientDrawable.OVAL);
        gd.setColor(color);
        if (color == Color.parseColor("#F2F2F7")) gd.setStroke(Math.max(1, dp(1)), border());
        return gd;
    }

    View dotView(int color, float sizeDp) {
        View v = new View(ctx);
        v.setBackground(dot(color));
        LinearLayout.LayoutParams lp = new LinearLayout.LayoutParams(dp(sizeDp), dp(sizeDp));
        lp.gravity = Gravity.CENTER_VERTICAL;
        v.setLayoutParams(lp);
        return v;
    }

    TextView label(String text, float sp, int color, boolean bold) {
        TextView t = new TextView(ctx);
        t.setText(text);
        t.setTextSize(sp);
        t.setTextColor(color);
        if (bold) t.setTypeface(null, Typeface.BOLD);
        return t;
    }

    /** kind: 0 = secondary, 1 = primary (blue), 2 = vermilion, 3 = danger outline. */
    Button button(String text, int kind) {
        Button b = new Button(ctx);
        b.setText(text);
        b.setAllCaps(false);
        b.setTextSize(13.5f);
        b.setTypeface(null, kind == 0 ? Typeface.NORMAL : Typeface.BOLD);
        b.setMinHeight(0);
        b.setMinimumHeight(dp(40));
        b.setMinWidth(0);
        b.setMinimumWidth(0);
        b.setPadding(dp(12), dp(8), dp(12), dp(8));
        b.setStateListAnimator(null);
        style(b, kind);
        return b;
    }

    void style(Button b, int kind) {
        int fill, fg, stroke = 0;
        switch (kind) {
            case 1: fill = BLUE; fg = Color.WHITE; break;
            case 2: fill = VERMILION; fg = Color.WHITE; break;
            case 3: fill = dark ? Color.parseColor("#3A2724") : Color.parseColor("#FBE9E6"); fg = DANGER; stroke = DANGER; break;
            default: fill = chipBg(); fg = text(); stroke = border(); break;
        }
        b.setTextColor(fg);
        b.setBackground(round(fill, 10, stroke, 1));
    }

    LinearLayout panel() {
        LinearLayout card = new LinearLayout(ctx);
        card.setOrientation(LinearLayout.VERTICAL);
        card.setPadding(dp(14), dp(14), dp(14), dp(14));
        card.setBackground(round(paper(), 12, border(), 1));
        LinearLayout.LayoutParams lp = new LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT);
        lp.bottomMargin = dp(12);
        card.setLayoutParams(lp);
        return card;
    }

    LinearLayout.LayoutParams fullWidth(int topDp) {
        LinearLayout.LayoutParams lp = new LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT);
        lp.topMargin = dp(topDp);
        return lp;
    }

    /** A rounded chip (tabs, device ports). */
    TextView chip(String text, boolean selected, int accent) {
        TextView c = new TextView(ctx);
        c.setText(text);
        c.setTextSize(13.5f);
        c.setSingleLine(true);
        c.setGravity(Gravity.CENTER);
        c.setPadding(dp(14), dp(8), dp(14), dp(8));
        c.setTextColor(selected ? Color.WHITE : text());
        c.setTypeface(null, selected ? Typeface.BOLD : Typeface.NORMAL);
        c.setBackground(round(selected ? accent : chipBg(), 18, selected ? accent : border(), 1));
        LinearLayout.LayoutParams lp = new LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.WRAP_CONTENT, LinearLayout.LayoutParams.WRAP_CONTENT);
        lp.rightMargin = dp(8);
        c.setLayoutParams(lp);
        return c;
    }
}
