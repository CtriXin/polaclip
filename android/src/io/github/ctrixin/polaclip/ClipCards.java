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
import android.view.ViewOutlineProvider;
import android.widget.FrameLayout;
import android.widget.ImageView;
import android.widget.LinearLayout;
import android.widget.TextView;
import java.io.File;
import java.util.HashSet;
import java.util.List;
import java.util.Set;

/**
 * Tactile Polaroid Print Card — 1:1 aligned with iOS PolaroidFeedView:
 * - Top warm archival photo well with vertical FilmPerforations sprocket dots on the left edge
 * - Monospace crisp text / cobalt domain capsule links / coral CONFIDENTIAL secret card / rounded image
 * - Bottom Polaroid chin: platform icon + bold device + soft type badge | tri-color stripe + thumbtack pin + expand detail
 */
final class ClipCards {
    private ClipCards() {}

    interface Callbacks {
        void onOpen(ClipItem item, PinboardStore.Pin pin, PolaroidCard card);
        void onQuickCopy(ClipItem item, PolaroidCard card);
        default void onTogglePin(ClipItem item, PinboardStore.Pin pin) {}
    }

    private static final Set<String> developed = new HashSet<>();
    private static final LruCache<String, Bitmap> thumbs = new LruCache<>(16);

    static View build(final Ui ui, final ClipItem it, final PinboardStore.Pin pin, List<PinboardStore.Group> tags,
                      final boolean compact, final int index, final Callbacks cb) {
        final android.content.Context ctx = ui.ctx;
        final boolean isPinned = pin != null || (tags != null && !tags.isEmpty());
        final PolaroidCard card = new PolaroidCard(ctx, ui.dark, isPinned);
        final int pColor = Ui.platformColor(it.platform);

        LinearLayout inner = new LinearLayout(ctx);
        inner.setOrientation(LinearLayout.VERTICAL);

        // ---- 1. Top photo print well (padded 10dp inside the white Polaroid frame)
        LinearLayout well = new LinearLayout(ctx);
        well.setOrientation(LinearLayout.HORIZONTAL);
        well.setGravity(Gravity.TOP);
        well.setPadding(ui.dp(13), ui.dp(13), ui.dp(13), ui.dp(13));
        well.setBackground(ui.round(ui.paper(), 11, 0, 0));
        well.setClickable(true);
        well.setFocusable(true);

        // Tactile Polaroid film sprocket dots along left edge
        int dotColor = it.isSecret() ? Ui.CORAL : (it.isLink() ? Ui.COBALT : pColor);
        View sprockets = ui.filmPerforations(dotColor, it.isImage() ? 6 : 4);
        LinearLayout.LayoutParams slp = new LinearLayout.LayoutParams(-2, -2);
        slp.topMargin = ui.dp(4);
        slp.rightMargin = ui.dp(11);
        well.addView(sprockets, slp);

        LinearLayout bodyCol = new LinearLayout(ctx);
        bodyCol.setOrientation(LinearLayout.VERTICAL);
        if (pin != null && !pin.title.isEmpty()) {
            TextView pt = ui.label(pin.title, 12.5f, Ui.CORAL, true);
            pt.setSingleLine(true);
            pt.setEllipsize(TextUtils.TruncateAt.END);
            pt.setPadding(0, 0, 0, ui.dp(5));
            bodyCol.addView(pt);
        }
        bodyCol.addView(buildWellContent(ui, it, compact), new LinearLayout.LayoutParams(-1, -2));
        well.addView(bodyCol, new LinearLayout.LayoutParams(0, -2, 1f));

        well.setOnClickListener(v -> {
            if (it.isSecret() || compact) cb.onOpen(it, pin, card);
            else cb.onQuickCopy(it, card);
        });
        well.setOnTouchListener((v, ev) -> {
            int a = ev.getActionMasked();
            if (a == MotionEvent.ACTION_DOWN) card.setPressedAccent(true);
            else if (a == MotionEvent.ACTION_UP || a == MotionEvent.ACTION_CANCEL) card.setPressedAccent(false);
            return false;
        });

        LinearLayout.LayoutParams wlp = new LinearLayout.LayoutParams(-1, -2);
        wlp.setMargins(ui.dp(10), ui.dp(10), ui.dp(10), 0);
        inner.addView(well, wlp);

        // ---- 2. Classic Polaroid bottom chin
        LinearLayout chin = new LinearLayout(ctx);
        chin.setOrientation(LinearLayout.HORIZONTAL);
        chin.setGravity(Gravity.CENTER_VERTICAL);
        chin.setPadding(ui.dp(14), ui.dp(11), ui.dp(11), ui.dp(11));

        ImageView devIc = ui.icon(Ui.platformIconRes(it.platform), 14, pColor);
        ((LinearLayout.LayoutParams) devIc.getLayoutParams()).rightMargin = ui.dp(6);
        chin.addView(devIc);

        TextView who = ui.label(it.device.isEmpty() ? "本机" : it.device, 12.5f, ui.text(), true);
        who.setSingleLine(true);
        who.setEllipsize(TextUtils.TruncateAt.END);
        LinearLayout.LayoutParams whoLp = new LinearLayout.LayoutParams(-2, -2);
        whoLp.rightMargin = ui.dp(7);
        chin.addView(who, whoLp);

        // Soft type badge (文本 / 链接 / 机密 / 图片)
        chin.addView(typeBadge(ui, it));

        // Flexible spacer
        chin.addView(new View(ctx), new LinearLayout.LayoutParams(0, 1, 1f));

        // Iconic single #FF5A36 Polaroid Vermilion dash
        View dash = ui.vermilionDash(18, 2.8f);
        LinearLayout.LayoutParams stLp = (LinearLayout.LayoutParams) dash.getLayoutParams();
        stLp.rightMargin = ui.dp(compact ? 4 : 8);
        chin.addView(dash);

        if (!compact) {
            // Tactile pin toggle button
            LinearLayout pinBtn = ui.iconBtn(R.drawable.ic_thumbtack, 28, 13.5f,
                    isPinned ? Ui.CORAL : ui.muted(),
                    isPinned ? Ui.withAlpha(Ui.CORAL, 30) : Color.TRANSPARENT,
                    0, isPinned ? "取消收藏" : "收藏");
            pinBtn.setOnClickListener(v -> cb.onTogglePin(it, pin));
            ((LinearLayout.LayoutParams) pinBtn.getLayoutParams()).rightMargin = ui.dp(2);
            chin.addView(pinBtn);

            // Diagonal expand detail button
            LinearLayout expBtn = ui.iconBtn(R.drawable.ic_expand, 28, 13.5f,
                    ui.muted(), Color.TRANSPARENT, 0, "查看详情");
            expBtn.setOnClickListener(v -> cb.onOpen(it, pin, card));
            chin.addView(expBtn);
        }

        inner.addView(chin);
        card.addView(inner, 0, new FrameLayout.LayoutParams(-1, -2));

        playDevelopIfNew(ui, it, card);
        return card;
    }

    private static View typeBadge(Ui ui, ClipItem it) {
        String label;
        int color;
        if (it.isSecret()) { label = "机密"; color = Ui.CORAL; }
        else if (it.isImage()) { label = "图片"; color = Ui.EMERALD; }
        else if (it.isLink()) { label = "链接"; color = Ui.COBALT; }
        else { label = "文本"; color = ui.muted(); }

        TextView tv = ui.label(label, 10f, color, true);
        tv.setSingleLine(true);
        tv.setPadding(ui.dp(7), ui.dp(2.5f), ui.dp(7), ui.dp(2.5f));
        tv.setBackground(ui.round(Ui.withAlpha(color, 26), 10, 0, 0));
        return tv;
    }

    private static View buildWellContent(Ui ui, ClipItem it, boolean compact) {
        android.content.Context ctx = ui.ctx;
        if (it.isImage()) return imageBody(ui, it, compact);

        if (it.isSecret()) {
            LinearLayout row = new LinearLayout(ctx);
            row.setOrientation(LinearLayout.HORIZONTAL);
            row.setGravity(Gravity.CENTER_VERTICAL);
            row.setPadding(0, ui.dp(4), 0, ui.dp(4));

            LinearLayout lockBox = ui.iconBtn(R.drawable.ic_lock, 38, 18, Ui.CORAL,
                    Ui.withAlpha(Ui.CORAL, 34), 0, "");
            lockBox.setBackground(ui.round(Ui.withAlpha(Ui.CORAL, 34), 10, 0, 0));
            lockBox.setClickable(false);
            ((LinearLayout.LayoutParams) lockBox.getLayoutParams()).rightMargin = ui.dp(12);
            row.addView(lockBox);

            LinearLayout col = new LinearLayout(ctx);
            col.setOrientation(LinearLayout.VERTICAL);
            TextView mask = ui.label(SecretDetector.FULL_MASK, 12.5f, Ui.CORAL, true);
            mask.setTypeface(Typeface.create(Typeface.MONOSPACE, Typeface.BOLD));
            mask.setLetterSpacing(0.10f);
            mask.setSingleLine(true);
            col.addView(mask);

            TextView hint = ui.label("机密内容已隐藏 · 点按查看 3 秒", 11f, ui.muted(), false);
            hint.setPadding(0, ui.dp(3), 0, 0);
            col.addView(hint);
            row.addView(col, new LinearLayout.LayoutParams(0, -2, 1f));
            return row;
        }

        if (it.isLink()) {
            LinearLayout box = new LinearLayout(ctx);
            box.setOrientation(LinearLayout.VERTICAL);

            LinearLayout hostPill = new LinearLayout(ctx);
            hostPill.setOrientation(LinearLayout.HORIZONTAL);
            hostPill.setGravity(Gravity.CENTER_VERTICAL);
            hostPill.setPadding(ui.dp(8), ui.dp(3.5f), ui.dp(9), ui.dp(3.5f));
            hostPill.setBackground(ui.round(Ui.withAlpha(Ui.COBALT, 26), 12, 0, 0));
            ImageView linkIc = ui.icon(R.drawable.ic_link, 12, Ui.COBALT);
            ((LinearLayout.LayoutParams) linkIc.getLayoutParams()).rightMargin = ui.dp(5);
            hostPill.addView(linkIc);
            String host = ClipFormat.host(it.text);
            TextView domain = ui.label(host.isEmpty() ? "网页链接" : host, 11.5f, Ui.COBALT, true);
            domain.setSingleLine(true);
            domain.setEllipsize(TextUtils.TruncateAt.END);
            hostPill.addView(domain);
            box.addView(hostPill, new LinearLayout.LayoutParams(-2, -2));

            TextView full = ui.label(it.text.trim(), 13f, ui.text(), false);
            full.setTypeface(Typeface.MONOSPACE);
            full.setMaxLines(compact ? 2 : 3);
            full.setEllipsize(TextUtils.TruncateAt.END);
            full.setLineSpacing(ui.dp(3), 1f);
            full.setPadding(0, ui.dp(7), 0, 0);
            box.addView(full);
            return box;
        }

        // Crisp monospace archival print text (matching iOS PolaroidFeedView!)
        TextView t = ui.label(it.text, compact ? 13f : 14f, ui.text(), false);
        t.setTypeface(Typeface.MONOSPACE);
        t.setLineSpacing(ui.dp(4), 1f);
        t.setMaxLines(compact ? 3 : 5);
        t.setEllipsize(TextUtils.TruncateAt.END);
        return t;
    }

    private static View imageBody(Ui ui, ClipItem it, boolean compact) {
        android.content.Context ctx = ui.ctx;
        FrameLayout photo = new FrameLayout(ctx);
        photo.setBackground(ui.round(ui.dark ? 0xFF282724 : 0xFFEAE4D8, 9, 0, 0));
        photo.setOutlineProvider(ViewOutlineProvider.BACKGROUND);
        photo.setClipToOutline(true);
        photo.setLayoutParams(new LinearLayout.LayoutParams(-1, ui.dp(compact ? 92 : 148)));

        Bitmap bmp = null;
        File f = SyncEngine.get().cachedImageFile(ctx, it);
        if (f != null) bmp = thumb(f, 640);
        if (bmp != null) {
            ImageView iv = new ImageView(ctx);
            iv.setImageBitmap(bmp);
            iv.setScaleType(ImageView.ScaleType.CENTER_CROP);
            photo.addView(iv, new FrameLayout.LayoutParams(-1, -1));
        } else {
            LinearLayout ph = new LinearLayout(ctx);
            ph.setOrientation(LinearLayout.VERTICAL);
            ph.setGravity(Gravity.CENTER);
            ph.addView(ui.icon(R.drawable.ic_camera, 22, ui.muted()));
            TextView t = ui.label(it.text, 11.5f, ui.muted(), false);
            t.setPadding(0, ui.dp(5), 0, 0);
            t.setGravity(Gravity.CENTER);
            ph.addView(t);
            photo.addView(ph, new FrameLayout.LayoutParams(-1, -1, Gravity.CENTER));
        }
        return photo;
    }

    static String maskOf(String ignored) {
        return SecretDetector.DOTS;
    }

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

    /** "吐片显影": a freshly arrived print develops smoothly in ~1.0s. */
    private static void playDevelopIfNew(Ui ui, ClipItem it, final View card) {
        String key = it.key() + "@" + it.timeMs;
        if (!developed.add(key)) return;
        if (System.currentTimeMillis() - it.timeMs > 2500) return;
        final Paint p = new Paint();
        final ColorMatrix cm = new ColorMatrix();
        card.setLayerType(View.LAYER_TYPE_HARDWARE, p);
        card.setTranslationY(-ui.dp(18));
        card.setAlpha(0f);
        card.animate().translationY(0f).alpha(1f).setDuration(220).start();
        ValueAnimator va = ValueAnimator.ofFloat(0f, 1f);
        va.setDuration(1050);
        va.addUpdateListener(a -> {
            float s = (float) a.getAnimatedValue();
            cm.setSaturation(s);
            float k = 1f - s;
            ColorMatrix tint = new ColorMatrix(new float[]{
                    1f, 0, 0, 0, 10 * k,
                    0, 1f, 0, 0, 5 * k,
                    0, 0, 1f - 0.14f * k, 0, -8 * k,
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
