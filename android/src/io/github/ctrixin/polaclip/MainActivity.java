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
import android.view.inputmethod.EditorInfo;
import android.widget.EditText;
import android.widget.FrameLayout;
import android.widget.HorizontalScrollView;
import android.widget.ImageView;
import android.widget.LinearLayout;
import android.widget.ScrollView;
import android.widget.TextView;
import android.widget.Toast;
import java.util.ArrayList;
import java.util.List;
import java.util.Locale;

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

    private String filter = FILTER_ALL;
    private String query = "";
    private int shown = PAGE;

    private View statusDot;
    private TextView statusText;
    private FrameLayout topCircleBtn;
    private LinearLayout alertBox;
    private LinearLayout otpBox;
    private String copiedOtpCode = "";
    private View toolsWrap;
    private LinearLayout searchWrap;
    private EditText searchInput;
    private LinearLayout searchClear;
    private HorizontalScrollView filterScroll;
    private LinearLayout filterRow;
    private LinearLayout feedBox;
    private ScrollView feedScroll;
    private LinearLayout bottomDockWrap;
    private TextView dockTargetLabel;
    private LinearLayout dockSendBtn;
    private ImageView dockSendIcon;
    private LinearLayout undoBar;
    private final java.util.Set<String> dismissedKeys = new java.util.HashSet<>();
    private String lastDismissedKey = null;
    private final Runnable hideUndoTask = () -> {
        lastDismissedKey = null;
        if (undoBar != null) undoBar.setVisibility(View.GONE);
    };

    private final SyncEngine.Listener syncListener = this::scheduleRefresh;
    private final Runnable refreshTask = this::refreshAll;

    // ------------------------------------------------------------------ lifecycle

    @Override
    protected void onCreate(Bundle savedInstanceState) {
        super.onCreate(savedInstanceState);
        SyncEngine.get().init(this);
        ui = new Ui(this);
        screenWidthDp = getResources().getConfiguration().screenWidthDp;
        wide = screenWidthDp >= 600;
        handleDeepLink(getIntent());
        buildUi();
        ui.applySystemBars(this);
        requestNotifIfNeeded();
        if (SyncPrefs.isEnabled(this)) ClipSyncService.startOrStop(this);
    }

    @Override
    public void onConfigurationChanged(Configuration newConfig) {
        super.onConfigurationChanged(newConfig);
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
        refreshAll();
        SyncEngine.get().refreshHistory(this, false);
    }

    @Override
    protected void onPause() {
        SyncEngine.get().removeListener(syncListener);
        SyncEngine.get().flushStore();
        super.onPause();
    }

    @Override
    protected void onDestroy() {
        h.removeCallbacksAndMessages(null);
        super.onDestroy();
    }

    @Override
    protected void onActivityResult(int requestCode, int resultCode, Intent data) {
        super.onActivityResult(requestCode, resultCode, data);
        if (SecretCopyGate.onActivityResult(requestCode, resultCode)) return;
        if (requestCode == REQ_QR_SCAN && resultCode == RESULT_OK && data != null) {
            String qr = data.getStringExtra(QrScanActivity.EXTRA_QR_TEXT);
            if (!PairingUi.looksLikePairing(qr)) {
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
        content.setPadding(sidePad, ui.dp(12), sidePad, ui.dp(116));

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

        filterScroll = new HorizontalScrollView(this);
        filterScroll.setHorizontalScrollBarEnabled(false);
        filterScroll.setClipToPadding(false);
        filterRow = new LinearLayout(this);
        filterRow.setOrientation(LinearLayout.HORIZONTAL);
        filterRow.setGravity(Gravity.CENTER_VERTICAL);
        filterRow.setPadding(0, ui.dp(2), 0, ui.dp(2));
        filterScroll.addView(filterRow);

        if (wide) {
            // Fold 8 unfolded: sleek single toolbar row (search on left + filter pills on right)
            LinearLayout toolsRow = new LinearLayout(this);
            toolsRow.setOrientation(LinearLayout.HORIZONTAL);
            toolsRow.setGravity(Gravity.CENTER_VERTICAL);
            toolsRow.setClipChildren(false);
            toolsRow.setClipToPadding(false);
            LinearLayout.LayoutParams swLp = new LinearLayout.LayoutParams(0, -2, 0.44f);
            swLp.rightMargin = ui.dp(14);
            toolsRow.addView(searchWrap, swLp);
            toolsRow.addView(filterScroll, new LinearLayout.LayoutParams(0, -2, 0.56f));
            toolsWrap = toolsRow;
            content.addView(toolsRow, ui.fullWidth(14));
        } else {
            toolsWrap = null;
            content.addView(searchWrap, ui.fullWidth(14));
            content.addView(filterScroll, ui.fullWidth(12));
        }

        feedBox = new LinearLayout(this);
        feedBox.setOrientation(LinearLayout.VERTICAL);
        feedBox.setClipChildren(false);
        feedBox.setClipToPadding(false);
        content.addView(feedBox, ui.fullWidth(14));

        feedScroll.addView(content);
        root.addView(feedScroll, new FrameLayout.LayoutParams(-1, -1));

        // Floating Undo pill tucked above the bottom dock (1:1 aligned with iOS 3.5s Undo toast)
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
        ulp.bottomMargin = ui.dp(86);
        root.addView(undoBar, ulp);

        // Floating frosted bottom pill dock (replaces generic Android corner FAB)
        bottomDockWrap = buildBottomDock();
        FrameLayout.LayoutParams dlp = new FrameLayout.LayoutParams(
                wide ? ui.dp(500) : FrameLayout.LayoutParams.MATCH_PARENT,
                FrameLayout.LayoutParams.WRAP_CONTENT,
                Gravity.BOTTOM | Gravity.CENTER_HORIZONTAL);
        dlp.setMargins(ui.dp(18), 0, ui.dp(18), ui.dp(16));
        root.addView(bottomDockWrap, dlp);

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
        statusText = ui.label("未配对 · 拍立得式跨端剪贴板", 11.5f, ui.muted(), true);
        statusText.setSingleLine(true);
        statusText.setEllipsize(TextUtils.TruncateAt.END);
        pill.addView(statusText);
        LinearLayout.LayoutParams plp = new LinearLayout.LayoutParams(-2, -2);
        plp.topMargin = ui.dp(6);
        left.addView(pill, plp);

        header.addView(left, new LinearLayout.LayoutParams(0, -2, 1f));

        topCircleBtn = ui.floatingCircleBtn(R.drawable.ic_settings, 46, 19, ui.text(), ui.faint(), "设置");
        topCircleBtn.setOnClickListener(v -> startActivity(new Intent(this, SettingsActivity.class)));
        header.addView(topCircleBtn);
        return header;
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

    /** Floating frosted pill dock: [➤ 所有设备 ⌄] + [Solid Coral 发送剪贴板]. */
    private LinearLayout buildBottomDock() {
        LinearLayout dock = new LinearLayout(this);
        dock.setOrientation(LinearLayout.HORIZONTAL);
        dock.setGravity(Gravity.CENTER_VERTICAL);
        dock.setPadding(ui.dp(7), ui.dp(7), ui.dp(7), ui.dp(7));
        int glassFill = ui.dark ? Color.parseColor("#EB262522") : Color.parseColor("#F2FDFCF8");
        dock.setBackground(ui.round(glassFill, 28, ui.border(), 1));
        ui.softCardShadow(dock, 10);

        // Left selector pill: pick target device or manually add a note
        LinearLayout targetPill = new LinearLayout(this);
        targetPill.setOrientation(LinearLayout.HORIZONTAL);
        targetPill.setGravity(Gravity.CENTER_VERTICAL);
        targetPill.setClickable(true);
        targetPill.setFocusable(true);
        targetPill.setMinimumHeight(ui.dp(46));
        targetPill.setPadding(ui.dp(14), ui.dp(10), ui.dp(12), ui.dp(10));
        targetPill.setBackground(ui.round(ui.surface(), 23, ui.border(), 1));

        ImageView arrowIc = ui.icon(R.drawable.ic_send, 14.5f, Ui.CORAL);
        ((LinearLayout.LayoutParams) arrowIc.getLayoutParams()).rightMargin = ui.dp(7);
        targetPill.addView(arrowIc);

        dockTargetLabel = ui.label("所有设备", 13.5f, ui.text(), true);
        dockTargetLabel.setSingleLine(true);
        dockTargetLabel.setEllipsize(TextUtils.TruncateAt.END);
        targetPill.addView(dockTargetLabel);

        ImageView updown = ui.icon(R.drawable.ic_updown, 13, Ui.withAlpha(Ui.CORAL, 175));
        ((LinearLayout.LayoutParams) updown.getLayoutParams()).leftMargin = ui.dp(5);
        targetPill.addView(updown);

        targetPill.setOnClickListener(v -> showDockMenu());
        LinearLayout.LayoutParams tlp = new LinearLayout.LayoutParams(-2, -2);
        tlp.rightMargin = ui.dp(8);
        dock.addView(targetPill, tlp);

        // Right primary solid coral button
        dockSendBtn = new LinearLayout(this);
        dockSendBtn.setOrientation(LinearLayout.HORIZONTAL);
        dockSendBtn.setGravity(Gravity.CENTER);
        dockSendBtn.setClickable(true);
        dockSendBtn.setFocusable(true);
        dockSendBtn.setMinimumHeight(ui.dp(46));
        dockSendBtn.setPadding(ui.dp(16), ui.dp(10), ui.dp(16), ui.dp(10));
        dockSendBtn.setBackground(ui.round(Ui.CORAL, 23, 0, 0));
        ui.softShadow(dockSendBtn, 4, Color.parseColor("#4DFF5A36"));

        dockSendIcon = ui.icon(R.drawable.ic_send, 16, Color.WHITE);
        ((LinearLayout.LayoutParams) dockSendIcon.getLayoutParams()).rightMargin = ui.dp(7);
        dockSendBtn.addView(dockSendIcon);
        TextView sendTv = ui.label("发送剪贴板", 14.5f, Color.WHITE, true);
        sendTv.setSingleLine(true);
        dockSendBtn.addView(sendTv);
        dockSendBtn.setTag(sendTv);
        dockSendBtn.setOnClickListener(v -> onDockPrimaryClick());

        dock.addView(dockSendBtn, new LinearLayout.LayoutParams(0, -2, 1f));
        return dock;
    }

    private void onDockPrimaryClick() {
        if (!SyncPrefs.isPaired(this) || !SyncPrefs.isEnabled(this)) {
            startActivityForResult(new Intent(this, QrScanActivity.class), REQ_QR_SCAN);
            return;
        }
        OverlayClipboardReader.triggerReadAndPush(this);
        String tn = SyncPrefs.getTargetName(this);
        Toast.makeText(this, tn.isEmpty() ? "已发送当前剪贴板" : "已定向发送到 " + tn, Toast.LENGTH_SHORT).show();
    }

    private void showDockMenu() {
        final List<SyncEngine.DeviceInfo> remotes = SyncEngine.get().getRemoteDevices(this);
        List<String> labels = new ArrayList<>();
        labels.add("发给所有在线设备" + (SyncPrefs.getTargetName(this).isEmpty() ? "  ✓" : ""));
        for (SyncEngine.DeviceInfo d : remotes) {
            boolean cur = isTarget(d);
            String plat = Ui.platformName(d.platform);
            labels.add("定向发给 " + d.name + (plat.isEmpty() ? "" : " · " + plat) + (cur ? "  ✓" : ""));
        }
        labels.add("手动记录一条拍立贴…");
        labels.add("刷新同步历史");

        final int addIdx = remotes.size() + 1;
        final int refreshIdx = remotes.size() + 2;
        new AlertDialog.Builder(this)
                .setTitle("发送目标与快捷操作")
                .setItems(labels.toArray(new String[0]), (d, which) -> {
                    if (which == 0) {
                        SyncPrefs.setTarget(this, "", "");
                        Toast.makeText(this, "已恢复发送给所有设备", Toast.LENGTH_SHORT).show();
                        refreshAll();
                    } else if (which <= remotes.size()) {
                        SyncEngine.DeviceInfo dev = remotes.get(which - 1);
                        SyncPrefs.setTarget(this, dev.id, dev.name);
                        Toast.makeText(this, "已设为定向发送：" + dev.name, Toast.LENGTH_SHORT).show();
                        refreshAll();
                    } else if (which == addIdx) {
                        showAddDialog();
                    } else if (which == refreshIdx) {
                        SyncEngine.get().refreshHistory(this, true);
                        Toast.makeText(this, "正在刷新同步历史…", Toast.LENGTH_SHORT).show();
                    }
                })
                .show();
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
        if (toolsWrap != null) toolsWrap.setVisibility(showChrome ? View.VISIBLE : View.GONE);
        searchWrap.setVisibility(showChrome ? View.VISIBLE : View.GONE);
        filterScroll.setVisibility(showChrome ? View.VISIBLE : View.GONE);
        bottomDockWrap.setVisibility(showChrome ? View.VISIBLE : View.GONE);

        if (showChrome) {
            rebuildFilterShelf();
            refreshDock(paired);
        }
        rebuildFeed(paired, hasClips);
    }

    private void refreshHeader(boolean paired) {
        SyncEngine eng = SyncEngine.get();
        boolean connected = eng.isConnected();
        boolean e2ee = SyncPrefs.isE2eeActive(this);
        boolean revoked = !SyncPrefs.getRevokedNote(this).isEmpty() && !SyncPrefs.isEnabled(this);

        int dotColor;
        String text;
        if (revoked) {
            dotColor = Ui.DANGER;
            text = "连接已停止 · 请重新配对";
        } else if (connected) {
            dotColor = Ui.EMERALD;
            int n = Math.max(1, eng.getOnlineDevices().size());
            text = (e2ee ? "E2EE 在线 · " : "在线 · ") + n + " 台设备已连通";
        } else if (paired && SyncPrefs.isEnabled(this)) {
            dotColor = Ui.OCHRE;
            text = eng.isCrossNetworkUnavailable() ? V3Sync.CROSS_NETWORK_UNAVAILABLE + " · 局域网继续同步" : "正在连接 E2EE 中继…";
        } else {
            dotColor = ui.faint();
            text = "未配对 · 拍立得式跨端剪贴板";
        }
        statusDot.setBackground(ui.dot(dotColor));
        statusText.setText(text);
        statusText.setTextColor(revoked ? Ui.DANGER : ui.muted());

        // Update floating circular settings button — only badge on actionable auth errors (never a misleading green dot)
        Object[] refs = (Object[]) topCircleBtn.getTag();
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

    private void refreshDock(boolean paired) {
        String tn = SyncPrefs.getTargetName(this);
        if (!paired) {
            dockTargetLabel.setText("本机操作");
            dockSendIcon.setImageResource(R.drawable.ic_qr);
            Ui.setActionText(dockSendBtn, "扫码加入同步组");
        } else if (tn.isEmpty()) {
            dockTargetLabel.setText("所有设备");
            dockSendIcon.setImageResource(R.drawable.ic_send);
            Ui.setActionText(dockSendBtn, "发送剪贴板");
        } else {
            dockTargetLabel.setText(tn.length() > 8 ? tn.substring(0, 8) + "…" : tn);
            dockSendIcon.setImageResource(R.drawable.ic_send);
            Ui.setActionText(dockSendBtn, "发给 " + (tn.length() > 6 ? tn.substring(0, 6) + "…" : tn));
        }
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

    /** Single unified horizontal filter shelf with pill counts (mirrors iOS sim-new-feed.png). */
    private void rebuildFilterShelf() {
        filterRow.removeAllViews();
        PinboardStore st = SyncEngine.get().store();
        List<ClipItem> hist = st.history();

        addFilter(FILTER_ALL, 0, "全部", hist.size());
        addFilter(FILTER_FAV, R.drawable.ic_thumbtack, "收藏", st.pinsIn(FILTER_FAV).size());
        addFilter(FILTER_SECRET, R.drawable.ic_lock, "密钥", st.pinsIn(FILTER_SECRET).size());

        int macCount = countPlatform(hist, "mac");
        int winCount = countPlatform(hist, "win");
        int andCount = countPlatform(hist, "android");
        int iosCount = countPlatform(hist, "ios");

        if (macCount > 0 || FILTER_MAC.equals(filter)) addFilter(FILTER_MAC, R.drawable.ic_laptop, "Mac", macCount);
        if (winCount > 0 || FILTER_WIN.equals(filter)) addFilter(FILTER_WIN, R.drawable.ic_desktop, "Win", winCount);
        if (andCount > 0 || FILTER_ANDROID.equals(filter)) addFilter(FILTER_ANDROID, R.drawable.ic_phone, "Android", andCount);
        if (iosCount > 0 || FILTER_IOS.equals(filter)) addFilter(FILTER_IOS, R.drawable.ic_phone, "iPhone", iosCount);

        for (PinboardStore.Group g : st.groups()) {
            if (!g.builtin) {
                addFilter(g.id, 0, g.name, st.pinsIn(g.id).size());
            }
        }
    }

    private void addFilter(final String id, int iconRes, String label, int count) {
        LinearLayout pill = ui.filterPill(iconRes, label, count, id.equals(filter));
        pill.setOnClickListener(v -> {
            filter = id;
            shown = PAGE;
            rebuildFilterShelf();
            rebuildFeed();
        });
        filterRow.addView(pill);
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
                if (!dismissedKeys.contains(it.key())) out.add(new Entry(it, null));
            }
        } else if (filter.startsWith("plat:")) {
            String key = filter.substring(5);
            String normKey = "macos".equals(key) ? "mac" : ("windows".equals(key) ? "win" : key);
            for (ClipItem it : PinboardStore.filter(st.history(), query, "")) {
                if (!dismissedKeys.contains(it.key()) && matchesPlatform(it.platform, normKey)) out.add(new Entry(it, null));
            }
        } else {
            for (PinboardStore.Pin p : st.filterPins(filter, query, "")) {
                if (!dismissedKeys.contains(p.item.key())) out.add(new Entry(p.item, p));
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
                final String targetGroup = item.isSecret() ? PinboardStore.GROUP_SECRET : PinboardStore.GROUP_FAV;
                final PinboardStore.Pin existing = pin != null ? pin : store.findPin(item, targetGroup);
                if (existing != null) {
                    store.unpin(existing.id);
                    Toast.makeText(MainActivity.this, "已取消收藏", Toast.LENGTH_SHORT).show();
                    SyncEngine.get().scheduleSave();
                    scheduleRefresh();
                } else if (item.isSecret()) {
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
        if (!query.trim().isEmpty()) {
            title = "没有找到匹配的卡片";
            body = "试试更短的关键词，或切换回「全部」。";
        } else if (!FILTER_ALL.equals(filter)) {
            title = "这个分类还没有卡片";
            body = "点卡片底部的图钉即可收藏，或切换回「全部」查看全部同步记录。";
        } else {
            title = "暗袋已就绪，等待第一张显影卡片";
            body = "在 Mac / Windows 复制文本、链接或截图，会立刻浮现在这里；也可以点下方按钮把手机剪贴板发过去。";
        }

        TextView t = ui.label(title, 15.5f, ui.text(), true);
        t.setGravity(Gravity.CENTER);
        t.setPadding(0, ui.dp(14), 0, ui.dp(6));
        p.addView(t);

        TextView b = ui.label(body, 12.5f, ui.muted(), false);
        b.setGravity(Gravity.CENTER);
        b.setLineSpacing(ui.dp(3), 1f);
        p.addView(b);

        if (!FILTER_ALL.equals(filter) || !query.trim().isEmpty()) {
            TextView reset = ui.label("查看全部", 13f, Ui.CORAL, true);
            reset.setPadding(ui.dp(14), ui.dp(12), ui.dp(14), ui.dp(4));
            reset.setOnClickListener(v -> {
                filter = FILTER_ALL;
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
        if (r.isSecret()) return 145;
        if (r.isLink()) return 155;
        return 135 + Math.min(5, 1 + r.text.length() / 32) * 18;
    }

    // ------------------------------------------------------------------ manual note dialog

    private void showAddDialog() {
        final PinboardStore st = SyncEngine.get().store();
        final PinboardStore.Group inGroup = (FILTER_ALL.equals(filter) || filter.startsWith("plat:")) ? null : st.group(filter);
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
