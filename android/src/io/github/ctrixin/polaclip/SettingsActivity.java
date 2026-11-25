package io.github.ctrixin.polaclip;

import android.app.Activity;
import android.app.AlertDialog;
import android.content.ClipData;
import android.content.ClipboardManager;
import android.content.Intent;
import android.graphics.Color;
import android.graphics.Typeface;
import android.net.Uri;
import android.os.Build;
import android.os.Bundle;
import android.os.Handler;
import android.os.Looper;
import android.provider.Settings;
import android.text.InputType;
import android.view.Gravity;
import android.view.View;
import android.widget.Button;
import android.widget.EditText;
import android.widget.LinearLayout;
import android.widget.ScrollView;
import android.widget.Switch;
import android.widget.TextView;
import android.widget.Toast;
import java.util.ArrayList;
import java.util.List;

/**
 * Everything that is configuration rather than content: sync on/off, pairing (QR / pasted code / LAN auto-discovery
 * with a 6-digit PIN), online devices with kick / leave, sync policy, verification-code push, auto-copy
 * permissions, manual server settings and diagnostics. Opened from the ⚙ button on the home screen.
 */
public final class SettingsActivity extends Activity {
    private static final int REQ_QR_SCAN = 301;
    /** How long 「显示」 reveals the pairing code / token before it is masked again. */
    static final long REVEAL_MS = 10_000L;

    private final Handler h = new Handler(Looper.getMainLooper());
    private Ui ui;
    private LanDiscovery discovery;
    private List<LanPairing.Host> hosts = new ArrayList<>();
    private boolean browsing = false;
    private long discoveryStartedAt = 0;
    private boolean updatingUi = false;
    private boolean cfgExpanded = false;

    private Switch enableSwitch;
    private TextView statusView;
    private TextView revokedView;
    private LinearLayout devicesBox;
    private Button leaveBtn;
    private LinearLayout hostsBox;
    private TextView lanHint;
    private Switch nonClobberSwitch;
    private Switch otpSwitch;
    private Switch secretsSwitch;
    private TextView pairCodeView;
    private Button pairRevealBtn;
    private boolean pairRevealed = false;
    private final Runnable remaskPairing = this::maskPairing;
    private TextView otpStatus;
    private Button otpAccessBtn;
    private LinearLayout permBody;
    private TextView permSummaryView;
    private TextView permOverlayView;
    private TextView permAccessView;
    private LinearLayout cfgBody;
    private TextView cfgToggle;
    private EditText hubInput;
    private EditText tokenInput;
    private EditText deviceInput;

    private final SyncEngine.Listener syncListener = this::refreshUi;

    @Override
    protected void onCreate(Bundle savedInstanceState) {
        super.onCreate(savedInstanceState);
        SyncEngine.get().init(this);
        ui = new Ui(this);
        buildUi();
    }

    @Override
    protected void onResume() {
        super.onResume();
        SyncEngine.get().addListener(syncListener);
        startDiscovery();
        refreshUi();
    }

    @Override
    protected void onPause() {
        maskPairing();                   // never leave the code revealed behind the recents screen
        SyncEngine.get().removeListener(syncListener);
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
        if (requestCode == REQ_QR_SCAN && resultCode == RESULT_OK && data != null) {
            String qr = data.getStringExtra(QrScanActivity.EXTRA_QR_TEXT);
            if (SyncPrefs.parsePairing(qr) == null && !PairingParser.isE2eeInvite(qr)) {
                Toast.makeText(this, "未识别到有效的 PolaClip 配对二维码", Toast.LENGTH_LONG).show();
            } else {
                PairingUi.confirmPairing(this, qr, "扫码配对成功，正在连接…", this::refreshUi);
            }
        }
    }

    // ------------------------------------------------------------------ LAN discovery

    private void startDiscovery() {
        if (discovery != null) return;
        discoveryStartedAt = System.currentTimeMillis();
        discovery = new LanDiscovery(this, SyncPrefs.getDeviceId(this), (list, isBrowsing) -> {
            hosts = list;
            browsing = isBrowsing;
            rebuildHosts();
        });
        discovery.start();
        h.postDelayed(this::rebuildHosts, 8500);   // flip the hint from "searching" to "nothing found"
    }

    private void stopDiscovery() {
        if (discovery != null) discovery.stop();
        discovery = null;
    }

    private void rebuildHosts() {
        if (hostsBox == null) return;
        hostsBox.removeAllViews();
        if (hosts.isEmpty()) {
            boolean waited = System.currentTimeMillis() - discoveryStartedAt > 8000;
            lanHint.setText(!browsing && waited
                    ? "没有发现局域网主机。请确认 Mac 上的 PolaClip 已开启「作为主机」，并且与手机在同一个 Wi-Fi；也可以用上方的扫码 / 粘贴配对码。"
                    : "正在搜索同一 Wi-Fi 下的 PolaClip 主机…");
            lanHint.setVisibility(View.VISIBLE);
            return;
        }
        lanHint.setVisibility(View.GONE);
        for (final LanPairing.Host host : hosts) {
            LinearLayout row = new LinearLayout(this);
            row.setOrientation(LinearLayout.HORIZONTAL);
            row.setGravity(Gravity.CENTER_VERTICAL);
            row.setPadding(ui.dp(12), ui.dp(10), ui.dp(10), ui.dp(10));
            row.setBackground(ui.round(ui.chipBg(), 10, ui.border(), 1));
            TextView name = ui.label("💻 " + host.label(), 14, ui.text(), true);
            LinearLayout col = new LinearLayout(this);
            col.setOrientation(LinearLayout.VERTICAL);
            col.addView(name);
            List<String> bases = host.baseUrls();
            col.addView(ui.label(bases.isEmpty() ? "正在解析地址…" : bases.get(0).replace("http://", "") + " · 局域网直连", 11.5f, ui.muted(), false));
            row.addView(col, new LinearLayout.LayoutParams(0, -2, 1f));
            Button go = ui.button("输入 PIN 连接", 1);
            go.setTextSize(12.5f);
            go.setOnClickListener(v -> PairingUi.showPinDialog(this, host, this::refreshUi));
            row.addView(go, new LinearLayout.LayoutParams(-2, -2));
            LinearLayout.LayoutParams lp = new LinearLayout.LayoutParams(-1, -2);
            lp.topMargin = ui.dp(8);
            hostsBox.addView(row, lp);
        }
    }

    // ------------------------------------------------------------------ static UI

    private void buildUi() {
        ScrollView scroll = new ScrollView(this);
        scroll.setBackgroundColor(ui.bg());
        LinearLayout root = new LinearLayout(this);
        root.setOrientation(LinearLayout.VERTICAL);
        root.setPadding(ui.dp(16), ui.dp(14), ui.dp(16), ui.dp(32));
        scroll.addView(root);

        LinearLayout bar = new LinearLayout(this);
        bar.setOrientation(LinearLayout.HORIZONTAL);
        bar.setGravity(Gravity.CENTER_VERTICAL);
        TextView back = ui.label("‹", 30, ui.text(), false);
        back.setPadding(ui.dp(4), 0, ui.dp(16), ui.dp(4));
        back.setOnClickListener(v -> finish());
        bar.addView(back);
        TextView title = ui.label("设置", 22, ui.text(), true);
        title.setTypeface(Typeface.create("serif", Typeface.BOLD));
        bar.addView(title);
        root.addView(bar);

        // ---- sync + online devices
        LinearLayout sync = ui.panel();
        ((LinearLayout.LayoutParams) sync.getLayoutParams()).topMargin = ui.dp(10);
        enableSwitch = new Switch(this);
        enableSwitch.setText("后台无感同步");
        enableSwitch.setTextSize(16);
        enableSwitch.setTextColor(ui.text());
        enableSwitch.setOnCheckedChangeListener((b, checked) -> {
            if (updatingUi) return;
            SyncPrefs.setEnabled(this, checked);
            ClipSyncService.startOrStop(this);
            refreshUi();
        });
        sync.addView(enableSwitch);
        statusView = ui.label("", 13.5f, ui.muted(), false);
        statusView.setPadding(0, ui.dp(6), 0, ui.dp(2));
        sync.addView(statusView);
        revokedView = ui.label("", 13, Ui.DANGER, true);
        revokedView.setPadding(0, ui.dp(2), 0, ui.dp(4));
        sync.addView(revokedView);

        TextView devTitle = ui.label("在线设备", 12, ui.muted(), true);
        devTitle.setPadding(0, ui.dp(10), 0, ui.dp(4));
        sync.addView(devTitle);
        devicesBox = new LinearLayout(this);
        devicesBox.setOrientation(LinearLayout.VERTICAL);
        sync.addView(devicesBox);
        leaveBtn = ui.button("退出同步并清除配对", 3);
        leaveBtn.setOnClickListener(v -> confirmLeave());
        sync.addView(leaveBtn, ui.fullWidth(12));
        root.addView(sync);

        // ---- pairing
        LinearLayout pair = ui.panel();
        pair.addView(ui.label("配对电脑", 16, ui.text(), true));
        LinearLayout row1 = new LinearLayout(this);
        Button scan = ui.button("📷 扫码配对", 1);
        scan.setOnClickListener(v -> startActivityForResult(new Intent(this, QrScanActivity.class), REQ_QR_SCAN));
        LinearLayout.LayoutParams l1 = new LinearLayout.LayoutParams(0, -2, 1f);
        l1.rightMargin = ui.dp(10);
        row1.addView(scan, l1);
        Button paste = ui.button("粘贴配对码", 0);
        paste.setOnClickListener(v -> pastePairingCode());
        row1.addView(paste, new LinearLayout.LayoutParams(0, -2, 1f));
        pair.addView(row1, ui.fullWidth(10));

        TextView lanTitle = ui.label("局域网自动发现  ·  无需 IP / Tailscale", 12, ui.muted(), true);
        lanTitle.setPadding(0, ui.dp(16), 0, ui.dp(2));
        pair.addView(lanTitle);
        lanHint = ui.label("正在搜索同一 Wi-Fi 下的 PolaClip 主机…", 12.5f, ui.muted(), false);
        lanHint.setLineSpacing(ui.dp(2), 1f);
        lanHint.setPadding(0, ui.dp(4), 0, 0);
        pair.addView(lanHint);
        hostsBox = new LinearLayout(this);
        hostsBox.setOrientation(LinearLayout.VERTICAL);
        pair.addView(hostsBox);
        root.addView(pair);

        // ---- sync policy
        LinearLayout policy = ui.panel();
        nonClobberSwitch = new Switch(this);
        nonClobberSwitch.setText("远端仅进抽屉，不自动覆盖本机剪贴板");
        nonClobberSwitch.setTextSize(14.5f);
        nonClobberSwitch.setTextColor(ui.text());
        nonClobberSwitch.setOnCheckedChangeListener((b, checked) -> {
            if (updatingUi) return;
            SyncPrefs.setRemoteOverwrite(this, !checked);
        });
        policy.addView(nonClobberSwitch);
        TextView policyNote = ui.label("开启（默认）：别的设备复制的内容只出现在首页照片栏，点一下才复制，避免双机互相覆盖。关闭：收到即写入本机剪贴板。", 12, ui.muted(), false);
        policyNote.setPadding(0, ui.dp(6), 0, 0);
        policy.addView(policyNote);
        secretsSwitch = new Switch(this);
        secretsSwitch.setText("同步密钥类内容（密码 / API Key / Token）");
        secretsSwitch.setTextSize(14.5f);
        secretsSwitch.setTextColor(ui.text());
        secretsSwitch.setOnCheckedChangeListener((b, checked) -> {
            if (updatingUi) return;
            SyncPrefs.setSyncSecrets(this, checked);
        });
        LinearLayout.LayoutParams sl = ui.fullWidth(14);
        policy.addView(secretsSwitch, sl);
        TextView secretsNote = ui.label("关闭（默认）：识别为密钥的内容只留在本机（遮罩显示、不落盘），不会推送到其它设备。", 12, ui.muted(), false);
        secretsNote.setPadding(0, ui.dp(6), 0, 0);
        policy.addView(secretsNote);
        root.addView(policy);

        // ---- OTP
        LinearLayout otp = ui.panel();
        otpSwitch = new Switch(this);
        otpSwitch.setText("验证码直达电脑");
        otpSwitch.setTextSize(16);
        otpSwitch.setTextColor(ui.text());
        otpSwitch.setOnCheckedChangeListener((b, checked) -> {
            if (updatingUi) return;
            SyncPrefs.setOtpPushEnabled(this, checked);
            refreshUi();
        });
        otp.addView(otpSwitch);
        TextView otpNote = ui.label("识别短信 / App 通知里的 4–8 位验证码（验证码、动态码、校验码、code、OTP），立即推到电脑剪贴板；60 秒自动焚毁，不写入任何历史。", 12, ui.muted(), false);
        otpNote.setPadding(0, ui.dp(6), 0, ui.dp(6));
        otp.addView(otpNote);
        otpStatus = ui.label("", 12.5f, ui.muted(), true);
        otp.addView(otpStatus);
        otpAccessBtn = ui.button("去开启通知使用权", 1);
        otpAccessBtn.setOnClickListener(v -> {
            try {
                startActivity(OtpNotificationListenerService.accessSettingsIntent(this));
            } catch (Exception e) {
                startActivity(new Intent(Settings.ACTION_NOTIFICATION_LISTENER_SETTINGS));
            }
        });
        otp.addView(otpAccessBtn, ui.fullWidth(8));
        root.addView(otp);

        // ---- auto-copy permissions
        LinearLayout permCard = ui.panel();
        permSummaryView = ui.label("", 14, ui.text(), true);
        permCard.addView(permSummaryView);
        permBody = new LinearLayout(this);
        permBody.setOrientation(LinearLayout.VERTICAL);
        permBody.setPadding(0, ui.dp(8), 0, 0);
        permOverlayView = ui.label("", 12.5f, ui.muted(), false);
        permBody.addView(permOverlayView);
        Button btnOverlay = ui.button("1. 开启悬浮窗（1像素隐形读剪贴板）", 0);
        btnOverlay.setOnClickListener(v ->
                startActivity(new Intent(Settings.ACTION_MANAGE_OVERLAY_PERMISSION, Uri.parse("package:" + getPackageName()))));
        LinearLayout.LayoutParams bl = ui.fullWidth(6);
        bl.bottomMargin = ui.dp(10);
        permBody.addView(btnOverlay, bl);
        permAccessView = ui.label("", 12.5f, ui.muted(), false);
        permBody.addView(permAccessView);
        Button btnAccess = ui.button("2. 开启无障碍（微信复制自动感应）", 0);
        btnAccess.setOnClickListener(v -> startActivity(new Intent(Settings.ACTION_ACCESSIBILITY_SETTINGS)));
        permBody.addView(btnAccess, ui.fullWidth(6));
        permCard.addView(permBody);
        root.addView(permCard);

        // ---- manual connection (collapsible)
        LinearLayout cfgCard = ui.panel();
        cfgToggle = ui.label("手动连接设置 ▸", 14, ui.text(), true);
        cfgToggle.setOnClickListener(v -> {
            cfgExpanded = !cfgExpanded;
            cfgBody.setVisibility(cfgExpanded ? View.VISIBLE : View.GONE);
            cfgToggle.setText(cfgExpanded ? "手动连接设置 ▾" : "手动连接设置 ▸");
        });
        cfgCard.addView(cfgToggle);
        cfgBody = new LinearLayout(this);
        cfgBody.setOrientation(LinearLayout.VERTICAL);
        cfgBody.setVisibility(View.GONE);
        cfgBody.setPadding(0, ui.dp(10), 0, 0);
        hubInput = new EditText(this);
        hubInput.setHint("Hub 地址，如 http://100.x.y.z:8765");
        hubInput.setTextColor(ui.text());
        hubInput.setHintTextColor(ui.muted());
        cfgBody.addView(hubInput);
        tokenInput = new EditText(this);
        tokenInput.setHint("访问 Token");
        tokenInput.setTextColor(ui.text());
        tokenInput.setHintTextColor(ui.muted());
        tokenInput.setInputType(InputType.TYPE_CLASS_TEXT | InputType.TYPE_TEXT_VARIATION_PASSWORD);
        cfgBody.addView(tokenInput);
        deviceInput = new EditText(this);
        deviceInput.setHint("设备名，如 z-fold8");
        deviceInput.setTextColor(ui.text());
        deviceInput.setHintTextColor(ui.muted());
        cfgBody.addView(deviceInput);
        Button btnSave = ui.button("保存并重连", 1);
        btnSave.setOnClickListener(v -> saveManual());
        cfgBody.addView(btnSave, ui.fullWidth(8));

        // This phone's pairing code (to pair another phone to the same hub): masked by default, timed reveal.
        TextView pcTitle = ui.label("本机配对码（含 Token，仅发给自己的设备）", 12, ui.muted(), true);
        pcTitle.setPadding(0, ui.dp(14), 0, ui.dp(4));
        cfgBody.addView(pcTitle);
        pairCodeView = ui.label(SecretDetector.FULL_MASK, 12.5f, ui.text(), false);
        pairCodeView.setTypeface(Typeface.MONOSPACE);
        cfgBody.addView(pairCodeView);
        LinearLayout pcRow = new LinearLayout(this);
        pairRevealBtn = ui.button("显示 10 秒", 0);
        pairRevealBtn.setOnClickListener(v -> { if (pairRevealed) maskPairing(); else revealPairing(); });
        LinearLayout.LayoutParams pl = new LinearLayout.LayoutParams(0, -2, 1f);
        pl.rightMargin = ui.dp(10);
        pcRow.addView(pairRevealBtn, pl);
        Button pairCopy = ui.button("复制配对码", 0);
        pairCopy.setOnClickListener(v -> {
            String code = currentPairingCode();
            if (code.isEmpty()) { Toast.makeText(this, "尚未配对", Toast.LENGTH_SHORT).show(); return; }
            ClipActions.copyPairingSecret(this, code);
            Toast.makeText(this, "已复制（不进历史、不同步，60 秒后自动清除）", Toast.LENGTH_SHORT).show();
        });
        pcRow.addView(pairCopy, new LinearLayout.LayoutParams(0, -2, 1f));
        cfgBody.addView(pcRow, ui.fullWidth(6));
        Button btnDiag = ui.button("复制诊断日志（不含 Token）", 0);
        btnDiag.setOnClickListener(v -> {
            SyncEngine.get().writeClipboardText(SyncEngine.get().getDiagnosticReport(this));
            Toast.makeText(this, "已复制诊断日志", Toast.LENGTH_SHORT).show();
        });
        cfgBody.addView(btnDiag, ui.fullWidth(8));
        cfgCard.addView(cfgBody);
        root.addView(cfgCard);

        // ---- history housekeeping
        LinearLayout hist = ui.panel();
        hist.addView(ui.label("本机历史", 14, ui.text(), true));
        TextView hn = ui.label("最近历史（最多 120 条，不含验证码）与常驻分组只保存在本机私有存储。清空最近历史不会影响常驻分组里的收藏。", 12, ui.muted(), false);
        hn.setPadding(0, ui.dp(4), 0, ui.dp(8));
        hist.addView(hn);
        Button clear = ui.button("清空最近历史", 3);
        clear.setOnClickListener(v -> new AlertDialog.Builder(this)
                .setTitle("清空最近历史？")
                .setMessage("只清空「最近」里的卡片，常驻分组里的收藏会保留。")
                .setPositiveButton("清空", (d, w) -> {
                    SyncEngine.get().store().clearHistory();
                    SyncEngine.get().scheduleSave();
                    Toast.makeText(this, "已清空最近历史", Toast.LENGTH_SHORT).show();
                })
                .setNegativeButton("取消", null)
                .show());
        hist.addView(clear);
        root.addView(hist);

        TextView about = ui.label("PolaClip · io.github.ctrixin.polaclip · 与 Clipline 并存，互不干扰", 11.5f, ui.muted(), false);
        about.setGravity(Gravity.CENTER);
        about.setPadding(0, ui.dp(8), 0, 0);
        root.addView(about);

        setContentView(scroll);
    }

    private static String currentPairingCode(android.content.Context c) {
        return PairingParser.buildPairingCode(SyncPrefs.getHubUrl(c), SyncPrefs.getToken(c));
    }

    private String currentPairingCode() { return currentPairingCode(this); }

    /** Reveal: FLAG_SECURE first (no screenshots / screen recording / recents thumbnail), then the real code. */
    private void revealPairing() {
        String code = currentPairingCode();
        if (code.isEmpty()) { Toast.makeText(this, "尚未配对", Toast.LENGTH_SHORT).show(); return; }
        getWindow().addFlags(android.view.WindowManager.LayoutParams.FLAG_SECURE);
        pairRevealed = true;
        pairCodeView.setText(code);
        tokenInput.setInputType(InputType.TYPE_CLASS_TEXT | InputType.TYPE_TEXT_VARIATION_VISIBLE_PASSWORD);
        pairRevealBtn.setText("隐藏");
        h.removeCallbacks(remaskPairing);
        h.postDelayed(remaskPairing, REVEAL_MS);
    }

    private void maskPairing() {
        h.removeCallbacks(remaskPairing);
        pairRevealed = false;
        if (pairCodeView != null) pairCodeView.setText(SecretDetector.FULL_MASK);
        if (tokenInput != null) tokenInput.setInputType(InputType.TYPE_CLASS_TEXT | InputType.TYPE_TEXT_VARIATION_PASSWORD);
        if (pairRevealBtn != null) pairRevealBtn.setText("显示 10 秒");
        getWindow().clearFlags(android.view.WindowManager.LayoutParams.FLAG_SECURE);
    }

    /** Manual hub / token edit: a changed pairing goes through the same confirmation as every other entry point. */
    private void saveManual() {
        SyncPrefs.setDeviceName(this, deviceInput.getText().toString());
        String hubs = PairingParser.normalizeHubs(hubInput.getText().toString());
        String tok = PairingParser.cleanToken(tokenInput.getText().toString());
        if (hubs == null || tok == null) {
            Toast.makeText(this, "Hub 地址或 Token 无效（需 http(s)://，Token 不能含空格）", Toast.LENGTH_LONG).show();
            return;
        }
        if (hubs.equals(SyncPrefs.getHubUrl(this)) && tok.equals(SyncPrefs.getToken(this))) {
            SyncPrefs.setEnabled(this, true);
            ClipSyncService.startOrStop(this);
            Toast.makeText(this, "已保存并重连", Toast.LENGTH_SHORT).show();
            refreshUi();
            return;
        }
        PairingUi.confirmApply(this, "确认更换同步主机？", hubs, tok, "已保存并重连", this::refreshUi);
    }

    private void pastePairingCode() {
        ClipboardManager cm = (ClipboardManager) getSystemService(CLIPBOARD_SERVICE);
        if (cm == null || !cm.hasPrimaryClip()) {
            Toast.makeText(this, "剪贴板为空", Toast.LENGTH_SHORT).show();
            return;
        }
        ClipData clip = cm.getPrimaryClip();
        CharSequence cs = (clip != null && clip.getItemCount() > 0) ? clip.getItemAt(0).coerceToText(this) : null;
        if (cs != null && (SyncPrefs.parsePairing(cs.toString()) != null || PairingParser.isE2eeInvite(cs.toString()))) {
            PairingUi.confirmPairing(this, cs.toString(), "配对成功，正在连接…", this::refreshUi);
        } else {
            Toast.makeText(this, "剪贴板中无有效配对码，建议点「扫码配对」或用下方局域网发现", Toast.LENGTH_SHORT).show();
        }
    }

    private void confirmLeave() {
        new AlertDialog.Builder(this)
                .setTitle("退出同步并清除配对？")
                .setMessage("本机会断开与主机的连接，并忘记主机地址和 Token。本机已保存的历史与常驻分组不会被删除；之后可以重新配对。")
                .setPositiveButton("退出并清除", (d, w) -> {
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
                .setMessage("主机会把它移出同步并关闭它的连接，它需要重新配对才能再接入。")
                .setPositiveButton("断开", (dlg, w) -> SyncEngine.get().kickDevice(this, d, (ok, msg) -> {
                    Toast.makeText(this, msg, Toast.LENGTH_SHORT).show();
                    refreshUi();
                }))
                .setNegativeButton("取消", null)
                .show();
    }

    // ------------------------------------------------------------------ dynamic UI

    private void refreshUi() {
        if (enableSwitch == null) return;
        boolean paired = SyncPrefs.isPaired(this);
        updatingUi = true;
        enableSwitch.setChecked(SyncPrefs.isEnabled(this));
        nonClobberSwitch.setChecked(!SyncPrefs.isRemoteOverwrite(this));
        otpSwitch.setChecked(SyncPrefs.isOtpPushEnabled(this));
        secretsSwitch.setChecked(SyncPrefs.isSyncSecrets(this));
        if (!hubInput.hasFocus()) hubInput.setText(SyncPrefs.getHubUrl(this));
        if (!tokenInput.hasFocus()) tokenInput.setText(SyncPrefs.getToken(this));
        if (!deviceInput.hasFocus()) deviceInput.setText(SyncPrefs.getDeviceName(this));
        updatingUi = false;

        SyncEngine eng = SyncEngine.get();
        statusView.setText("状态：" + eng.getStatus());
        statusView.setTextColor(eng.isConnected() ? Ui.GREEN : ui.muted());
        String revoked = SyncPrefs.getRevokedNote(this);
        revokedView.setVisibility(revoked.isEmpty() ? View.GONE : View.VISIBLE);
        revokedView.setText("⛔ " + revoked + " · 已停止自动重连，请重新配对");
        leaveBtn.setVisibility(paired ? View.VISIBLE : View.GONE);

        rebuildDevices();

        boolean otpAccess = OtpNotificationListenerService.isAccessGranted(this);
        if (otpAccess) {
            otpStatus.setText(SyncPrefs.isOtpPushEnabled(this) ? "✅ 通知使用权已开启 · 验证码监听运行中" : "✅ 通知使用权已开启 · 推送已暂停（开关关闭）");
            otpStatus.setTextColor(Ui.GREEN);
        } else {
            otpStatus.setText("⚪ 通知使用权未开启，验证码无法被识别");
            otpStatus.setTextColor(ui.muted());
        }
        otpAccessBtn.setVisibility(otpAccess ? View.GONE : View.VISIBLE);

        boolean overlayOk = Build.VERSION.SDK_INT < Build.VERSION_CODES.M || Settings.canDrawOverlays(this);
        boolean accOk = isAccessibilityEnabled();
        if (overlayOk && accOk) {
            permSummaryView.setText("✅ 微信内复制自动上传已就绪");
            permSummaryView.setTextColor(Ui.GREEN);
            permBody.setVisibility(View.GONE);
        } else {
            permSummaryView.setText("开启微信内复制自动上传（还差 " + ((!overlayOk && !accOk) ? "2" : "1") + " 项）");
            permSummaryView.setTextColor(ui.text());
            permBody.setVisibility(View.VISIBLE);
            permOverlayView.setText(overlayOk ? "✅ 悬浮窗权限已开启" : "⚪ 悬浮窗权限未开启");
            permAccessView.setText(accOk ? "✅ 无障碍感应已开启" : "⚪ 无障碍感应未开启");
        }
    }

    private void rebuildDevices() {
        devicesBox.removeAllViews();
        List<SyncEngine.DeviceInfo> devs = SyncEngine.get().getOnlineDevices();
        if (devs.isEmpty()) {
            devicesBox.addView(ui.label("暂无在线设备（未连接时不会显示）", 12.5f, ui.muted(), false));
            return;
        }
        for (final SyncEngine.DeviceInfo d : devs) {
            boolean self = SyncEngine.get().isSelf(this, d);
            LinearLayout row = new LinearLayout(this);
            row.setOrientation(LinearLayout.HORIZONTAL);
            row.setGravity(Gravity.CENTER_VERTICAL);
            row.setPadding(0, ui.dp(5), 0, ui.dp(5));
            View dot = ui.dotView(Ui.platformColor(d.platform), 10);
            ((LinearLayout.LayoutParams) dot.getLayoutParams()).rightMargin = ui.dp(10);
            row.addView(dot);
            String plat = Ui.platformName(d.platform);
            TextView name = ui.label(Ui.platformGlyph(d.platform, d.name) + " " + d.name
                    + (plat.isEmpty() ? "" : "  ·  " + plat), 14, ui.text(), false);
            name.setSingleLine(true);
            name.setEllipsize(android.text.TextUtils.TruncateAt.END);
            row.addView(name, new LinearLayout.LayoutParams(0, -2, 1f));
            if (self) {
                TextView me = ui.label("本机", 12, ui.muted(), true);
                me.setPadding(ui.dp(10), ui.dp(4), ui.dp(10), ui.dp(4));
                me.setBackground(ui.round(ui.chipBg(), 10, ui.border(), 1));
                row.addView(me);
            } else {
                Button kick = ui.button("断开", 3);
                kick.setMinimumHeight(ui.dp(34));
                kick.setPadding(ui.dp(14), ui.dp(4), ui.dp(14), ui.dp(4));
                kick.setOnClickListener(v -> confirmKick(d));
                row.addView(kick);
            }
            devicesBox.addView(row);
        }
    }

    private boolean isAccessibilityEnabled() {
        String enabled = Settings.Secure.getString(getContentResolver(), Settings.Secure.ENABLED_ACCESSIBILITY_SERVICES);
        return enabled != null && enabled.contains(getPackageName() + "/" + ClipAccessibilityService.class.getName());
    }
}
