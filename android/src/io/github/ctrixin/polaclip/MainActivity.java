package io.github.ctrixin.polaclip;

import android.Manifest;
import android.app.Activity;
import android.app.AlertDialog;
import android.content.ClipData;
import android.content.ClipboardManager;
import android.content.Context;
import android.content.Intent;
import android.content.pm.PackageManager;
import android.content.res.Configuration;
import android.graphics.Canvas;
import android.graphics.Color;
import android.graphics.Paint;
import android.graphics.PorterDuff;
import android.graphics.drawable.ColorDrawable;
import android.graphics.drawable.GradientDrawable;
import android.os.Build;
import android.os.Bundle;
import android.os.Handler;
import android.os.Looper;
import android.text.Editable;
import android.text.InputType;
import android.text.TextUtils;
import android.text.TextWatcher;
import android.view.Gravity;
import android.view.View;
import android.view.ViewOutlineProvider;
import android.view.animation.DecelerateInterpolator;
import android.view.inputmethod.EditorInfo;
import android.widget.EditText;
import android.widget.FrameLayout;
import android.widget.HorizontalScrollView;
import android.widget.ImageView;
import android.widget.LinearLayout;
import android.widget.PopupWindow;
import android.widget.ScrollView;
import android.widget.TextView;
import android.widget.Toast;
import java.util.ArrayList;
import java.util.HashSet;
import java.util.List;
import java.util.Locale;
import java.util.Set;

/**
 * PolaClip "拍立得暗袋" Home — 1:1 aligned with iOS PolaroidFeedView:
 * - Warm archival paper canvas (#F7F4EE / #181817)
 * - Hero header: 「拍立贴 — — —」 + live status pill + single floating circular settings/QR button with status dot
 * - Unpaired state: tactile Polaroid Darkroom Aperture Hero print + 3 trust badges + 2 thumb-friendly CTAs (zero clutter)
 * - Paired / Feed state: clean search bar + single unified filter shelf with counts + Polaroid print cards
 *   (1-col cover / 2-col Fold unfolded) + floating frosted bottom quick-send pill dock (replaces generic Android FAB)
 */
public final class MainActivity extends Activity {
    private static final int REQ_QR_SCAN = 301;
    private static final String FILTER_ALL = "all";
    private static final String FILTER_FAV = PinboardStore.GROUP_FAV;
    private static final String FILTER_SECRET = PinboardStore.GROUP_SECRET;
    private static final String FILTER_MAC = "plat:macos";
    private static final String FILTER_WIN = "plat:windows";
    private static final String FILTER_ANDROID = "plat:android";
    private static final String FILTER_IOS = "plat:ios";
    private static final int PAGE = 40;

    private final Handler h = new Handler(Looper.getMainLooper());
    private Ui ui;
    private int screenWidthDp;
    private boolean wide;
    private boolean hadHistoryOnCreate;

    private String filter = FILTER_ALL;
    private String deviceFilter = "";
    private String deviceFilterLabel = "";
    private String deviceFilterPlatform = "";
    private String query = "";
    private int shown = PAGE;

    private View statusDot;
    private ImageView statusBolt;
    private TextView statusText;
    private FrameLayout topCircleBtn;
    private FrameLayout tempSessionBtn;
    private TextView updateBtn;
    private LinearLayout stickyTopBar;
    private View stickyStatusDot;
    private ImageView stickyStatusBolt;
    private TextView stickyStatusText;
    private FrameLayout stickyTempBtn;
    private FrameLayout stickySettingsBtn;
    private boolean stickyTopVisible;
    private int lastScrollY;
    private int scrollDirAccum;
    private PopupWindow activePopup;
    private LinearLayout alertBox;
    private LinearLayout otpBox;
    private String copiedOtpCode = "";
    private LinearLayout searchWrap;
    private EditText searchInput;
    private LinearLayout searchClear;
    private LinearLayout feedBox;
    private ScrollView feedScroll;
    private LinearLayout actionFloatRow;
    private LinearLayout filterPillBtn;
    private TextView filterPillLabel;
    private ImageView filterPillIcon;
    private FrameLayout sendFab;
    private ImageView sendFabIcon;
    private View sendFabDot;
    private LinearLayout bottomTabBar;
    private LinearLayout undoBar;
    private final java.util.Set<String> dismissedKeys = new java.util.HashSet<>();
    private String lastDismissedKey = null;
    private final Runnable hideUndoTask = () -> {
        lastDismissedKey = null;
        if (undoBar != null) undoBar.setVisibility(View.GONE);
    };

    private final SyncEngine.Listener syncListener = this::scheduleRefresh;
    private final Runnable refreshTask = this::refreshAll;
    private final TempSessionManager.Listener tempListener = this::scheduleRefresh;
    private final AppUpdater.Listener updaterListener = this::scheduleRefresh;

    // ------------------------------------------------------------------ lifecycle

    @Override
    protected void onCreate(Bundle savedInstanceState) {
        super.onCreate(savedInstanceState);
        SyncEngine.get().init(this);
        hadHistoryOnCreate = !SyncEngine.get().store().history().isEmpty();
        SyncEngine.get().scheduleCacheCleanup(this, false);
        TempSessionManager.get().init(this);
        ui = new Ui(this);
        screenWidthDp = getResources().getConfiguration().screenWidthDp;
        wide = screenWidthDp >= 600;
        handleDeepLink(getIntent());
        buildUi();
        ui.applySystemBars(this);
        requestNotifIfNeeded();
        if (SyncPrefs.isEnabled(this)) ClipSyncService.startOrStop(this);
        h.postDelayed(this::maybeShowGuide, 180);
    }

    @Override
    public void onConfigurationChanged(Configuration newConfig) {
        super.onConfigurationChanged(newConfig);
        dismissActivePopup();
        ui = new Ui(this);
        screenWidthDp = newConfig.screenWidthDp;
        wide = screenWidthDp >= 600;
        buildUi();
        ui.applySystemBars(this);
        refreshAll();
    }

    @Override
    protected void onNewIntent(Intent intent) {
        super.onNewIntent(intent);
        handleDeepLink(intent);
        scheduleRefresh();
    }

    @Override
    protected void onResume() {
        super.onResume();
        SyncEngine.get().addListener(syncListener);
        SyncEngine.get().scheduleCacheCleanup(this, false);
        TempSessionManager.get().addListener(tempListener);
        AppUpdater.get().addListener(updaterListener);
        AppUpdater.get().check(this, false);
        int pruned = SyncEngine.get().pruneUncachedImages(this);
        refreshAll();
        if (pruned > 0) {
            Toast.makeText(this, "本机缓存仅保留最近 24 张图片，已自动过滤 " + pruned + " 条失效记录", Toast.LENGTH_LONG).show();
        }
        SyncEngine.get().refreshHistory(this, false);
    }

    @Override
    protected void onPause() {
        dismissActivePopup();
        SyncEngine.get().removeListener(syncListener);
        TempSessionManager.get().removeListener(tempListener);
        AppUpdater.get().removeListener(updaterListener);
        SyncEngine.get().flushStore();
        super.onPause();
    }

    private void dismissActivePopup() {
        if (activePopup != null) {
            try { activePopup.dismiss(); } catch (Exception ignored) {}
            activePopup = null;
        }
    }

    @Override
    protected void onDestroy() {
        h.removeCallbacksAndMessages(null);
        super.onDestroy();
    }

    private static final int REQ_PICK_IMAGES = 202;

    @Override
    protected void onActivityResult(int requestCode, int resultCode, Intent data) {
        super.onActivityResult(requestCode, resultCode, data);
        if (SecretCopyGate.onActivityResult(requestCode, resultCode)) return;
        if (requestCode == REQ_PICK_IMAGES && resultCode == RESULT_OK && data != null) {
            final java.util.List<android.net.Uri> uris = new java.util.ArrayList<>();
            android.content.ClipData clipData = data.getClipData();
            if (clipData != null && clipData.getItemCount() > 0) {
                for (int i = 0; i < clipData.getItemCount(); i++) {
                    android.net.Uri u = clipData.getItemAt(i).getUri();
                    if (u != null) uris.add(u);
                }
            } else if (data.getData() != null) {
                uris.add(data.getData());
            }
            if (!uris.isEmpty()) {
                sendGalleryImages(uris);
            }
            return;
        }
        if (requestCode == REQ_QR_SCAN && resultCode == RESULT_OK && data != null) {
            String qr = data.getStringExtra(QrScanActivity.EXTRA_QR_TEXT);
            if (TempCrypto.parseInviteLink(qr) != null) {
                TempSessionManager.get().joinByLink(this, qr);
                TempSessionSheet.show(this);
            } else if (!PairingUi.looksLikePairing(qr)) {
                Toast.makeText(this, "未识别到有效的 polaclip://v3/pair 邀请二维码", Toast.LENGTH_LONG).show();
            } else {
                PairingUi.handleIncoming(this, qr, this::scheduleRefresh);
            }
        }
    }

    private void handleDeepLink(Intent intent) {
        if (intent == null || intent.getData() == null) return;
        final String raw = intent.getData().toString();
        intent.setData(null);
        if (TempCrypto.parseInviteLink(raw) != null) {
            TempSessionManager.get().joinByLink(this, raw);
            return;
        }
        // §8.2-4: any other polaclip:// deep link (e.g. polaclip://open) triggers nothing at all.
        if (!PairingUi.looksLikePairing(raw)) return;
        PairingUi.handleIncoming(this, raw, this::scheduleRefresh);
    }

    private void requestNotifIfNeeded() {
        if (Build.VERSION.SDK_INT >= 33
                && checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED) {
            requestPermissions(new String[]{Manifest.permission.POST_NOTIFICATIONS}, 100);
        }
    }

    private void maybeShowGuide() {
        if (isFinishing() || (Build.VERSION.SDK_INT >= 17 && isDestroyed())) return;
        PinboardStore store = SyncEngine.get().store();
        boolean legacyEvidence = SyncPrefs.hasLegacyInstallEvidence(this)
                || SyncPrefs.isPaired(this) || hadHistoryOnCreate || !store.history().isEmpty() || store.pinCount() > 0
                || store.groups().size() > 2;
        GuidePolicy.GuideLaunchAction action = GuidePolicy.launch(
                new GuideStateStore(this), legacyEvidence, GuidePolicy.CURRENT_GUIDE_BUILD);
        if (action == GuidePolicy.GuideLaunchAction.ONBOARDING) OnboardingGuideSheet.show(this, 0);
        else if (action == GuidePolicy.GuideLaunchAction.WHATS_NEW) WhatsNewSheet.show(this);
    }

    // ------------------------------------------------------------------ root layout

    private void buildUi() {
        FrameLayout root = new FrameLayout(this);
        root.setBackgroundColor(ui.bg());
        root.setFitsSystemWindows(true);

        feedScroll = new ScrollView(this);
        feedScroll.setClipToPadding(false);
        feedScroll.setVerticalScrollBarEnabled(false);

        LinearLayout content = new LinearLayout(this);
        content.setOrientation(LinearLayout.VERTICAL);
        content.setClipChildren(false);
        content.setClipToPadding(false);
        int sidePad = ui.dp(wide ? 24 : 18);
        // Tighter bottom clearance on Fold 8 cover / narrow phones so cards keep maximum viewport height
        content.setPadding(sidePad, ui.dp(12), sidePad, ui.dp(wide ? 156 : 136));

        content.addView(buildHeader());

        alertBox = new LinearLayout(this);
        alertBox.setOrientation(LinearLayout.VERTICAL);
        content.addView(alertBox, ui.fullWidth(12));

        otpBox = new LinearLayout(this);
        otpBox.setOrientation(LinearLayout.VERTICAL);
        otpBox.setClipChildren(false);
        otpBox.setClipToPadding(false);
        LinearLayout.LayoutParams otpLp = new LinearLayout.LayoutParams(
                wide ? ui.dp(Math.min(560, screenWidthDp - 48)) : LinearLayout.LayoutParams.MATCH_PARENT,
                LinearLayout.LayoutParams.WRAP_CONTENT);
        otpLp.topMargin = ui.dp(12);
        content.addView(otpBox, otpLp);

        searchWrap = buildSearchBar();
        content.addView(searchWrap, ui.fullWidth(14));

        feedBox = new LinearLayout(this);
        feedBox.setOrientation(LinearLayout.VERTICAL);
        feedBox.setClipChildren(false);
        feedBox.setClipToPadding(false);
        content.addView(feedBox, ui.fullWidth(14));

        feedScroll.addView(content);
        stickyTopVisible = false;
        lastScrollY = 0;
        scrollDirAccum = 0;
        feedScroll.setOnScrollChangeListener((v, scrollX, scrollY, oldScrollX, oldScrollY) ->
                onFeedScrollChanged(scrollY, oldScrollY));
        root.addView(feedScroll, new FrameLayout.LayoutParams(-1, -1));

        // Option A: Scroll-reveal ultra-compact floating top capsule (zero permanent squeeze on Fold 8 cover)
        stickyTopBar = buildStickyTopBar();
        FrameLayout.LayoutParams stlp = new FrameLayout.LayoutParams(
                wide ? ui.dp(560) : FrameLayout.LayoutParams.MATCH_PARENT,
                FrameLayout.LayoutParams.WRAP_CONTENT,
                Gravity.TOP | Gravity.CENTER_HORIZONTAL);
        stlp.setMargins(ui.dp(wide ? 24 : 16), ui.dp(8), ui.dp(wide ? 24 : 16), 0);
        root.addView(stickyTopBar, stlp);

        // Floating Undo pill tucked above the floating action row
        undoBar = new LinearLayout(this);
        undoBar.setOrientation(LinearLayout.HORIZONTAL);
        undoBar.setGravity(Gravity.CENTER_VERTICAL);
        undoBar.setPadding(ui.dp(16), ui.dp(10), ui.dp(14), ui.dp(10));
        undoBar.setBackground(ui.round(ui.surface(), 22, ui.border(), 1));
        ui.softCardShadow(undoBar, 6);
        TextView undoMsg = ui.label("已从本机列表移除", 12.5f, ui.text(), true);
        LinearLayout.LayoutParams uml = new LinearLayout.LayoutParams(-2, -2);
        uml.rightMargin = ui.dp(12);
        undoBar.addView(undoMsg, uml);
        TextView undoBtn = ui.label("撤销", 12.5f, Ui.CORAL, true);
        undoBtn.setPadding(ui.dp(8), ui.dp(4), ui.dp(6), ui.dp(4));
        undoBtn.setOnClickListener(v -> {
            h.removeCallbacks(hideUndoTask);
            if (lastDismissedKey != null) {
                dismissedKeys.remove(lastDismissedKey);
                lastDismissedKey = null;
            }
            undoBar.setVisibility(View.GONE);
            refreshAll();
        });
        undoBar.addView(undoBtn);
        undoBar.setVisibility(View.GONE);
        FrameLayout.LayoutParams ulp = new FrameLayout.LayoutParams(
                FrameLayout.LayoutParams.WRAP_CONTENT,
                FrameLayout.LayoutParams.WRAP_CONTENT,
                Gravity.BOTTOM | Gravity.CENTER_HORIZONTAL);
        ulp.bottomMargin = ui.dp(wide ? 150 : 132);
        root.addView(undoBar, ulp);

        // Floating action row directly above bottom nav: [Device filter pill (left)] + [Large circular Send FAB (right)]
        actionFloatRow = buildFloatingActionRow();
        FrameLayout.LayoutParams flp = new FrameLayout.LayoutParams(
                wide ? ui.dp(500) : FrameLayout.LayoutParams.MATCH_PARENT,
                FrameLayout.LayoutParams.WRAP_CONTENT,
                Gravity.BOTTOM | Gravity.CENTER_HORIZONTAL);
        flp.setMargins(ui.dp(18), 0, ui.dp(18), ui.dp(wide ? 82 : 70));
        root.addView(actionFloatRow, flp);

        // Fixed 3-tab bottom navigation bar (全部 / 常用 / 密钥 — zero horizontal clipping)
        bottomTabBar = buildBottomTabBar();
        FrameLayout.LayoutParams blp = new FrameLayout.LayoutParams(
                wide ? ui.dp(500) : FrameLayout.LayoutParams.MATCH_PARENT,
                FrameLayout.LayoutParams.WRAP_CONTENT,
                Gravity.BOTTOM | Gravity.CENTER_HORIZONTAL);
        blp.setMargins(ui.dp(16), 0, ui.dp(16), ui.dp(wide ? 12 : 10));
        root.addView(bottomTabBar, blp);

        setContentView(root);
    }

    /** Hero Header: 「拍立贴 — — —」 + compact status capsule | single floating circular button with live dot. */
    private View buildHeader() {
        LinearLayout header = new LinearLayout(this);
        header.setOrientation(LinearLayout.HORIZONTAL);
        header.setGravity(Gravity.CENTER_VERTICAL);
        header.setClipChildren(false);
        header.setClipToPadding(false);

        LinearLayout left = new LinearLayout(this);
        left.setOrientation(LinearLayout.VERTICAL);

        LinearLayout titleRow = new LinearLayout(this);
        titleRow.setOrientation(LinearLayout.HORIZONTAL);
        titleRow.setGravity(Gravity.CENTER_VERTICAL);
        TextView title = ui.label("拍立贴", 30f, ui.text(), true);
        title.setLetterSpacing(-0.02f);
        titleRow.addView(title);

        View dash = ui.vermilionDash(22, 3.5f);
        LinearLayout.LayoutParams slp = (LinearLayout.LayoutParams) dash.getLayoutParams();
        slp.leftMargin = ui.dp(10);
        slp.topMargin = ui.dp(4);
        titleRow.addView(dash);
        left.addView(titleRow);

        LinearLayout pill = new LinearLayout(this);
        pill.setOrientation(LinearLayout.HORIZONTAL);
        pill.setGravity(Gravity.CENTER_VERTICAL);
        pill.setPadding(ui.dp(10), ui.dp(5), ui.dp(11), ui.dp(5));
        pill.setBackground(ui.round(Ui.withAlpha(ui.surface(), 220), 16, ui.border(), 1));
        statusDot = ui.dotView(ui.faint(), 7);
        ((LinearLayout.LayoutParams) statusDot.getLayoutParams()).rightMargin = ui.dp(6);
        pill.addView(statusDot);
        statusBolt = ui.icon(R.drawable.ic_bolt, 12.5f, Ui.EMERALD);
        ((LinearLayout.LayoutParams) statusBolt.getLayoutParams()).rightMargin = ui.dp(5);
        statusBolt.setVisibility(View.GONE);
        pill.addView(statusBolt);
        statusText = ui.label("未配对 · 拍立得式跨端剪贴板", 11.5f, ui.muted(), true);
        statusText.setSingleLine(true);
        statusText.setEllipsize(TextUtils.TruncateAt.END);
        pill.addView(statusText);
        LinearLayout.LayoutParams plp = new LinearLayout.LayoutParams(-2, -2);
        plp.topMargin = ui.dp(6);
        left.addView(pill, plp);

        header.addView(left, new LinearLayout.LayoutParams(0, -2, 1f));

        LinearLayout actions = new LinearLayout(this);
        actions.setOrientation(LinearLayout.HORIZONTAL);
        actions.setGravity(Gravity.CENTER_VERTICAL);
        actions.setClipChildren(false);
        actions.setClipToPadding(false);

        updateBtn = ui.label("↑ 更新", 11.5f, Color.WHITE, true);
        updateBtn.setGravity(Gravity.CENTER);
        updateBtn.setPadding(ui.dp(11), ui.dp(9), ui.dp(11), ui.dp(9));
        updateBtn.setBackground(ui.round(Ui.CORAL, 19, 0, 0));
        ui.softCardShadow(updateBtn, 4);
        updateBtn.setOnClickListener(v -> AppUpdater.get().show(this, false));
        LinearLayout.LayoutParams ulp = new LinearLayout.LayoutParams(-2, -2);
        ulp.rightMargin = ui.dp(8);
        actions.addView(updateBtn, ulp);

        tempSessionBtn = ui.floatingCircleBtn(R.drawable.ic_temp_group, 46, 19, ui.text(), 0, "临时组队");
        tempSessionBtn.setOnClickListener(v -> TempSessionSheet.show(this));
        LinearLayout.LayoutParams tlp = new LinearLayout.LayoutParams(-2, -2);
        tlp.rightMargin = ui.dp(6);
        actions.addView(tempSessionBtn, tlp);

        topCircleBtn = ui.floatingCircleBtn(R.drawable.ic_settings, 46, 19, ui.text(), ui.faint(), "设置");
        topCircleBtn.setOnClickListener(v -> startActivity(new Intent(this, SettingsActivity.class)));
        actions.addView(topCircleBtn);
        header.addView(actions);
        return header;
    }

    /** Ultra-slim scroll-reveal floating top bar: [status pill (tap = scroll to top)] ... [Settings button]. */
    private LinearLayout buildStickyTopBar() {
        LinearLayout bar = new LinearLayout(this);
        bar.setOrientation(LinearLayout.HORIZONTAL);
        bar.setGravity(Gravity.CENTER_VERTICAL);
        bar.setClipChildren(false);
        bar.setClipToPadding(false);

        int glassFill = ui.dark ? Color.parseColor("#F0262522") : Color.parseColor("#F7FDFCF8");
        LinearLayout pill = new LinearLayout(this);
        pill.setOrientation(LinearLayout.HORIZONTAL);
        pill.setGravity(Gravity.CENTER_VERTICAL);
        pill.setClickable(true);
        pill.setFocusable(true);
        pill.setMinimumHeight(ui.dp(38));
        pill.setPadding(ui.dp(12), ui.dp(7), ui.dp(13), ui.dp(7));
        pill.setBackground(ui.round(glassFill, 20, ui.border(), 1));
        ui.softCardShadow(pill, 6);
        pill.setOnClickListener(v -> feedScroll.smoothScrollTo(0, 0));

        stickyStatusDot = ui.dotView(ui.faint(), 7);
        ((LinearLayout.LayoutParams) stickyStatusDot.getLayoutParams()).rightMargin = ui.dp(6);
        pill.addView(stickyStatusDot);

        stickyStatusBolt = ui.icon(R.drawable.ic_bolt, 12.5f, Ui.EMERALD);
        ((LinearLayout.LayoutParams) stickyStatusBolt.getLayoutParams()).rightMargin = ui.dp(5);
        stickyStatusBolt.setVisibility(View.GONE);
        pill.addView(stickyStatusBolt);

        stickyStatusText = ui.label("未配对", 12f, ui.text(), true);
        stickyStatusText.setSingleLine(true);
        stickyStatusText.setEllipsize(TextUtils.TruncateAt.END);
        pill.addView(stickyStatusText);

        LinearLayout.LayoutParams plp = new LinearLayout.LayoutParams(-2, -2);
        plp.rightMargin = ui.dp(8);
        bar.addView(pill, plp);

        bar.addView(new View(this), new LinearLayout.LayoutParams(0, 1, 1f));

        stickyTempBtn = ui.floatingCircleBtn(R.drawable.ic_temp_group, 40, 17.5f, ui.text(), 0, "临时组队");
        stickyTempBtn.setOnClickListener(v -> TempSessionSheet.show(this));
        LinearLayout.LayoutParams stlp = new LinearLayout.LayoutParams(-2, -2);
        stlp.rightMargin = ui.dp(6);
        bar.addView(stickyTempBtn, stlp);

        stickySettingsBtn = ui.floatingCircleBtn(R.drawable.ic_settings, 40, 17.5f, ui.text(), ui.faint(), "设置");
        stickySettingsBtn.setOnClickListener(v -> startActivity(new Intent(this, SettingsActivity.class)));
        bar.addView(stickySettingsBtn);

        bar.setVisibility(View.GONE);
        bar.setAlpha(0f);
        bar.setTranslationY(-ui.dp(56));
        return bar;
    }

    private void onFeedScrollChanged(int scrollY, int oldScrollY) {
        int heroThreshold = ui.dp(72);
        if (scrollY < heroThreshold) {
            scrollDirAccum = 0;
            lastScrollY = scrollY;
            setStickyTopBarVisible(false);
            return;
        }
        int dy = scrollY - oldScrollY;
        if (dy == 0) return;
        if ((dy > 0 && scrollDirAccum < 0) || (dy < 0 && scrollDirAccum > 0)) {
            scrollDirAccum = 0;
        }
        scrollDirAccum += dy;
        if (scrollDirAccum > ui.dp(12)) {
            setStickyTopBarVisible(false);
        } else if (scrollDirAccum < -ui.dp(18)) {
            setStickyTopBarVisible(true);
        }
        lastScrollY = scrollY;
    }

    private void setStickyTopBarVisible(boolean show) {
        if (stickyTopBar == null || stickyTopVisible == show) return;
        stickyTopVisible = show;
        stickyTopBar.animate().cancel();
        if (show) {
            stickyTopBar.setVisibility(View.VISIBLE);
            stickyTopBar.animate()
                    .translationY(0f)
                    .alpha(1f)
                    .setDuration(190)
                    .setInterpolator(new DecelerateInterpolator(1.6f))
                    .withEndAction(null)
                    .start();
        } else {
            stickyTopBar.animate()
                    .translationY(-ui.dp(56))
                    .alpha(0f)
                    .setDuration(150)
                    .setInterpolator(new DecelerateInterpolator(1.4f))
                    .withEndAction(() -> {
                        if (!stickyTopVisible && stickyTopBar != null) {
                            stickyTopBar.setVisibility(View.GONE);
                        }
                    })
                    .start();
        }
    }

    private LinearLayout buildSearchBar() {
        LinearLayout row = new LinearLayout(this);
        row.setOrientation(LinearLayout.HORIZONTAL);
        row.setGravity(Gravity.CENTER_VERTICAL);
        row.setBackground(ui.round(ui.surface(), 14, ui.border(), 1));
        ui.softCardShadow(row, 2);
        row.setPadding(ui.dp(14), 0, ui.dp(6), 0);

        row.addView(ui.icon(R.drawable.ic_search, 16, ui.muted()));

        searchInput = new EditText(this);
        searchInput.setHint("搜索卡片文本、链接或设备…");
        searchInput.setHintTextColor(ui.faint());
        searchInput.setTextColor(ui.text());
        searchInput.setTextSize(14f);
        searchInput.setSingleLine(true);
        searchInput.setBackground(null);
        searchInput.setImeOptions(EditorInfo.IME_ACTION_SEARCH);
        searchInput.setInputType(InputType.TYPE_CLASS_TEXT);
        searchInput.setPadding(ui.dp(10), ui.dp(11), ui.dp(4), ui.dp(11));
        searchInput.setText(query);
        searchInput.addTextChangedListener(new TextWatcher() {
            @Override public void beforeTextChanged(CharSequence s, int a, int b, int c) {}
            @Override public void onTextChanged(CharSequence s, int a, int b, int c) {}
            @Override public void afterTextChanged(Editable e) {
                query = e.toString();
                shown = PAGE;
                searchClear.setVisibility(query.isEmpty() ? View.GONE : View.VISIBLE);
                rebuildFeed();
            }
        });
        row.addView(searchInput, new LinearLayout.LayoutParams(0, -2, 1f));

        searchClear = ui.iconBtn(R.drawable.ic_close, 32, 14, ui.muted(), Color.TRANSPARENT, 0, "清除");
        searchClear.setVisibility(query.isEmpty() ? View.GONE : View.VISIBLE);
        searchClear.setOnClickListener(v -> searchInput.setText(""));
        row.addView(searchClear);
        return row;
    }

    /** Floating row above the bottom nav: compact device filter pill (left) + large circular coral Send FAB (right). */
    private LinearLayout buildFloatingActionRow() {
        LinearLayout row = new LinearLayout(this);
        row.setOrientation(LinearLayout.HORIZONTAL);
        row.setGravity(Gravity.CENTER_VERTICAL);
        row.setClipChildren(false);
        row.setClipToPadding(false);

        filterPillBtn = new LinearLayout(this);
        filterPillBtn.setOrientation(LinearLayout.HORIZONTAL);
        filterPillBtn.setGravity(Gravity.CENTER_VERTICAL);
        filterPillBtn.setClickable(true);
        filterPillBtn.setFocusable(true);
        filterPillBtn.setMinimumHeight(ui.dp(wide ? 44 : 40));
        filterPillBtn.setPadding(ui.dp(14), ui.dp(wide ? 9 : 8), ui.dp(12), ui.dp(wide ? 9 : 8));
        int glassFill = ui.dark ? Color.parseColor("#EB262522") : Color.parseColor("#F5FDFCF8");
        filterPillBtn.setBackground(ui.round(glassFill, 22, ui.border(), 1));
        ui.softCardShadow(filterPillBtn, 6);

        filterPillIcon = ui.icon(R.drawable.ic_laptop, 14.5f, ui.muted());
        ((LinearLayout.LayoutParams) filterPillIcon.getLayoutParams()).rightMargin = ui.dp(7);
        filterPillBtn.addView(filterPillIcon);

        filterPillLabel = ui.label("所有设备", 13f, ui.text(), true);
        filterPillLabel.setSingleLine(true);
        filterPillLabel.setEllipsize(TextUtils.TruncateAt.END);
        filterPillBtn.addView(filterPillLabel);

        ImageView updown = ui.icon(R.drawable.ic_updown, 12.5f, ui.muted());
        ((LinearLayout.LayoutParams) updown.getLayoutParams()).leftMargin = ui.dp(5);
        filterPillBtn.addView(updown);

        filterPillBtn.setOnClickListener(v -> showDeviceFilterDialog());
        row.addView(filterPillBtn, new LinearLayout.LayoutParams(-2, -2));

        // Transparent non-clickable spacer so cards underneath remain scrollable and tappable
        row.addView(new View(this), new LinearLayout.LayoutParams(0, 1, 1f));

        // Floating circular Gallery multi-photo picker button (1-tap send photos from phone to all devices)
        FrameLayout pickImageBtn = ui.floatingCircleBtn(R.drawable.ic_plus, wide ? 48 : 44, 20, ui.text(), 0, "从相册选图发送");
        pickImageBtn.setOnClickListener(v -> openGalleryImagePicker());
        LinearLayout.LayoutParams pickLp = new LinearLayout.LayoutParams(-2, -2);
        pickLp.rightMargin = ui.dp(10);
        row.addView(pickImageBtn, pickLp);

        // Large circular coral Send FAB (tap = send clipboard; long-press = pick target device / manual note)
        sendFab = new FrameLayout(this);
        sendFab.setClickable(true);
        sendFab.setFocusable(true);
        sendFab.setContentDescription("发送剪贴板");
        sendFab.setBackground(ui.oval(Ui.CORAL, 0, 0));
        ui.softShadow(sendFab, 7, Color.parseColor("#59FF5A36"));

        sendFabIcon = ui.icon(R.drawable.ic_send, 22, Color.WHITE);
        sendFab.addView(sendFabIcon, new FrameLayout.LayoutParams(ui.dp(22), ui.dp(22), Gravity.CENTER));

        sendFabDot = new View(this);
        sendFabDot.setBackground(ui.oval(Color.WHITE, Ui.CORAL, 1.5f));
        FrameLayout.LayoutParams dotLp = new FrameLayout.LayoutParams(ui.dp(10), ui.dp(10), Gravity.TOP | Gravity.END);
        dotLp.setMargins(0, ui.dp(8), ui.dp(8), 0);
        sendFabDot.setVisibility(View.GONE);
        sendFab.addView(sendFabDot, dotLp);

        sendFab.setOnClickListener(v -> onDockPrimaryClick());
        sendFab.setOnLongClickListener(v -> {
            v.performHapticFeedback(android.view.HapticFeedbackConstants.LONG_PRESS);
            showDockMenu();
            return true;
        });

        int fabSize = ui.dp(wide ? 56 : 52);
        row.addView(sendFab, new LinearLayout.LayoutParams(fabSize, fabSize));
        return row;
    }

    /** Fixed 3-tab bottom navigation bar (全部 / 常用 / 密钥 — equal width, zero horizontal clipping). */
    private LinearLayout buildBottomTabBar() {
        LinearLayout bar = new LinearLayout(this);
        bar.setOrientation(LinearLayout.HORIZONTAL);
        bar.setGravity(Gravity.CENTER_VERTICAL);
        bar.setPadding(ui.dp(6), ui.dp(6), ui.dp(6), ui.dp(6));
        int glassFill = ui.dark ? Color.parseColor("#F0262522") : Color.parseColor("#F7FDFCF8");
        bar.setBackground(ui.round(glassFill, 26, ui.border(), 1));
        ui.softCardShadow(bar, 10);
        return bar;
    }

    private void onDockPrimaryClick() {
        if (!SyncPrefs.isPaired(this) || !SyncPrefs.isEnabled(this)) {
            startActivityForResult(new Intent(this, QrScanActivity.class), REQ_QR_SCAN);
            return;
        }
        if (!SyncPrefs.isOutboundSyncEnabled(this)) {
            Toast.makeText(this, "已暂停本机向外同步（可在设置中重新开启）", Toast.LENGTH_SHORT).show();
            return;
        }
        OverlayClipboardReader.triggerReadAndPush(this);
        String tn = SyncPrefs.getTargetName(this);
        Toast.makeText(this, tn.isEmpty() ? "已发送当前剪贴板" : "已定向发送到 " + tn, Toast.LENGTH_SHORT).show();
    }

    private static final class PopoverOption {
        final int iconRes;
        final int iconTint;
        final String label;
        final String badge;
        final boolean selected;
        final boolean dividerBefore;
        final Runnable onSelect;

        PopoverOption(int iconRes, int iconTint, String label, String badge, boolean selected,
                      boolean dividerBefore, Runnable onSelect) {
            this.iconRes = iconRes;
            this.iconTint = iconTint;
            this.label = label;
            this.badge = badge;
            this.selected = selected;
            this.dividerBefore = dividerBefore;
            this.onSelect = onSelect;
        }
    }

    /**
     * Tactile upward-popping floating menu anchored directly above the tapped button
     * (replaces Samsung One UI bottom-anchored AlertDialog so the menu emerges from finger origin).
     */
    private void showAnchoredPopover(View anchor, boolean alignRight, String heading, List<PopoverOption> options) {
        if (anchor == null || options.isEmpty()) return;
        dismissActivePopup();

        final LinearLayout card = new LinearLayout(this);
        card.setOrientation(LinearLayout.VERTICAL);
        card.setPadding(ui.dp(6), ui.dp(8), ui.dp(6), ui.dp(8));
        card.setBackground(ui.round(ui.surface(), 18, ui.border(), 1));
        ui.softCardShadow(card, 12);

        if (heading != null && !heading.isEmpty()) {
            TextView head = ui.label(heading, 11.5f, ui.muted(), true);
            head.setPadding(ui.dp(12), ui.dp(4), ui.dp(12), ui.dp(8));
            card.addView(head);
        }

        ScrollView listScroll = new ScrollView(this);
        listScroll.setVerticalScrollBarEnabled(false);
        listScroll.setOverScrollMode(View.OVER_SCROLL_NEVER);
        LinearLayout list = new LinearLayout(this);
        list.setOrientation(LinearLayout.VERTICAL);

        final PopupWindow[] holder = new PopupWindow[1];
        for (int i = 0; i < options.size(); i++) {
            final PopoverOption opt = options.get(i);
            if (opt.dividerBefore) {
                View div = new View(this);
                div.setBackgroundColor(ui.border());
                LinearLayout.LayoutParams dlp = new LinearLayout.LayoutParams(-1, Math.max(1, ui.dp(0.75f)));
                dlp.setMargins(ui.dp(10), ui.dp(4), ui.dp(10), ui.dp(4));
                list.addView(div, dlp);
            }
            LinearLayout row = new LinearLayout(this);
            row.setOrientation(LinearLayout.HORIZONTAL);
            row.setGravity(Gravity.CENTER_VERTICAL);
            row.setClickable(true);
            row.setFocusable(true);
            row.setMinimumHeight(ui.dp(42));
            row.setPadding(ui.dp(10), ui.dp(8), ui.dp(10), ui.dp(8));
            if (opt.selected) {
                row.setBackground(ui.round(Ui.withAlpha(Ui.CORAL, ui.dark ? 38 : 22), 12, 0, 0));
            }
            if (opt.iconRes != 0) {
                ImageView ic = ui.icon(opt.iconRes, 15, opt.selected ? Ui.CORAL : opt.iconTint);
                ((LinearLayout.LayoutParams) ic.getLayoutParams()).rightMargin = ui.dp(9);
                row.addView(ic);
            }
            TextView tv = ui.label(opt.label, 13.5f, opt.selected ? Ui.CORAL : ui.text(), opt.selected);
            tv.setSingleLine(true);
            tv.setEllipsize(TextUtils.TruncateAt.END);
            row.addView(tv, new LinearLayout.LayoutParams(0, -2, 1f));

            if (opt.badge != null && !opt.badge.isEmpty()) {
                TextView bg = ui.label(opt.badge, 11f, opt.selected ? Ui.CORAL : ui.muted(), true);
                bg.setPadding(ui.dp(7), ui.dp(2), ui.dp(7), ui.dp(2));
                bg.setBackground(ui.round(opt.selected ? Ui.withAlpha(Ui.CORAL, 32) : ui.subtleFill(), 10, 0, 0));
                LinearLayout.LayoutParams blp = new LinearLayout.LayoutParams(-2, -2);
                blp.leftMargin = ui.dp(8);
                row.addView(bg, blp);
            }
            if (opt.selected) {
                ImageView ck = ui.icon(R.drawable.ic_check, 14, Ui.CORAL);
                ((LinearLayout.LayoutParams) ck.getLayoutParams()).leftMargin = ui.dp(6);
                row.addView(ck);
            }
            row.setOnClickListener(v -> {
                if (holder[0] != null) holder[0].dismiss();
                if (opt.onSelect != null) opt.onSelect.run();
            });
            list.addView(row, new LinearLayout.LayoutParams(-1, -2));
        }

        listScroll.addView(list);
        card.addView(listScroll, new LinearLayout.LayoutParams(-1, -2));

        int[] loc = new int[2];
        anchor.getLocationInWindow(loc);
        int screenW = getResources().getDisplayMetrics().widthPixels;
        int popW = Math.min(screenW - ui.dp(32), ui.dp(248));
        int maxH = Math.max(ui.dp(140), loc[1] - ui.dp(72));

        card.measure(
                View.MeasureSpec.makeMeasureSpec(popW, View.MeasureSpec.EXACTLY),
                View.MeasureSpec.makeMeasureSpec(maxH, View.MeasureSpec.AT_MOST));
        int popH = Math.min(card.getMeasuredHeight(), maxH);

        PopupWindow pop = new PopupWindow(card, popW, popH, true);
        holder[0] = pop;
        activePopup = pop;
        pop.setBackgroundDrawable(new ColorDrawable(Color.TRANSPARENT));
        pop.setOutsideTouchable(true);
        pop.setElevation(ui.dp(12));
        pop.setOnDismissListener(() -> {
            if (activePopup == pop) activePopup = null;
        });

        int x = alignRight
                ? Math.max(ui.dp(12), loc[0] + anchor.getWidth() - popW)
                : Math.min(screenW - popW - ui.dp(12), Math.max(ui.dp(12), loc[0]));
        int y = Math.max(ui.dp(48), loc[1] - popH - ui.dp(8));

        card.setPivotX(alignRight ? popW : 0f);
        card.setPivotY(popH);
        card.setScaleX(0.90f);
        card.setScaleY(0.90f);
        card.setTranslationY(ui.dp(10));
        card.setAlpha(0f);

        pop.showAtLocation(anchor, Gravity.NO_GRAVITY, x, y);
        card.animate()
                .scaleX(1f)
                .scaleY(1f)
                .translationY(0f)
                .alpha(1f)
                .setDuration(170)
                .setInterpolator(new DecelerateInterpolator(1.8f))
                .start();
    }

    private static final class DeviceFilterChoice {
        final String key;
        final String label;
        final String platform;
        final boolean lan;
        final int count;
        DeviceFilterChoice(String key, String label, String platform, boolean lan, int count) {
            this.key = key;
            this.label = label;
            this.platform = platform;
            this.lan = lan;
            this.count = count;
        }
    }

    private List<DeviceFilterChoice> collectDeviceChoices(List<ClipItem> hist) {
        List<DeviceFilterChoice> out = new ArrayList<>();
        Set<String> seenKeys = new HashSet<>();
        Set<String> seenNames = new HashSet<>();
        String selfId = SyncPrefs.getDeviceId(this);
        String selfName = SyncPrefs.getDeviceName(this);

        // 1. Online peer devices first (exact device names like Macmini-24G-Home, Xin MacBook Pro 16, Macmini-M4, XIN-PC).
        for (SyncEngine.DeviceInfo d : SyncEngine.get().getRemoteDevices(this)) {
            String key = (d.id != null && !d.id.isEmpty()) ? d.id : d.name;
            String label = (d.name != null && !d.name.isEmpty()) ? d.name : key;
            if (key == null || key.isEmpty()) continue;
            seenKeys.add(key);
            seenNames.add(label.toLowerCase(Locale.US));
            int count = countForDevice(hist, key, label);
            out.add(new DeviceFilterChoice(key, label, d.platform, !d.lanUrl.isEmpty(), count));
        }

        // 2. Any other devices present in history (e.g. this phone itself or offline devices with clips).
        for (ClipItem it : hist) {
            String key = it.deviceKey();
            if (key == null || key.isEmpty()) continue;
            boolean isSelf = (!selfId.isEmpty() && selfId.equals(it.deviceId))
                    || (!selfName.isEmpty() && selfName.equalsIgnoreCase(it.device));
            String label = isSelf
                    ? (selfName.isEmpty() ? "本机" : selfName + "（本机）")
                    : (!it.device.isEmpty() ? it.device : key);
            String nameKey = (!it.device.isEmpty() ? it.device : label).toLowerCase(Locale.US);
            if (seenKeys.contains(key) || seenNames.contains(nameKey)) continue;
            seenKeys.add(key);
            seenNames.add(nameKey);
            int count = countForDevice(hist, key, it.device);
            out.add(new DeviceFilterChoice(key, label, it.platform, false, count));
        }
        return out;
    }

    private int countForDevice(List<ClipItem> hist, String key, String name) {
        int n = 0;
        for (ClipItem it : hist) {
            if (matchesDevice(it, key, name)) n++;
        }
        return n;
    }

    private boolean matchesDevice(ClipItem it, String key, String name) {
        if (key == null || key.isEmpty()) return true;
        if (key.equals(it.deviceKey()) || (!it.deviceId.isEmpty() && key.equals(it.deviceId))) return true;
        String cleanName = name == null ? "" : name.replace("（本机）", "").trim();
        if (!cleanName.isEmpty() && !it.device.isEmpty() && cleanName.equalsIgnoreCase(it.device)) return true;
        return false;
    }

    private void showDeviceFilterDialog() {
        final PinboardStore st = SyncEngine.get().store();
        final List<ClipItem> hist = st.history();
        final List<PopoverOption> opts = new ArrayList<>();

        boolean allSel = deviceFilter.isEmpty() && isMainTab(filter);
        opts.add(new PopoverOption(R.drawable.ic_laptop, ui.muted(), "所有设备", String.valueOf(hist.size()), allSel, false, () -> {
            deviceFilter = "";
            deviceFilterLabel = "";
            deviceFilterPlatform = "";
            if (!isMainTab(filter)) filter = FILTER_ALL;
            shown = PAGE;
            refreshAll();
        }));

        for (final DeviceFilterChoice d : collectDeviceChoices(hist)) {
            boolean sel = d.key.equals(deviceFilter);
            int iconRes = d.lan ? R.drawable.ic_bolt : Ui.platformIconRes(d.platform);
            int tint = d.lan ? Ui.EMERALD : Ui.platformColor(d.platform);
            opts.add(new PopoverOption(iconRes, tint, d.label, String.valueOf(d.count), sel, false, () ->
                    selectDeviceFilter(d.key, d.label, d.platform)));
        }

        boolean hasCustomGroups = false;
        boolean firstGrp = true;
        for (final PinboardStore.Group g : st.groups()) {
            if (!g.builtin) {
                hasCustomGroups = true;
                opts.add(new PopoverOption(R.drawable.ic_thumbtack, ui.muted(), g.name,
                        String.valueOf(st.pinsIn(g.id).size()), g.id.equals(filter), firstGrp, () -> {
                    filter = g.id;
                    deviceFilter = "";
                    deviceFilterLabel = "";
                    deviceFilterPlatform = "";
                    shown = PAGE;
                    refreshAll();
                }));
                firstGrp = false;
            }
        }

        showAnchoredPopover(filterPillBtn, false, hasCustomGroups ? "按设备或分组筛选" : "按设备筛选", opts);
    }

    private void selectDeviceFilter(String dev) {
        selectDeviceFilter(dev, dev, "");
    }

    private void selectDeviceFilter(String key, String label, String platform) {
        deviceFilter = key == null ? "" : key;
        deviceFilterLabel = label == null ? "" : label;
        deviceFilterPlatform = platform == null ? "" : platform;
        if (!isMainTab(filter)) filter = FILTER_ALL;
        shown = PAGE;
        refreshAll();
    }

    private boolean isMainTab(String id) {
        return FILTER_ALL.equals(id) || FILTER_FAV.equals(id) || FILTER_SECRET.equals(id);
    }

    private void showDockMenu() {
        final List<SyncEngine.DeviceInfo> remotes = SyncEngine.get().getRemoteDevices(this);
        final List<PopoverOption> opts = new ArrayList<>();
        boolean allTargets = SyncPrefs.getTargetName(this).isEmpty();
        opts.add(new PopoverOption(R.drawable.ic_send, ui.muted(), "发给所有在线设备", "", allTargets, false, () -> {
            SyncPrefs.setTarget(this, "", "");
            Toast.makeText(this, "已恢复发送给所有设备", Toast.LENGTH_SHORT).show();
            refreshAll();
        }));
        for (final SyncEngine.DeviceInfo d : remotes) {
            boolean cur = isTarget(d);
            boolean lan = !d.lanUrl.isEmpty();
            String badge = lan ? "⚡" : Ui.platformName(d.platform);
            opts.add(new PopoverOption(lan ? R.drawable.ic_bolt : Ui.platformIconRes(d.platform),
                    lan ? Ui.EMERALD : Ui.platformColor(d.platform),
                    d.name, badge, cur, false, () -> {
                SyncPrefs.setTarget(this, d.id, d.name);
                Toast.makeText(this, "已设为定向发送：" + d.name, Toast.LENGTH_SHORT).show();
                refreshAll();
            }));
        }
        opts.add(new PopoverOption(R.drawable.ic_camera, Ui.CORAL, "从相册选图发送（可多选）", "", false, true, this::openGalleryImagePicker));
        opts.add(new PopoverOption(R.drawable.ic_plus, ui.muted(), "手动记录一条拍立贴", "", false, false, this::showAddDialog));
        opts.add(new PopoverOption(R.drawable.ic_refresh, ui.muted(), "刷新同步历史", "", false, false, () -> {
            SyncEngine.get().refreshHistory(this, true);
            Toast.makeText(this, "正在刷新同步历史…", Toast.LENGTH_SHORT).show();
        }));
        showAnchoredPopover(sendFab, true, "发送目标与快捷操作", opts);
    }

    private void openGalleryImagePicker() {
        Intent pick = new Intent(Intent.ACTION_GET_CONTENT);
        pick.setType("image/*");
        pick.addCategory(Intent.CATEGORY_OPENABLE);
        pick.putExtra(Intent.EXTRA_ALLOW_MULTIPLE, true);
        try {
            startActivityForResult(Intent.createChooser(pick, "选择图片发送到其他设备"), REQ_PICK_IMAGES);
        } catch (Exception e) {
            Toast.makeText(this, "无法打开系统相册", Toast.LENGTH_SHORT).show();
        }
    }

    private void sendGalleryImages(final java.util.List<android.net.Uri> uris) {
        final int total = uris.size();
        Toast.makeText(this, total > 1 ? "正在发送 " + total + " 张图片…" : "正在发送图片…", Toast.LENGTH_SHORT).show();
        final android.content.Context app = getApplicationContext();
        final String targetName = SyncPrefs.getTargetName(this);
        new Thread(() -> {
            int sent = 0;
            for (android.net.Uri u : uris) {
                ImageSendHelper.EncodedImage enc = ImageSendHelper.readAndFit(app, u, null);
                if (enc != null) {
                    SyncEngine.get().pushImage(app, enc.bytes, enc.mime);
                    sent++;
                }
            }
            final int okCount = sent;
            runOnUiThread(() -> {
                if (okCount > 0) {
                    String where = targetName.isEmpty() ? "所有在线设备" : targetName;
                    Toast.makeText(this, "已发送 " + okCount + " 张图片给 " + where, Toast.LENGTH_LONG).show();
                } else {
                    Toast.makeText(this, "未能发送图片（请确认已配对并开启同步）", Toast.LENGTH_LONG).show();
                }
                scheduleRefresh();
            });
        }, "PolaClipPickImages").start();
    }

    // ------------------------------------------------------------------ refresh pipeline

    private void scheduleRefresh() {
        h.removeCallbacks(refreshTask);
        h.postDelayed(refreshTask, 50);
    }

    private void refreshAll() {
        boolean paired = SyncPrefs.isPaired(this);
        boolean hasClips = !SyncEngine.get().store().history().isEmpty()
                || !SyncEngine.get().store().pinsIn(FILTER_FAV).isEmpty()
                || !SyncEngine.get().store().pinsIn(FILTER_SECRET).isEmpty();
        boolean showChrome = paired || hasClips;

        refreshHeader(paired);
        rebuildAlertBanner();
        rebuildOtpBanner();
        searchWrap.setVisibility(showChrome ? View.VISIBLE : View.GONE);
        actionFloatRow.setVisibility(showChrome ? View.VISIBLE : View.GONE);
        bottomTabBar.setVisibility(showChrome ? View.VISIBLE : View.GONE);

        if (showChrome) {
            rebuildBottomTabs();
            refreshFloatingChrome(paired);
        }
        rebuildFeed(paired, hasClips);
    }

    private void refreshHeader(boolean paired) {
        SyncEngine eng = SyncEngine.get();
        boolean connected = eng.isConnected();
        boolean e2ee = SyncPrefs.isE2eeActive(this);
        boolean revoked = !SyncPrefs.getRevokedNote(this).isEmpty() && !SyncPrefs.isEnabled(this);

        boolean hasLan = false;
        boolean hasWarning = false;
        for (SyncEngine.DeviceInfo d : eng.getRemoteDevices(this)) {
            if (!d.lanUrl.isEmpty()) hasLan = true;
            if (d.incompatiblePinSync || d.relayReportedLeft) hasWarning = true;
        }
        if (SyncEngine.ROUTE_LAN_DIRECT.equals(eng.getLastRoute())) hasLan = true;

        int dotColor;
        boolean showBolt = false;
        String text;
        String compactText;
        if (revoked) {
            dotColor = Ui.DANGER;
            text = "连接已停止 · 请重新配对";
            compactText = "连接已停止";
        } else if (connected && hasWarning) {
            dotColor = Ui.OCHRE;
            int n = Math.max(1, eng.getOnlineDevices().size());
            text = "在线 · " + n + " 台设备（有版本提示）";
            compactText = n + " 台在线 · 有提示";
        } else if (connected && hasLan) {
            dotColor = Ui.EMERALD;
            showBolt = true;
            int n = Math.max(1, eng.getOnlineDevices().size());
            text = "局域网直连 · " + n + " 台设备已连通";
            compactText = "局域网 · " + n + " 台在线";
        } else if (connected) {
            dotColor = Ui.EMERALD;
            int n = Math.max(1, eng.getOnlineDevices().size());
            text = (e2ee ? "E2EE 在线 · " : "在线 · ") + n + " 台设备已连通";
            compactText = (e2ee ? "E2EE · " : "在线 · ") + n + " 台";
        } else if (paired && SyncPrefs.isEnabled(this)) {
            dotColor = Ui.OCHRE;
            text = eng.isCrossNetworkUnavailable() ? V3Sync.CROSS_NETWORK_UNAVAILABLE + " · 局域网继续同步" : "正在连接 E2EE 中继…";
            compactText = eng.isCrossNetworkUnavailable() ? "局域网同步中" : "正在连接…";
        } else {
            dotColor = ui.faint();
            text = "未配对 · 拍立得式跨端剪贴板";
            compactText = "未配对";
        }

        if (showBolt) {
            statusDot.setVisibility(View.GONE);
            statusBolt.setVisibility(View.VISIBLE);
            statusBolt.setColorFilter(Ui.EMERALD, PorterDuff.Mode.SRC_IN);
        } else {
            statusBolt.setVisibility(View.GONE);
            statusDot.setVisibility(View.VISIBLE);
            statusDot.setBackground(ui.dot(dotColor));
        }
        statusText.setText(text);
        statusText.setTextColor(revoked ? Ui.DANGER : (showBolt ? Ui.EMERALD : ui.muted()));

        if (stickyStatusDot != null && stickyStatusBolt != null && stickyStatusText != null) {
            if (showBolt) {
                stickyStatusDot.setVisibility(View.GONE);
                stickyStatusBolt.setVisibility(View.VISIBLE);
                stickyStatusBolt.setColorFilter(Ui.EMERALD, PorterDuff.Mode.SRC_IN);
            } else {
                stickyStatusBolt.setVisibility(View.GONE);
                stickyStatusDot.setVisibility(View.VISIBLE);
                stickyStatusDot.setBackground(ui.dot(dotColor));
            }
            stickyStatusText.setText(compactText);
            stickyStatusText.setTextColor(revoked ? Ui.DANGER : (showBolt ? Ui.EMERALD : ui.text()));
        }

        updateSettingsCircleBadge(topCircleBtn, revoked);
        updateSettingsCircleBadge(stickySettingsBtn, revoked);
        refreshFeaturePills();
    }

    private void refreshFeaturePills() {
        TempSessionManager m = TempSessionManager.get();
        boolean active = m.isActive();
        long minsLeft = active ? Math.max(0, (m.getExpiresAt() - System.currentTimeMillis()) / 60000) : 0;
        updateTempCircleBadge(tempSessionBtn, active, minsLeft);
        updateTempCircleBadge(stickyTempBtn, active, minsLeft);
        if (updateBtn != null) updateBtn.setVisibility(AppUpdater.get().hasUpdate() ? View.VISIBLE : View.GONE);
    }

    private void updateTempCircleBadge(FrameLayout btn, boolean active, long minsLeft) {
        if (btn == null) return;
        btn.setContentDescription(active ? "临时组队进行中，剩余 " + minsLeft + " 分钟" : "临时组队");
        Object[] refs = (Object[]) btn.getTag();
        if (refs != null) {
            ImageView iv = (ImageView) refs[0];
            View dot = (View) refs[1];
            iv.setImageResource(R.drawable.ic_temp_group);
            iv.setColorFilter(active ? Ui.EMERALD : ui.text(), PorterDuff.Mode.SRC_IN);
            if (active) {
                dot.setBackground(ui.oval(Ui.EMERALD, ui.bg(), 2));
                dot.setVisibility(View.VISIBLE);
            } else {
                dot.setVisibility(View.GONE);
            }
        }
    }

    private void updateSettingsCircleBadge(FrameLayout btn, boolean revoked) {
        if (btn == null) return;
        Object[] refs = (Object[]) btn.getTag();
        if (refs != null) {
            ImageView iv = (ImageView) refs[0];
            View dot = (View) refs[1];
            iv.setImageResource(R.drawable.ic_settings);
            iv.setColorFilter(ui.text(), PorterDuff.Mode.SRC_IN);
            if (revoked) {
                dot.setBackground(ui.oval(Ui.DANGER, ui.bg(), 2));
                dot.setVisibility(View.VISIBLE);
            } else {
                dot.setVisibility(View.GONE);
            }
        }
    }

    private void refreshFloatingChrome(boolean paired) {
        PinboardStore st = SyncEngine.get().store();
        boolean filtered = !deviceFilter.isEmpty() || !isMainTab(filter);
        String pillText = "所有设备";
        int iconRes = R.drawable.ic_laptop;
        if (!isMainTab(filter)) {
            PinboardStore.Group g = st.group(filter);
            pillText = g != null ? g.name : "分组";
            iconRes = R.drawable.ic_thumbtack;
        } else if (!deviceFilter.isEmpty()) {
            pillText = !deviceFilterLabel.isEmpty() ? deviceFilterLabel : deviceFilter;
            iconRes = Ui.platformIconRes(deviceFilterPlatform);
        }
        filterPillLabel.setText(pillText);
        filterPillLabel.setTextColor(filtered ? Ui.CORAL : ui.text());
        filterPillIcon.setImageResource(iconRes);
        filterPillIcon.setColorFilter(filtered ? Ui.CORAL : ui.muted(), PorterDuff.Mode.SRC_IN);
        int glassFill = ui.dark ? Color.parseColor("#EB262522") : Color.parseColor("#F5FDFCF8");
        filterPillBtn.setBackground(filtered
                ? ui.round(Ui.withAlpha(Ui.CORAL, ui.dark ? 42 : 24), 22, Ui.withAlpha(Ui.CORAL, 120), 1)
                : ui.round(glassFill, 22, ui.border(), 1));

        boolean outbound = SyncPrefs.isOutboundSyncEnabled(this);
        String tn = SyncPrefs.getTargetName(this);
        sendFabIcon.setImageResource(paired ? R.drawable.ic_send : R.drawable.ic_qr);
        sendFab.setAlpha(!paired || outbound ? 1f : 0.55f);
        sendFabDot.setVisibility(paired && !tn.isEmpty() ? View.VISIBLE : View.GONE);
    }

    private void rebuildAlertBanner() {
        alertBox.removeAllViews();
        PinboardStore st = null;
        try { st = SyncEngine.get().store(); } catch (Exception ignored) {}
        if (st != null && st.isLocked()) {
            // The on-disk vault/history could not be decrypted or parsed — surface it loudly, never silently.
            alertBox.setVisibility(View.VISIBLE);
            LinearLayout row = new LinearLayout(this);
            row.setOrientation(LinearLayout.HORIZONTAL);
            row.setGravity(Gravity.CENTER_VERTICAL);
            row.setPadding(ui.dp(14), ui.dp(12), ui.dp(12), ui.dp(12));
            row.setBackground(ui.round(Ui.withAlpha(Ui.DANGER, 22), 14, Ui.withAlpha(Ui.DANGER, 55), 1));
            TextView tv = ui.label("本机常驻库已锁定 · 已停止写入以保护原数据", 12.5f, Ui.DANGER, true);
            row.addView(tv, new LinearLayout.LayoutParams(0, -2, 1f));
            TextView btn = ui.label("去处理", 12f, Ui.DANGER, true);
            btn.setPadding(ui.dp(10), ui.dp(6), ui.dp(10), ui.dp(6));
            btn.setBackground(ui.round(Ui.withAlpha(Ui.DANGER, 30), 14, 0, 0));
            btn.setOnClickListener(v -> startActivity(new Intent(this, SettingsActivity.class)));
            row.addView(btn);
            alertBox.addView(row);
            return;
        }
        String revoked = SyncPrefs.getRevokedNote(this);
        if (revoked.isEmpty() || SyncPrefs.isEnabled(this)) {
            alertBox.setVisibility(View.GONE);
            return;
        }
        alertBox.setVisibility(View.VISIBLE);
        LinearLayout row = new LinearLayout(this);
        row.setOrientation(LinearLayout.HORIZONTAL);
        row.setGravity(Gravity.CENTER_VERTICAL);
        row.setPadding(ui.dp(14), ui.dp(12), ui.dp(12), ui.dp(12));
        row.setBackground(ui.round(Ui.withAlpha(Ui.DANGER, 22), 14, Ui.withAlpha(Ui.DANGER, 55), 1));
        TextView tv = ui.label(revoked, 12.5f, Ui.DANGER, true);
        row.addView(tv, new LinearLayout.LayoutParams(0, -2, 1f));
        TextView btn = ui.label("去配对", 12f, Ui.DANGER, true);
        btn.setPadding(ui.dp(10), ui.dp(6), ui.dp(10), ui.dp(6));
        btn.setBackground(ui.round(Ui.withAlpha(Ui.DANGER, 30), 14, 0, 0));
        btn.setOnClickListener(v -> startActivity(new Intent(this, SettingsActivity.class)));
        row.addView(btn);
        alertBox.addView(row);
    }

    /** Top verification-code hero card (mirrors iOS OTPBanner; stays until replaced or dismissed, no forced burn). */
    private void rebuildOtpBanner() {
        if (otpBox == null) return;
        otpBox.removeAllViews();
        final SyncEngine.LastOtp otp = SyncEngine.get().getLastOtp();
        if (otp == null || otp.code == null || otp.code.isEmpty()) {
            otpBox.setVisibility(View.GONE);
            return;
        }
        otpBox.setVisibility(View.VISIBLE);

        LinearLayout card = new LinearLayout(this);
        card.setOrientation(LinearLayout.VERTICAL);
        card.setPadding(ui.dp(16), ui.dp(14), ui.dp(16), ui.dp(14));
        card.setBackground(ui.round(ui.surface(), 18, Ui.withAlpha(Ui.CORAL, 110), 1.3f));
        ui.softCardShadow(card, 4);

        // Top row: bolt icon + source & time | dismiss pill ("收起")
        LinearLayout top = new LinearLayout(this);
        top.setOrientation(LinearLayout.HORIZONTAL);
        top.setGravity(Gravity.CENTER_VERTICAL);

        ImageView bolt = ui.icon(R.drawable.ic_bolt, 15, Ui.CORAL);
        ((LinearLayout.LayoutParams) bolt.getLayoutParams()).rightMargin = ui.dp(6);
        top.addView(bolt);

        String who = otp.source.isEmpty() ? "短信通知" : otp.source;
        String rel = ClipFormat.relativeTime(System.currentTimeMillis(), otp.timeMs);
        String prefix = otp.fromRemote ? "收到验证码 · " : "短信验证码 · ";
        TextView headTv = ui.label(prefix + who + (rel.isEmpty() ? "" : " · " + rel), 12.5f, ui.text(), true);
        headTv.setSingleLine(true);
        headTv.setEllipsize(TextUtils.TruncateAt.END);
        top.addView(headTv, new LinearLayout.LayoutParams(0, -2, 1f));

        TextView dismiss = ui.label("收起", 12f, Ui.CORAL, true);
        dismiss.setPadding(ui.dp(12), ui.dp(5), ui.dp(12), ui.dp(5));
        dismiss.setBackground(ui.round(Ui.withAlpha(Ui.CORAL, 34), 14, 0, 0));
        dismiss.setOnClickListener(v -> {
            copiedOtpCode = "";
            SyncEngine.get().clearLastOtp();
        });
        top.addView(dismiss);
        card.addView(top);

        // Middle row: big bold spaced digits | emerald status/copy pill
        LinearLayout mid = new LinearLayout(this);
        mid.setOrientation(LinearLayout.HORIZONTAL);
        mid.setGravity(Gravity.CENTER_VERTICAL);
        mid.setPadding(0, ui.dp(10), 0, ui.dp(12));

        TextView codeTv = ui.label(otp.code, 31f, ui.text(), true);
        codeTv.setTypeface(android.graphics.Typeface.create(android.graphics.Typeface.MONOSPACE, android.graphics.Typeface.BOLD));
        codeTv.setLetterSpacing(0.22f);
        codeTv.setSingleLine(true);
        mid.addView(codeTv, new LinearLayout.LayoutParams(0, -2, 1f));

        boolean isCopied = otp.code.equals(copiedOtpCode) || (otp.fromRemote && SyncPrefs.isRemoteOverwrite(this));
        String badgeLabel = isCopied ? "已复制到本机" : (otp.pushedToRemote ? "已直达电脑" : "点按复制");
        TextView statusBadge = ui.label(badgeLabel, 12f, Ui.EMERALD, true);
        statusBadge.setPadding(ui.dp(12), ui.dp(6), ui.dp(12), ui.dp(6));
        statusBadge.setBackground(ui.round(Ui.withAlpha(Ui.EMERALD, 32), 14, 0, 0));
        mid.addView(statusBadge);
        card.addView(mid);

        // Bottom crisp coral accent bar (mirrors iOS OTPBanner bottom visual bar)
        View accentBar = new View(this);
        accentBar.setBackground(ui.round(Ui.CORAL, 3, 0, 0));
        card.addView(accentBar, new LinearLayout.LayoutParams(-1, ui.dp(4)));

        card.setOnClickListener(v -> {
            ClipActions.copyText(this, otp.code, true);
            copiedOtpCode = otp.code;
            Toast.makeText(this, "验证码已复制到本机剪贴板", Toast.LENGTH_SHORT).show();
            rebuildOtpBanner();
        });

        otpBox.addView(card);
    }

    /** Fixed equal-width 3-tab bottom navigation (全部 / 常用 / 密钥) with live counts. */
    private void rebuildBottomTabs() {
        bottomTabBar.removeAllViews();
        PinboardStore st = SyncEngine.get().store();
        addBottomTab(FILTER_ALL, 0, "全部", st.history().size());
        addBottomTab(FILTER_FAV, R.drawable.ic_thumbtack, "常用", st.pinsIn(FILTER_FAV).size());
        addBottomTab(FILTER_SECRET, R.drawable.ic_lock, "密钥", st.pinsIn(FILTER_SECRET).size());
    }

    private void addBottomTab(final String id, int iconRes, String label, int count) {
        boolean sel = id.equals(filter);
        LinearLayout tab = new LinearLayout(this);
        tab.setOrientation(LinearLayout.HORIZONTAL);
        tab.setGravity(Gravity.CENTER);
        tab.setClickable(true);
        tab.setFocusable(true);
        tab.setMinimumHeight(ui.dp(wide ? 44 : 40));
        tab.setPadding(ui.dp(8), ui.dp(wide ? 9 : 7), ui.dp(8), ui.dp(wide ? 9 : 7));
        tab.setBackground(sel ? ui.round(Ui.CORAL, 20, 0, 0) : null);

        int fg = sel ? Color.WHITE : ui.muted();
        if (iconRes != 0) {
            ImageView ic = ui.icon(iconRes, 14, fg);
            ((LinearLayout.LayoutParams) ic.getLayoutParams()).rightMargin = ui.dp(5);
            tab.addView(ic);
        }
        TextView tv = ui.label(label, 13.5f, sel ? Color.WHITE : ui.text(), true);
        tv.setSingleLine(true);
        tab.addView(tv);

        if (count > 0) {
            TextView badge = ui.label(String.valueOf(count), 10.5f, sel ? Color.WHITE : ui.muted(), true);
            badge.setSingleLine(true);
            badge.setPadding(ui.dp(6), ui.dp(1.5f), ui.dp(6), ui.dp(1.5f));
            badge.setBackground(ui.round(sel ? 0x38FFFFFF : ui.subtleFill(), 10, 0, 0));
            LinearLayout.LayoutParams blp = new LinearLayout.LayoutParams(-2, -2);
            blp.leftMargin = ui.dp(5);
            tab.addView(badge, blp);
        }

        tab.setOnClickListener(v -> {
            if (id.equals(filter)) {
                feedScroll.smoothScrollTo(0, 0);
                return;
            }
            filter = id;
            shown = PAGE;
            refreshAll();
        });
        bottomTabBar.addView(tab, new LinearLayout.LayoutParams(0, -2, 1f));
    }

    private int countPlatform(List<ClipItem> hist, String key) {
        int n = 0;
        for (ClipItem it : hist) {
            if (matchesPlatform(it.platform, key)) n++;
        }
        return n;
    }

    private boolean matchesPlatform(String plat, String key) {
        String p = plat == null ? "" : plat.toLowerCase(Locale.ROOT);
        if ("mac".equals(key)) return p.contains("mac") || p.contains("darwin");
        if ("win".equals(key)) return p.contains("win");
        if ("ios".equals(key)) return p.contains("ios") || p.contains("iphone") || p.contains("ipad");
        if ("android".equals(key)) return p.contains("android");
        return false;
    }

    private boolean isTarget(SyncEngine.DeviceInfo d) {
        String tid = SyncPrefs.getTargetId(this);
        String tn = SyncPrefs.getTargetName(this);
        if (!tid.isEmpty()) return tid.equalsIgnoreCase(d.id);
        return !tn.isEmpty() && tn.equalsIgnoreCase(d.name);
    }

    // ------------------------------------------------------------------ Feed & Hero

    private static final class Entry {
        final ClipItem item;
        final PinboardStore.Pin pin;
        Entry(ClipItem item, PinboardStore.Pin pin) { this.item = item; this.pin = pin; }
    }

    private List<Entry> collect() {
        PinboardStore st = SyncEngine.get().store();
        List<Entry> out = new ArrayList<>();
        if (FILTER_ALL.equals(filter)) {
            for (ClipItem it : PinboardStore.filter(st.history(), query, "")) {
                if (dismissedKeys.contains(it.key())) continue;
                if (!deviceFilter.isEmpty() && !matchesDevice(it, deviceFilter, deviceFilterLabel)) continue;
                out.add(new Entry(it, null));
            }
        } else {
            for (PinboardStore.Pin p : st.filterPins(filter, query, "")) {
                if (dismissedKeys.contains(p.item.key())) continue;
                if (!deviceFilter.isEmpty() && !matchesDevice(p.item, deviceFilter, deviceFilterLabel)) continue;
                out.add(new Entry(p.item, p));
            }
        }
        return out;
    }

    private void rebuildFeed() {
        boolean paired = SyncPrefs.isPaired(this);
        boolean hasClips = !SyncEngine.get().store().history().isEmpty();
        rebuildFeed(paired, hasClips);
    }

    private void rebuildFeed(boolean paired, boolean hasClips) {
        feedBox.removeAllViews();
        final PinboardStore st = SyncEngine.get().store();

        // Clean Unpaired Darkroom Hero Showcase (1:1 aligned with iOS sim-new-empty.png!)
        if (!paired && !hasClips) {
            feedBox.addView(buildUnpairedHero());
            return;
        }

        List<Entry> entries = collect();
        if (entries.isEmpty()) {
            feedBox.addView(buildEmptyCard(paired));
            return;
        }

        int colCount = screenWidthDp >= 840 ? 3 : (wide ? 2 : 1);
        LinearLayout[] cols = new LinearLayout[colCount];
        int[] heights = new int[colCount];
        if (colCount > 1) {
            LinearLayout rowBox = new LinearLayout(this);
            rowBox.setOrientation(LinearLayout.HORIZONTAL);
            rowBox.setClipChildren(false);
            // 20dp hinge-safe center gutter for 2-col Fold 8 portrait; 16dp gallery gutters for 3-col landscape
            int halfGap = ui.dp(colCount == 2 ? 10 : 8);
            for (int k = 0; k < colCount; k++) {
                cols[k] = newColumn();
                LinearLayout.LayoutParams clp = new LinearLayout.LayoutParams(0, -2, 1f);
                if (k > 0) clp.leftMargin = halfGap;
                if (k < colCount - 1) clp.rightMargin = halfGap;
                rowBox.addView(cols[k], clp);
            }
            feedBox.addView(rowBox);
        } else {
            cols[0] = newColumn();
            feedBox.addView(cols[0], new LinearLayout.LayoutParams(-1, -2));
        }

        final ClipCards.Callbacks cb = new ClipCards.Callbacks() {
            @Override public void onOpen(ClipItem item, PinboardStore.Pin pin, PolaroidCard card) {
                ClipDetailSheet.show(MainActivity.this, item, pin, MainActivity.this::scheduleRefresh);
            }
            @Override public void onQuickCopy(ClipItem item, PolaroidCard card) {
                if (item.isImage()) {
                    ClipActions.copyItem(MainActivity.this, item, ok -> { if (ok) card.flashCopied(); });
                } else {
                    ClipActions.copyItem(MainActivity.this, item, null);
                    card.flashCopied();
                }
            }
            @Override public void onSecretCopy(ClipItem item, PinboardStore.Pin pin, PolaroidCard card) {
                final String remark = pin != null ? pin.title : "";
                SecretCopyGate.authorize(MainActivity.this, () -> {
                    ClipActions.copyConcealed(MainActivity.this, item.text, remark);
                    card.flashCopied();
                });
            }
            @Override public void onTogglePin(ClipItem item, PinboardStore.Pin pin) {
                final PinboardStore store = SyncEngine.get().store();
                final boolean sec = SyncEngine.isEffectiveSecret(MainActivity.this, item);
                final String targetGroup = sec ? PinboardStore.GROUP_SECRET : PinboardStore.GROUP_FAV;
                final PinboardStore.Pin existing = pin != null ? pin : store.findPin(item, targetGroup);
                if (existing != null) {
                    store.unpin(existing.id);
                    Toast.makeText(MainActivity.this, "已取消收藏", Toast.LENGTH_SHORT).show();
                    SyncEngine.get().scheduleSave();
                    scheduleRefresh();
                } else if (sec) {
                    // Secrets get a 备注名 first — it's what the CONFIDENTIAL card shows in plaintext.
                    ClipActions.promptSecretRemark(MainActivity.this, item, "", title -> {
                        store.pin(item, PinboardStore.GROUP_SECRET, title);
                        Toast.makeText(MainActivity.this, "已收藏到「密钥」", Toast.LENGTH_SHORT).show();
                        SyncEngine.get().scheduleSave();
                        scheduleRefresh();
                    });
                } else {
                    store.pin(item, targetGroup, "");
                    Toast.makeText(MainActivity.this, "已收藏", Toast.LENGTH_SHORT).show();
                    SyncEngine.get().scheduleSave();
                    scheduleRefresh();
                }
            }
            @Override public void onDismiss(ClipItem item, PinboardStore.Pin pin) {
                String key = item.key();
                dismissedKeys.add(key);
                lastDismissedKey = key;
                h.removeCallbacks(hideUndoTask);
                if (undoBar != null) undoBar.setVisibility(View.VISIBLE);
                h.postDelayed(hideUndoTask, 3500);
                scheduleRefresh();
            }
        };

        int total = entries.size();
        int limit = Math.min(total, shown);
        for (int i = 0; i < limit; i++) {
            Entry e = entries.get(i);
            int c = 0;
            for (int k = 1; k < cols.length; k++) if (heights[k] < heights[c]) c = k;
            List<PinboardStore.Group> tags = null;
            if (e.pin == null) {
                List<String> ids = st.groupsOf(e.item);
                if (!ids.isEmpty()) {
                    tags = new ArrayList<>();
                    for (String id : ids) { PinboardStore.Group g = st.group(id); if (g != null) tags.add(g); }
                }
            }
            View card = ClipCards.build(ui, e.item, e.pin, tags, false, i, cb);
            LinearLayout.LayoutParams lp = new LinearLayout.LayoutParams(-1, -2);
            lp.bottomMargin = ui.dp(16);
            cols[c].addView(card, lp);
            heights[c] += estimateHeight(e.item);
        }
        if (total > limit) {
            LinearLayout more = ui.actionButton(0, "显示更多（还有 " + (total - limit) + " 条）", 0);
            more.setOnClickListener(v -> { shown += PAGE; rebuildFeed(); });
            feedBox.addView(more, ui.fullWidth(2));
        }
    }

    /** Custom darkroom aperture viewfinder canvas (concentric white aperture rings). */
    private static final class ApertureRingCanvas extends View {
        private final Paint ring1 = new Paint(Paint.ANTI_ALIAS_FLAG);
        private final Paint ring2 = new Paint(Paint.ANTI_ALIAS_FLAG);
        private final float dp;

        ApertureRingCanvas(Context ctx) {
            super(ctx);
            dp = ctx.getResources().getDisplayMetrics().density;
            ring1.setStyle(Paint.Style.STROKE);
            ring1.setColor(0x14FFFFFF);
            ring1.setStrokeWidth(Math.max(1f, dp));
            ring2.setStyle(Paint.Style.STROKE);
            ring2.setColor(0x20FFFFFF);
            ring2.setStrokeWidth(Math.max(1f, dp));
        }

        @Override
        protected void onDraw(Canvas c) {
            float cx = getWidth() / 2f;
            float cy = getHeight() / 2f;
            c.drawCircle(cx, cy, 76 * dp, ring1);
            c.drawCircle(cx, cy, 52 * dp, ring2);
        }
    }

    /** Tactile Polaroid Instant-Film Darkroom Hero Showcase (1:1 aligned with iOS sim-new-empty.png). */
    private View buildUnpairedHero() {
        LinearLayout wrap = new LinearLayout(this);
        wrap.setOrientation(LinearLayout.VERTICAL);
        wrap.setClipChildren(false);
        wrap.setClipToPadding(false);

        // 1. Tactile Polaroid Print Hero Card
        LinearLayout heroCard = new LinearLayout(this);
        heroCard.setOrientation(LinearLayout.VERTICAL);
        heroCard.setBackground(ui.round(ui.surface(), 18, ui.border(), 1));
        ui.softCardShadow(heroCard, 9);

        // Darkroom viewfinder upper frame
        FrameLayout vf = new FrameLayout(this);
        GradientDrawable darkroom = new GradientDrawable(GradientDrawable.Orientation.TL_BR,
                new int[]{Color.parseColor("#1E1E20"), Color.parseColor("#302E2B")});
        darkroom.setCornerRadius(ui.dp(11));
        vf.setBackground(darkroom);
        vf.setOutlineProvider(ViewOutlineProvider.BACKGROUND);
        vf.setClipToOutline(true);

        vf.addView(new ApertureRingCanvas(this), new FrameLayout.LayoutParams(-1, -1));

        LinearLayout center = new LinearLayout(this);
        center.setOrientation(LinearLayout.VERTICAL);
        center.setGravity(Gravity.CENTER);

        FrameLayout shutterCircle = new FrameLayout(this);
        shutterCircle.setBackground(ui.oval(Ui.withAlpha(Ui.CORAL, 46), 0, 0));
        shutterCircle.addView(ui.icon(R.drawable.ic_aperture, 30, Ui.CORAL),
                new FrameLayout.LayoutParams(ui.dp(30), ui.dp(30), Gravity.CENTER));
        center.addView(shutterCircle, new LinearLayout.LayoutParams(ui.dp(64), ui.dp(64)));

        TextView tagline = ui.label("跨端剪贴板 · 像拍立得一样显影", 14.5f, Color.parseColor("#EBF7F4EE"), true);
        tagline.setGravity(Gravity.CENTER);
        tagline.setPadding(0, ui.dp(14), 0, 0);
        center.addView(tagline, new LinearLayout.LayoutParams(-2, -2));

        vf.addView(center, new FrameLayout.LayoutParams(-1, -1, Gravity.CENTER));

        LinearLayout.LayoutParams vflp = new LinearLayout.LayoutParams(-1, ui.dp(190));
        vflp.setMargins(ui.dp(14), ui.dp(14), ui.dp(14), 0);
        heroCard.addView(vf, vflp);

        // Wide Polaroid white bottom chin
        LinearLayout chin = new LinearLayout(this);
        chin.setOrientation(LinearLayout.HORIZONTAL);
        chin.setGravity(Gravity.CENTER_VERTICAL);
        chin.setPadding(ui.dp(16), ui.dp(16), ui.dp(16), ui.dp(16));

        LinearLayout chinLeft = new LinearLayout(this);
        chinLeft.setOrientation(LinearLayout.VERTICAL);
        chinLeft.addView(ui.label("PolaClip · 你的边缘暗袋", 15f, ui.text(), true));
        TextView sub = ui.label("Mac · Windows · Android · iPhone 无缝同步", 12f, ui.muted(), false);
        sub.setPadding(0, ui.dp(3), 0, 0);
        chinLeft.addView(sub);
        chin.addView(chinLeft, new LinearLayout.LayoutParams(0, -2, 1f));
        chin.addView(ui.vermilionDash(24, 4f));
        heroCard.addView(chin);

        // Action column (trust badges + 2 CTAs + quick links + disclaimer)
        LinearLayout actionsCol = new LinearLayout(this);
        actionsCol.setOrientation(LinearLayout.VERTICAL);
        actionsCol.setClipChildren(false);
        actionsCol.setClipToPadding(false);

        // 2. Three trust badges (exact iOS symmetry)
        LinearLayout badges = new LinearLayout(this);
        badges.setOrientation(LinearLayout.HORIZONTAL);
        LinearLayout b1 = trustBadge(R.drawable.ic_shield_lock, "仅本机 Keystore", Ui.EMERALD);
        LinearLayout b2 = trustBadge(R.drawable.ic_cloud, "E2EE 加密中继", Ui.COBALT);
        LinearLayout b3 = trustBadge(R.drawable.ic_radar, "局域网直连", Ui.CORAL);
        LinearLayout.LayoutParams blp1 = new LinearLayout.LayoutParams(0, -2, 1f);
        blp1.rightMargin = ui.dp(8);
        LinearLayout.LayoutParams blp2 = new LinearLayout.LayoutParams(0, -2, 1f);
        blp2.rightMargin = ui.dp(8);
        badges.addView(b1, blp1);
        badges.addView(b2, blp2);
        badges.addView(b3, new LinearLayout.LayoutParams(0, -2, 1f));
        actionsCol.addView(badges, new LinearLayout.LayoutParams(-1, -2));

        // 3. Two generous full-width CTAs
        LinearLayout scanBtn = ui.actionButton(R.drawable.ic_qr, "扫描桌面端配对二维码", 2);
        scanBtn.setMinimumHeight(ui.dp(52));
        scanBtn.setOnClickListener(v -> startActivityForResult(new Intent(this, QrScanActivity.class), REQ_QR_SCAN));
        actionsCol.addView(scanBtn, ui.fullWidth(16));

        LinearLayout pasteBtn = ui.actionButton(R.drawable.ic_copy, "一键粘贴剪贴板邀请链接", 0);
        pasteBtn.setMinimumHeight(ui.dp(50));
        pasteBtn.setOnClickListener(v -> pastePairingFromClipboard());
        actionsCol.addView(pasteBtn, ui.fullWidth(10));

        // 4. Clean understated secondary links
        LinearLayout links = new LinearLayout(this);
        links.setOrientation(LinearLayout.HORIZONTAL);
        links.setGravity(Gravity.CENTER);
        links.setPadding(0, ui.dp(14), 0, ui.dp(4));

        TextView createRoom = ui.label("创建 E2EE 同步组", 12.5f, Ui.CORAL, true);
        createRoom.setPadding(ui.dp(10), ui.dp(6), ui.dp(10), ui.dp(6));
        createRoom.setOnClickListener(v -> startActivity(new Intent(this, SettingsActivity.class)));
        links.addView(createRoom);

        links.addView(ui.label("·", 12.5f, ui.faint(), false));

        TextView lanPair = ui.label("局域网发现", 12.5f, ui.muted(), true);
        lanPair.setPadding(ui.dp(10), ui.dp(6), ui.dp(10), ui.dp(6));
        lanPair.setOnClickListener(v -> startActivity(new Intent(this, SettingsActivity.class)));
        links.addView(lanPair);

        links.addView(ui.label("·", 12.5f, ui.faint(), false));

        TextView addLocal = ui.label("手动记一条", 12.5f, ui.muted(), true);
        addLocal.setPadding(ui.dp(10), ui.dp(6), ui.dp(10), ui.dp(6));
        addLocal.setOnClickListener(v -> showAddDialog());
        links.addView(addLocal);
        actionsCol.addView(links);

        // 5. Concise E2EE privacy caption
        TextView cap = ui.label(V3Pairing.E2EE_DISCLAIMER, 11.5f, ui.faint(), false);
        cap.setGravity(Gravity.CENTER);
        cap.setLineSpacing(ui.dp(3), 1f);
        cap.setPadding(ui.dp(10), ui.dp(8), ui.dp(10), 0);
        actionsCol.addView(cap);

        if (screenWidthDp >= 680) {
            // Fold 8 unfolded: side-by-side Polaroid Darkroom Hero (fits 704dp/932dp in a single screen!)
            wrap.setOrientation(LinearLayout.HORIZONTAL);
            wrap.setGravity(Gravity.CENTER_VERTICAL);
            wrap.setPadding(0, ui.dp(12), 0, ui.dp(12));
            LinearLayout.LayoutParams leftLp = new LinearLayout.LayoutParams(0, -2, 1.05f);
            leftLp.rightMargin = ui.dp(12);
            wrap.addView(heroCard, leftLp);
            LinearLayout.LayoutParams rightLp = new LinearLayout.LayoutParams(0, -2, 0.95f);
            rightLp.leftMargin = ui.dp(12);
            wrap.addView(actionsCol, rightLp);
        } else {
            wrap.addView(heroCard, new LinearLayout.LayoutParams(-1, -2));
            wrap.addView(actionsCol, ui.fullWidth(18));
        }

        return wrap;
    }

    private LinearLayout trustBadge(int iconRes, String title, int tint) {
        LinearLayout b = new LinearLayout(this);
        b.setOrientation(LinearLayout.HORIZONTAL);
        b.setGravity(Gravity.CENTER);
        b.setPadding(ui.dp(6), ui.dp(9), ui.dp(6), ui.dp(9));
        b.setBackground(ui.round(ui.surface(), 11, ui.border(), 1));
        ui.softCardShadow(b, 1.5f);
        ImageView iv = ui.icon(iconRes, 13, tint);
        ((LinearLayout.LayoutParams) iv.getLayoutParams()).rightMargin = ui.dp(4);
        b.addView(iv);
        TextView tv = ui.label(title, 10.5f, ui.text(), true);
        tv.setSingleLine(true);
        tv.setEllipsize(TextUtils.TruncateAt.END);
        b.addView(tv);
        return b;
    }

    private View buildEmptyCard(boolean paired) {
        LinearLayout p = ui.panel();
        p.setGravity(Gravity.CENTER_HORIZONTAL);
        p.setPadding(ui.dp(22), ui.dp(28), ui.dp(22), ui.dp(24));

        FrameLayout icWrap = new FrameLayout(this);
        icWrap.setBackground(ui.oval(Ui.withAlpha(Ui.CORAL, 28), 0, 0));
        icWrap.addView(ui.icon(query.trim().isEmpty() ? R.drawable.ic_camera : R.drawable.ic_search, 24, Ui.CORAL),
                new FrameLayout.LayoutParams(ui.dp(24), ui.dp(24), Gravity.CENTER));
        p.addView(icWrap, new LinearLayout.LayoutParams(ui.dp(54), ui.dp(54)));

        String title, body;
        boolean hasFilter = !FILTER_ALL.equals(filter) || !deviceFilter.isEmpty();
        if (!query.trim().isEmpty()) {
            title = "没有找到匹配的卡片";
            body = "试试更短的关键词，或切换回「全部」。";
        } else if (hasFilter) {
            title = "这个分类还没有卡片";
            body = "点卡片底部的图钉即可收藏，或切换回「全部」查看全部同步记录。";
        } else {
            title = "暗袋已就绪，等待第一张显影卡片";
            body = "在 Mac / Windows 复制文本、链接或截图，会立刻浮现在这里；也可以点右下角按钮把手机剪贴板发过去。";
        }

        TextView t = ui.label(title, 15.5f, ui.text(), true);
        t.setGravity(Gravity.CENTER);
        t.setPadding(0, ui.dp(14), 0, ui.dp(6));
        p.addView(t);

        TextView b = ui.label(body, 12.5f, ui.muted(), false);
        b.setGravity(Gravity.CENTER);
        b.setLineSpacing(ui.dp(3), 1f);
        p.addView(b);

        if (hasFilter || !query.trim().isEmpty()) {
            TextView reset = ui.label("查看全部", 13f, Ui.CORAL, true);
            reset.setPadding(ui.dp(14), ui.dp(12), ui.dp(14), ui.dp(4));
            reset.setOnClickListener(v -> {
                filter = FILTER_ALL;
                deviceFilter = "";
                deviceFilterLabel = "";
                deviceFilterPlatform = "";
                query = "";
                searchInput.setText("");
                refreshAll();
            });
            p.addView(reset);
        }
        return p;
    }

    private void pastePairingFromClipboard() {
        ClipboardManager cm = (ClipboardManager) getSystemService(CLIPBOARD_SERVICE);
        if (cm == null || !cm.hasPrimaryClip()) {
            Toast.makeText(this, "剪贴板为空", Toast.LENGTH_SHORT).show();
            return;
        }
        ClipData clip = cm.getPrimaryClip();
        CharSequence cs = (clip != null && clip.getItemCount() > 0) ? clip.getItemAt(0).coerceToText(this) : null;
        String raw = cs == null ? "" : cs.toString();
        if (PairingUi.looksLikePairing(raw)) {
            PairingUi.handleIncoming(this, raw, this::scheduleRefresh);
        } else {
            Toast.makeText(this, "剪贴板中没有 polaclip://v3/pair 邀请链接", Toast.LENGTH_LONG).show();
        }
    }

    private LinearLayout newColumn() {
        LinearLayout l = new LinearLayout(this);
        l.setOrientation(LinearLayout.VERTICAL);
        l.setClipChildren(false);
        return l;
    }

    private int estimateHeight(ClipItem r) {
        if (r.isImage()) return 220;
        if (SyncEngine.isEffectiveSecret(this, r)) return 145;
        if (r.isLink()) return 155;
        return 135 + Math.min(5, 1 + r.text.length() / 32) * 18;
    }

    // ------------------------------------------------------------------ manual note dialog

    private void showAddDialog() {
        final PinboardStore st = SyncEngine.get().store();
        final PinboardStore.Group inGroup = FILTER_ALL.equals(filter) ? null : st.group(filter);
        LinearLayout box = new LinearLayout(this);
        box.setOrientation(LinearLayout.VERTICAL);
        box.setPadding(ui.dp(22), ui.dp(8), ui.dp(22), 0);
        final EditText et = new EditText(this);
        et.setHint(inGroup == null ? "写点什么，或粘贴一段文字…" : "写点什么，会直接收藏到「" + inGroup.name + "」");
        et.setMinLines(4);
        et.setGravity(Gravity.TOP);
        et.setInputType(InputType.TYPE_CLASS_TEXT | InputType.TYPE_TEXT_FLAG_MULTI_LINE);
        box.addView(et);
        AlertDialog.Builder b = new AlertDialog.Builder(this)
                .setTitle("手动记录拍立贴")
                .setView(box)
                .setPositiveButton("保存", (d, w) -> addNote(et.getText().toString(), false, inGroup))
                .setNegativeButton("取消", null);
        if (SyncPrefs.isEnabled(this)) b.setNeutralButton("保存并发送", (d, w) -> addNote(et.getText().toString(), true, inGroup));
        b.show();
    }

    private void addNote(String text, boolean send, PinboardStore.Group group) {
        ClipItem it = SyncEngine.get().addLocalNote(this, text, send);
        if (it == null) {
            Toast.makeText(this, "内容为空", Toast.LENGTH_SHORT).show();
            return;
        }
        if (group != null) SyncEngine.get().store().pin(it, group.id, "");
        SyncEngine.get().scheduleSave();
        Toast.makeText(this, send ? "已保存并发送" : "已显影到暗袋", Toast.LENGTH_SHORT).show();
        scheduleRefresh();
    }
}
