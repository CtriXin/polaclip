package io.github.ctrixin.polaclip;

import android.animation.Animator;
import android.animation.AnimatorListenerAdapter;
import android.animation.ValueAnimator;
import android.content.Context;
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
import android.view.HapticFeedbackConstants;
import android.view.MotionEvent;
import android.view.VelocityTracker;
import android.view.View;
import android.view.ViewConfiguration;
import android.view.ViewOutlineProvider;
import android.view.ViewParent;
import android.view.animation.DecelerateInterpolator;
import android.view.animation.PathInterpolator;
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
        /** 一键复制 on a CONFIDENTIAL card (verification + concealed copy handled by the caller). */
        default void onSecretCopy(ClipItem item, PinboardStore.Pin pin, PolaroidCard card) {
            onOpen(item, pin, card);
        }
        default void onTogglePin(ClipItem item, PinboardStore.Pin pin) {}
        default void onDismiss(ClipItem item, PinboardStore.Pin pin) {}
    }

    private static final Set<String> developed = new HashSet<>();
    private static final LruCache<String, Bitmap> thumbs = new LruCache<>(16);

    static View build(final Ui ui, final ClipItem it, final PinboardStore.Pin pin, List<PinboardStore.Group> tags,
                      final boolean compact, final int index, final Callbacks cb) {
        final android.content.Context ctx = ui.ctx;
        final boolean isPinned = pin != null || (tags != null && !tags.isEmpty());
        // CONFIDENTIAL treatment: a detected secret (unless user marked "这不是密码") OR anything pinned into 密钥.
        boolean taggedSecret = false;
        if (tags != null) for (PinboardStore.Group g : tags) if (PinboardStore.GROUP_SECRET.equals(g.id)) taggedSecret = true;
        final boolean secretCard = SyncEngine.isEffectiveSecret(ctx, it) || (pin != null && pin.isSecretPin()) || taggedSecret;
        final String paperStyle = SyncPrefs.getPhotoPaperStyle(ctx);
        final boolean darkPaper = Ui.isDarkPaper(paperStyle);
        final PolaroidCard card = new PolaroidCard(ctx, ui.dark, isPinned, secretCard ? null : paperStyle);
        final int pColor = Ui.platformColor(it.platform);

        if (it.isImage() && !secretCard) {
            LinearLayout photoRoot = buildGalleryPhotoInner(ui, it, pin, compact, paperStyle, pColor, cb, card);
            card.addView(photoRoot, 0, new FrameLayout.LayoutParams(-1, -2));
            playDevelopIfNew(ui, it, card);
            return compact ? card : wrapWithSwipe(ui, card, it, pin, isPinned, false, cb);
        }

        if (!it.isImage() && !it.isLink() && !secretCard) {
            LinearLayout sleeveRoot = buildTextSleeveInner(ui, it, pin, compact, index, isPinned, paperStyle, pColor, cb, card);
            card.addView(sleeveRoot, 0, new FrameLayout.LayoutParams(-1, -2));
            playDevelopIfNew(ui, it, card);
            return compact ? card : wrapWithSwipe(ui, card, it, pin, isPinned, false, cb);
        }

        LinearLayout inner = new LinearLayout(ctx);
        inner.setOrientation(LinearLayout.VERTICAL);

        if (!secretCard && darkPaper) {
            View sprocketsTop = ui.filmSprocketRow(14);
            LinearLayout.LayoutParams stp = new LinearLayout.LayoutParams(-1, -2);
            stp.setMargins(ui.dp(12), ui.dp(7), ui.dp(12), 0);
            inner.addView(sprocketsTop, stp);
        }

        // ---- 1. Top photo print well (padded 10dp inside the frame)
        LinearLayout well = new LinearLayout(ctx);
        well.setOrientation(LinearLayout.HORIZONTAL);
        well.setGravity(Gravity.TOP);
        well.setPadding(ui.dp(13), ui.dp(13), ui.dp(13), ui.dp(13));
        well.setBackground(secretCard ? ui.round(0xFF1E1E20, 11, 0, 0) : ui.round(Ui.paperSleeveTint(paperStyle), 11, 0, 0));
        well.setClickable(true);
        well.setFocusable(true);

        // Tactile Polaroid film sprocket dots along left edge
        int dotColor = secretCard ? Ui.CORAL : (it.isLink() ? Ui.COBALT : pColor);
        View sprockets = ui.filmPerforations(dotColor, it.isImage() ? 6 : 4);
        LinearLayout.LayoutParams slp = new LinearLayout.LayoutParams(-2, -2);
        slp.topMargin = ui.dp(4);
        slp.rightMargin = ui.dp(11);
        well.addView(sprockets, slp);

        LinearLayout bodyCol = new LinearLayout(ctx);
        bodyCol.setOrientation(LinearLayout.VERTICAL);
        if (pin != null && !pin.title.isEmpty() && !secretCard) {
            TextView pt = ui.label(pin.title, 12.5f, Ui.CORAL, true);
            pt.setSingleLine(true);
            pt.setEllipsize(TextUtils.TruncateAt.END);
            pt.setPadding(0, 0, 0, ui.dp(5));
            bodyCol.addView(pt);
        }
        bodyCol.addView(buildWellContent(ui, it, pin, compact, paperStyle, cb, card), new LinearLayout.LayoutParams(-1, -2));
        well.addView(bodyCol, new LinearLayout.LayoutParams(0, -2, 1f));

        // Tap card = zoom into full detail sheet (1:1 unified with iOS PolaroidFeedView)
        well.setOnClickListener(v -> cb.onOpen(it, pin, card));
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

        int chinTextColor = secretCard ? ui.text() : Ui.paperPrimaryInk(paperStyle);
        int chinMutedColor = secretCard ? ui.muted() : Ui.paperMutedInk(paperStyle);

        ImageView devIc = ui.icon(Ui.platformIconRes(it.platform), 14, pColor);
        ((LinearLayout.LayoutParams) devIc.getLayoutParams()).rightMargin = ui.dp(6);
        chin.addView(devIc);

        TextView who = ui.label(it.device.isEmpty() ? "本机" : it.device, 12.5f, chinTextColor, true);
        who.setSingleLine(true);
        who.setEllipsize(TextUtils.TruncateAt.END);
        LinearLayout.LayoutParams whoLp = new LinearLayout.LayoutParams(-2, -2);
        whoLp.rightMargin = ui.dp(7);
        chin.addView(who, whoLp);

        // Soft type badge (文本 / 链接 / 机密 / 图片)
        chin.addView(typeBadge(ui, it, secretCard));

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
                    isPinned ? Ui.CORAL : chinMutedColor,
                    isPinned ? Ui.withAlpha(Ui.CORAL, 30) : Color.TRANSPARENT,
                    0, isPinned ? "取消收藏" : "收藏");
            pinBtn.setOnClickListener(v -> cb.onTogglePin(it, pin));
            ((LinearLayout.LayoutParams) pinBtn.getLayoutParams()).rightMargin = ui.dp(2);
            chin.addView(pinBtn);

            // 一键复制: direct concealed copy for CONFIDENTIAL cards, quick copy otherwise
            LinearLayout copyBtn = ui.iconBtn(R.drawable.ic_copy, 28, 13.5f,
                    secretCard ? Ui.CORAL : chinMutedColor,
                    secretCard ? Ui.withAlpha(Ui.CORAL, 30) : Color.TRANSPARENT,
                    0, secretCard ? "一键复制" : "复制");
            copyBtn.setOnClickListener(v -> {
                if (secretCard) cb.onSecretCopy(it, pin, card);
                else cb.onQuickCopy(it, card);
            });
            chin.addView(copyBtn);
        }

        inner.addView(chin);
        card.addView(inner, 0, new FrameLayout.LayoutParams(-1, -2));

        playDevelopIfNew(ui, it, card);
        return compact ? card : wrapWithSwipe(ui, card, it, pin, isPinned, secretCard, cb);
    }

    /** 1. IMAGE: Gallery photo print with 4 selectable photo paper styles, top darkroom sprockets, and Leica-inspired watermark chin. */
    private static LinearLayout buildGalleryPhotoInner(final Ui ui, final ClipItem it, final PinboardStore.Pin pin,
                                                       final boolean compact, final String paperStyle, final int pColor,
                                                       final Callbacks cb, final PolaroidCard card) {
        Context ctx = ui.ctx;
        boolean darkPaper = Ui.isDarkPaper(paperStyle);
        LinearLayout root = new LinearLayout(ctx);
        root.setOrientation(LinearLayout.VERTICAL);

        if (darkPaper) {
            View sprockets = ui.filmSprocketRow(14);
            LinearLayout.LayoutParams sp = new LinearLayout.LayoutParams(-1, -2);
            sp.setMargins(ui.dp(12), ui.dp(7), ui.dp(12), ui.dp(5));
            root.addView(sprockets, sp);
        }

        View photo = imageBody(ui, it, compact, paperStyle);
        photo.setClickable(true);
        photo.setFocusable(true);
        photo.setOnClickListener(v -> cb.onOpen(it, pin, card));
        photo.setOnTouchListener((v, ev) -> {
            int a = ev.getActionMasked();
            if (a == MotionEvent.ACTION_DOWN) card.setPressedAccent(true);
            else if (a == MotionEvent.ACTION_UP || a == MotionEvent.ACTION_CANCEL) card.setPressedAccent(false);
            return false;
        });
        LinearLayout.LayoutParams plp = new LinearLayout.LayoutParams(-1, ui.dp(compact ? 96 : 158));
        plp.setMargins(ui.dp(10), darkPaper ? 0 : ui.dp(10), ui.dp(10), 0);
        root.addView(photo, plp);

        // Gallery watermark chin: device + origin/time | red P emblem + vertical divider + spec + copy
        LinearLayout chin = new LinearLayout(ctx);
        chin.setOrientation(LinearLayout.HORIZONTAL);
        chin.setGravity(Gravity.CENTER_VERTICAL);
        chin.setPadding(ui.dp(13), ui.dp(11), ui.dp(12), ui.dp(12));

        LinearLayout leftCol = new LinearLayout(ctx);
        leftCol.setOrientation(LinearLayout.VERTICAL);
        TextView title = ui.label(it.device.isEmpty() ? "PolaClip" : it.device, 12.5f, Ui.paperPrimaryInk(paperStyle), true);
        title.setSingleLine(true);
        title.setEllipsize(TextUtils.TruncateAt.END);
        leftCol.addView(title);

        LinearLayout metaRow = new LinearLayout(ctx);
        metaRow.setOrientation(LinearLayout.HORIZONTAL);
        metaRow.setGravity(Gravity.CENTER_VERTICAL);
        metaRow.setPadding(0, ui.dp(2), 0, 0);
        View dot = ui.dotView(pColor, 5.5f);
        ((LinearLayout.LayoutParams) dot.getLayoutParams()).rightMargin = ui.dp(5);
        metaRow.addView(dot);
        String plat = Ui.platformName(it.platform);
        String origin = plat.isEmpty() ? "本机" : plat;
        String relTime = ClipFormat.relativeTime(System.currentTimeMillis(), it.timeMs);
        TextView sub = ui.label(relTime.isEmpty() ? origin : origin + " · " + relTime, 10f, Ui.paperMutedInk(paperStyle), false);
        sub.setTypeface(Typeface.MONOSPACE);
        sub.setSingleLine(true);
        sub.setEllipsize(TextUtils.TruncateAt.END);
        metaRow.addView(sub);
        leftCol.addView(metaRow);
        chin.addView(leftCol, new LinearLayout.LayoutParams(0, -2, 1f));

        // Miniature vermilion P emblem
        FrameLayout badge = new FrameLayout(ctx);
        badge.setBackground(ui.oval(Ui.CORAL, 0, 0));
        TextView pGlyph = ui.label("P", 10f, Color.WHITE, true);
        pGlyph.setTypeface(Typeface.create(Typeface.SERIF, Typeface.BOLD_ITALIC));
        pGlyph.setGravity(Gravity.CENTER);
        badge.addView(pGlyph, new FrameLayout.LayoutParams(-2, -2, Gravity.CENTER));
        LinearLayout.LayoutParams blp = new LinearLayout.LayoutParams(ui.dp(17), ui.dp(17));
        blp.leftMargin = ui.dp(6);
        blp.rightMargin = ui.dp(6);
        chin.addView(badge, blp);

        // Vertical hairline divider
        View vDiv = new View(ctx);
        vDiv.setBackgroundColor(Ui.paperDivider(paperStyle));
        LinearLayout.LayoutParams dlp = new LinearLayout.LayoutParams(Math.max(1, ui.dp(0.8f)), ui.dp(18));
        dlp.rightMargin = ui.dp(6);
        chin.addView(vDiv, dlp);

        LinearLayout specCol = new LinearLayout(ctx);
        specCol.setOrientation(LinearLayout.VERTICAL);
        TextView sizeTv = ui.label(ClipFormat.sizeLabel(it), 10f, Ui.paperSpecInk(paperStyle), true);
        sizeTv.setTypeface(Typeface.MONOSPACE, Typeface.BOLD);
        sizeTv.setSingleLine(true);
        specCol.addView(sizeTv);
        TextView fmtTv = ui.label("IMG", 9f, Ui.paperMutedInk(paperStyle), false);
        fmtTv.setTypeface(Typeface.MONOSPACE);
        fmtTv.setSingleLine(true);
        specCol.addView(fmtTv);
        chin.addView(specCol, new LinearLayout.LayoutParams(-2, -2));

        if (!compact) {
            LinearLayout copyBtn = ui.iconBtn(R.drawable.ic_copy, 28, 13.5f,
                    Ui.paperMutedInk(paperStyle), Color.TRANSPARENT, 0, "复制图片");
            copyBtn.setOnClickListener(v -> cb.onQuickCopy(it, card));
            ((LinearLayout.LayoutParams) copyBtn.getLayoutParams()).leftMargin = ui.dp(4);
            chin.addView(copyBtn);
        }

        root.addView(chin);
        return root;
    }

    /** 2. TEXT: Clean photo-sleeve archive tag + bottom minimalist micro-barcode, linked to PhotoPaperStyle. */
    private static LinearLayout buildTextSleeveInner(final Ui ui, final ClipItem it, final PinboardStore.Pin pin,
                                                     final boolean compact, final int index, final boolean isPinned,
                                                     final String paperStyle, final int pColor,
                                                     final Callbacks cb, final PolaroidCard card) {
        Context ctx = ui.ctx;
        boolean darkPaper = Ui.isDarkPaper(paperStyle);
        LinearLayout root = new LinearLayout(ctx);
        root.setOrientation(LinearLayout.VERTICAL);

        if (darkPaper) {
            View sprockets = ui.filmSprocketRow(14);
            LinearLayout.LayoutParams sp = new LinearLayout.LayoutParams(-1, -2);
            sp.setMargins(ui.dp(12), ui.dp(6), ui.dp(12), ui.dp(2));
            root.addView(sprockets, sp);
        }

        // Top archive sleeve tag header
        LinearLayout head = new LinearLayout(ctx);
        head.setOrientation(LinearLayout.HORIZONTAL);
        head.setGravity(Gravity.CENTER_VERTICAL);
        head.setPadding(ui.dp(14), ui.dp(darkPaper ? 7 : 11), ui.dp(14), ui.dp(8));

        View dot = ui.dotView(pColor, 6.5f);
        ((LinearLayout.LayoutParams) dot.getLayoutParams()).rightMargin = ui.dp(6);
        head.addView(dot);

        String whoStr = it.device.isEmpty() ? "本机" : it.device;
        TextView who = ui.label(whoStr, 11.5f, darkPaper ? Ui.paperSpecInk(paperStyle) : Ui.CORAL, true);
        who.setTypeface(Typeface.MONOSPACE, Typeface.BOLD);
        who.setSingleLine(true);
        who.setEllipsize(TextUtils.TruncateAt.END);
        head.addView(who, new LinearLayout.LayoutParams(0, -2, 1f));

        String serial = String.format(java.util.Locale.US, "NO.%02d", Math.min(99, Math.max(1, index + 1)));
        TextView serialTv = ui.label(serial, 10.5f, Ui.paperMutedInk(paperStyle), true);
        serialTv.setTypeface(Typeface.MONOSPACE, Typeface.BOLD);
        serialTv.setSingleLine(true);
        head.addView(serialTv);
        root.addView(head);

        // Delicate dashed archival tear hairline
        View tearLine = ui.dashedHairline(Ui.paperDivider(paperStyle));
        LinearLayout.LayoutParams tlp = new LinearLayout.LayoutParams(-1, Math.max(2, ui.dp(1.5f)));
        tlp.setMargins(ui.dp(12), 0, ui.dp(12), 0);
        root.addView(tearLine, tlp);

        // Body text area
        LinearLayout body = new LinearLayout(ctx);
        body.setOrientation(LinearLayout.VERTICAL);
        body.setPadding(ui.dp(14), ui.dp(11), ui.dp(14), ui.dp(12));
        body.setClickable(true);
        body.setFocusable(true);
        body.setOnClickListener(v -> cb.onOpen(it, pin, card));
        body.setOnTouchListener((v, ev) -> {
            int a = ev.getActionMasked();
            if (a == MotionEvent.ACTION_DOWN) card.setPressedAccent(true);
            else if (a == MotionEvent.ACTION_UP || a == MotionEvent.ACTION_CANCEL) card.setPressedAccent(false);
            return false;
        });

        if (pin != null && !pin.title.isEmpty()) {
            TextView pt = ui.label(pin.title, 12.5f, darkPaper ? Ui.paperSpecInk(paperStyle) : Ui.CORAL, true);
            pt.setSingleLine(true);
            pt.setEllipsize(TextUtils.TruncateAt.END);
            pt.setPadding(0, 0, 0, ui.dp(5));
            body.addView(pt);
        }

        TextView t = ui.label(it.text, compact ? 13f : 14f, Ui.paperPrimaryInk(paperStyle), false);
        t.setTypeface(Typeface.MONOSPACE);
        t.setLineSpacing(ui.dp(4), 1f);
        t.setMaxLines(compact ? 3 : 5);
        t.setEllipsize(TextUtils.TruncateAt.END);
        body.addView(t);

        String otp = OtpExtractor.extract(it.text);
        if (otp != null) {
            TextView preciseOtp = ui.label("复制验证码", 11.5f, Ui.COBALT, true);
            preciseOtp.setPadding(ui.dp(9), ui.dp(5), ui.dp(9), ui.dp(5));
            preciseOtp.setBackground(ui.round(Ui.withAlpha(Ui.COBALT, 26), 12, 0, 0));
            preciseOtp.setOnClickListener(v -> ClipActions.copyPairingSecret(ctx, otp));
            LinearLayout.LayoutParams olp = new LinearLayout.LayoutParams(-2, -2);
            olp.topMargin = ui.dp(8);
            body.addView(preciseOtp, olp);
        }
        root.addView(body);

        // Bottom archival footer strip + minimalist micro-barcode + pin & copy
        LinearLayout foot = new LinearLayout(ctx);
        foot.setOrientation(LinearLayout.HORIZONTAL);
        foot.setGravity(Gravity.CENTER_VERTICAL);
        foot.setPadding(ui.dp(14), ui.dp(7), ui.dp(11), ui.dp(10));
        foot.setBackgroundColor(Ui.paperSleeveTint(paperStyle));

        boolean hasMd = MarkdownStripper.containsMarkdown(it.text);
        String countText = (hasMd ? "MD · " : "") + ClipFormat.sizeLabel(it);
        TextView countTv = ui.label(countText, 10f, Ui.paperMutedInk(paperStyle), false);
        countTv.setTypeface(Typeface.MONOSPACE);
        countTv.setSingleLine(true);
        LinearLayout.LayoutParams clp = new LinearLayout.LayoutParams(-2, -2);
        clp.rightMargin = ui.dp(7);
        foot.addView(countTv, clp);

        String relTime = ClipFormat.relativeTime(System.currentTimeMillis(), it.timeMs);
        if (!relTime.isEmpty()) {
            TextView timeTv = ui.label(relTime, 10f, Ui.withAlpha(Ui.paperMutedInk(paperStyle), 205), false);
            timeTv.setTypeface(Typeface.MONOSPACE);
            timeTv.setSingleLine(true);
            foot.addView(timeTv);
        }

        foot.addView(new View(ctx), new LinearLayout.LayoutParams(0, 1, 1f));

        View barcode = ui.microBarcodeView(it.key(), Ui.paperBarcodeInk(paperStyle), compact ? 14 : 18, 10f);
        LinearLayout.LayoutParams bcl = (LinearLayout.LayoutParams) barcode.getLayoutParams();
        bcl.rightMargin = ui.dp(compact ? 4 : 8);
        foot.addView(barcode);

        if (!compact) {
            LinearLayout pinBtn = ui.iconBtn(R.drawable.ic_thumbtack, 28, 13.5f,
                    isPinned ? Ui.CORAL : Ui.paperMutedInk(paperStyle),
                    isPinned ? Ui.withAlpha(Ui.CORAL, 30) : Color.TRANSPARENT,
                    0, isPinned ? "取消收藏" : "收藏");
            pinBtn.setOnClickListener(v -> cb.onTogglePin(it, pin));
            ((LinearLayout.LayoutParams) pinBtn.getLayoutParams()).rightMargin = ui.dp(2);
            foot.addView(pinBtn);

            LinearLayout copyBtn = ui.iconBtn(R.drawable.ic_copy, 28, 13.5f,
                    Ui.paperMutedInk(paperStyle), Color.TRANSPARENT, 0, "复制");
            copyBtn.setOnClickListener(v -> cb.onQuickCopy(it, card));
            foot.addView(copyBtn);
        }

        root.addView(foot);
        return root;
    }

    /**
     * 120Hz zero-jank horizontal swipe container aligned 1:1 with iOS:
     * - Swipe right (or crisp flick right): Copy (or Unlock for locked secrets)
     * - Swipe left (or crisp flick left): Pin / Unpin
     * - Deep swipe left: Smooth slide-out Dismiss with Undo
     * Uses onInterceptTouchEvent across the whole card (well + chin), zero per-frame allocations
     * or requestLayout() during ACTION_MOVE, C1-continuous rubber-band resistance, GPU hardware
     * layer during drag/settle, and VelocityTracker flick detection.
     */
    private static View wrapWithSwipe(final Ui ui, final PolaroidCard card, final ClipItem it,
                                      final PinboardStore.Pin pin, final boolean isPinned,
                                      final boolean secretCard, final Callbacks cb) {
        return new SwipeCardHost(ui, card, it, pin, isPinned, secretCard, cb);
    }

    private static final class SwipeCardHost extends FrameLayout {
        private static final int DRAG_IDLE = 0;
        private static final int DRAG_HORIZONTAL = 1;
        private static final int DRAG_VERTICAL = 2;

        private static final int VISUAL_NONE = 0;
        private static final int VISUAL_COPY = 1;
        private static final int VISUAL_PIN = -1;
        private static final int VISUAL_DELETE = -2;

        private static final PathInterpolator SETTLE_EASE = new PathInterpolator(0.18f, 0.96f, 0.28f, 1.0f);
        private static final DecelerateInterpolator DISMISS_EASE = new DecelerateInterpolator(1.8f);

        private final Ui ui;
        private final PolaroidCard card;
        private final ClipItem it;
        private final PinboardStore.Pin pin;
        private final Callbacks cb;

        private final FrameLayout actionBg;
        private final GradientDrawable bgDrawable;
        private final LinearLayout copyTray;
        private final LinearLayout pinTray;
        private final LinearLayout delTray;

        private final int pinColor;
        private final int touchSlop;
        private final float rightThresh;
        private final float leftPinThresh;
        private final float leftDelThresh;
        private final float softRight;
        private final float maxExtra;
        private final float flickVelPx;
        private final float flickMinDist;

        private int activePointerId = MotionEvent.INVALID_POINTER_ID;
        private float downX, downY;
        private float dragOriginX;
        private float baseTx;
        private int dragState = DRAG_IDLE;
        private int visualState = VISUAL_NONE;
        private int lastZone = 0; // 0=none, 1=copy, -1=pin, -2=delete
        private boolean dismissing = false;
        private boolean ownHardwareLayer = false;
        private boolean secretCard = false;
        private VelocityTracker velocity;

        SwipeCardHost(Ui ui, PolaroidCard card, ClipItem it, PinboardStore.Pin pin,
                      boolean isPinned, boolean secretCard, Callbacks cb) {
            super(ui.ctx);
            this.ui = ui;
            this.card = card;
            this.it = it;
            this.pin = pin;
            this.cb = cb;
            this.secretCard = secretCard;

            setClipChildren(false);
            setClipToPadding(false);

            Context ctx = ui.ctx;
            touchSlop = ViewConfiguration.get(ctx).getScaledTouchSlop();
            rightThresh = ui.dp(64);
            leftPinThresh = ui.dp(60);
            leftDelThresh = ui.dp(134);
            softRight = ui.dp(88);
            maxExtra = ui.dp(36);
            flickVelPx = ui.dp(620);
            flickMinDist = ui.dp(24);
            pinColor = isPinned ? Color.parseColor("#6E6A63") : Ui.OCHRE;

            // Single pre-allocated rounded background; color updates use setColor() with zero allocation/layout
            bgDrawable = ui.round(Ui.CORAL, 16, 0, 0);
            actionBg = new FrameLayout(ctx);
            actionBg.setBackground(bgDrawable);
            actionBg.setVisibility(View.INVISIBLE);

            copyTray = makeTray(ui, R.drawable.ic_copy,
                    secretCard ? "一键复制" : "复制卡片");
            pinTray = makeTray(ui, R.drawable.ic_thumbtack, isPinned ? "取消收藏" : "置顶收藏");
            delTray = makeTray(ui, R.drawable.ic_close, "松手移除");

            int padH = ui.dp(18);
            LayoutParams lpCopy = new LayoutParams(-2, -2, Gravity.START | Gravity.CENTER_VERTICAL);
            lpCopy.leftMargin = padH;
            actionBg.addView(copyTray, lpCopy);

            LayoutParams lpPin = new LayoutParams(-2, -2, Gravity.END | Gravity.CENTER_VERTICAL);
            lpPin.rightMargin = padH;
            actionBg.addView(pinTray, lpPin);

            LayoutParams lpDel = new LayoutParams(-2, -2, Gravity.END | Gravity.CENTER_VERTICAL);
            lpDel.rightMargin = padH;
            actionBg.addView(delTray, lpDel);

            copyTray.setVisibility(View.INVISIBLE);
            pinTray.setVisibility(View.INVISIBLE);
            delTray.setVisibility(View.INVISIBLE);

            addView(actionBg, new LayoutParams(-1, -1));
            addView(card, new LayoutParams(-1, -2));
        }

        private static LinearLayout makeTray(Ui ui, int iconRes, String label) {
            LinearLayout row = new LinearLayout(ui.ctx);
            row.setOrientation(LinearLayout.HORIZONTAL);
            row.setGravity(Gravity.CENTER_VERTICAL);
            ImageView ic = ui.icon(iconRes, 18, Color.WHITE);
            ((LinearLayout.LayoutParams) ic.getLayoutParams()).rightMargin = ui.dp(7);
            TextView tv = ui.label(label, 13.5f, Color.WHITE, true);
            tv.setSingleLine(true);
            row.addView(ic);
            row.addView(tv);
            return row;
        }

        private float effectiveDelThresh() {
            int w = getWidth();
            if (w <= 0) return leftDelThresh;
            return Math.min(leftDelThresh, w * 0.46f);
        }

        private float applyResistance(float rawTx, float delThresh) {
            if (rawTx > softRight) {
                float over = rawTx - softRight;
                return softRight + (over * maxExtra) / (over + maxExtra);
            }
            float softLeft = delThresh + ui.dp(18);
            if (rawTx < -softLeft) {
                float over = -rawTx - softLeft;
                return -(softLeft + (over * maxExtra) / (over + maxExtra));
            }
            return rawTx;
        }

        private void acquireHardwareLayer() {
            if (!ownHardwareLayer && card.getLayerType() == View.LAYER_TYPE_NONE) {
                card.setLayerType(View.LAYER_TYPE_HARDWARE, null);
                ownHardwareLayer = true;
            }
        }

        private void releaseHardwareLayer() {
            if (ownHardwareLayer) {
                card.setLayerType(View.LAYER_TYPE_NONE, null);
                ownHardwareLayer = false;
            }
        }

        private void beginHorizontalDrag(float x) {
            dragState = DRAG_HORIZONTAL;
            dragOriginX = x;
            baseTx = card.getTranslationX();
            card.animate().cancel();
            card.setScaleX(1f);
            card.setScaleY(1f);
            acquireHardwareLayer();
            actionBg.animate().cancel();
            actionBg.setAlpha(0f);
            actionBg.setVisibility(View.VISIBLE);
            ViewParent p = getParent();
            if (p != null) p.requestDisallowInterceptTouchEvent(true);
        }

        private void resetVelocity() {
            if (velocity != null) {
                velocity.recycle();
                velocity = null;
            }
        }

        private void trackVelocity(MotionEvent ev) {
            if (velocity == null) velocity = VelocityTracker.obtain();
            velocity.addMovement(ev);
        }

        @Override
        public boolean onInterceptTouchEvent(MotionEvent ev) {
            if (dismissing) return true;
            int action = ev.getActionMasked();
            switch (action) {
                case MotionEvent.ACTION_DOWN: {
                    activePointerId = ev.getPointerId(0);
                    downX = ev.getX(0);
                    downY = ev.getY(0);
                    dragState = DRAG_IDLE;
                    resetVelocity();
                    trackVelocity(ev);
                    if (Math.abs(card.getTranslationX()) > 1f) {
                        // Catch a bouncing card cleanly mid-animation
                        beginHorizontalDrag(downX);
                        return true;
                    }
                    return false;
                }
                case MotionEvent.ACTION_MOVE: {
                    if (dragState == DRAG_HORIZONTAL) return true;
                    if (dragState == DRAG_VERTICAL) return false;
                    int idx = ev.findPointerIndex(activePointerId);
                    if (idx < 0) return false;
                    trackVelocity(ev);
                    float x = ev.getX(idx);
                    float y = ev.getY(idx);
                    float dx = x - downX;
                    float dy = y - downY;
                    float adx = Math.abs(dx);
                    float ady = Math.abs(dy);
                    if (adx > touchSlop && adx > ady * 1.15f) {
                        beginHorizontalDrag(x);
                        return true;
                    } else if (ady > touchSlop && ady >= adx) {
                        dragState = DRAG_VERTICAL;
                        return false;
                    }
                    return false;
                }
                case MotionEvent.ACTION_UP:
                case MotionEvent.ACTION_CANCEL:
                    dragState = DRAG_IDLE;
                    activePointerId = MotionEvent.INVALID_POINTER_ID;
                    resetVelocity();
                    return false;
            }
            return false;
        }

        @Override
        public boolean onTouchEvent(MotionEvent ev) {
            if (dismissing) return true;
            int action = ev.getActionMasked();
            trackVelocity(ev);
            switch (action) {
                case MotionEvent.ACTION_DOWN:
                    activePointerId = ev.getPointerId(0);
                    downX = ev.getX(0);
                    downY = ev.getY(0);
                    return true;
                case MotionEvent.ACTION_MOVE: {
                    int idx = ev.findPointerIndex(activePointerId);
                    if (idx < 0) return true;
                    float x = ev.getX(idx);
                    float y = ev.getY(idx);
                    if (dragState == DRAG_IDLE) {
                        float dx = x - downX;
                        float dy = y - downY;
                        float adx = Math.abs(dx);
                        float ady = Math.abs(dy);
                        if (adx > touchSlop && adx > ady * 1.15f) {
                            beginHorizontalDrag(x);
                        } else if (ady > touchSlop && ady >= adx) {
                            dragState = DRAG_VERTICAL;
                            return false;
                        } else {
                            return true;
                        }
                    }
                    if (dragState != DRAG_HORIZONTAL) return false;

                    float delThresh = effectiveDelThresh();
                    float rawTx = baseTx + (x - dragOriginX);
                    float tx = applyResistance(rawTx, delThresh);
                    card.setTranslationX(tx);
                    updateVisuals(tx, delThresh);
                    return true;
                }
                case MotionEvent.ACTION_POINTER_UP: {
                    int pIdx = ev.getActionIndex();
                    if (ev.getPointerId(pIdx) == activePointerId) {
                        int nextIdx = pIdx == 0 ? 1 : 0;
                        if (nextIdx < ev.getPointerCount()) {
                            activePointerId = ev.getPointerId(nextIdx);
                            float nx = ev.getX(nextIdx);
                            if (dragState == DRAG_HORIZONTAL) {
                                baseTx = card.getTranslationX();
                                dragOriginX = nx;
                            } else {
                                downX = nx;
                                downY = ev.getY(nextIdx);
                            }
                        }
                    }
                    return true;
                }
                case MotionEvent.ACTION_UP:
                case MotionEvent.ACTION_CANCEL: {
                    float vx = 0f;
                    if (velocity != null) {
                        velocity.computeCurrentVelocity(1000);
                        vx = velocity.getXVelocity(activePointerId);
                    }
                    resetVelocity();
                    boolean wasDragging = (dragState == DRAG_HORIZONTAL);
                    dragState = DRAG_IDLE;
                    activePointerId = MotionEvent.INVALID_POINTER_ID;
                    if (!wasDragging) {
                        if (Math.abs(card.getTranslationX()) > 0.5f) snapBack(null);
                        return false;
                    }
                    finishDrag(action == MotionEvent.ACTION_UP, vx);
                    return true;
                }
            }
            return super.onTouchEvent(ev);
        }

        private void updateVisuals(float tx, float delThresh) {
            int nextVisual = VISUAL_NONE;
            int zone = 0;
            if (tx > 0.5f) {
                nextVisual = VISUAL_COPY;
                if (tx >= rightThresh) zone = 1;
            } else if (tx < -0.5f) {
                if (tx <= -delThresh) {
                    nextVisual = VISUAL_DELETE;
                    zone = -2;
                } else {
                    nextVisual = VISUAL_PIN;
                    if (tx <= -leftPinThresh) zone = -1;
                }
            }

            // Smooth initial fade-in over first 10dp so no edge color flash ever appears
            actionBg.setAlpha(Math.min(1f, Math.abs(tx) / Math.max(1f, ui.dp(10))));

            // State-change-only updates: zero allocations & zero requestLayout() per frame
            if (nextVisual != visualState) {
                visualState = nextVisual;
                if (nextVisual == VISUAL_COPY) {
                    bgDrawable.setColor(Ui.CORAL);
                    copyTray.setVisibility(View.VISIBLE);
                    pinTray.setVisibility(View.INVISIBLE);
                    delTray.setVisibility(View.INVISIBLE);
                } else if (nextVisual == VISUAL_PIN) {
                    bgDrawable.setColor(pinColor);
                    copyTray.setVisibility(View.INVISIBLE);
                    pinTray.setVisibility(View.VISIBLE);
                    delTray.setVisibility(View.INVISIBLE);
                } else if (nextVisual == VISUAL_DELETE) {
                    bgDrawable.setColor(Ui.DANGER);
                    copyTray.setVisibility(View.INVISIBLE);
                    pinTray.setVisibility(View.INVISIBLE);
                    delTray.setVisibility(View.VISIBLE);
                } else {
                    copyTray.setVisibility(View.INVISIBLE);
                    pinTray.setVisibility(View.INVISIBLE);
                    delTray.setVisibility(View.INVISIBLE);
                }
            }

            // Pure RenderThread reveal scale/alpha (zero layout pass)
            LinearLayout activeTray = nextVisual == VISUAL_COPY ? copyTray
                    : (nextVisual == VISUAL_PIN ? pinTray : (nextVisual == VISUAL_DELETE ? delTray : null));
            if (activeTray != null) {
                float denom = nextVisual == VISUAL_COPY ? rightThresh : leftPinThresh;
                float progress = Math.min(1f, Math.abs(tx) / Math.max(1f, denom));
                float scale = 0.88f + 0.12f * progress;
                if (zone != 0) scale = 1.03f;
                activeTray.setAlpha(0.45f + 0.55f * progress);
                activeTray.setScaleX(scale);
                activeTray.setScaleY(scale);
            }

            if (zone != lastZone && zone != 0) {
                performHapticFeedback(HapticFeedbackConstants.CLOCK_TICK);
            }
            lastZone = zone;
        }

        private void finishDrag(boolean isUp, float vx) {
            float tx = card.getTranslationX();
            float delThresh = effectiveDelThresh();
            int resolved = 0;
            if (isUp) {
                if (tx <= -delThresh) {
                    resolved = -2;
                } else if (tx >= rightThresh || (vx > flickVelPx && tx > flickMinDist)) {
                    resolved = 1;
                } else if (tx <= -leftPinThresh || (vx < -flickVelPx && tx < -flickMinDist)) {
                    resolved = -1;
                }
            }
            lastZone = 0;

            if (resolved == -2) {
                // Physical slide-out dismiss before notifying callback
                dismissing = true;
                float exitX = -Math.max(getWidth(), ui.dp(260));
                actionBg.animate().alpha(0f).setDuration(150).start();
                card.animate()
                        .translationX(exitX)
                        .alpha(0f)
                        .setDuration(175)
                        .setInterpolator(DISMISS_EASE)
                        .setListener(new AnimatorListenerAdapter() {
                            @Override public void onAnimationEnd(Animator animation) {
                                card.animate().setListener(null);
                                releaseHardwareLayer();
                                cb.onDismiss(it, pin);
                            }
                        })
                        .start();
                return;
            }

            if (resolved == 1) {
                snapBack(null);
                if (secretCard) cb.onSecretCopy(it, pin, card);
                else cb.onQuickCopy(it, card);
            } else if (resolved == -1) {
                // Let card glide smoothly back into place before rebuilding feed for pin state
                snapBack(() -> cb.onTogglePin(it, pin));
            } else {
                snapBack(null);
            }
        }

        private void snapBack(final Runnable onSettled) {
            card.animate().cancel();
            card.animate()
                    .translationX(0f)
                    .scaleX(1f)
                    .scaleY(1f)
                    .setDuration(220)
                    .setInterpolator(SETTLE_EASE)
                    .setListener(new AnimatorListenerAdapter() {
                        private boolean canceled = false;
                        @Override public void onAnimationCancel(Animator animation) {
                            canceled = true;
                        }
                        @Override public void onAnimationEnd(Animator animation) {
                            card.animate().setListener(null);
                            if (canceled) return;
                            visualState = VISUAL_NONE;
                            actionBg.setVisibility(View.INVISIBLE);
                            releaseHardwareLayer();
                            if (onSettled != null) onSettled.run();
                        }
                    })
                    .start();
        }

        @Override
        protected void onDetachedFromWindow() {
            resetVelocity();
            releaseHardwareLayer();
            super.onDetachedFromWindow();
        }
    }

    private static View typeBadge(Ui ui, ClipItem it, boolean secretCard) {
        String label;
        int color;
        if (secretCard) { label = "机密"; color = Ui.CORAL; }
        else if (it.isImage()) { label = "图片"; color = Ui.EMERALD; }
        else if (it.isLink()) { label = "链接"; color = Ui.COBALT; }
        else { label = "文本"; color = ui.muted(); }

        TextView tv = ui.label(label, 10f, color, true);
        tv.setSingleLine(true);
        tv.setPadding(ui.dp(7), ui.dp(2.5f), ui.dp(7), ui.dp(2.5f));
        tv.setBackground(ui.round(Ui.withAlpha(color, 26), 10, 0, 0));
        return tv;
    }

    private static View buildWellContent(final Ui ui, final ClipItem it, final PinboardStore.Pin pin,
                                         boolean compact, String paperStyle, final Callbacks cb, final PolaroidCard card) {
        android.content.Context ctx = ui.ctx;
        if (it.isImage()) return imageBody(ui, it, compact, paperStyle);

        boolean secret = SyncEngine.isEffectiveSecret(ctx, it) || (pin != null && pin.isSecretPin());
        if (secret) {
            // Dark CONFIDENTIAL print: bold 备注名 on top, fixed mask, visible 一键复制 chip.
            LinearLayout col = new LinearLayout(ctx);
            col.setOrientation(LinearLayout.VERTICAL);
            col.setPadding(0, ui.dp(2), 0, ui.dp(4));

            LinearLayout top = new LinearLayout(ctx);
            top.setOrientation(LinearLayout.HORIZONTAL);
            top.setGravity(Gravity.CENTER_VERTICAL);
            TextView stamp = ui.label("CONFIDENTIAL", 9.5f, Ui.CORAL, true);
            stamp.setTypeface(Typeface.create(Typeface.MONOSPACE, Typeface.BOLD));
            stamp.setLetterSpacing(0.18f);
            stamp.setRotation(-3f);
            stamp.setPadding(ui.dp(6), ui.dp(2), ui.dp(6), ui.dp(2));
            stamp.setBackground(ui.round(Color.TRANSPARENT, 4, Ui.withAlpha(Ui.CORAL, 200), 1));
            top.addView(stamp, new LinearLayout.LayoutParams(-2, -2));
            top.addView(new View(ctx), new LinearLayout.LayoutParams(0, 1, 1f));

            // Primary action: 一键复制 → concealed copy (verification handled by the callback).
            LinearLayout copyChip = new LinearLayout(ctx);
            copyChip.setOrientation(LinearLayout.HORIZONTAL);
            copyChip.setGravity(Gravity.CENTER_VERTICAL);
            copyChip.setPadding(ui.dp(10), ui.dp(5), ui.dp(11), ui.dp(5));
            copyChip.setBackground(ui.round(Ui.withAlpha(Ui.CORAL, 52), 12, Ui.withAlpha(Ui.CORAL, 110), 1));
            copyChip.setClickable(true);
            copyChip.setFocusable(true);
            ImageView cpIc = ui.icon(R.drawable.ic_copy, 13, Ui.CORAL);
            ((LinearLayout.LayoutParams) cpIc.getLayoutParams()).rightMargin = ui.dp(5);
            copyChip.addView(cpIc);
            copyChip.addView(ui.label("一键复制", 11.5f, Ui.CORAL, true));
            copyChip.setOnClickListener(v -> cb.onSecretCopy(it, pin, card));
            top.addView(copyChip, new LinearLayout.LayoutParams(-2, -2));
            col.addView(top, new LinearLayout.LayoutParams(-1, -2));

            String title = pin != null ? pin.title.trim() : "";
            TextView pt = ui.label(title.isEmpty() ? "未命名机密" : title, 15f, 0xFFF7F4EE, true);
            pt.setSingleLine(true);
            pt.setEllipsize(TextUtils.TruncateAt.END);
            pt.setPadding(0, ui.dp(8), 0, 0);
            col.addView(pt);

            TextView mask = ui.label(SecretDetector.FULL_MASK, 12.5f, Ui.CORAL, true);
            mask.setTypeface(Typeface.create(Typeface.MONOSPACE, Typeface.BOLD));
            mask.setLetterSpacing(0.10f);
            mask.setSingleLine(true);
            mask.setPadding(0, ui.dp(6), 0, 0);
            col.addView(mask);

            if (ctx instanceof android.app.Activity) {
                int seconds = SyncPrefs.getSecretRevealSeconds(ctx);
                TextView reveal = ui.label(seconds == 0 ? "显示原文（永久）" : "显示 " + seconds + " 秒", 11.5f, Ui.CORAL, true);
                reveal.setPadding(ui.dp(8), ui.dp(6), ui.dp(8), ui.dp(6));
                reveal.setBackground(ui.round(Ui.withAlpha(Ui.CORAL, 32), 12, 0, 0));
                reveal.setOnClickListener(v -> ClipDetailSheet.showAndReveal((android.app.Activity)ctx, it, pin));
                col.addView(reveal, new LinearLayout.LayoutParams(-2, -2));
            }
            String value = SecretDetector.extractSecretValue(it.text);
            if (value != null && ctx instanceof android.app.Activity) {
                TextView precise = ui.label("仅复制密文", 11.5f, Ui.CORAL, true);
                precise.setPadding(ui.dp(8), ui.dp(6), ui.dp(8), ui.dp(6));
                precise.setBackground(ui.round(Ui.withAlpha(Ui.CORAL, 32), 12, 0, 0));
                precise.setOnClickListener(v -> SecretCopyGate.authorize((android.app.Activity)ctx,
                        () -> ClipActions.copyConcealed(ctx, value, pin == null ? "" : pin.title)));
                col.addView(precise, new LinearLayout.LayoutParams(-2, -2));
            }

            TextView hint = ui.label("机密内容已隐藏 · 点按卡片查看 · 复制需验证", 10.5f, 0xFF9A9388, false);
            hint.setPadding(0, ui.dp(7), 0, 0);
            col.addView(hint);
            return col;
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

            TextView full = ui.label(it.text.trim(), 13f, Ui.paperPrimaryInk(paperStyle), false);
            full.setTypeface(Typeface.MONOSPACE);
            full.setMaxLines(compact ? 2 : 3);
            full.setEllipsize(TextUtils.TruncateAt.END);
            full.setLineSpacing(ui.dp(3), 1f);
            full.setPadding(0, ui.dp(7), 0, 0);
            box.addView(full);
            return box;
        }

        // Crisp monospace archival print text (matching iOS PolaroidFeedView!)
        TextView t = ui.label(it.text, compact ? 13f : 14f, Ui.paperPrimaryInk(paperStyle), false);
        t.setTypeface(Typeface.MONOSPACE);
        t.setLineSpacing(ui.dp(4), 1f);
        t.setMaxLines(compact ? 3 : 5);
        t.setEllipsize(TextUtils.TruncateAt.END);
        String otp = OtpExtractor.extract(it.text);
        if (otp == null) return t;
        LinearLayout body = new LinearLayout(ctx); body.setOrientation(LinearLayout.VERTICAL); body.addView(t);
        TextView preciseOtp = ui.label("复制验证码", 11.5f, Ui.COBALT, true);
        preciseOtp.setPadding(ui.dp(8), ui.dp(6), ui.dp(8), ui.dp(6));
        preciseOtp.setBackground(ui.round(Ui.withAlpha(Ui.COBALT, 26), 12, 0, 0));
        preciseOtp.setOnClickListener(v -> ClipActions.copyPairingSecret(ctx, otp));
        body.addView(preciseOtp, new LinearLayout.LayoutParams(-2, -2));
        return body;
    }

    private static View imageBody(Ui ui, ClipItem it, boolean compact, String paperStyle) {
        android.content.Context ctx = ui.ctx;
        boolean darkPaper = Ui.isDarkPaper(paperStyle);
        float apertureRadius = SyncPrefs.PHOTO_PAPER_LEICA_WHITE.equals(SyncPrefs.normalizePhotoPaperStyle(paperStyle)) ? 3f : 5f;
        FrameLayout photo = new FrameLayout(ctx);
        int bgColor = darkPaper ? 0xFF1A1B1E : 0xFFEAE4D8;
        int rimColor = darkPaper ? 0x20FFFFFF : 0x16000000;
        photo.setBackground(ui.round(bgColor, apertureRadius, rimColor, 0.7f));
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
            // Refined Polaroid photo placeholder: camera medallion + "照片 · 1.7 MB" + coral "轻触加载" pill
            LinearLayout ph = new LinearLayout(ctx);
            ph.setOrientation(LinearLayout.VERTICAL);
            ph.setGravity(Gravity.CENTER);

            FrameLayout icWrap = new FrameLayout(ctx);
            icWrap.setBackground(ui.oval(Ui.withAlpha(ui.muted(), 24), 0, 0));
            ImageView camIc = ui.icon(R.drawable.ic_camera, compact ? 15 : 19, ui.muted());
            icWrap.addView(camIc, new FrameLayout.LayoutParams(-2, -2, Gravity.CENTER));
            ph.addView(icWrap, new LinearLayout.LayoutParams(ui.dp(compact ? 30 : 40), ui.dp(compact ? 30 : 40)));

            String size = ClipFormat.sizeLabel(it);
            TextView t = ui.label("图片".equals(size) ? "照片" : "照片 · " + size, compact ? 11.5f : 12.5f, ui.text(), true);
            t.setGravity(Gravity.CENTER);
            t.setPadding(0, ui.dp(compact ? 5 : 8), 0, 0);
            ph.addView(t);

            TextView hint = ui.label("轻触加载", compact ? 10.5f : 11f, Ui.CORAL, true);
            hint.setGravity(Gravity.CENTER);
            hint.setPadding(ui.dp(compact ? 9 : 12), ui.dp(3.5f), ui.dp(compact ? 9 : 12), ui.dp(3.5f));
            hint.setBackground(ui.round(Ui.withAlpha(Ui.CORAL, 30), 12, Ui.withAlpha(Ui.CORAL, 64), 1));
            LinearLayout.LayoutParams hlp = new LinearLayout.LayoutParams(-2, -2);
            hlp.topMargin = ui.dp(compact ? 5 : 7);
            ph.addView(hint, hlp);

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
