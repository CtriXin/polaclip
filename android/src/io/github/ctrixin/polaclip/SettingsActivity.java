package io.github.ctrixin.polaclip;

import android.Manifest;
import android.app.Activity;
import android.app.AlertDialog;
import android.content.ClipData;
import android.content.ClipboardManager;
import android.content.Intent;
import android.content.pm.PackageManager;
import android.content.res.Configuration;
import android.graphics.Color;
import android.graphics.PorterDuff;
import android.graphics.Typeface;
import android.net.Uri;
import android.os.Build;
import android.os.Bundle;
import android.os.Handler;
import android.os.Looper;
import android.provider.Settings;
import android.text.InputType;
import android.text.TextUtils;
import android.view.Gravity;
import android.view.View;
import android.view.WindowManager;
import android.widget.EditText;
import android.widget.FrameLayout;
import android.widget.ImageView;
import android.widget.LinearLayout;
import android.widget.ScrollView;
import android.widget.Switch;
import android.widget.TextView;
import android.widget.Toast;
import java.util.ArrayList;
import java.util.List;
import java.util.Map;

/**
 * Organized 3-tab Settings ("拍立得暗袋" style):
 * 0. 连接与配对 — sync switch, live route & online devices, Protocol v3 E2EE group (scan / paste a polaclip://v3/pair
 *    invite → 6-digit SAS; owner: create group, 2-minute add-device window + SAS entry), collapsible LAN v3 hosts
 * 1. 剪贴与权限 — clipboard & Markdown & secret sync switches, OTP notification pickup, auto-copy permissions
 * 2. 高级与存储 — device name & relay address (default {@link RelayConfig#DEFAULT_RELAY_URL}, the built-in public relay), diagnostics, history
 */
public final class SettingsActivity extends Activity {
    private static final int REQ_QR_SCAN = 301;
    private static final int TAB_CONNECT = 0;
    private static final int TAB_CLIP = 1;
    private static final int TAB_ADVANCED = 2;
    private static final int[] CACHE_RETENTION_DAYS = {1, 3, 7, 14, 30};
    private static final String[] CACHE_RETENTION_LABELS = {"1 天", "3 天", "7 天（默认）", "14 天", "30 天"};
    /** How long 「显示 10 秒」 reveals the v3 invite link before auto-masking. */
    static final long REVEAL_MS = 10_000L;

    private final Handler h = new Handler(Looper.getMainLooper());
    private Ui ui;
    private LanDiscovery discovery;
    private List<LanDiscovery.Host> hosts = new ArrayList<>();
    private boolean browsing = false;
    private long discoveryStartedAt = 0;
    private boolean updatingUi = false;

    private int activeTab = TAB_CONNECT;
    private boolean lanExpanded = false;
    private boolean lanUserToggled = false;
    private int screenWidthDp;
    private boolean splitPane;

    private LinearLayout[] tabButtons;
    private ImageView[] tabIcons;
    private View[] tabDots;
    private ScrollView mainScroll;
    private LinearLayout pageConnect;
    private LinearLayout pageClip;
    private LinearLayout pageAdvanced;

    private Switch enableSwitch;
    private TextView statusView;
    private LinearLayout routeBadge;
    private ImageView routeIcon;
    private TextView routeSend;
    private TextView routeRecv;
    private TextView revokedView;
    private LinearLayout devicesBox;
    private LinearLayout leaveBtn;

    private LinearLayout e2eeRoomBox;
    private TextView e2eeRoomMeta;
    private LinearLayout createGroupBtn;
    private LinearLayout ownerBox;
    private LinearLayout addDeviceBtn;
    private LinearLayout inviteBox;
    private TextView windowStatus;
    private EditText sasInput;
    private LinearLayout sasSubmit;
    private final Runnable windowTicker = new Runnable() {
        @Override public void run() {
            refreshPairingWindow();
            V3Pairing.Window w = SyncEngine.get().pairingWindow();
            if (w != null && w.isOpen()) h.postDelayed(this, 1000);
        }
    };
    private TextView pairCodeView;
    private LinearLayout pairRevealBtn;
    private boolean pairRevealed = false;
    private final Runnable remaskPairing = this::maskPairing;

    private LinearLayout lanBody;
    private ImageView lanChevron;
    private TextView lanCountBadge;
    private LinearLayout hostsBox;
    private TextView lanHint;

    private Switch outboundSwitch;
    private Switch screenshotSwitch;
    private Switch maskSecretsSwitch;
    private Switch nonClobberSwitch;
    private Switch stripMdSwitch;
    private Switch otpSwitch;
    private Switch secretsSwitch;
    private Switch pinSecretsSwitch;
    private LinearLayout[] paperOptionCards;
    private TextView[] paperOptionChecks;
    private boolean secretPreviewRevealed = false;
    private LinearLayout secretPreviewCard;
    private TextView secretPreviewCode;
    private TextView secretPreviewPill;
    private TextView secretPreviewDesc;
    private PreviewStrip outboundPreview;
    private PreviewStrip screenshotPreview;
    private PreviewStrip nonClobberPreview;
    private PreviewStrip stripMdPreview;
    private PreviewStrip secretsPreview;
    private PreviewStrip otpPreview;
    private boolean sasConfirmShown = false;
    private boolean quarantineShown = false;

    private static final String[] PHOTO_PAPER_STYLES = {
            SyncPrefs.PHOTO_PAPER_LEICA_WHITE,
            SyncPrefs.PHOTO_PAPER_DARKROOM_FILM,
            SyncPrefs.PHOTO_PAPER_VINTAGE_POLAROID,
            SyncPrefs.PHOTO_PAPER_PASTEL_DREAM
    };

    private static final class PreviewStrip {
        final LinearLayout root;
        final TextView badge;
        final TextView detail;
        PreviewStrip(LinearLayout root, TextView badge, TextView detail) {
            this.root = root;
            this.badge = badge;
            this.detail = detail;
        }
    }

    private ImageView otpIcon;
    private TextView otpStatus;
    private LinearLayout otpAccessBtn;

    private LinearLayout permBody;
    private TextView permSummaryView;
    private TextView permOverlayView;
    private TextView permAccessView;

    private EditText relayInput;
    private TextView relayNote;
    private EditText deviceInput;

    private TextView secretAuthValue;
    private LinearLayout vaultLockBox;
    private TextView vaultLockReason;
    private TextView vaultStatus;
    private LinearLayout vaultGroupsBox;
    private TextView retentionValue;
    private TextView cacheSize;
    private LinearLayout clearCacheButton;
    private boolean clearingCache;
    private static final java.util.concurrent.ExecutorService VAULT_IO =
            java.util.concurrent.Executors.newSingleThreadExecutor();
    private byte[] pendingVaultExport;

    private static final int REQ_VAULT_EXPORT = 401;
    private static final int REQ_VAULT_IMPORT = 402;
    private static final int REQ_MEDIA_PERM = 403;

    private TextView tempRoomBadge;
    private TextView tempRoomDesc;
    private LinearLayout tempRoomBtn;

    private final SyncEngine.Listener syncListener = this::refreshUi;
    private final TempSessionManager.Listener tempListener = this::refreshTempSessionCard;

    @Override
    protected void onCreate(Bundle savedInstanceState) {
        super.onCreate(savedInstanceState);
        SyncEngine.get().init(this);
        TempSessionManager.get().init(this);
        ui = new Ui(this);
        screenWidthDp = getResources().getConfiguration().screenWidthDp;
        splitPane = screenWidthDp >= 680;
        lanExpanded = !SyncPrefs.isPaired(this);
        buildUi();
        ui.applySystemBars(this);
    }

    @Override
    public void onConfigurationChanged(Configuration newConfig) {
        super.onConfigurationChanged(newConfig);
        ui = new Ui(this);
        screenWidthDp = newConfig.screenWidthDp;
        splitPane = screenWidthDp >= 680;
        buildUi();
        ui.applySystemBars(this);
        refreshUi();
    }

    @Override
    protected void onResume() {
        super.onResume();
        SyncEngine.get().addListener(syncListener);
        SyncEngine.get().scheduleCacheCleanup(this, false);
        TempSessionManager.get().addListener(tempListener);
        startDiscovery();
        refreshUi();
    }

    @Override
    protected void onPause() {
        h.removeCallbacks(windowTicker);
        maskPairing();
        SyncEngine.get().removeListener(syncListener);
        TempSessionManager.get().removeListener(tempListener);
        stopDiscovery();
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
                PairingUi.handleIncoming(this, qr, this::refreshUi);
            }
            return;
        }
        if (requestCode == REQ_VAULT_EXPORT && resultCode == RESULT_OK && data != null) {
            byte[] blob = pendingVaultExport;
            pendingVaultExport = null;
            if (blob != null && data.getData() != null) {
                try (java.io.OutputStream out = getContentResolver().openOutputStream(data.getData())) {
                    out.write(blob);
                    Toast.makeText(this, "已导出 .pcvault 备份", Toast.LENGTH_SHORT).show();
                } catch (Exception e) {
                    Toast.makeText(this, "写入备份失败", Toast.LENGTH_SHORT).show();
                }
            }
            return;
        }
        if (requestCode == REQ_VAULT_IMPORT && resultCode == RESULT_OK && data != null && data.getData() != null) {
            Uri uri = data.getData();
            VAULT_IO.execute(() -> readVaultForImport(uri));
        }
    }

    // ------------------------------------------------------------------ LAN discovery

    private void startDiscovery() {
        if (discovery != null) return;
        discoveryStartedAt = System.currentTimeMillis();
        discovery = new LanDiscovery(this, (list, isBrowsing) -> {
            hosts = list;
            browsing = isBrowsing;
            rebuildHosts();
        });
        discovery.start();
        h.postDelayed(this::rebuildHosts, 8500);
    }

    private void stopDiscovery() {
        if (discovery != null) discovery.stop();
        discovery = null;
    }

    private void rebuildHosts() {
        if (hostsBox == null) return;
        hostsBox.removeAllViews();
        if (lanCountBadge != null) {
            if (hosts.isEmpty()) {
                lanCountBadge.setVisibility(View.GONE);
            } else {
                lanCountBadge.setVisibility(View.VISIBLE);
                lanCountBadge.setText(hosts.size() + " 台");
            }
        }
        if (hosts.isEmpty()) {
            boolean waited = System.currentTimeMillis() - discoveryStartedAt > 8000;
            lanHint.setText(!browsing && waited
                    ? "未发现局域网主机。请确认同一 Wi-Fi 下电脑已点击「添加新设备」，或扫码加入上方的 E2EE 同步组。"
                    : "正在搜索同一 Wi-Fi 下的 PolaClip v3 主机…");
            lanHint.setVisibility(View.VISIBLE);
            return;
        }
        lanHint.setVisibility(View.GONE);
        for (final LanDiscovery.Host host : hosts) {
            LinearLayout row = new LinearLayout(this);
            row.setOrientation(LinearLayout.HORIZONTAL);
            row.setGravity(Gravity.CENTER_VERTICAL);
            row.setPadding(ui.dp(12), ui.dp(11), ui.dp(10), ui.dp(11));
            row.setBackground(ui.round(ui.subtleFill(), 12, ui.border(), 1));

            ImageView ic = ui.icon(R.drawable.ic_laptop, 18, ui.muted());
            ((LinearLayout.LayoutParams) ic.getLayoutParams()).rightMargin = ui.dp(10);
            row.addView(ic);

            LinearLayout col = new LinearLayout(this);
            col.setOrientation(LinearLayout.VERTICAL);
            TextView name = ui.label(host.name, 14f, ui.text(), true);
            name.setSingleLine(true);
            name.setEllipsize(TextUtils.TruncateAt.END);
            col.addView(name);
            String base = host.baseUrl();
            col.addView(ui.label(base == null ? "正在解析地址…" : base.replace("http://", "")
                    + (host.pairOpen ? " · 正在等待添加设备" : " · 未打开添加窗口"), 11.5f, host.pairOpen ? ui.green() : ui.muted(), false));
            row.addView(col, new LinearLayout.LayoutParams(0, -2, 1f));

            LinearLayout go = ui.actionButton(0, "加入", host.pairOpen ? 2 : 0);
            go.setMinimumHeight(ui.dp(34));
            go.setPadding(ui.dp(12), ui.dp(6), ui.dp(12), ui.dp(6));
            go.setOnClickListener(v -> PairingUi.confirmLanHost(this, host, this::refreshUi));
            row.addView(go, new LinearLayout.LayoutParams(-2, -2));

            LinearLayout.LayoutParams lp = new LinearLayout.LayoutParams(-1, -2);
            lp.topMargin = ui.dp(8);
            hostsBox.addView(row, lp);
        }
    }

    // ------------------------------------------------------------------ static UI

    private void buildUi() {
        LinearLayout outer = new LinearLayout(this);
        outer.setOrientation(LinearLayout.VERTICAL);
        outer.setBackgroundColor(ui.bg());
        outer.setFitsSystemWindows(true);

        // Clean NoActionBar header
        LinearLayout bar = new LinearLayout(this);
        bar.setOrientation(LinearLayout.HORIZONTAL);
        bar.setGravity(Gravity.CENTER_VERTICAL);
        bar.setClipChildren(false);
        bar.setClipToPadding(false);
        bar.setPadding(ui.dp(18), ui.dp(12), ui.dp(18), ui.dp(8));
        FrameLayout back = ui.floatingCircleBtn(R.drawable.ic_back, 40, 18, ui.text(), 0, "返回");
        back.setOnClickListener(v -> finish());
        ((LinearLayout.LayoutParams) back.getLayoutParams()).rightMargin = ui.dp(12);
        bar.addView(back);
        TextView title = ui.label("通用与同步", 22f, ui.text(), true);
        title.setLetterSpacing(-0.02f);
        bar.addView(title);
        View dash = ui.vermilionDash(18, 3f);
        LinearLayout.LayoutParams stLp = (LinearLayout.LayoutParams) dash.getLayoutParams();
        stLp.leftMargin = ui.dp(10);
        stLp.topMargin = ui.dp(2);
        bar.addView(dash);
        outer.addView(bar);

        pageConnect = buildConnectPage();
        pageClip = buildClipPage();
        pageAdvanced = buildAdvancedPage();

        mainScroll = new ScrollView(this);
        mainScroll.setVerticalScrollBarEnabled(false);

        if (splitPane) {
            // Fold 8 unfolded Master-Detail 2-pane layout: fixed 204dp left rail + max-580dp right detail pane
            LinearLayout split = new LinearLayout(this);
            split.setOrientation(LinearLayout.HORIZONTAL);
            split.setPadding(ui.dp(24), ui.dp(8), ui.dp(24), 0);

            View rail = buildSidebarRail();
            LinearLayout.LayoutParams rlp = new LinearLayout.LayoutParams(ui.dp(204), -2);
            rlp.rightMargin = ui.dp(22);
            split.addView(rail, rlp);

            FrameLayout detailWrap = new FrameLayout(this);
            LinearLayout body = new LinearLayout(this);
            body.setOrientation(LinearLayout.VERTICAL);
            body.setPadding(0, 0, 0, ui.dp(36));
            body.addView(pageConnect);
            body.addView(pageClip);
            body.addView(pageAdvanced);
            int maxDetailPx = ui.dp(Math.min(580, Math.max(420, screenWidthDp - 274)));
            detailWrap.addView(body, new FrameLayout.LayoutParams(maxDetailPx, -2, Gravity.START));
            mainScroll.addView(detailWrap);
            split.addView(mainScroll, new LinearLayout.LayoutParams(0, -1, 1f));
            outer.addView(split, new LinearLayout.LayoutParams(-1, 0, 1f));
        } else {
            // Cover screen / phone: sleek 3-segment top pill switcher
            outer.addView(buildSegmentedTabs());

            LinearLayout body = new LinearLayout(this);
            body.setOrientation(LinearLayout.VERTICAL);
            body.setPadding(ui.dp(18), ui.dp(10), ui.dp(18), ui.dp(36));
            body.addView(pageConnect);
            body.addView(pageClip);
            body.addView(pageAdvanced);
            mainScroll.addView(body);
            outer.addView(mainScroll, new LinearLayout.LayoutParams(-1, 0, 1f));
        }

        applyActiveTab();
        setContentView(outer);
    }

    /** Left vertical navigation rail for Fold 8 unfolded (>= 680dp). */
    private View buildSidebarRail() {
        LinearLayout rail = new LinearLayout(this);
        rail.setOrientation(LinearLayout.VERTICAL);
        rail.setPadding(ui.dp(8), ui.dp(8), ui.dp(8), ui.dp(8));
        rail.setBackground(ui.round(ui.surface(), 18, ui.border(), 1));
        ui.softCardShadow(rail, 4);

        String[] names = {"连接与配对", "外观与隐私", "通用"};
        int[] icons = {R.drawable.ic_cloud, R.drawable.ic_settings, R.drawable.ic_lock};
        tabButtons = new LinearLayout[names.length];
        tabIcons = new ImageView[names.length];
        tabDots = new View[names.length];
        for (int i = 0; i < names.length; i++) {
            final int idx = i;
            LinearLayout item = new LinearLayout(this);
            item.setOrientation(LinearLayout.HORIZONTAL);
            item.setGravity(Gravity.CENTER_VERTICAL);
            item.setClickable(true);
            item.setFocusable(true);
            item.setPadding(ui.dp(12), ui.dp(12), ui.dp(12), ui.dp(12));

            ImageView iv = ui.icon(icons[i], 16, ui.muted());
            ((LinearLayout.LayoutParams) iv.getLayoutParams()).rightMargin = ui.dp(10);
            item.addView(iv);

            TextView tv = ui.label(names[i], 13.5f, ui.muted(), true);
            tv.setSingleLine(true);
            item.addView(tv, new LinearLayout.LayoutParams(0, -2, 1f));
            item.setTag(tv);

            View dot = ui.dotView(Ui.CORAL, 7);
            dot.setVisibility(View.GONE);
            item.addView(dot);

            item.setOnClickListener(v -> {
                if (activeTab == idx) return;
                maskPairing();
                activeTab = idx;
                applyActiveTab();
                mainScroll.scrollTo(0, 0);
            });
            LinearLayout.LayoutParams ilp = new LinearLayout.LayoutParams(-1, -2);
            if (i < names.length - 1) ilp.bottomMargin = ui.dp(4);
            rail.addView(item, ilp);

            tabButtons[i] = item;
            tabIcons[i] = iv;
            tabDots[i] = dot;
        }
        return rail;
    }

    private View buildSegmentedTabs() {
        LinearLayout track = new LinearLayout(this);
        track.setOrientation(LinearLayout.HORIZONTAL);
        track.setPadding(ui.dp(4), ui.dp(4), ui.dp(4), ui.dp(4));
        int trackFill = ui.dark ? Color.parseColor("#20201D") : Color.parseColor("#ECE7DD");
        track.setBackground(ui.round(trackFill, 14, ui.border(), 1));

        String[] names = {"连接与配对", "外观与隐私", "通用"};
        tabButtons = new LinearLayout[names.length];
        tabIcons = null;
        tabDots = new View[names.length];
        for (int i = 0; i < names.length; i++) {
            final int idx = i;
            LinearLayout seg = new LinearLayout(this);
            seg.setOrientation(LinearLayout.HORIZONTAL);
            seg.setGravity(Gravity.CENTER);
            seg.setClickable(true);
            seg.setFocusable(true);
            seg.setPadding(ui.dp(6), ui.dp(9), ui.dp(6), ui.dp(9));

            TextView tv = ui.label(names[i], 13f, ui.muted(), true);
            tv.setSingleLine(true);
            seg.addView(tv);
            seg.setTag(tv);

            View dot = ui.dotView(Ui.CORAL, 6);
            ((LinearLayout.LayoutParams) dot.getLayoutParams()).leftMargin = ui.dp(5);
            dot.setVisibility(View.GONE);
            seg.addView(dot);

            seg.setOnClickListener(v -> {
                if (activeTab == idx) return;
                maskPairing();
                activeTab = idx;
                applyActiveTab();
                mainScroll.scrollTo(0, 0);
            });
            tabButtons[i] = seg;
            tabDots[i] = dot;
            track.addView(seg, new LinearLayout.LayoutParams(0, -2, 1f));
        }

        LinearLayout.LayoutParams lp = new LinearLayout.LayoutParams(-1, -2);
        lp.setMargins(ui.dp(18), ui.dp(4), ui.dp(18), ui.dp(6));
        track.setLayoutParams(lp);
        return track;
    }

    private void applyActiveTab() {
        if (pageConnect == null) return;
        pageConnect.setVisibility(activeTab == TAB_CONNECT ? View.VISIBLE : View.GONE);
        pageClip.setVisibility(activeTab == TAB_CLIP ? View.VISIBLE : View.GONE);
        pageAdvanced.setVisibility(activeTab == TAB_ADVANCED ? View.VISIBLE : View.GONE);
        for (int i = 0; i < tabButtons.length; i++) {
            boolean sel = (i == activeTab);
            LinearLayout seg = tabButtons[i];
            TextView tv = (TextView) seg.getTag();
            if (splitPane) {
                if (sel) {
                    seg.setBackground(ui.round(Ui.withAlpha(Ui.CORAL, 28), 12, 0, 0));
                    tv.setTextColor(Ui.CORAL);
                    if (tabIcons != null && tabIcons[i] != null) tabIcons[i].setColorFilter(Ui.CORAL, PorterDuff.Mode.SRC_IN);
                } else {
                    seg.setBackground(null);
                    tv.setTextColor(ui.text());
                    if (tabIcons != null && tabIcons[i] != null) tabIcons[i].setColorFilter(ui.muted(), PorterDuff.Mode.SRC_IN);
                }
            } else {
                if (sel) {
                    seg.setBackground(ui.round(ui.surface(), 11, ui.border(), 1));
                    ui.softCardShadow(seg, 2);
                    tv.setTextColor(ui.text());
                } else {
                    seg.setBackground(null);
                    seg.setElevation(0f);
                    tv.setTextColor(ui.muted());
                }
            }
        }
        if (activeTab == TAB_ADVANCED) refreshCacheSize();
    }

    private TextView sectionLabel(String title, int topDp) {
        TextView t = ui.label(title, 12f, ui.muted(), true);
        t.setLetterSpacing(0.04f);
        t.setPadding(ui.dp(4), ui.dp(topDp), 0, ui.dp(8));
        return t;
    }

    private View divider() {
        View div = new View(this);
        div.setBackgroundColor(ui.border());
        LinearLayout.LayoutParams dlp = new LinearLayout.LayoutParams(-1, Math.max(1, ui.dp(1)));
        dlp.setMargins(0, ui.dp(14), 0, ui.dp(14));
        div.setLayoutParams(dlp);
        return div;
    }

    // ------------------------------------------------------------------ Tab 0: 连接与配对

    private LinearLayout buildConnectPage() {
        LinearLayout col = new LinearLayout(this);
        col.setOrientation(LinearLayout.VERTICAL);

        col.addView(sectionLabel("同步状态与在线设备", 2));
        LinearLayout sync = ui.panel();
        enableSwitch = new Switch(this);
        enableSwitch.setText("后台无感同步");
        enableSwitch.setTextSize(15.5f);
        enableSwitch.setTypeface(Typeface.create("sans-serif", Typeface.BOLD));
        enableSwitch.setTextColor(ui.text());
        ui.styleSwitch(enableSwitch);
        enableSwitch.setOnCheckedChangeListener((b, checked) -> {
            if (updatingUi) return;
            SyncPrefs.setEnabled(this, checked);
            ClipSyncService.startOrStop(this);
            refreshUi();
        });
        sync.addView(enableSwitch);

        statusView = ui.label("", 13f, ui.muted(), false);
        statusView.setPadding(0, ui.dp(8), 0, ui.dp(4));
        sync.addView(statusView);

        routeBadge = new LinearLayout(this);
        routeBadge.setOrientation(LinearLayout.HORIZONTAL);
        routeBadge.setGravity(Gravity.CENTER_VERTICAL);
        routeBadge.setPadding(ui.dp(10), ui.dp(7), ui.dp(12), ui.dp(7));
        routeBadge.setBackground(ui.round(ui.subtleFill(), 10, ui.border(), 1));
        routeIcon = ui.icon(R.drawable.ic_bolt, 14, Ui.CORAL);
        ((LinearLayout.LayoutParams) routeIcon.getLayoutParams()).rightMargin = ui.dp(6);
        routeBadge.addView(routeIcon);
        LinearLayout routeCol = new LinearLayout(this);
        routeCol.setOrientation(LinearLayout.VERTICAL);
        routeSend = ui.label("", 12f, ui.text(), true);
        routeCol.addView(routeSend);
        routeRecv = ui.label("", 11.5f, ui.muted(), false);
        routeRecv.setPadding(0, ui.dp(2), 0, 0);
        routeCol.addView(routeRecv);
        routeBadge.addView(routeCol);
        LinearLayout.LayoutParams rblp = new LinearLayout.LayoutParams(-2, -2);
        rblp.topMargin = ui.dp(4);
        sync.addView(routeBadge, rblp);

        revokedView = ui.label("", 12.5f, Ui.DANGER, true);
        revokedView.setPadding(0, ui.dp(6), 0, ui.dp(4));
        sync.addView(revokedView);

        TextView devTitle = ui.label("在线设备", 12f, ui.muted(), true);
        devTitle.setPadding(0, ui.dp(14), 0, ui.dp(6));
        sync.addView(devTitle);
        devicesBox = new LinearLayout(this);
        devicesBox.setOrientation(LinearLayout.VERTICAL);
        sync.addView(devicesBox);

        leaveBtn = ui.actionButton(0, "退出同步并清除配对", 3);
        leaveBtn.setOnClickListener(v -> confirmLeave());
        sync.addView(leaveBtn, ui.fullWidth(12));
        col.addView(sync);

        col.addView(sectionLabel("临时组队（临时互联）", 12));
        LinearLayout tempCard = ui.panel();
        LinearLayout tempHead = new LinearLayout(this);
        tempHead.setOrientation(LinearLayout.HORIZONTAL);
        tempHead.setGravity(Gravity.CENTER_VERTICAL);
        ImageView tempIc = ui.icon(R.drawable.ic_temp_group, 18, Ui.EMERALD);
        ((LinearLayout.LayoutParams) tempIc.getLayoutParams()).rightMargin = ui.dp(8);
        tempHead.addView(tempIc);
        TextView tempTitle = ui.label("临时会话房间", 15f, ui.text(), true);
        tempHead.addView(tempTitle, new LinearLayout.LayoutParams(0, -2, 1f));
        tempRoomBadge = ui.label("未开启", 11.5f, ui.muted(), true);
        tempRoomBadge.setPadding(ui.dp(8), ui.dp(3), ui.dp(8), ui.dp(3));
        tempRoomBadge.setBackground(ui.round(ui.subtleFill(), 10, ui.border(), 1));
        tempHead.addView(tempRoomBadge);
        tempCard.addView(tempHead);

        tempRoomDesc = ui.label("不影响当前永久同步组 · 纯内存端到端加密 · 支持 6 位码、二维码与邀请链接加入，到期自动焚毁。", 12.5f, ui.muted(), false);
        tempRoomDesc.setLineSpacing(ui.dp(3), 1f);
        tempRoomDesc.setPadding(0, ui.dp(6), 0, ui.dp(12));
        tempCard.addView(tempRoomDesc);

        tempRoomBtn = ui.actionButton(R.drawable.ic_temp_group, "打开临时组队", 2);
        tempRoomBtn.setOnClickListener(v -> TempSessionSheet.show(this));
        tempCard.addView(tempRoomBtn, ui.fullWidth(0));
        col.addView(tempCard);

        col.addView(sectionLabel("E2EE 同步组（Protocol v3 · 局域网优先）", 4));
        LinearLayout pair = ui.panel();
        LinearLayout pairHead = new LinearLayout(this);
        pairHead.setOrientation(LinearLayout.HORIZONTAL);
        pairHead.setGravity(Gravity.CENTER_VERTICAL);
        ImageView cloudIc = ui.icon(R.drawable.ic_cloud, 18, Ui.CORAL);
        ((LinearLayout.LayoutParams) cloudIc.getLayoutParams()).rightMargin = ui.dp(8);
        pairHead.addView(cloudIc);
        pairHead.addView(ui.label("加入或创建同步组", 15f, ui.text(), true));
        pair.addView(pairHead);

        TextView pairSub = ui.label("已内置公共 E2EE 中继 " + ClipFormat.host(RelayConfig.DEFAULT_RELAY_URL)
                + " · 同一 Wi-Fi 下自动走 " + V3Sync.LABEL_LAN_DIRECT + "。\n扫描或粘贴电脑「添加新设备」生成的邀请链接，本机会显示 6 位校验码，回电脑输入即可加密入组。", 12.5f, ui.muted(), false);
        pairSub.setLineSpacing(ui.dp(3), 1f);
        pairSub.setPadding(0, ui.dp(6), 0, ui.dp(12));
        pair.addView(pairSub);

        LinearLayout row1 = new LinearLayout(this);
        row1.setOrientation(LinearLayout.HORIZONTAL);
        LinearLayout scan = ui.actionButton(R.drawable.ic_qr, "扫码加入", 2);
        scan.setOnClickListener(v -> startActivityForResult(new Intent(this, QrScanActivity.class), REQ_QR_SCAN));
        LinearLayout.LayoutParams l1 = new LinearLayout.LayoutParams(0, -2, 1f);
        l1.rightMargin = ui.dp(8);
        row1.addView(scan, l1);

        LinearLayout paste = ui.actionButton(R.drawable.ic_copy, "粘贴邀请链接", 0);
        paste.setOnClickListener(v -> pastePairingCode());
        row1.addView(paste, new LinearLayout.LayoutParams(0, -2, 1f));
        pair.addView(row1, new LinearLayout.LayoutParams(-1, -2));

        createGroupBtn = ui.actionButton(R.drawable.ic_lock, "一键创建 E2EE 同步组（本机为主机）", 4);
        createGroupBtn.setOnClickListener(v -> confirmCreateGroup());
        pair.addView(createGroupBtn, ui.fullWidth(8));

        // Current group + owner add-device window (invite link masked by default, 10 s reveal under FLAG_SECURE)
        e2eeRoomBox = new LinearLayout(this);
        e2eeRoomBox.setOrientation(LinearLayout.VERTICAL);
        e2eeRoomBox.setPadding(ui.dp(12), ui.dp(12), ui.dp(12), ui.dp(12));
        e2eeRoomBox.setBackground(ui.round(ui.subtleFill(), 12, ui.border(), 1));

        e2eeRoomMeta = ui.label("", 12f, ui.muted(), true);
        e2eeRoomBox.addView(e2eeRoomMeta);

        ownerBox = new LinearLayout(this);
        ownerBox.setOrientation(LinearLayout.VERTICAL);
        addDeviceBtn = ui.actionButton(R.drawable.ic_qr, "添加设备（打开 2 分钟窗口）", 2);
        addDeviceBtn.setOnClickListener(v -> openAddDevice());
        ownerBox.addView(addDeviceBtn, ui.fullWidth(10));

        inviteBox = new LinearLayout(this);
        inviteBox.setOrientation(LinearLayout.VERTICAL);

        TextView step1 = ui.label("① 复制邀请链接发给新设备", 12f, ui.muted(), true);
        step1.setPadding(0, ui.dp(12), 0, 0);
        inviteBox.addView(step1);

        pairCodeView = ui.label(SecretDetector.FULL_MASK, 12.5f, ui.text(), false);
        pairCodeView.setTypeface(Typeface.MONOSPACE);
        pairCodeView.setPadding(0, ui.dp(8), 0, ui.dp(10));
        inviteBox.addView(pairCodeView);

        LinearLayout pcRow = new LinearLayout(this);
        pcRow.setOrientation(LinearLayout.HORIZONTAL);
        pairRevealBtn = ui.actionButton(R.drawable.ic_eye, "显示 10 秒", 0);
        pairRevealBtn.setMinimumHeight(ui.dp(38));
        pairRevealBtn.setOnClickListener(v -> { if (pairRevealed) maskPairing(); else revealPairing(); });
        LinearLayout.LayoutParams pl = new LinearLayout.LayoutParams(0, -2, 1f);
        pl.rightMargin = ui.dp(8);
        pcRow.addView(pairRevealBtn, pl);

        LinearLayout pairCopy = ui.actionButton(R.drawable.ic_copy, "复制邀请链接", 0);
        pairCopy.setMinimumHeight(ui.dp(38));
        pairCopy.setOnClickListener(v -> {
            String code = currentPairingCode();
            if (code.isEmpty()) { Toast.makeText(this, "请先点「添加设备」打开配对窗口", Toast.LENGTH_SHORT).show(); return; }
            ClipActions.copyPairingSecret(this, code);
            SyncEngine.get().skipLocal(code);
            Toast.makeText(this, "已复制（敏感保护、不进历史、60 秒后自动清除）", Toast.LENGTH_SHORT).show();
        });
        pcRow.addView(pairCopy, new LinearLayout.LayoutParams(0, -2, 1f));
        inviteBox.addView(pcRow);

        TextView sasLabel = ui.label("② 输入新设备上显示的 6 位校验码", 12f, ui.muted(), true);
        sasLabel.setPadding(0, ui.dp(12), 0, ui.dp(6));
        inviteBox.addView(sasLabel);
        LinearLayout sasRow = new LinearLayout(this);
        sasRow.setOrientation(LinearLayout.HORIZONTAL);
        sasRow.setGravity(Gravity.CENTER_VERTICAL);
        sasInput = styledInput("000 000", InputType.TYPE_CLASS_NUMBER);
        sasInput.setTextSize(20f);
        sasInput.setLetterSpacing(0.2f);
        sasInput.setGravity(Gravity.CENTER);
        sasInput.setFilters(new android.text.InputFilter[]{new android.text.InputFilter.LengthFilter(7)});
        LinearLayout.LayoutParams sl = new LinearLayout.LayoutParams(0, -2, 1f);
        sl.rightMargin = ui.dp(8);
        sasRow.addView(sasInput, sl);
        sasSubmit = ui.actionButton(0, "确认", 2);
        sasSubmit.setOnClickListener(v -> submitSas());
        sasRow.addView(sasSubmit, new LinearLayout.LayoutParams(-2, -2));
        inviteBox.addView(sasRow);
        windowStatus = ui.label("", 12f, ui.muted(), false);
        windowStatus.setLineSpacing(ui.dp(2.5f), 1f);
        windowStatus.setPadding(0, ui.dp(8), 0, 0);
        inviteBox.addView(windowStatus);
        ownerBox.addView(inviteBox);
        e2eeRoomBox.addView(ownerBox);
        pair.addView(e2eeRoomBox, ui.fullWidth(12));

        TextView disclaimer = ui.label(V3Pairing.E2EE_DISCLAIMER, 11.5f, ui.faint(), false);
        disclaimer.setLineSpacing(ui.dp(3), 1f);
        disclaimer.setPadding(0, ui.dp(12), 0, 0);
        pair.addView(disclaimer);
        col.addView(pair);

        // Collapsible LAN auto-discovery (expanded when unpaired, collapsed when already paired)
        LinearLayout lanCard = ui.panel();
        LinearLayout lanHead = new LinearLayout(this);
        lanHead.setOrientation(LinearLayout.HORIZONTAL);
        lanHead.setGravity(Gravity.CENTER_VERTICAL);
        lanHead.setClickable(true);
        ImageView radarIc = ui.icon(R.drawable.ic_radar, 17, ui.muted());
        ((LinearLayout.LayoutParams) radarIc.getLayoutParams()).rightMargin = ui.dp(8);
        lanHead.addView(radarIc);
        lanHead.addView(ui.label("局域网主机（同一 Wi-Fi · 6 位校验码）", 14.5f, ui.text(), true),
                new LinearLayout.LayoutParams(0, -2, 1f));

        lanCountBadge = ui.label("", 11f, Ui.EMERALD, true);
        lanCountBadge.setPadding(ui.dp(7), ui.dp(2), ui.dp(7), ui.dp(2));
        lanCountBadge.setBackground(ui.round(Ui.withAlpha(Ui.EMERALD, 28), 10, 0, 0));
        lanCountBadge.setVisibility(View.GONE);
        LinearLayout.LayoutParams lcb = new LinearLayout.LayoutParams(-2, -2);
        lcb.rightMargin = ui.dp(6);
        lanHead.addView(lanCountBadge, lcb);

        lanChevron = ui.icon(lanExpanded ? R.drawable.ic_chevron_down : R.drawable.ic_chevron_right, 16, ui.muted());
        lanHead.addView(lanChevron);
        lanHead.setOnClickListener(v -> {
            lanUserToggled = true;
            lanExpanded = !lanExpanded;
            lanBody.setVisibility(lanExpanded ? View.VISIBLE : View.GONE);
            lanChevron.setImageResource(lanExpanded ? R.drawable.ic_chevron_down : R.drawable.ic_chevron_right);
        });
        lanCard.addView(lanHead);

        lanBody = new LinearLayout(this);
        lanBody.setOrientation(LinearLayout.VERTICAL);
        lanBody.setVisibility(lanExpanded ? View.VISIBLE : View.GONE);
        lanHint = ui.label("正在搜索同一 Wi-Fi 下的 PolaClip v3 主机…", 12.5f, ui.muted(), false);
        lanHint.setLineSpacing(ui.dp(3), 1f);
        lanHint.setPadding(0, ui.dp(8), 0, 0);
        lanBody.addView(lanHint);
        hostsBox = new LinearLayout(this);
        hostsBox.setOrientation(LinearLayout.VERTICAL);
        lanBody.addView(hostsBox);
        lanCard.addView(lanBody);
        col.addView(lanCard);

        return col;
    }

    // ------------------------------------------------------------------ Tab 1: 外观与隐私

    private PreviewStrip makePreviewStrip() {
        LinearLayout box = new LinearLayout(this);
        box.setOrientation(LinearLayout.HORIZONTAL);
        box.setGravity(Gravity.CENTER_VERTICAL);
        box.setPadding(ui.dp(10), ui.dp(7), ui.dp(10), ui.dp(7));
        box.setBackground(ui.round(ui.subtleFill(), 10, ui.border(), 0.7f));

        TextView badge = ui.label("", 10f, ui.muted(), true);
        badge.setSingleLine(true);
        badge.setPadding(ui.dp(7), ui.dp(2.5f), ui.dp(7), ui.dp(2.5f));
        LinearLayout.LayoutParams blp = new LinearLayout.LayoutParams(-2, -2);
        blp.rightMargin = ui.dp(8);
        box.addView(badge, blp);

        TextView detail = ui.label("", 11.5f, ui.muted(), false);
        detail.setLineSpacing(ui.dp(2), 1f);
        box.addView(detail, new LinearLayout.LayoutParams(0, -2, 1f));

        return new PreviewStrip(box, badge, detail);
    }

    private void updatePreviewStrip(PreviewStrip strip, boolean active, String badgeText, String detailText, int activeTint) {
        if (strip == null) return;
        int tint = active ? activeTint : ui.muted();
        strip.badge.setText(badgeText);
        strip.badge.setTextColor(tint);
        strip.badge.setBackground(ui.round(Ui.withAlpha(tint, 30), 10, 0, 0));
        strip.detail.setText(detailText);
    }

    private LinearLayout buildPhotoPaperStylePanel() {
        LinearLayout card = ui.panel();
        LinearLayout head = new LinearLayout(this);
        head.setOrientation(LinearLayout.HORIZONTAL);
        head.setGravity(Gravity.CENTER_VERTICAL);
        head.addView(ui.label("相纸画框风格", 15f, ui.text(), true), new LinearLayout.LayoutParams(0, -2, 1f));
        head.addView(ui.label("图片与文字卡联动", 11.5f, ui.muted(), false));
        card.addView(head);

        paperOptionCards = new LinearLayout[PHOTO_PAPER_STYLES.length];
        paperOptionChecks = new TextView[PHOTO_PAPER_STYLES.length];

        for (int row = 0; row < 2; row++) {
            LinearLayout rowBox = new LinearLayout(this);
            rowBox.setOrientation(LinearLayout.HORIZONTAL);
            LinearLayout.LayoutParams rlp = new LinearLayout.LayoutParams(-1, -2);
            rlp.topMargin = ui.dp(row == 0 ? 12 : 9);
            for (int colIdx = 0; colIdx < 2; colIdx++) {
                final int idx = row * 2 + colIdx;
                final String styleKey = PHOTO_PAPER_STYLES[idx];

                LinearLayout opt = new LinearLayout(this);
                opt.setOrientation(LinearLayout.VERTICAL);
                opt.setPadding(ui.dp(9), ui.dp(9), ui.dp(9), ui.dp(9));
                opt.setClickable(true);
                opt.setFocusable(true);
                opt.addView(ui.photoPaperMiniPreview(styleKey));

                LinearLayout captionRow = new LinearLayout(this);
                captionRow.setOrientation(LinearLayout.HORIZONTAL);
                captionRow.setGravity(Gravity.CENTER_VERTICAL);
                captionRow.setPadding(ui.dp(2), ui.dp(8), ui.dp(2), 0);

                LinearLayout textCol = new LinearLayout(this);
                textCol.setOrientation(LinearLayout.VERTICAL);
                TextView t = ui.label(Ui.photoPaperTitle(styleKey), 12.5f, ui.text(), true);
                t.setSingleLine(true);
                textCol.addView(t);
                TextView sub = ui.label(Ui.photoPaperSubtitle(styleKey), 10.5f, ui.muted(), false);
                sub.setSingleLine(true);
                sub.setEllipsize(TextUtils.TruncateAt.END);
                sub.setPadding(0, ui.dp(1.5f), 0, 0);
                textCol.addView(sub);
                captionRow.addView(textCol, new LinearLayout.LayoutParams(0, -2, 1f));

                TextView check = ui.label("✓", 12.5f, Ui.CORAL, true);
                check.setPadding(ui.dp(4), 0, 0, 0);
                captionRow.addView(check);
                opt.addView(captionRow);

                opt.setOnClickListener(v -> {
                    SyncPrefs.setPhotoPaperStyle(this, styleKey);
                    refreshPhotoPaperPicker();
                });

                paperOptionCards[idx] = opt;
                paperOptionChecks[idx] = check;

                LinearLayout.LayoutParams olp = new LinearLayout.LayoutParams(0, -2, 1f);
                if (colIdx == 0) olp.rightMargin = ui.dp(9);
                rowBox.addView(opt, olp);
            }
            card.addView(rowBox, rlp);
        }
        return card;
    }

    private void refreshPhotoPaperPicker() {
        if (paperOptionCards == null) return;
        String current = SyncPrefs.getPhotoPaperStyle(this);
        for (int i = 0; i < PHOTO_PAPER_STYLES.length; i++) {
            boolean sel = PHOTO_PAPER_STYLES[i].equals(current);
            paperOptionCards[i].setBackground(ui.round(
                    sel ? ui.surface() : ui.subtleFill(),
                    13,
                    sel ? Ui.CORAL : ui.border(),
                    sel ? 1.6f : 0.9f));
            paperOptionChecks[i].setVisibility(sel ? View.VISIBLE : View.INVISIBLE);
        }
    }

    private void refreshTogglePreviews() {
        boolean maskOn = SyncPrefs.isMaskSecrets(this);
        if (!maskOn) secretPreviewRevealed = false;
        if (secretPreviewCode != null && secretPreviewPill != null && secretPreviewDesc != null) {
            boolean plain = !maskOn || secretPreviewRevealed;
            secretPreviewCode.setText(plain ? "sk-proj-9a8f2c4e1b7d" : "sk-proj-••••••••••••");
            int pillTint = maskOn ? Ui.OCHRE : ui.muted();
            secretPreviewPill.setText(maskOn ? (secretPreviewRevealed ? "临时显影" : "已打码") : "明文直显");
            secretPreviewPill.setTextColor(pillTint);
            secretPreviewPill.setBackground(ui.round(Ui.withAlpha(pillTint, 34), 10, 0, 0));
            secretPreviewDesc.setText(maskOn
                    ? (secretPreviewRevealed ? "再次轻点此卡片可立即恢复遮挡" : "自动识别密码与密钥并打码；轻点此卡片试看显影")
                    : "遮挡已关闭：列表中将直接显示明文密码与密钥");
        }
        boolean outOn = SyncPrefs.isOutboundSyncEnabled(this);
        updatePreviewStrip(outboundPreview, outOn,
                outOn ? "双向同步" : "仅接收",
                outOn ? "开启：本机新复制的文字与图片会自动发给同组设备" : "关闭：暂停向外发送，仍正常接收电脑发来的卡片",
                Ui.EMERALD);
        boolean shotOn = SyncPrefs.isAutoSyncScreenshots(this);
        updatePreviewStrip(screenshotPreview, shotOn,
                shotOn ? "自动收片" : "手动发送",
                shotOn ? "开启：新截屏会自动收进暗盒并同步给同组设备" : "关闭：不自动读取相册截图，需要时手动选择发图",
                Ui.EMERALD);
        boolean writeOn = SyncPrefs.isRemoteOverwrite(this);
        updatePreviewStrip(nonClobberPreview, writeOn,
                writeOn ? "自动写入" : "仅收列表",
                writeOn ? "开启：电脑复制后自动写入手机剪贴板，切回应用可直接粘贴" : "关闭：只收进暗盒列表，不打扰手机原剪贴板内容",
                Ui.EMERALD);
        boolean mdOn = SyncPrefs.isAutoStripMarkdown(this);
        updatePreviewStrip(stripMdPreview, mdOn,
                mdOn ? "纯文本" : "保留符号",
                mdOn ? "示例：### **重点** → 重点（自动去掉星号、井号与反引号）" : "示例：### **重点** → ### **重点**（原样保留标记符号）",
                Ui.COBALT);
        boolean secOn = SyncPrefs.isSyncSecrets(this);
        updatePreviewStrip(secretsPreview, secOn,
                secOn ? "加密同步" : "仅留本机",
                secOn ? "开启：密码与密钥会端到端加密同步到同组设备" : "关闭：识别到的密码与密钥默认不发出，仅留在本机",
                Ui.OCHRE);
        boolean otpOn = SyncPrefs.isOtpPushEnabled(this);
        updatePreviewStrip(otpPreview, otpOn,
                otpOn ? "60 秒即焚" : "已关闭",
                otpOn ? "开启：收到短信验证码自动推给电脑，60 秒后自动焚毁不留历史" : "关闭：不再自动转发短信验证码",
                Ui.EMERALD);
    }

    private LinearLayout buildClipPage() {
        LinearLayout col = new LinearLayout(this);
        col.setOrientation(LinearLayout.VERTICAL);

        col.addView(sectionLabel("画廊相纸画框", 2));
        col.addView(buildPhotoPaperStylePanel());

        col.addView(sectionLabel("发送与截屏", 6));
        LinearLayout sendCard = ui.panel();

        outboundSwitch = new Switch(this);
        outboundSwitch.setText("将本机复制同步到其他设备");
        outboundSwitch.setTextSize(14.5f);
        outboundSwitch.setTextColor(ui.text());
        ui.styleSwitch(outboundSwitch);
        outboundSwitch.setOnCheckedChangeListener((b, checked) -> {
            if (updatingUi) return;
            SyncPrefs.setOutboundSyncEnabled(this, checked);
            SyncEngine.get().onOutboundSyncChanged();
            refreshTogglePreviews();
        });
        sendCard.addView(outboundSwitch);
        outboundPreview = makePreviewStrip();
        sendCard.addView(outboundPreview.root, ui.fullWidth(8));

        sendCard.addView(divider());

        screenshotSwitch = new Switch(this);
        screenshotSwitch.setText("自动同步本机截图");
        screenshotSwitch.setTextSize(14.5f);
        screenshotSwitch.setTextColor(ui.text());
        ui.styleSwitch(screenshotSwitch);
        screenshotSwitch.setOnCheckedChangeListener((b, checked) -> {
            if (updatingUi) return;
            if (!checked) {
                SyncPrefs.setAutoSyncScreenshots(this, false);
                refreshTogglePreviews();
                return;
            }
            if (hasMediaReadPermission()) {
                SyncPrefs.setAutoSyncScreenshots(this, true);
                ClipSyncService.startOrStop(this);
                refreshTogglePreviews();
            } else {
                String perm = Build.VERSION.SDK_INT >= 33
                        ? Manifest.permission.READ_MEDIA_IMAGES
                        : Manifest.permission.READ_EXTERNAL_STORAGE;
                requestPermissions(new String[]{perm}, REQ_MEDIA_PERM);
            }
        });
        sendCard.addView(screenshotSwitch);
        screenshotPreview = makePreviewStrip();
        sendCard.addView(screenshotPreview.root, ui.fullWidth(8));
        col.addView(sendCard);

        col.addView(sectionLabel("剪贴与防窥", 4));
        LinearLayout policy = ui.panel();

        maskSecretsSwitch = new Switch(this);
        maskSecretsSwitch.setText("密码与密钥自动防窥遮挡");
        maskSecretsSwitch.setTextSize(14.5f);
        maskSecretsSwitch.setTextColor(ui.text());
        ui.styleSwitch(maskSecretsSwitch);
        maskSecretsSwitch.setOnCheckedChangeListener((b, checked) -> {
            if (updatingUi) return;
            SyncPrefs.setMaskSecrets(this, checked);
            if (!checked) secretPreviewRevealed = false;
            refreshTogglePreviews();
        });
        policy.addView(maskSecretsSwitch);

        secretPreviewCard = new LinearLayout(this);
        secretPreviewCard.setOrientation(LinearLayout.VERTICAL);
        secretPreviewCard.setPadding(ui.dp(11), ui.dp(9), ui.dp(11), ui.dp(9));
        secretPreviewCard.setBackground(ui.round(ui.subtleFill(), 11, ui.border(), 0.7f));
        secretPreviewCard.setClickable(true);
        secretPreviewCard.setFocusable(true);
        secretPreviewCard.setOnClickListener(v -> {
            if (!SyncPrefs.isMaskSecrets(this)) return;
            secretPreviewRevealed = !secretPreviewRevealed;
            refreshTogglePreviews();
        });
        LinearLayout secTop = new LinearLayout(this);
        secTop.setOrientation(LinearLayout.HORIZONTAL);
        secTop.setGravity(Gravity.CENTER_VERTICAL);
        secretPreviewCode = ui.label("sk-proj-••••••••••••", 12f, ui.text(), true);
        secretPreviewCode.setTypeface(Typeface.MONOSPACE, Typeface.BOLD);
        secTop.addView(secretPreviewCode, new LinearLayout.LayoutParams(0, -2, 1f));
        secretPreviewPill = ui.label("已打码", 10f, Ui.OCHRE, true);
        secretPreviewPill.setPadding(ui.dp(7), ui.dp(2.5f), ui.dp(7), ui.dp(2.5f));
        secTop.addView(secretPreviewPill);
        secretPreviewCard.addView(secTop);
        secretPreviewDesc = ui.label("", 11f, ui.muted(), false);
        secretPreviewDesc.setPadding(0, ui.dp(4), 0, 0);
        secretPreviewCard.addView(secretPreviewDesc);
        policy.addView(secretPreviewCard, ui.fullWidth(8));

        policy.addView(divider());

        nonClobberSwitch = new Switch(this);
        nonClobberSwitch.setText("远端复制自动写入本机剪贴板");
        nonClobberSwitch.setTextSize(14.5f);
        nonClobberSwitch.setTextColor(ui.text());
        ui.styleSwitch(nonClobberSwitch);
        nonClobberSwitch.setOnCheckedChangeListener((b, checked) -> {
            if (updatingUi) return;
            SyncPrefs.setRemoteOverwrite(this, checked);
            refreshTogglePreviews();
        });
        policy.addView(nonClobberSwitch);
        nonClobberPreview = makePreviewStrip();
        policy.addView(nonClobberPreview.root, ui.fullWidth(8));

        policy.addView(divider());

        stripMdSwitch = new Switch(this);
        stripMdSwitch.setText("Markdown 自动去格式");
        stripMdSwitch.setTextSize(14.5f);
        stripMdSwitch.setTextColor(ui.text());
        ui.styleSwitch(stripMdSwitch);
        stripMdSwitch.setOnCheckedChangeListener((b, checked) -> {
            if (updatingUi) return;
            SyncPrefs.setAutoStripMarkdown(this, checked);
            refreshTogglePreviews();
        });
        policy.addView(stripMdSwitch);
        stripMdPreview = makePreviewStrip();
        policy.addView(stripMdPreview.root, ui.fullWidth(8));

        policy.addView(divider());

        secretsSwitch = new Switch(this);
        secretsSwitch.setText("同步密码与密钥");
        secretsSwitch.setTextSize(14.5f);
        secretsSwitch.setTextColor(ui.text());
        ui.styleSwitch(secretsSwitch);
        secretsSwitch.setOnCheckedChangeListener((b, checked) -> {
            if (updatingUi) return;
            SyncPrefs.setSyncSecrets(this, checked);
            refreshTogglePreviews();
        });
        policy.addView(secretsSwitch);
        secretsPreview = makePreviewStrip();
        policy.addView(secretsPreview.root, ui.fullWidth(8));

        policy.addView(divider());

        pinSecretsSwitch = new Switch(this);
        pinSecretsSwitch.setText("跨端同步「密钥」分组");
        pinSecretsSwitch.setTextSize(14.5f);
        pinSecretsSwitch.setTextColor(ui.text());
        ui.styleSwitch(pinSecretsSwitch);
        pinSecretsSwitch.setOnCheckedChangeListener((b, checked) -> {
            if (updatingUi) return;
            SyncEngine.get().setPinSyncSecrets(this, checked);
        });
        policy.addView(pinSecretsSwitch);

        policy.addView(divider());

        LinearLayout authRow = new LinearLayout(this);
        authRow.setOrientation(LinearLayout.HORIZONTAL);
        authRow.setGravity(Gravity.CENTER_VERTICAL);
        authRow.setPadding(0, ui.dp(4), 0, ui.dp(4));
        TextView authTitle = ui.label("密钥复制验证", 14.5f, ui.text(), true);
        authRow.addView(authTitle, new LinearLayout.LayoutParams(0, -2, 1f));
        secretAuthValue = ui.label("", 13f, Ui.CORAL, true);
        secretAuthValue.setPadding(ui.dp(10), ui.dp(4), ui.dp(10), ui.dp(4));
        secretAuthValue.setBackground(ui.round(Ui.withAlpha(Ui.CORAL, 24), 12, 0, 0));
        authRow.addView(secretAuthValue);
        authRow.setOnClickListener(v -> authChoiceDialog());
        policy.addView(authRow);

        policy.addView(divider());
        LinearLayout revealRow = new LinearLayout(this);
        revealRow.setOrientation(LinearLayout.HORIZONTAL);
        revealRow.setGravity(Gravity.CENTER_VERTICAL);
        TextView revealTitle = ui.label("机密显示时长", 14.5f, ui.text(), true);
        revealRow.addView(revealTitle, new LinearLayout.LayoutParams(0, -2, 1f));
        TextView revealValue = ui.label(revealDurationLabel(SyncPrefs.getSecretRevealSeconds(this)), 13f, Ui.CORAL, true);
        revealValue.setPadding(ui.dp(10), ui.dp(4), ui.dp(10), ui.dp(4));
        revealValue.setBackground(ui.round(Ui.withAlpha(Ui.CORAL, 24), 12, 0, 0));
        revealRow.addView(revealValue);
        revealRow.setOnClickListener(v -> {
            String[] labels = {"3 秒", "5 秒", "7 秒", "永久"};
            int[] values = {3, 5, 7, 0};
            new AlertDialog.Builder(this).setTitle("机密显示时长").setSingleChoiceItems(labels, revealIndex(SyncPrefs.getSecretRevealSeconds(this)), (d, which) -> {
                SyncPrefs.setSecretRevealSeconds(this, values[which]); revealValue.setText(labels[which]); d.dismiss();
            }).show();
        });
        policy.addView(revealRow);

        policy.addView(divider());
        LinearLayout ocrRow = new LinearLayout(this);
        ocrRow.setOrientation(LinearLayout.HORIZONTAL);
        ocrRow.setGravity(Gravity.CENTER_VERTICAL);
        ocrRow.setPadding(0, ui.dp(6), 0, ui.dp(4));

        ImageView ocrIcon = ui.icon(R.drawable.ic_cloud, 18, Ui.CORAL);
        LinearLayout ocrIconBadge = new LinearLayout(this);
        ocrIconBadge.setGravity(Gravity.CENTER);
        ocrIconBadge.addView(ocrIcon);
        LinearLayout.LayoutParams ocrBadgeLp = new LinearLayout.LayoutParams(ui.dp(34), ui.dp(34));
        ocrBadgeLp.rightMargin = ui.dp(10);
        ocrRow.addView(ocrIconBadge, ocrBadgeLp);

        LinearLayout ocrTexts = new LinearLayout(this);
        ocrTexts.setOrientation(LinearLayout.VERTICAL);
        TextView ocrTitle = ui.label("离线 OCR 模型包", 14.5f, ui.text(), true);
        TextView ocrSub = ui.label("", 12f, ui.muted(), false);
        ocrTexts.addView(ocrTitle);
        ocrTexts.addView(ocrSub);
        ocrRow.addView(ocrTexts, new LinearLayout.LayoutParams(0, -2, 1f));

        TextView ocrStatusPill = ui.label("", 12.5f, Ui.CORAL, true);
        ocrStatusPill.setPadding(ui.dp(10), ui.dp(5), ui.dp(10), ui.dp(5));
        ocrRow.addView(ocrStatusPill);

        TextView ocrCleanBtn = ui.label("清理", 12f, ui.muted(), false);
        ocrCleanBtn.setPadding(ui.dp(10), ui.dp(5), ui.dp(4), ui.dp(5));
        ocrRow.addView(ocrCleanBtn);

        final Runnable[] refreshOcrRow = {null};
        refreshOcrRow[0] = () -> {
            boolean installed = OcrModelManager.isInstalled(this);
            if (installed) {
                ocrIcon.setImageResource(R.drawable.ic_check);
                ocrIcon.setColorFilter(Ui.EMERALD);
                ocrIconBadge.setBackground(ui.round(Ui.withAlpha(Ui.EMERALD, 28), 17, 0, 0));
                ocrSub.setText("永久离线可用 · 更新 App 不会丢失");
                ocrStatusPill.setText("✓ 已下载");
                ocrStatusPill.setTextColor(Ui.EMERALD);
                ocrStatusPill.setBackground(ui.round(Ui.withAlpha(Ui.EMERALD, 24), 12, 0, 0));
                ocrCleanBtn.setVisibility(View.VISIBLE);
            } else {
                ocrIcon.setImageResource(R.drawable.ic_cloud);
                ocrIcon.setColorFilter(Ui.CORAL);
                ocrIconBadge.setBackground(ui.round(Ui.withAlpha(Ui.CORAL, 24), 17, 0, 0));
                ocrSub.setText("Apache-2.0 开源 · 约 14 MB");
                ocrStatusPill.setText("下载");
                ocrStatusPill.setTextColor(Ui.CORAL);
                ocrStatusPill.setBackground(ui.round(Ui.withAlpha(Ui.CORAL, 24), 12, 0, 0));
                ocrCleanBtn.setVisibility(View.GONE);
            }
        };
        refreshOcrRow[0].run();

        ocrRow.setOnClickListener(v -> {
            if (OcrModelManager.isInstalled(this)) {
                Toast.makeText(this, "离线 OCR 模型已就绪，更新 App 不会丢失", Toast.LENGTH_SHORT).show();
            } else {
                ImageOcrOverlaySheet.downloadOnly(this, refreshOcrRow[0]);
            }
        });
        ocrCleanBtn.setOnClickListener(v -> {
            if (!OcrModelManager.isInstalled(this)) return;
            new AlertDialog.Builder(this).setTitle("清理离线 OCR 模型缓存？")
                    .setMessage("清理后可释放约 14 MB 空间，下次识别图片时可随时重新下载。")
                    .setPositiveButton("清理", (d, w) -> {
                        try { OcrModelManager.deleteCached(this); refreshOcrRow[0].run(); Toast.makeText(this, "已清理离线 OCR 模型", Toast.LENGTH_SHORT).show(); }
                        catch (IllegalStateException e) { Toast.makeText(this, e.getMessage(), Toast.LENGTH_SHORT).show(); }
                    })
                    .setNegativeButton("取消", null).show();
        });
        policy.addView(ocrRow, ui.fullWidth(2));
        col.addView(policy);

        col.addView(sectionLabel("验证码与后台权限", 4));
        LinearLayout otp = ui.panel();
        otpSwitch = new Switch(this);
        otpSwitch.setText("验证码拾取并直达电脑");
        otpSwitch.setTextSize(14.5f);
        otpSwitch.setTextColor(ui.text());
        ui.styleSwitch(otpSwitch);
        otpSwitch.setOnCheckedChangeListener((b, checked) -> {
            if (updatingUi) return;
            SyncPrefs.setOtpPushEnabled(this, checked);
            refreshUi();
        });
        otp.addView(otpSwitch);
        otpPreview = makePreviewStrip();
        otp.addView(otpPreview.root, ui.fullWidth(8));

        LinearLayout otpRow = new LinearLayout(this);
        otpRow.setOrientation(LinearLayout.HORIZONTAL);
        otpRow.setGravity(Gravity.CENTER_VERTICAL);
        otpRow.setPadding(0, ui.dp(8), 0, 0);
        otpIcon = ui.icon(R.drawable.ic_check, 15, ui.muted());
        ((LinearLayout.LayoutParams) otpIcon.getLayoutParams()).rightMargin = ui.dp(6);
        otpRow.addView(otpIcon);
        otpStatus = ui.label("", 12.5f, ui.muted(), true);
        otpRow.addView(otpStatus);
        otp.addView(otpRow);

        otpAccessBtn = ui.actionButton(0, "去开启通知使用权", 2);
        otpAccessBtn.setOnClickListener(v -> {
            try {
                confirmSystemPermission("通知访问权限", "PolaClip 只读取通知中的验证码用于端到端同步，数据仅在本机短暂处理，不写入历史。", () -> startActivity(OtpNotificationListenerService.accessSettingsIntent(this)));
            } catch (Exception e) {
                startActivity(new Intent(Settings.ACTION_NOTIFICATION_LISTENER_SETTINGS));
            }
        });
        otp.addView(otpAccessBtn, ui.fullWidth(10));
        col.addView(otp);

        LinearLayout permCard = ui.panel();
        permSummaryView = ui.label("", 14.5f, ui.text(), true);
        permCard.addView(permSummaryView);
        permBody = new LinearLayout(this);
        permBody.setOrientation(LinearLayout.VERTICAL);
        permBody.setPadding(0, ui.dp(10), 0, 0);
        permOverlayView = ui.label("", 12.5f, ui.muted(), false);
        permBody.addView(permOverlayView);
        LinearLayout btnOverlay = ui.actionButton(0, "1. 开启悬浮窗（读剪贴板）", 0);
        btnOverlay.setOnClickListener(v -> confirmSystemPermission("悬浮窗权限", "PolaClip 仅使用本机悬浮窗读取剪贴板，数据留在本机并通过 E2EE 同步。", () -> startActivity(new Intent(Settings.ACTION_MANAGE_OVERLAY_PERMISSION, Uri.parse("package:" + getPackageName())))));
        LinearLayout.LayoutParams bl = ui.fullWidth(6);
        bl.bottomMargin = ui.dp(10);
        permBody.addView(btnOverlay, bl);
        permAccessView = ui.label("", 12.5f, ui.muted(), false);
        permBody.addView(permAccessView);
        LinearLayout btnAccess = ui.actionButton(0, "2. 开启无障碍（跨应用复制感应）", 0);
        btnAccess.setOnClickListener(v -> confirmSystemPermission("无障碍权限", "PolaClip 仅读取你主动操作的剪贴板内容，数据留在本机并通过端到端加密同步。", () -> startActivity(new Intent(Settings.ACTION_ACCESSIBILITY_SETTINGS))));
        permBody.addView(btnAccess, ui.fullWidth(6));
        permCard.addView(permBody);
        col.addView(permCard);

        return col;
    }

    private static String revealDurationLabel(int v) { return v == 0 ? "永久" : v + " 秒"; }
    private static int revealIndex(int v) { return v == 3 ? 0 : v == 5 ? 1 : v == 7 ? 2 : 3; }

    private boolean hasMediaReadPermission() {
        if (Build.VERSION.SDK_INT >= 33) {
            return checkSelfPermission(Manifest.permission.READ_MEDIA_IMAGES) == PackageManager.PERMISSION_GRANTED;
        }
        return checkSelfPermission(Manifest.permission.READ_EXTERNAL_STORAGE) == PackageManager.PERMISSION_GRANTED;
    }

    @Override
    public void onRequestPermissionsResult(int requestCode, String[] permissions, int[] grantResults) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults);
        if (requestCode == REQ_MEDIA_PERM) {
            boolean granted = grantResults != null && grantResults.length > 0
                    && grantResults[0] == PackageManager.PERMISSION_GRANTED;
            SyncPrefs.setAutoSyncScreenshots(this, granted);
            if (granted) {
                ClipSyncService.startOrStop(this);
                Toast.makeText(this, "已开启自动同步本机截图", Toast.LENGTH_SHORT).show();
            } else {
                Toast.makeText(this, "需要相册权限才能自动同步截图", Toast.LENGTH_SHORT).show();
            }
            refreshUi();
        }
    }

    // ------------------------------------------------------------------ Tab 2: 通用

    private LinearLayout buildAdvancedPage() {
        LinearLayout col = new LinearLayout(this);
        col.setOrientation(LinearLayout.VERTICAL);

        col.addView(sectionLabel("设备名与中继地址", 2));
        LinearLayout cfgCard = ui.panel();
        cfgCard.addView(ui.label("设备名与中继", 15f, ui.text(), true));
        TextView cfgHint = ui.label("设备名会出现在电脑的配对确认提示里。中继服务器只转发端到端加密密文，也支持填写自建地址。", 12f, ui.muted(), false);
        cfgHint.setLineSpacing(ui.dp(2.5f), 1f);
        cfgHint.setPadding(0, ui.dp(4), 0, ui.dp(12));
        cfgCard.addView(cfgHint);

        deviceInput = styledInput("本机设备名，如 我的手机", InputType.TYPE_CLASS_TEXT);
        cfgCard.addView(deviceInput);
        relayInput = styledInput("留空默认使用内置中继：" + RelayConfig.DEFAULT_RELAY_URL, InputType.TYPE_CLASS_TEXT | InputType.TYPE_TEXT_VARIATION_URI);
        cfgCard.addView(relayInput, ui.fullWidth(8));
        relayNote = ui.label("", 11.5f, ui.muted(), false);
        relayNote.setPadding(ui.dp(2), ui.dp(6), 0, 0);
        cfgCard.addView(relayNote);

        LinearLayout btnSave = ui.actionButton(0, "保存", 2);
        btnSave.setOnClickListener(v -> saveManual());
        cfgCard.addView(btnSave, ui.fullWidth(12));
        col.addView(cfgCard);

        col.addView(sectionLabel("常驻库与本机密钥", 4));
        col.addView(buildVaultPanel());

        col.addView(sectionLabel("本机存储与诊断", 4));
        col.addView(buildCacheHealthPanel());
        LinearLayout hist = ui.panel();
        hist.addView(ui.label("本机加密历史与日志", 15f, ui.text(), true));
        TextView hn = ui.label("同步组密钥、最近历史（最多 120 条，不含验证码）与常驻收藏均由系统安全芯片加密保存，不进云备份。清空历史不影响常驻收藏。",
                12f, ui.muted(), false);
        hn.setLineSpacing(ui.dp(2.5f), 1f);
        hn.setPadding(0, ui.dp(6), 0, ui.dp(12));
        hist.addView(hn);

        LinearLayout btnDiag = ui.actionButton(R.drawable.ic_copy, "复制诊断日志（不含密钥）", 0);
        btnDiag.setOnClickListener(v -> {
            SyncEngine.get().writeClipboardText(SyncEngine.get().getDiagnosticReport(this));
            Toast.makeText(this, "已复制诊断日志", Toast.LENGTH_SHORT).show();
        });
        hist.addView(btnDiag);

        LinearLayout clear = ui.actionButton(0, "清空最近历史", 3);
        clear.setOnClickListener(v -> new AlertDialog.Builder(this)
                .setTitle("清空最近历史？")
                .setMessage("只清空「最近」里的卡片，常驻分组里的收藏会保留。")
                .setPositiveButton("清空", (d, w) -> {
                    SyncEngine.get().store().clearHistory();
                    SyncEngine.get().scheduleSave();
                    refreshCacheSize();
                    Toast.makeText(this, "已清空最近历史", Toast.LENGTH_SHORT).show();
                })
                .setNegativeButton("取消", null)
                .show());
        hist.addView(clear, ui.fullWidth(8));
        col.addView(hist, ui.fullWidth(8));

        col.addView(sectionLabel("关于 PolaClip", 4));
        LinearLayout aboutCard = ui.panel();
        final String versionLabel = appVersionDisplay();
        LinearLayout verHeader = new LinearLayout(this);
        verHeader.setOrientation(LinearLayout.HORIZONTAL);
        verHeader.setGravity(Gravity.CENTER_VERTICAL);
        verHeader.addView(ui.label("PolaClip 拍立贴（Android）", 14.5f, ui.text(), true),
                new LinearLayout.LayoutParams(0, -2, 1f));
        TextView verPill = ui.label(versionLabel, 11.5f, Ui.CORAL, true);
        verPill.setTypeface(Typeface.MONOSPACE, Typeface.BOLD);
        verPill.setPadding(ui.dp(8), ui.dp(3), ui.dp(8), ui.dp(3));
        verPill.setBackground(ui.round(Ui.withAlpha(Ui.CORAL, 26), 8, Ui.withAlpha(Ui.CORAL, 72), 1));
        verHeader.addView(verPill);
        aboutCard.addView(verHeader);

        TextView aboutMeta = ui.label("Protocol v3 · 端到端加密 · " + getPackageName(), 11.5f, ui.muted(), false);
        aboutMeta.setPadding(0, ui.dp(6), 0, ui.dp(10));
        aboutCard.addView(aboutMeta);

        LinearLayout replayGuide = ui.actionButton(R.drawable.ic_aperture, "重新观看引导教程", 0);
        replayGuide.setOnClickListener(v -> OnboardingGuideSheet.show(this, 0));
        aboutCard.addView(replayGuide, ui.fullWidth(8));

        LinearLayout showHighlights = ui.actionButton(R.drawable.ic_refresh, "查看本版更新亮点", 0);
        showHighlights.setOnClickListener(v -> WhatsNewSheet.show(this));
        aboutCard.addView(showHighlights, ui.fullWidth(8));

        LinearLayout updateRow = ui.actionButton(R.drawable.ic_refresh, "检查更新", 0);
        updateRow.setOnClickListener(v -> {
            if (AppUpdater.get().hasUpdate()) AppUpdater.get().show(this, false);
            else {
                AppUpdater.get().check(this, true);
                new Handler(Looper.getMainLooper()).postDelayed(() -> AppUpdater.get().show(this, false), 900);
            }
        });
        aboutCard.addView(updateRow, ui.fullWidth(8));

        LinearLayout btnCopyVer = ui.actionButton(R.drawable.ic_copy, "复制版本信息", 0);
        btnCopyVer.setOnClickListener(v -> {
            String info = "PolaClip " + versionLabel + " · Protocol v3 E2EE · Android · " + getPackageName();
            SyncEngine.get().writeClipboardText(info);
            Toast.makeText(this, "已复制版本信息", Toast.LENGTH_SHORT).show();
        });
        aboutCard.addView(btnCopyVer, ui.fullWidth(10));
        col.addView(aboutCard);

        return col;
    }

    private LinearLayout buildCacheHealthPanel() {
        LinearLayout card = ui.panel();
        card.addView(ui.label("缓存健康与自动清理", 15f, ui.text(), true));

        LinearLayout picker = ui.actionButton(0, "", 0);
        updateCacheRetentionLabel(picker);
        picker.setOnClickListener(v -> new AlertDialog.Builder(this)
                .setTitle("临时缓存自动清理")
                .setSingleChoiceItems(CACHE_RETENTION_LABELS, cacheRetentionIndex(), (dialog, which) -> {
                    SyncPrefs.setCacheRetentionDays(this, CACHE_RETENTION_DAYS[which]);
                    updateCacheRetentionLabel(picker);
                    SyncEngine.get().scheduleCacheCleanup(this, true);
                    refreshCacheSize();
                    dialog.dismiss();
                })
                .setNegativeButton("取消", null)
                .show());
        card.addView(picker, ui.fullWidth(8));

        cacheSize = ui.label("正在读取临时缓存占用…", 12f, ui.muted(), false);
        card.addView(cacheSize, ui.fullWidth(8));
        card.addView(ui.label("不影响常驻库与已下载离线 OCR 模型", 12f, ui.muted(), false), ui.fullWidth(4));

        clearCacheButton = ui.actionButton(0, "立即清理临时缓存", 3);
        clearCacheButton.setEnabled(!clearingCache);
        clearCacheButton.setOnClickListener(v -> new AlertDialog.Builder(this)
                .setTitle("立即清理临时缓存？")
                .setMessage("将清理临时图片、闲置更新安装包与未常驻的最近记录。不影响常驻库与已下载离线 OCR 模型。")
                .setPositiveButton("清理", (dialog, which) -> {
                    clearingCache = true;
                    clearCacheButton.setEnabled(false);
                    SyncEngine.get().clearTemporaryCaches(this, (ok, message) -> {
                        if (isFinishing() || isDestroyed()) return;
                        clearingCache = false;
                        clearCacheButton.setEnabled(true);
                        refreshCacheSize();
                        Toast.makeText(this, message, Toast.LENGTH_SHORT).show();
                    });
                })
                .setNegativeButton("取消", null)
                .show());
        card.addView(clearCacheButton, ui.fullWidth(8));
        return card;
    }

    private int cacheRetentionIndex() {
        int days = SyncPrefs.getCacheRetentionDays(this);
        for (int i = 0; i < CACHE_RETENTION_DAYS.length; i++) {
            if (CACHE_RETENTION_DAYS[i] == days) return i;
        }
        return 2;
    }

    private void updateCacheRetentionLabel(LinearLayout picker) {
        Ui.setActionText(picker, "临时缓存自动清理 · " + CACHE_RETENTION_LABELS[cacheRetentionIndex()]);
    }

    private void refreshCacheSize() {
        if (cacheSize == null) return;
        SyncEngine.get().readTemporaryCacheBytes(this, bytes -> {
            if (isFinishing() || isDestroyed()) return;
            cacheSize.setText("当前临时缓存占用：" + CacheHealthManager.formatMb(bytes) + "（上限 30 MB）");
        });
    }

    // ------------------------------------------------------------------ vault manager (Tab 2)

    /** 「常驻库与本机密钥」 panel: lock banner + status + group manager + retention + .pcvault + 安全擦除. */
    private LinearLayout buildVaultPanel() {
        LinearLayout vault = ui.panel();
        vault.addView(ui.label("常驻分组加密库", 15f, ui.text(), true));
        TextView vn = ui.label("常驻收藏与最近历史分开加密存储，写入日常历史不会影响常驻库；每次更新前自动保留最近 3 份滚动备份。",
                12f, ui.muted(), false);
        vn.setLineSpacing(ui.dp(2.5f), 1f);
        vn.setPadding(0, ui.dp(6), 0, ui.dp(10));
        vault.addView(vn);

        // Lock banner — only visible while the store is in read-only protection mode.
        vaultLockBox = new LinearLayout(this);
        vaultLockBox.setOrientation(LinearLayout.VERTICAL);
        vaultLockBox.setPadding(ui.dp(12), ui.dp(10), ui.dp(12), ui.dp(10));
        vaultLockBox.setBackground(ui.round(Ui.withAlpha(Ui.DANGER, 20), 12, Ui.withAlpha(Ui.DANGER, 60), 1));
        vaultLockReason = ui.label("", 12f, Ui.DANGER, true);
        vaultLockReason.setLineSpacing(ui.dp(2), 1f);
        vaultLockBox.addView(vaultLockReason);
        LinearLayout lockBtns = new LinearLayout(this);
        lockBtns.setOrientation(LinearLayout.HORIZONTAL);
        lockBtns.setPadding(0, ui.dp(8), 0, 0);
        TextView bRetry = lockChip("重试加载");
        bRetry.setOnClickListener(v -> {
            boolean ok = SyncEngine.get().store().retry();
            if (ok) SyncEngine.get().onPinboardUnlocked();
            Toast.makeText(this, ok ? "已解锁" : "仍无法读取：" + SyncEngine.get().store().getLockReason(), Toast.LENGTH_LONG).show();
            refreshUi();
        });
        TextView bRestore = lockChip("从备份恢复");
        bRestore.setOnClickListener(v -> {
            boolean ok = SyncEngine.get().store().restoreFromBackup();
            if (ok) SyncEngine.get().onPinboardUnlocked();
            Toast.makeText(this, ok ? "已从备份恢复" : "没有可用备份或备份同样不可读", Toast.LENGTH_LONG).show();
            refreshUi();
        });
        TextView bReset = lockChip("重置（原文件移走）");
        bReset.setOnClickListener(v -> new AlertDialog.Builder(this)
                .setTitle("重置常驻库？")
                .setMessage("无法读取的文件会被改名保留（.corrupt），随后以空库重新启动。已知的收藏会被重置。")
                .setPositiveButton("重置", (d, w) -> {
                    SyncEngine.get().store().resetLocked();
                    SyncEngine.get().scheduleSave();
                    Toast.makeText(this, "已重置，原文件已改名保留", Toast.LENGTH_SHORT).show();
                    refreshUi();
                })
                .setNegativeButton("取消", null)
                .show());
        lockBtns.addView(bRetry);
        lockBtns.addView(bRestore);
        lockBtns.addView(bReset);
        vaultLockBox.addView(lockBtns);
        vault.addView(vaultLockBox, ui.fullWidth(8));

        vaultStatus = ui.label("", 12f, ui.muted(), false);
        vaultStatus.setLineSpacing(ui.dp(2), 1f);
        vault.addView(vaultStatus, ui.fullWidth(4));

        // Pinboard group manager.
        TextView gmTitle = ui.label("常驻分组管理", 12f, ui.muted(), true);
        gmTitle.setPadding(0, ui.dp(10), 0, ui.dp(4));
        vault.addView(gmTitle);
        vaultGroupsBox = new LinearLayout(this);
        vaultGroupsBox.setOrientation(LinearLayout.VERTICAL);
        vault.addView(vaultGroupsBox);

        vault.addView(divider());

        // Retention policy switch.
        LinearLayout retRow = new LinearLayout(this);
        retRow.setOrientation(LinearLayout.HORIZONTAL);
        retRow.setGravity(Gravity.CENTER_VERTICAL);
        retRow.setPadding(0, ui.dp(4), 0, ui.dp(4));
        retRow.addView(ui.label("保留策略", 14.5f, ui.text(), true), new LinearLayout.LayoutParams(0, -2, 1f));
        retentionValue = ui.label("", 13f, Ui.CORAL, true);
        retentionValue.setPadding(ui.dp(10), ui.dp(4), ui.dp(10), ui.dp(4));
        retentionValue.setBackground(ui.round(Ui.withAlpha(Ui.CORAL, 24), 12, 0, 0));
        retRow.addView(retentionValue);
        retRow.setOnClickListener(v -> retentionDialog());
        vault.addView(retRow);

        LinearLayout btnVaultDiag = ui.actionButton(0, "常驻库诊断（不含内容）", 0);
        btnVaultDiag.setOnClickListener(v -> new AlertDialog.Builder(this)
                .setTitle("常驻库诊断")
                .setMessage(SyncEngine.get().store().vaultDiagnostics()
                        + "\nretention=" + retentionLabel(SyncPrefs.getRetentionPolicy(this)))
                .setPositiveButton("关闭", null)
                .show());
        vault.addView(btnVaultDiag, ui.fullWidth(8));

        LinearLayout btnExport = ui.actionButton(0, "导出 .pcvault 加密备份", 0);
        btnExport.setOnClickListener(v -> exportVaultDialog());
        vault.addView(btnExport, ui.fullWidth(8));

        LinearLayout btnImport = ui.actionButton(0, "导入 .pcvault 备份", 0);
        btnImport.setOnClickListener(v -> {
            Intent i = new Intent(Intent.ACTION_OPEN_DOCUMENT)
                    .addCategory(Intent.CATEGORY_OPENABLE).setType("*/*");
            try { startActivityForResult(i, REQ_VAULT_IMPORT); }
            catch (Exception e) { Toast.makeText(this, "没有可用的文件选择器", Toast.LENGTH_SHORT).show(); }
        });
        vault.addView(btnImport, ui.fullWidth(8));

        // 安全擦除: long-press to arm, then a confirmation dialog — a stray tap can never nuke the vault.
        LinearLayout wipe = ui.actionButton(R.drawable.ic_close, "安全擦除本机常驻库（长按）", 3);
        wipe.setOnClickListener(v -> Toast.makeText(this, "请长按以执行安全擦除", Toast.LENGTH_SHORT).show());
        wipe.setOnLongClickListener(v -> {
            new AlertDialog.Builder(this)
                    .setTitle("安全擦除本机常驻库？")
                    .setMessage("将删除全部收藏与自定义分组，覆盖写入空库并清除 .bak 备份，不可撤销。最近历史与配对不受影响。")
                    .setPositiveButton("擦除", (d, w) -> {
                        boolean ok = SyncEngine.get().store().eraseVault();
                        Toast.makeText(this, ok ? "已安全擦除常驻库" : "擦除写入失败", Toast.LENGTH_SHORT).show();
                        refreshUi();
                    })
                    .setNegativeButton("取消", null)
                    .show();
            return true;
        });
        vault.addView(wipe, ui.fullWidth(8));
        return vault;
    }

    private TextView lockChip(String label) {
        TextView t = ui.label(label, 11.5f, Ui.DANGER, true);
        t.setPadding(ui.dp(9), ui.dp(5), ui.dp(9), ui.dp(5));
        t.setBackground(ui.round(Ui.withAlpha(Ui.DANGER, 28), 10, 0, 0));
        LinearLayout.LayoutParams lp = new LinearLayout.LayoutParams(-2, -2);
        lp.rightMargin = ui.dp(6);
        t.setLayoutParams(lp);
        return t;
    }

    private void refreshVaultSection() {
        if (vaultStatus == null) return;
        PinboardStore st = SyncEngine.get().store();
        vaultLockBox.setVisibility(st.isLocked() ? View.VISIBLE : View.GONE);
        if (st.isLocked()) {
            vaultLockReason.setText("常驻库已锁定 · " + st.getLockReason() + "\n所有写入已暂停，原文件不会被覆盖。");
        }
        vaultStatus.setText("分组 " + st.groups().size() + " 个 · 收藏 " + st.pinCount() + " 条 · 最近历史 "
                + st.history().size() + " 条" + (st.isLocked() ? " · 已锁定" : " · 已加密落盘"));
        retentionValue.setText(retentionLabel(SyncPrefs.getRetentionPolicy(this)));

        vaultGroupsBox.removeAllViews();
        for (final PinboardStore.Group g : st.groups()) {
            LinearLayout row = new LinearLayout(this);
            row.setOrientation(LinearLayout.HORIZONTAL);
            row.setGravity(Gravity.CENTER_VERTICAL);
            row.setPadding(0, ui.dp(3), 0, ui.dp(3));
            View sw = new View(this);
            sw.setBackground(ui.round(g.color, 5, 0, 0));
            LinearLayout.LayoutParams slp = new LinearLayout.LayoutParams(ui.dp(10), ui.dp(10));
            slp.rightMargin = ui.dp(8);
            row.addView(sw, slp);
            row.addView(ui.label(g.name + "（" + st.pinsIn(g.id).size() + " 条）" + (g.builtin ? " · 内置" : ""),
                    12.5f, ui.text(), false), new LinearLayout.LayoutParams(0, -2, 1f));
            if (!g.builtin) {
                TextView del = ui.label("删除", 11.5f, Ui.DANGER, true);
                del.setPadding(ui.dp(9), ui.dp(4), ui.dp(9), ui.dp(4));
                del.setBackground(ui.round(Ui.withAlpha(Ui.DANGER, 24), 10, 0, 0));
                del.setOnClickListener(v -> new AlertDialog.Builder(this)
                        .setTitle("删除分组「" + g.name + "」？")
                        .setMessage("其中收藏会并入「常用」，不会被删除。")
                        .setPositiveButton("删除", (d, w) -> {
                            SyncEngine.get().store().removeGroup(g.id);
                            SyncEngine.get().scheduleSave();
                            Toast.makeText(this, "已删除分组，收藏并入「常用」", Toast.LENGTH_SHORT).show();
                            refreshUi();
                        })
                        .setNegativeButton("取消", null)
                        .show());
                row.addView(del);
            }
            vaultGroupsBox.addView(row);
        }
    }

    private static String retentionLabel(int v) {
        switch (v) {
            case PinboardStore.RETENTION_CLEAR_ON_LAUNCH: return "每次启动清空";
            case PinboardStore.RETENTION_CLEAR_ON_UPGRADE: return "版本升级后清空（高敏模式）";
            default: return "保留（默认）";
        }
    }

    private void retentionDialog() {
        final String[] labels = {"保留（默认）", "每次启动清空", "版本升级后清空（高敏模式）"};
        new AlertDialog.Builder(this)
                .setTitle("保留策略")
                .setSingleChoiceItems(labels, SyncPrefs.getRetentionPolicy(this), (d, which) -> {
                    SyncPrefs.setRetentionPolicy(this, which);
                    retentionValue.setText(labels[which]);
                    d.dismiss();
                })
                .setNegativeButton("取消", null)
                .show();
    }

    private static String authLabel(int v) {
        switch (v) {
            case SyncPrefs.SECRET_AUTH_ALWAYS: return "每次验证";
            case SyncPrefs.SECRET_AUTH_NEVER: return "免验证";
            default: return "5 分钟内免验证（默认）";
        }
    }

    private void authChoiceDialog() {
        final String[] labels = {"每次验证", "5 分钟内免验证（默认）", "免验证"};
        new AlertDialog.Builder(this)
                .setTitle("密钥复制验证")
                .setSingleChoiceItems(labels, SyncPrefs.getSecretCopyAuth(this), (d, which) -> {
                    SyncPrefs.setSecretCopyAuth(this, which);
                    secretAuthValue.setText(labels[which]);
                    d.dismiss();
                })
                .setNegativeButton("取消", null)
                .show();
    }

    // ------------------------------------------------------------------ .pcvault export / import

    private void readVaultForImport(Uri uri) {
        long knownSize = -1;
        try (android.database.Cursor cursor = getContentResolver().query(uri,
                new String[]{android.provider.OpenableColumns.SIZE}, null, null, null)) {
            if (cursor != null && cursor.moveToFirst() && !cursor.isNull(0)) knownSize = cursor.getLong(0);
        } catch (RuntimeException ignored) {
            // Providers that cannot report a size are still subject to the stream limit.
        }
        try {
            if (knownSize > VaultExport.VAULT_MAX_FILE_BYTES) throw new VaultExport.SizeException();
            byte[] blob;
            try (android.content.res.AssetFileDescriptor fd = getContentResolver().openAssetFileDescriptor(uri, "r")) {
                if (fd == null) throw new java.io.IOException("missing vault");
                long size = Math.max(knownSize, fd.getLength());
                try (java.io.InputStream in = fd.createInputStream()) {
                    blob = VaultExport.readBounded(in, size);
                }
            }
            boolean valid = VaultExport.isVault(blob);
            runOnUiThread(() -> {
                if (isFinishing() || isDestroyed()) return;
                if (valid) importVaultPassword(blob);
                else Toast.makeText(this, "不是有效的 .pcvault 备份文件", Toast.LENGTH_LONG).show();
            });
        } catch (VaultExport.SizeException e) {
            showVaultToast("备份文件不能超过 64 MiB");
        } catch (Exception e) {
            showVaultToast("读取备份失败");
        }
    }

    private void showVaultToast(String message) {
        runOnUiThread(() -> {
            if (!isFinishing() && !isDestroyed()) Toast.makeText(this, message, Toast.LENGTH_LONG).show();
        });
    }

    private void exportVaultDialog() {
        int passwordType = InputType.TYPE_CLASS_TEXT | InputType.TYPE_TEXT_VARIATION_PASSWORD;
        EditText password = styledInput("备份口令（至少 8 个字符）", passwordType);
        EditText confirm = styledInput("确认口令", passwordType);
        LinearLayout box = new LinearLayout(this);
        box.setOrientation(LinearLayout.VERTICAL);
        box.setPadding(ui.dp(22), ui.dp(4), ui.dp(22), 0);
        box.addView(password);
        box.addView(confirm);
        AlertDialog dialog = new AlertDialog.Builder(this)
                .setTitle("导出 .pcvault 加密备份")
                .setMessage("备份将加密整个常驻分组库。请妥善保存口令，导入时需要输入。")
                .setView(box)
                .setPositiveButton("导出", null)
                .setNegativeButton("取消", null)
                .show();
        dialog.getButton(AlertDialog.BUTTON_POSITIVE).setOnClickListener(v -> {
            String value = password.getText().toString();
            if (!VaultExport.validExportPassphrase(value)) {
                password.setError("口令至少需要 8 个字符");
                return;
            }
            if (!value.contentEquals(confirm.getText())) {
                confirm.setError("两次输入的口令不一致");
                return;
            }
            char[] secret = value.toCharArray();
            password.getText().clear();
            confirm.getText().clear();
            dialog.dismiss();
            VAULT_IO.execute(() -> {
                try {
                    byte[] blob = SyncEngine.get().store().exportVault(secret);
                    runOnUiThread(() -> {
                        if (isFinishing() || isDestroyed()) return;
                        pendingVaultExport = blob;
                        Intent i = new Intent(Intent.ACTION_CREATE_DOCUMENT)
                                .addCategory(Intent.CATEGORY_OPENABLE)
                                .setType("application/octet-stream")
                                .putExtra(Intent.EXTRA_TITLE, "pinboard2.pcvault");
                        startActivityForResult(i, REQ_VAULT_EXPORT);
                    });
                } catch (Exception e) {
                    showVaultToast("导出备份失败");
                } finally {
                    java.util.Arrays.fill(secret, '\0');
                }
            });
        });
    }

    private void importVaultPassword(byte[] blob) {
        EditText password = styledInput("备份口令", InputType.TYPE_CLASS_TEXT | InputType.TYPE_TEXT_VARIATION_PASSWORD);
        LinearLayout box = new LinearLayout(this);
        box.setOrientation(LinearLayout.VERTICAL);
        box.setPadding(ui.dp(22), ui.dp(4), ui.dp(22), 0);
        box.addView(password);
        new AlertDialog.Builder(this)
                .setTitle("导入 .pcvault 备份")
                .setMessage("导入会替换当前常驻分组与收藏（最近历史不受影响）。")
                .setView(box)
                .setPositiveButton("导入", (d, w) -> {
                    char[] secret = password.getText().toString().toCharArray();
                    password.getText().clear();
                    VAULT_IO.execute(() -> {
                        boolean ok;
                        try {
                            ok = SyncEngine.get().store().importVault(blob, secret);
                        } finally {
                            java.util.Arrays.fill(secret, '\0');
                        }
                        if (ok) SyncEngine.get().scheduleSave();
                        runOnUiThread(() -> {
                            if (isFinishing() || isDestroyed()) return;
                            Toast.makeText(this, ok ? "已导入常驻库" : "口令错误或备份文件已损坏",
                                    Toast.LENGTH_LONG).show();
                            if (ok) refreshUi();
                        });
                    });
                })
                .setNegativeButton("取消", null)
                .show();
    }

    @SuppressWarnings("deprecation")
    private String appVersionDisplay() {
        try {
            android.content.pm.PackageInfo pi = getPackageManager().getPackageInfo(getPackageName(), 0);
            long code = Build.VERSION.SDK_INT >= 28 ? pi.getLongVersionCode() : pi.versionCode;
            String name = pi.versionName != null ? pi.versionName : "dev";
            return "v" + name + " (Build " + code + ")";
        } catch (Exception e) {
            return "v1.0.0";
        }
    }

    private EditText styledInput(String hint, int inputType) {
        EditText et = new EditText(this);
        et.setHint(hint);
        et.setHintTextColor(ui.faint());
        et.setTextColor(ui.text());
        et.setTextSize(13.5f);
        et.setSingleLine(true);
        et.setInputType(inputType);
        et.setPadding(ui.dp(12), ui.dp(10), ui.dp(12), ui.dp(10));
        et.setBackground(ui.round(ui.subtleFill(), 10, ui.border(), 1));
        return et;
    }

    // ------------------------------------------------------------------ v3 group creation, add-device window & reveal

    private void confirmCreateGroup() {
        final String relay = SyncPrefs.effectiveDefaultRelay(this);
        if (relay.isEmpty()) {
            Toast.makeText(this, RelayConfig.MISSING_RELAY_NOTICE + "（通用 → 中继地址）", Toast.LENGTH_LONG).show();
            activeTab = TAB_ADVANCED;
            applyActiveTab();
            if (relayInput != null) relayInput.requestFocus();
            return;
        }
        final boolean isBuiltinPublic = RelayConfig.DEFAULT_RELAY_URL.equals(relay);
        LinearLayout box = new LinearLayout(this);
        box.setOrientation(LinearLayout.VERTICAL);
        box.setPadding(ui.dp(22), ui.dp(8), ui.dp(22), 0);
        TextView msg = ui.label("将在中继：\n" + relay + "\n创建端到端加密（E2EE）同步组，同一 Wi-Fi 下自动局域网直连。\n\n"
                + (SyncPrefs.isPaired(this) ? "⚠ 将替换当前配对（原组的密钥会被删除）。\n\n" : "")
                + (isBuiltinPublic ? "使用内置公共中继无需管理口令，直接点下方按钮即可建组。"
                        : "自建私有中继（-profile private）需要填写管理口令；公共中继可留空。"), 13f, ui.muted(), false);
        msg.setLineSpacing(ui.dp(3), 1f);
        box.addView(msg);
        final EditText admin = isBuiltinPublic ? null
                : styledInput("私有中继管理口令（可选，不会发送或保存）", InputType.TYPE_CLASS_TEXT | InputType.TYPE_TEXT_VARIATION_PASSWORD);
        if (admin != null) box.addView(admin, ui.fullWidth(12));
        new AlertDialog.Builder(this)
                .setTitle("创建 E2EE 同步组？")
                .setView(box)
                .setPositiveButton("创建并启用", (d, w) -> {
                    getWindow().addFlags(WindowManager.LayoutParams.FLAG_SECURE);
                    Toast.makeText(this, "正在创建同步组…", Toast.LENGTH_SHORT).show();
                    String tok = admin == null ? "" : admin.getText().toString();
                    SyncEngine.get().createGroup(this, relay, tok, (ok, m) -> {
                        getWindow().clearFlags(WindowManager.LayoutParams.FLAG_SECURE);
                        Toast.makeText(this, ok ? "已创建 E2EE 同步组，点「添加设备」邀请电脑加入" : m, Toast.LENGTH_LONG).show();
                        refreshUi();
                    });
                })
                .setNegativeButton("取消", null)
                .show();
    }

    private void openAddDevice() {
        Toast.makeText(this, "正在打开配对窗口…", Toast.LENGTH_SHORT).show();
        SyncEngine.get().openPairingWindow((ok, m) -> {
            if (!ok) Toast.makeText(this, m == null ? "无法打开配对窗口" : m, Toast.LENGTH_LONG).show();
            if (sasInput != null) sasInput.setText("");
            refreshUi();
            h.removeCallbacks(windowTicker);
            h.post(windowTicker);
        });
    }

    private void submitSas() {
        String input = sasInput.getText().toString();
        if (V3Crypto.normalizeSas(input) == null) { Toast.makeText(this, "请输入 6 位数字校验码", Toast.LENGTH_SHORT).show(); return; }
        sasSubmit.setEnabled(false);
        SyncEngine.get().enterSas(input, (ok, m) -> {
            sasSubmit.setEnabled(true);
            sasInput.setText("");
            if (m != null) Toast.makeText(this, m, Toast.LENGTH_LONG).show();
            maskPairing();
            refreshUi();
        });
    }

    /** Countdown, remaining SAS attempts and verified sessions waiting for the owner's input. */
    private void refreshPairingWindow() {
        if (inviteBox == null) return;
        V3Pairing.Window w = SyncEngine.get().pairingWindow();
        boolean open = w != null && w.isOpen() && SyncEngine.get().isOwner();
        if (w != null) w.tick(System.currentTimeMillis());
        inviteBox.setVisibility(open ? View.VISIBLE : View.GONE);
        if (addDeviceBtn != null) Ui.setActionText(addDeviceBtn, open ? "重新打开添加窗口" : "添加设备（打开 2 分钟窗口）");
        if (!open) { if (pairRevealed) maskPairing(); return; }
        long left = Math.max(0, (w.expiresAtMs - System.currentTimeMillis()) / 1000);
        StringBuilder sb = new StringBuilder("窗口剩余 " + left + " 秒 · 还可输入 " + w.remainingSasAttempts() + " 次");
        List<String> pending = w.pendingNames();
        if (!pending.isEmpty()) sb.append("\n等待确认：").append(TextUtils.join("、", pending));
        String pm = SyncEngine.get().pairingMessage();
        if (pm != null) sb.append("\n").append(pm);
        windowStatus.setText(sb.toString());

        // §7.3: a SAS match must be explicitly allowed or denied by the owner.
        String pendingLabel = SyncEngine.get().pendingPairLabel();
        if (pendingLabel != null && !sasConfirmShown) {
            sasConfirmShown = true;
            new AlertDialog.Builder(this).setTitle("校验码一致")
                    .setMessage("「" + pendingLabel + "」输入的校验码与本机一致。\n\n确认允许这台设备加入同步组？")
                    .setPositiveButton("允许加入", (d, w2) -> SyncEngine.get().confirmPairSas(true,
                            (ok, m) -> { if (m != null) Toast.makeText(this, m, Toast.LENGTH_LONG).show(); refreshUi(); }))
                    .setNegativeButton("拒绝", (d, w2) -> SyncEngine.get().confirmPairSas(false, (ok, m) -> refreshUi()))
                    .setCancelable(false)
                    .show();
        } else if (pendingLabel == null) {
            sasConfirmShown = false;
        }
    }

    private String currentPairingCode() {
        V3Pairing.Window w = SyncEngine.get().pairingWindow();
        return w != null && w.isOpen() ? SyncEngine.get().pairingInviteUri() : "";
    }

    /** Reveal: FLAG_SECURE first (no screenshots / screen recording / recents thumbnail), then the invite link. */
    private void revealPairing() {
        String code = currentPairingCode();
        if (code.isEmpty()) { Toast.makeText(this, "请先点「添加设备」打开配对窗口", Toast.LENGTH_SHORT).show(); return; }
        getWindow().addFlags(WindowManager.LayoutParams.FLAG_SECURE);
        pairRevealed = true;
        pairCodeView.setText(code);
        Ui.setActionText(pairRevealBtn, "隐藏");
        h.removeCallbacks(remaskPairing);
        h.postDelayed(remaskPairing, REVEAL_MS);
    }

    private void maskPairing() {
        h.removeCallbacks(remaskPairing);
        pairRevealed = false;
        if (pairCodeView != null) pairCodeView.setText(SecretDetector.FULL_MASK);
        Ui.setActionText(pairRevealBtn, "显示 10 秒");
        getWindow().clearFlags(WindowManager.LayoutParams.FLAG_SECURE);
    }

    private void saveManual() {
        SyncPrefs.setDeviceName(this, deviceInput.getText().toString());
        String raw = relayInput.getText().toString().trim();
        if (!raw.isEmpty() && V3Crypto.normalizeBase(raw) == null) {
            Toast.makeText(this, "中继地址无效（需要 https://，不能含账号、参数）", Toast.LENGTH_LONG).show();
            return;
        }
        SyncPrefs.setRelayUrl(this, raw);
        if (SyncPrefs.isEnabled(this)) SyncEngine.get().reconnectNow(this);
        Toast.makeText(this, raw.isEmpty() ? "已恢复内置公共中继：" + RelayConfig.DEFAULT_RELAY_URL : "已保存", Toast.LENGTH_SHORT).show();
        refreshUi();
    }

    private void pastePairingCode() {
        ClipboardManager cm = (ClipboardManager) getSystemService(CLIPBOARD_SERVICE);
        if (cm == null || !cm.hasPrimaryClip()) {
            Toast.makeText(this, "剪贴板为空", Toast.LENGTH_SHORT).show();
            return;
        }
        ClipData clip = cm.getPrimaryClip();
        CharSequence cs = (clip != null && clip.getItemCount() > 0) ? clip.getItemAt(0).coerceToText(this) : null;
        if (cs != null && PairingUi.looksLikePairing(cs.toString())) {
            PairingUi.handleIncoming(this, cs.toString(), this::refreshUi);
        } else {
            Toast.makeText(this, "剪贴板中没有 polaclip://v3/pair 邀请链接", Toast.LENGTH_LONG).show();
        }
    }

    private void confirmLeave() {
        boolean owner = SyncEngine.get().isOwner();
        new AlertDialog.Builder(this)
                .setTitle(owner ? "解散此组？" : "退出同步并清除配对？")
                .setMessage(owner ? "本机是组主机：将删除本机全部组密钥，组内其他设备将无法再同步，需要重新建组并配对。本机历史与常驻分组会保留。"
                        : "本机会在中继上撤销自己的凭据，并删除本地的组密钥。本机历史与常驻分组会保留，随时可重新扫码加入。")
                .setPositiveButton(owner ? "解散" : "退出并清除", (d, w) -> {
                    SyncEngine.get().leaveSync(this);
                    Toast.makeText(this, "已退出同步并清除配对", Toast.LENGTH_SHORT).show();
                    refreshUi();
                })
                .setNegativeButton("取消", null)
                .show();
    }

    private void confirmKick(final SyncEngine.DeviceInfo d) {
        new AlertDialog.Builder(this)
                .setTitle("断开「" + d.name + "」？")
                .setMessage("将撤销它的凭据并轮换组密钥（epoch +1）：它之后无法再解密任何内容，需要重新配对才能加入。")
                .setPositiveButton("断开", (dlg, w) -> SyncEngine.get().kickDevice(this, d, (ok, msg) -> {
                    Toast.makeText(this, msg, Toast.LENGTH_SHORT).show();
                    refreshUi();
                }))
                .setNegativeButton("取消", null)
                .show();
    }

    // ------------------------------------------------------------------ dynamic UI

    private void refreshTempSessionCard() {
        if (tempRoomBadge == null || tempRoomBtn == null) return;
        TempSessionManager m = TempSessionManager.get();
        boolean active = m.isActive();
        if (active) {
            long mins = Math.max(0, (m.getExpiresAt() - System.currentTimeMillis()) / 60000);
            tempRoomBadge.setText("进行中 · 剩 " + mins + " 分钟");
            tempRoomBadge.setTextColor(Ui.EMERALD);
            tempRoomBadge.setBackground(ui.round(Ui.withAlpha(Ui.EMERALD, ui.dark ? 40 : 24), 10, Ui.withAlpha(Ui.EMERALD, 110), 1));
            Ui.setActionText(tempRoomBtn, "管理临时房间");
        } else {
            tempRoomBadge.setText("未开启");
            tempRoomBadge.setTextColor(ui.muted());
            tempRoomBadge.setBackground(ui.round(ui.subtleFill(), 10, ui.border(), 1));
            Ui.setActionText(tempRoomBtn, "打开临时组队");
        }
    }

    private void refreshUi() {
        refreshTempSessionCard();
        if (activeTab == TAB_ADVANCED) refreshCacheSize();
        if (enableSwitch == null) return;
        boolean paired = SyncPrefs.isPaired(this);
        V3Sync.Group group = SyncEngine.get().currentGroup();
        boolean owner = SyncEngine.get().isOwner();

        if (!lanUserToggled) {
            lanExpanded = !paired;
            if (lanBody != null) lanBody.setVisibility(lanExpanded ? View.VISIBLE : View.GONE);
            if (lanChevron != null) lanChevron.setImageResource(lanExpanded ? R.drawable.ic_chevron_down : R.drawable.ic_chevron_right);
        }

        updatingUi = true;
        enableSwitch.setChecked(SyncPrefs.isEnabled(this));
        if (outboundSwitch != null) outboundSwitch.setChecked(SyncPrefs.isOutboundSyncEnabled(this));
        if (screenshotSwitch != null) screenshotSwitch.setChecked(SyncPrefs.isAutoSyncScreenshots(this));
        if (maskSecretsSwitch != null) maskSecretsSwitch.setChecked(SyncPrefs.isMaskSecrets(this));
        nonClobberSwitch.setChecked(SyncPrefs.isRemoteOverwrite(this));
        stripMdSwitch.setChecked(SyncPrefs.isAutoStripMarkdown(this));
        otpSwitch.setChecked(SyncPrefs.isOtpPushEnabled(this));
        secretsSwitch.setChecked(SyncPrefs.isSyncSecrets(this));
        if (pinSecretsSwitch != null) pinSecretsSwitch.setChecked(SyncPrefs.isPinSyncSecrets(this));
        secretAuthValue.setText(authLabel(SyncPrefs.getSecretCopyAuth(this)));
        if (!relayInput.hasFocus()) relayInput.setText(SyncPrefs.getRelayUrl(this));
        if (!deviceInput.hasFocus()) deviceInput.setText(SyncPrefs.getDeviceName(this));
        updatingUi = false;
        refreshPhotoPaperPicker();
        refreshTogglePreviews();

        SyncEngine eng = SyncEngine.get();
        statusView.setText("状态：" + eng.getStatus());
        statusView.setTextColor(eng.isConnected() ? ui.green() : ui.muted());

        String revoked = SyncPrefs.getRevokedNote(this);
        String storageWarning = SyncPrefs.getGroupStorageWarning();

        // Tab indicator dots: only badge Tab 0 when auth is revoked (never a misleading green dot when online)
        if (tabDots != null && tabDots.length >= 2) {
            tabDots[TAB_CONNECT].setBackground(ui.dot(Ui.DANGER));
            tabDots[TAB_CONNECT].setVisibility((!revoked.isEmpty() || !storageWarning.isEmpty()) ? View.VISIBLE : View.GONE);
        }

        if (paired) {
            routeBadge.setVisibility(View.VISIBLE);
            int lanN = eng.lanPeerCount(this);
            boolean isLan = lanN > 0 || SyncEngine.ROUTE_LAN_DIRECT.equals(eng.getLastRoute());
            routeIcon.setImageResource(isLan ? R.drawable.ic_bolt : R.drawable.ic_cloud);
            routeIcon.setColorFilter(isLan ? ui.green() : Ui.CORAL, PorterDuff.Mode.SRC_IN);
            // Split 发送/接收 path — the old single 「当前链路」 line hid the relay-vs-LAN distinction.
            String[] lines = eng.getRouteLines(this);
            routeSend.setText(lines[0]);
            routeSend.setTextColor(isLan ? ui.green() : ui.text());
            routeRecv.setText(lines[1]);
        } else {
            routeBadge.setVisibility(View.GONE);
        }

        revokedView.setVisibility(revoked.isEmpty() && storageWarning.isEmpty() ? View.GONE : View.VISIBLE);
        revokedView.setText(storageWarning.isEmpty() ? revoked + (paired ? "" : " · 请重新配对") : storageWarning);
        leaveBtn.setVisibility(paired ? View.VISIBLE : View.GONE);

        if (paired && group != null) {
            e2eeRoomBox.setVisibility(View.VISIBLE);
            String host = group.relay.isEmpty() ? "仅局域网" : ClipFormat.host(group.relay);
            e2eeRoomMeta.setText((owner ? "本机是组主机" : "已加入同步组") + " · " + (host.isEmpty() ? group.relay : host)
                    + " · 组 " + group.roomId.substring(0, 8) + "… · " + group.roster.size() + " 台设备 · epoch " + group.epoch);
            ownerBox.setVisibility(owner ? View.VISIBLE : View.GONE);
            if (!pairRevealed) pairCodeView.setText(SecretDetector.FULL_MASK);
        } else {
            e2eeRoomBox.setVisibility(View.GONE);
        }
        createGroupBtn.setVisibility(owner ? View.GONE : View.VISIBLE);
        refreshPairingWindow();
        String effRelay = SyncPrefs.effectiveDefaultRelay(this);
        relayNote.setText(effRelay.isEmpty() ? RelayConfig.MISSING_RELAY_NOTICE + "：创建同步组前请填写自建或公共中继地址。"
                : "当前默认中继：" + effRelay + (group != null && !group.relay.isEmpty() && !group.relay.equals(effRelay)
                ? "\n已加入的组使用邀请中的中继：" + group.relay : ""));
        relayNote.setTextColor(effRelay.isEmpty() ? Ui.CORAL : ui.muted());

        rebuildDevices();
        refreshVaultSection();

        boolean otpAccess = OtpNotificationListenerService.isAccessGranted(this);
        if (otpAccess) {
            otpIcon.setImageResource(R.drawable.ic_check);
            otpIcon.setColorFilter(ui.green(), PorterDuff.Mode.SRC_IN);
            otpStatus.setText(SyncPrefs.isOtpPushEnabled(this) ? "通知使用权已开启 · 验证码自动拾取中" : "通知使用权已开启 · 拾取已暂停");
            otpStatus.setTextColor(ui.green());
        } else {
            otpIcon.setImageResource(R.drawable.ic_lock);
            otpIcon.setColorFilter(ui.faint(), PorterDuff.Mode.SRC_IN);
            otpStatus.setText("通知使用权未开启，验证码无法拾取");
            otpStatus.setTextColor(ui.muted());
        }
        otpAccessBtn.setVisibility(otpAccess ? View.GONE : View.VISIBLE);

        boolean overlayOk = Build.VERSION.SDK_INT < Build.VERSION_CODES.M || Settings.canDrawOverlays(this);
        boolean accOk = isAccessibilityEnabled();
        if (overlayOk && accOk) {
            permSummaryView.setText("跨应用复制自动同步已就绪");
            permSummaryView.setTextColor(ui.green());
            permBody.setVisibility(View.GONE);
        } else {
            permSummaryView.setText("跨应用复制自动同步（还差 " + ((!overlayOk && !accOk) ? "2" : "1") + " 项权限）");
            permSummaryView.setTextColor(ui.text());
            permBody.setVisibility(View.VISIBLE);
            permOverlayView.setText(overlayOk ? "已开启 · 悬浮窗权限" : "未开启 · 悬浮窗权限");
            permOverlayView.setTextColor(overlayOk ? ui.green() : ui.muted());
            permAccessView.setText(accOk ? "已开启 · 无障碍感应" : "未开启 · 无障碍感应");
            permAccessView.setTextColor(accOk ? ui.green() : ui.muted());
        }

        if (tabDots != null && tabDots.length >= 2) {
            boolean needPerm = !overlayOk || !accOk || (SyncPrefs.isOtpPushEnabled(this) && !otpAccess);
            tabDots[TAB_CLIP].setBackground(ui.dot(Ui.CORAL));
            tabDots[TAB_CLIP].setVisibility(needPerm ? View.VISIBLE : View.GONE);
        }

        // §18.9 bulk-delete gate: a peer removed too many pinned items at once — require a local decision.
        Map<String, Object> q = eng.pinQuarantine();
        int pinLimit = eng.consumePinLimitNotice();
        if (pinLimit > 0) Toast.makeText(this, "已达上限，" + pinLimit + " 条未同步", Toast.LENGTH_LONG).show();
        if (q != null && !quarantineShown) {
            quarantineShown = true;
            long n = q.get("count") instanceof Number ? ((Number) q.get("count")).longValue() : 0;
            String peer = String.valueOf(q.get("peer"));
            new AlertDialog.Builder(this).setTitle("批量删除确认")
                    .setMessage("「" + peer + "」请求删除 " + n + " 个固定项，超过单次同步安全阈值。\n\n是否在本机也删除这些固定项？")
                    .setPositiveButton("删除", (d, w) -> eng.resolvePinQuarantine(true))
                    .setNegativeButton("保留", (d, w) -> eng.resolvePinQuarantine(false))
                    .setCancelable(false)
                    .show();
        } else if (q == null) {
            quarantineShown = false;
        }
    }

    private void rebuildDevices() {
        devicesBox.removeAllViews();
        List<SyncEngine.DeviceInfo> devs = SyncEngine.get().getSettingsDevices();
        if (devs.isEmpty()) {
            devicesBox.addView(ui.label("暂无在线设备（未连接时不会显示）", 12.5f, ui.faint(), false));
            return;
        }
        for (final SyncEngine.DeviceInfo d : devs) {
            boolean self = SyncEngine.get().isSelf(this, d);
            LinearLayout row = new LinearLayout(this);
            row.setOrientation(LinearLayout.HORIZONTAL);
            row.setGravity(Gravity.CENTER_VERTICAL);
            row.setPadding(ui.dp(10), ui.dp(8), ui.dp(10), ui.dp(8));
            row.setBackground(ui.round(ui.subtleFill(), 10, ui.border(), 1));

            boolean hasLan = !d.lanUrl.isEmpty();
            boolean hasWarning = d.relayReportedLeft || d.incompatiblePinSync;
            boolean isOnline = self || !d.relayReportedLeft;
            TextView statusMark = ui.label(
                    hasWarning ? "●" : (!isOnline ? "●" : (hasLan ? "⚡" : "●")),
                    hasLan && !hasWarning && isOnline ? 12.5f : 10f,
                    hasWarning ? 0xFFF59E0B : (!isOnline ? ui.faint() : ui.green()),
                    true);
            LinearLayout.LayoutParams smLp = new LinearLayout.LayoutParams(ui.dp(14), -2);
            smLp.rightMargin = ui.dp(6);
            statusMark.setGravity(Gravity.CENTER);
            row.addView(statusMark, smLp);

            ImageView devIc = ui.icon(Ui.platformIconRes(d.platform), 16, Ui.platformColor(d.platform));
            ((LinearLayout.LayoutParams) devIc.getLayoutParams()).rightMargin = ui.dp(10);
            row.addView(devIc);

            String plat = Ui.platformName(d.platform);
            LinearLayout col = new LinearLayout(this);
            col.setOrientation(LinearLayout.VERTICAL);
            TextView name = ui.label(d.name, 13.5f, ui.text(), true);
            name.setSingleLine(true);
            name.setEllipsize(TextUtils.TruncateAt.END);
            col.addView(name);
            String sub = (plat.isEmpty() ? "" : plat) + ("owner".equals(d.role) ? " · 组主机" : "") + (hasLan ? " · " + V3Sync.LABEL_LAN_DIRECT : "");
            if (d.relayReportedLeft) sub += (sub.isEmpty() ? "" : " · ") + "中继报告已退出";
            if (d.incompatiblePinSync) sub += (sub.isEmpty() ? "" : " · ") + "对方版本过旧，常驻条目未同步";
            if (!sub.isEmpty()) col.addView(ui.label(sub, 11f, hasWarning ? 0xFFF59E0B : (hasLan ? ui.green() : ui.muted()), false));
            row.addView(col, new LinearLayout.LayoutParams(0, -2, 1f));

            if (self) {
                TextView me = ui.label("本机", 11.5f, ui.muted(), true);
                me.setPadding(ui.dp(10), ui.dp(4), ui.dp(10), ui.dp(4));
                me.setBackground(ui.round(ui.surface(), 10, ui.border(), 1));
                row.addView(me);
            } else if (SyncEngine.get().isOwner() && !"owner".equals(d.role)) {
                LinearLayout kick = ui.actionButton(0, d.relayReportedLeft ? "移除" : "断开", 3);
                kick.setMinimumHeight(ui.dp(32));
                kick.setPadding(ui.dp(12), ui.dp(4), ui.dp(12), ui.dp(4));
                kick.setOnClickListener(v -> {
                    if (!d.relayReportedLeft) {
                        confirmKick(d);
                        return;
                    }
                    kick.setEnabled(false);
                    SyncEngine.get().kickDevice(this, d, (ok, msg) -> {
                        Toast.makeText(this, msg, Toast.LENGTH_SHORT).show();
                        refreshUi();
                    });
                });
                row.addView(kick);
            }
            LinearLayout.LayoutParams rlp = new LinearLayout.LayoutParams(-1, -2);
            rlp.bottomMargin = ui.dp(6);
            devicesBox.addView(row, rlp);
        }
    }

    private boolean isAccessibilityEnabled() {
        String enabled = Settings.Secure.getString(getContentResolver(), Settings.Secure.ENABLED_ACCESSIBILITY_SERVICES);
        return enabled != null && enabled.contains(getPackageName() + "/" + ClipAccessibilityService.class.getName());
    }

    private void confirmSystemPermission(String title, String message, Runnable launch) {
        new AlertDialog.Builder(this).setTitle(title).setMessage(message + "\n\n是否前往 Android 系统设置？")
                .setNegativeButton("取消", null).setPositiveButton("继续", (d, w) -> launch.run()).show();
    }
}
