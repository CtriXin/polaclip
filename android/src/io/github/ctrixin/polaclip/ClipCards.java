package io.github.ctrixin.polaclip;

import android.animation.ValueAnimator;
import android.graphics.Bitmap;
import android.graphics.BitmapFactory;
import android.graphics.Color;
import android.graphics.ColorMatrix;
import android.graphics.ColorMatrixColorFilter;
import android.graphics.Paint;
import android.graphics.Typeface;
import android.graphics.drawable.GradientDrawable;
import android.text.TextUtils;
import android.util.LruCache;
import android.view.Gravity;
import android.view.MotionEvent;
import android.view.View;
import android.widget.FrameLayout;
import android.widget.ImageView;
import android.widget.LinearLayout;
import android.widget.TextView;
import java.io.File;
import java.util.HashSet;
import java.util.List;
import java.util.Set;

/** Builds the Polaroid history card (feed + quick overlay). */
final class ClipCards {
    private ClipCards() {}

    interface Callbacks {
        void onOpen(ClipItem item, PinboardStore.Pin pin, PolaroidCard card);
        void onQuickCopy(ClipItem item, PolaroidCard card);
    }

    private static final Set<String> developed = new HashSet<>();
    private static final LruCache<String, Bitmap> thumbs = new LruCache<>(12);

    static View build(final Ui ui, final ClipItem it, final PinboardStore.Pin pin, List<PinboardStore.Group> tags,
                      final boolean compact, final int index, final Callbacks cb) {
        final android.content.Context ctx = ui.ctx;
        final PolaroidCard card = new PolaroidCard(ctx, ui.dark);
        final float tilt = compact ? 0f : (index % 2 == 0 ? -1.2f : 1.2f);   // gentle ±1.2° charm
        card.setRotation(tilt);

        LinearLayout inner = new LinearLayout(ctx);
        inner.setOrientation(LinearLayout.VERTICAL);
        inner.setPadding(ui.dp(12), ui.dp(14), ui.dp(12), ui.dp(10));

        // ---- meta row: platform dot · device · time · size · quick-copy
        LinearLayout meta = new LinearLayout(ctx);
        meta.setOrientation(LinearLayout.HORIZONTAL);
        meta.setGravity(Gravity.CENTER_VERTICAL);
        View dot = ui.dotView(Ui.platformColor(it.platform), 9);
        ((LinearLayout.LayoutParams) dot.getLayoutParams()).rightMargin = ui.dp(7);
        meta.addView(dot);
        TextView who = ui.label(it.device.isEmpty() ? "未知设备" : it.device, 13, ui.text(), true);
        who.setSingleLine(true);
        who.setEllipsize(TextUtils.TruncateAt.END);
        meta.addView(who, new LinearLayout.LayoutParams(0, -2, 1f));
        TextView when = ui.label(ClipFormat.relativeTime(System.currentTimeMillis(), it.timeMs)
                + (it.isSecret() ? "" : " · " + ClipFormat.sizeLabel(it)), 11.5f, ui.muted(), false);
        when.setSingleLine(true);
        LinearLayout.LayoutParams wlp = new LinearLayout.LayoutParams(-2, -2);
        wlp.leftMargin = ui.dp(8);
        meta.addView(when, wlp);
        if (!compact) {
            TextView copy = new TextView(ctx);
            copy.setText("📋");
            copy.setTextSize(15);
            copy.setGravity(Gravity.CENTER);
            copy.setContentDescription("快速复制");
            copy.setBackground(ui.round(ui.chipBg(), 14, ui.border(), 1));
            LinearLayout.LayoutParams clp = new LinearLayout.LayoutParams(ui.dp(34), ui.dp(30));
            clp.leftMargin = ui.dp(8);
            meta.addView(copy, clp);
            copy.setOnClickListener(v -> cb.onQuickCopy(it, card));
        }
        inner.addView(meta);

        // ---- pin title
        if (pin != null && !pin.title.isEmpty()) {
            TextView t = ui.label("📌 " + pin.title, 13, ui.text(), true);
            t.setSingleLine(true);
            t.setEllipsize(TextUtils.TruncateAt.END);
            t.setPadding(0, ui.dp(8), 0, 0);
            inner.addView(t);
        }

        // ---- body
        // a picture needs an explicit height (its children are match_parent); everything else wraps its text
        LinearLayout.LayoutParams blp = new LinearLayout.LayoutParams(-1, it.isImage() ? ui.dp(compact ? 90 : 130) : -2);
        blp.topMargin = ui.dp(8);
        inner.addView(buildBody(ui, it, compact), blp);

        // ---- group tags
        if (tags != null && !tags.isEmpty() && !compact) {
            LinearLayout row = new LinearLayout(ctx);
            row.setOrientation(LinearLayout.HORIZONTAL);
            row.setPadding(0, ui.dp(8), 0, 0);
            for (PinboardStore.Group g : tags) {
                TextView tag = ui.label("● " + g.name, 11, g.color, true);
                tag.setPadding(ui.dp(8), ui.dp(2), ui.dp(8), ui.dp(2));
                tag.setBackground(ui.round((0x22 << 24) | (g.color & 0xFFFFFF), 9, 0, 0));
                LinearLayout.LayoutParams tlp = new LinearLayout.LayoutParams(-2, -2);
                tlp.rightMargin = ui.dp(6);
                row.addView(tag, tlp);
            }
            inner.addView(row);
        }
        card.addView(inner, 0, new FrameLayout.LayoutParams(-1, -2));

        card.setOnClickListener(v -> cb.onOpen(it, pin, card));
        card.setOnTouchListener((v, ev) -> {
            int a = ev.getActionMasked();
            if (a == MotionEvent.ACTION_DOWN) {
                card.setPressedAccent(true);
                v.animate().rotation(0f).translationY(-ui.dp(3)).setDuration(110).start();
            } else if (a == MotionEvent.ACTION_UP || a == MotionEvent.ACTION_CANCEL) {
                card.setPressedAccent(false);
                v.animate().rotation(tilt).translationY(0f).setDuration(160).start();
            }
            return false;
        });
        playDevelopIfNew(ui, it, card);
        return card;
    }

    private static View buildBody(Ui ui, ClipItem it, boolean compact) {
        android.content.Context ctx = ui.ctx;
        if (it.isImage()) return imageBody(ui, it, compact);
        if (it.isSecret()) {
            FrameLayout back = new FrameLayout(ctx);
            back.setBackground(ui.round(ui.dark ? 0xFF1E2026 : 0xFFE9E3D6, 3, 0, 0));
            back.setPadding(ui.dp(8), ui.dp(8), ui.dp(8), ui.dp(8));
            TextView stampTv = ui.label("CONFIDENTIAL", 11.5f, Ui.DANGER, true);
            stampTv.setTypeface(Typeface.create(Typeface.MONOSPACE, Typeface.BOLD));
            stampTv.setLetterSpacing(0.14f);
            stampTv.setPadding(ui.dp(6), ui.dp(2), ui.dp(6), ui.dp(2));
            stampTv.setBackground(ui.round(0, 3, Ui.DANGER, 2));
            stampTv.setRotation(-5f);
            back.addView(stampTv, new FrameLayout.LayoutParams(-2, -2, Gravity.TOP | Gravity.START));
            TextView mask = ui.label(maskOf(it.text), 14, ui.text(), false);
            mask.setTypeface(Typeface.MONOSPACE);
            mask.setSingleLine(true);
            FrameLayout.LayoutParams mlp = new FrameLayout.LayoutParams(-1, -2, Gravity.BOTTOM);
            mlp.topMargin = ui.dp(34);
            back.addView(mask, mlp);
            back.setMinimumHeight(ui.dp(74));
            return back;
        }
        if (it.isLink()) {
            LinearLayout box = new LinearLayout(ctx);
            box.setOrientation(LinearLayout.VERTICAL);
            box.setPadding(ui.dp(10), ui.dp(10), ui.dp(10), ui.dp(10));
            GradientDrawable g = new GradientDrawable(GradientDrawable.Orientation.TL_BR,
                    new int[]{(0x18 << 24) | 0x2F6FEB, (0x06 << 24) | 0x2F6FEB});
            g.setCornerRadius(ui.dp(3));
            box.setBackground(g);
            String host = ClipFormat.host(it.text);
            TextView domain = ui.label("🔗 " + (host.isEmpty() ? it.text.trim() : host), compact ? 15 : 17, ui.text(), true);
            domain.setSingleLine(true);
            domain.setEllipsize(TextUtils.TruncateAt.END);
            box.addView(domain);
            TextView full = ui.label(it.text.trim(), 11, ui.muted(), false);
            full.setMaxLines(2);
            full.setEllipsize(TextUtils.TruncateAt.END);
            full.setPadding(0, ui.dp(3), 0, 0);
            box.addView(full);
            return box;
        }
        RuledTextView t = new RuledTextView(ctx, ui.dark);
        t.setTypeface(Typeface.MONOSPACE);
        t.setTextSize(12.5f);
        t.setTextColor(ui.text());
        t.setLineSpacing(ui.dp(3), 1f);
        t.setMaxLines(compact ? 2 : 4);
        t.setEllipsize(TextUtils.TruncateAt.END);
        t.setText(it.text);
        t.setPadding(ui.dp(2), ui.dp(2), ui.dp(2), ui.dp(4));
        return t;
    }

    private static View imageBody(Ui ui, ClipItem it, boolean compact) {
        android.content.Context ctx = ui.ctx;
        FrameLayout photo = new FrameLayout(ctx);
        GradientDrawable g = new GradientDrawable(GradientDrawable.Orientation.TL_BR,
                ui.dark ? new int[]{0xFF3A3D46, 0xFF22252C} : new int[]{0xFFCFC7B6, 0xFFA89F8C});
        g.setCornerRadius(ui.dp(3));
        photo.setBackground(g);
        Bitmap bmp = null;
        File f = SyncEngine.get().cachedImageFile(ctx, it);
        if (f != null) bmp = thumb(f, 640);
        if (bmp != null) {
            ImageView iv = new ImageView(ctx);
            iv.setImageBitmap(bmp);
            iv.setScaleType(ImageView.ScaleType.CENTER_CROP);
            photo.addView(iv, new FrameLayout.LayoutParams(-1, -1));
        } else {
            TextView t = ui.label("📷\n" + it.text, 12.5f, ui.dark ? 0xFFD8D1C2 : 0xFF4A4439, false);
            t.setGravity(Gravity.CENTER);
            photo.addView(t, new FrameLayout.LayoutParams(-1, -1, Gravity.CENTER));
        }
        return photo;
    }

    static String maskOf(String s) {
        int n = Math.min(14, Math.max(6, s.length()));
        StringBuilder sb = new StringBuilder();
        for (int i = 0; i < n; i++) sb.append('•');
        return sb.toString();
    }

    /** Down-sampled decode (never the full-resolution bitmap), cached by path + mtime. */
    static Bitmap thumb(File f, int maxPx) {
        if (f == null || !f.isFile()) return null;
        String key = f.getPath() + "@" + f.lastModified() + "@" + maxPx;
        Bitmap b = thumbs.get(key);
        if (b != null) return b;
        b = decodeScaled(f, maxPx);
        if (b != null) thumbs.put(key, b);
        return b;
    }

    static Bitmap decodeScaled(File f, int maxPx) {
        try {
            BitmapFactory.Options o = new BitmapFactory.Options();
            o.inJustDecodeBounds = true;
            BitmapFactory.decodeFile(f.getPath(), o);
            int big = Math.max(o.outWidth, o.outHeight);
            if (big <= 0) return null;
            int sample = 1;
            while (big / (sample * 2) >= maxPx) sample *= 2;
            BitmapFactory.Options d = new BitmapFactory.Options();
            d.inSampleSize = sample;
            return BitmapFactory.decodeFile(f.getPath(), d);
        } catch (Throwable t) {
            return null;
        }
    }

    /** "吐片显影": a freshly arrived print starts as a grey-brown negative and develops to color in ~1.2s. */
    private static void playDevelopIfNew(Ui ui, ClipItem it, final View card) {
        String key = it.key() + "@" + it.timeMs;
        if (!developed.add(key)) return;
        if (System.currentTimeMillis() - it.timeMs > 2500) return;
        final Paint p = new Paint();
        final ColorMatrix cm = new ColorMatrix();
        card.setLayerType(View.LAYER_TYPE_HARDWARE, p);
        card.setTranslationY(-ui.dp(26));
        card.setAlpha(0f);
        card.animate().translationY(0f).alpha(1f).setDuration(220).start();
        ValueAnimator va = ValueAnimator.ofFloat(0f, 1f);
        va.setDuration(1200);
        va.addUpdateListener(a -> {
            float s = (float) a.getAnimatedValue();
            cm.setSaturation(s);
            float k = 1f - s;
            ColorMatrix tint = new ColorMatrix(new float[]{
                    1f, 0, 0, 0, 14 * k,
                    0, 1f, 0, 0, 6 * k,
                    0, 0, 1f - 0.18f * k, 0, -10 * k,
                    0, 0, 0, 1f, 0});
            cm.postConcat(tint);
            p.setColorFilter(new ColorMatrixColorFilter(cm));
            card.setLayerPaint(p);
        });
        va.addListener(new android.animation.AnimatorListenerAdapter() {
            @Override public void onAnimationEnd(android.animation.Animator animation) {
                card.setLayerType(View.LAYER_TYPE_NONE, null);
            }
        });
        va.start();
    }
}
