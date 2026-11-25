package io.github.ctrixin.polaclip;

import android.Manifest;
import android.animation.ValueAnimator;
import android.app.Activity;
import android.app.AlertDialog;
import android.content.ClipData;
import android.content.ClipboardManager;
import android.content.Intent;
import android.content.pm.PackageManager;
import android.content.res.Configuration;
import android.graphics.Color;
import android.graphics.ColorMatrix;
import android.graphics.ColorMatrixColorFilter;
import android.graphics.Paint;
import android.graphics.Typeface;
import android.graphics.drawable.GradientDrawable;
import android.net.Uri;
import android.os.Build;
import android.os.Bundle;
import android.os.Handler;
import android.os.Looper;
import android.provider.Settings;
import android.text.InputType;
import android.text.TextUtils;
import android.view.Gravity;
import android.view.MotionEvent;
import android.view.View;
import android.widget.Button;
import android.widget.EditText;
import android.widget.FrameLayout;
import android.widget.HorizontalScrollView;
import android.widget.LinearLayout;
import android.widget.ScrollView;
import android.widget.Switch;
import android.widget.TextView;
import android.widget.Toast;
import java.text.SimpleDateFormat;
import java.util.ArrayList;
import java.util.Date;
import java.util.IdentityHashMap;
import java.util.List;
import java.util.Locale;
import java.util.Map;

/**
 * PolaClip main screen: online device ports, Polaroid card stream (1 column on phones,
 * 2-column masonry from sw600dp — Z Fold unfolded / tablets) and the P0 settings.
 */
public final class MainActivity extends Activity {
    private static final int REQ_QR_SCAN = 301;
    private static final long REVEAL_MS = 3000L;

    private final Handler ui = new Handler(Looper.getMainLooper());
    private final Map<SyncEngine.ClipRecord, Long> revealedUntil = new IdentityHashMap<>();
    private final Map<SyncEngine.ClipRecord, Boolean> developed = new IdentityHashMap<>();

    private Switch enableSwitch;
    private TextView statusView;
    private TextView devicesView;
    private LinearLayout onboardCard;
    private LinearLayout permBody;
    private TextView permSummaryView;
    private TextView permOverlayView;
    private TextView permAccessView;
    private LinearLayout cfgBody;
    private TextView cfgToggle;
    private EditText hubInput;
    private EditText tokenInput;
    private EditText deviceInput;
    private LinearLayout portsRow;
    private TextView targetHint;
    private LinearLayout historyBox;
    private Switch nonClobberSwitch;
    private Switch otpSwitch;
    private TextView otpStatus;
    private Button otpAccessBtn;
    private Button pushNowBtn;
    private boolean updatingUi = false;
    private boolean cfgExpanded = false;
    private boolean isDark = false;
    private boolean wide = false;
    /** "" = all devices; otherwise a device id (or name when the hub gave none). */
    private String filterKey = "";

    private final SyncEngine.Listener syncListener = this::refreshUi;

    // ------------------------------------------------------------------ lifecycle

    @Override
    protected void onCreate(Bundle savedInstanceState) {
        super.onCreate(savedInstanceState);
        int night = getResources().getConfiguration().uiMode & Configuration.UI_MODE_NIGHT_MASK;
        isDark = (night == Configuration.UI_MODE_NIGHT_YES);
        wide = getResources().getConfiguration().screenWidthDp >= 600; // sw600dp: Fold unfolded / tablet
        handleDeepLink(getIntent());
        buildUi();
        requestNotifIfNeeded();
        if (SyncPrefs.isEnabled(this)) ClipSyncService.startOrStop(this);
    }

    @Override
    protected void onNewIntent(Intent intent) {
        super.onNewIntent(intent);
        handleDeepLink(intent);
        refreshUi();
    }

    @Override
    protected void onResume() {
        super.onResume();
        SyncEngine.get().addListener(syncListener);
        refreshUi();
    }

    @Override
    protected void onPause() {
        SyncEngine.get().removeListener(syncListener);
        super.onPause();
    }

    @Override
    protected void onDestroy() {
        ui.removeCallbacksAndMessages(null);
        super.onDestroy();
    }

    @Override
    protected void onActivityResult(int requestCode, int resultCode, Intent data) {
        super.onActivityResult(requestCode, resultCode, data);
        if (requestCode == REQ_QR_SCAN && resultCode == RESULT_OK && data != null) {
            String qr = data.getStringExtra(QrScanActivity.EXTRA_QR_TEXT);
            if (SyncPrefs.parsePairing(qr) == null) {
                Toast.makeText(this, "未识别到有效的 PolaClip 配对二维码", Toast.LENGTH_LONG).show();
            } else {
                confirmPairing(qr, "扫码配对成功，正在连接…");
            }
        }
    }

    private void handleDeepLink(Intent intent) {
        if (intent == null || intent.getData() == null) return;
        final String raw = intent.getData().toString();
        intent.setData(null);   // consumed: a rotation / re-creation must not ask (or apply) again
        if (SyncPrefs.parsePairing(raw) == null) {
            Toast.makeText(this, "无效的配对链接", Toast.LENGTH_LONG).show();
            return;
        }
        confirmPairing(raw, "已完成配对，正在连接…");
    }

    private AlertDialog pairingDialog;

    /**
     * EVERY way a pairing payload can arrive (polaclip:// / clipsync:// deep link, http(s)://host/#pair=token link,
     * QR scan, pasted code) goes through this dialog. It shows the target Hub URL and nothing is applied until the
     * user explicitly confirms: a hostile link or QR must never silently re-point this phone's clipboard sync.
     */
    private void confirmPairing(final String raw, final String successToast) {
        final String[] parsed = SyncPrefs.parsePairing(raw);
        if (parsed == null) {
            Toast.makeText(this, "无效的配对码", Toast.LENGTH_LONG).show();
            return;
        }
        if (isFinishing()) return;
        if (pairingDialog != null && pairingDialog.isShowing()) pairingDialog.dismiss();
        final String hubs = parsed[0];
        boolean plainHttp = hubs.toLowerCase(Locale.ROOT).contains("http://");
        String msg = "目标 Hub 地址：\n" + hubs.replace(",", "\n") + "\n\n"
                + (plainHttp ? "⚠ 此地址未加密（HTTP）。仅在可信的局域网 / Tailscale 内确认。\n\n" : "")
                + "确认后，本机的剪贴板内容将同步到此服务器。若非您本人发起，请点取消。";
        pairingDialog = new AlertDialog.Builder(this)
                .setTitle("确认配对到同步主机？")
                .setMessage(msg)
                .setPositiveButton("确认配对", (d, which) -> {
                    if (SyncPrefs.importPairing(this, raw)) {
                        ClipSyncService.startOrStop(this);
                        Toast.makeText(this, successToast, Toast.LENGTH_SHORT).show();
                        refreshUi();
                    } else {
                        Toast.makeText(this, "配对失败", Toast.LENGTH_SHORT).show();
                    }
                })
                .setNegativeButton("取消", null)
                .show();
    }

    private void requestNotifIfNeeded() {
        if (Build.VERSION.SDK_INT >= 33
                && checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED) {
            requestPermissions(new String[]{Manifest.permission.POST_NOTIFICATIONS}, 100);
        }
    }

    // ------------------------------------------------------------------ palette

    private int colorBg() { return isDark ? Color.parseColor("#141311") : Color.parseColor("#E8E2D6"); }
    private int colorPaper() { return isDark ? Color.parseColor("#2B2A28") : Color.parseColor("#F7F4EE"); }
    private int colorBorder() { return isDark ? Color.parseColor("#3A3835") : Color.parseColor("#DDD5C4"); }
    private int colorText() { return isDark ? Color.parseColor("#EDE8DE") : Color.parseColor("#2A2723"); }
    private int colorMuted() { return isDark ? Color.parseColor("#A39C8E") : Color.parseColor("#7A7365"); }
    private int colorAccent() { return Color.parseColor("#2F6FEB"); }
    private static final int GREEN = Color.parseColor("#2EA043");

    /** Mac silver / Win teal / iPhone white / Fold purple. */
    private static int platformColor(String platform, String name) {
        String p = platform == null ? "" : platform.toLowerCase(Locale.ROOT);
        if (p.contains("mac") || p.contains("darwin")) return Color.parseColor("#B8BEC6");
        if (p.contains("win")) return Color.parseColor("#22B8B0");
        if (p.contains("ios") || p.contains("iphone") || p.contains("ipad")) return Color.WHITE;
        return Color.parseColor("#8B5CF6");
    }

    private static String platformGlyph(String platform, String name) {
        String p = platform == null ? "" : platform.toLowerCase(Locale.ROOT);
        String n = name == null ? "" : name.toLowerCase(Locale.ROOT);
        if (p.contains("mac") || p.contains("darwin")) return "💻";
        if (p.contains("win")) return "🖥";
        if (p.contains("ios") || p.contains("iphone") || p.contains("ipad")) return "📱";
        if (n.contains("fold")) return "📖";
        return "📱";
    }

    // ------------------------------------------------------------------ small builders

    private LinearLayout makePanel() {
        LinearLayout card = new LinearLayout(this);
        card.setOrientation(LinearLayout.VERTICAL);
        int p = dp(14);
        card.setPadding(p, p, p, p);
        GradientDrawable gd = new GradientDrawable();
        gd.setColor(colorPaper());
        gd.setCornerRadius(dp(12));
        gd.setStroke(dp(1), colorBorder());
        card.setBackground(gd);
        LinearLayout.LayoutParams lp = new LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT);
        lp.bottomMargin = dp(12);
        card.setLayoutParams(lp);
        return card;
    }

    private Button makeButton(String text, boolean primary) {
        Button b = new Button(this);
        b.setText(text);
        b.setAllCaps(false);
        b.setTextSize(14);
        b.setTypeface(null, primary ? Typeface.BOLD : Typeface.NORMAL);
        b.setTextColor(primary ? Color.WHITE : colorText());
        b.setPadding(dp(14), dp(10), dp(14), dp(10));
        b.setMinHeight(0);
        b.setMinimumHeight(dp(40));
        GradientDrawable gd = new GradientDrawable();
        gd.setColor(primary ? colorAccent() : (isDark ? Color.parseColor("#363431") : Color.parseColor("#EFEAE0")));
        gd.setCornerRadius(dp(10));
        if (!primary) gd.setStroke(dp(1), colorBorder());
        b.setBackground(gd);
        return b;
    }

    private TextView makeLabel(String text, float sp, int color, boolean bold) {
        TextView t = new TextView(this);
        t.setText(text);
        t.setTextSize(sp);
        t.setTextColor(color);
        if (bold) t.setTypeface(null, Typeface.BOLD);
        return t;
    }

    private LinearLayout.LayoutParams fullWidth(int topDp) {
        LinearLayout.LayoutParams lp = new LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT);
        lp.topMargin = dp(topDp);
        return lp;
    }

    // ------------------------------------------------------------------ static UI

    private void buildUi() {
        ScrollView scroll = new ScrollView(this);
        scroll.setBackgroundColor(colorBg());
        LinearLayout root = new LinearLayout(this);
        root.setOrientation(LinearLayout.VERTICAL);
        int pad = dp(16);
        root.setPadding(pad, dp(20), pad, dp(28));
        scroll.addView(root);

        // Header: wordmark + live status
        LinearLayout header = new LinearLayout(this);
        header.setOrientation(LinearLayout.HORIZONTAL);
        header.setGravity(Gravity.CENTER_VERTICAL);
        TextView title = makeLabel("PolaClip", 26, colorText(), true);
        title.setTypeface(Typeface.create("serif", Typeface.BOLD));
        header.addView(title);
        TextView sub = makeLabel("  拍立贴", 13, colorMuted(), false);
        header.addView(sub);
        root.addView(header, fullWidth(0));

        // First-time pairing guide (hidden once paired)
        onboardCard = makePanel();
        onboardCard.addView(makeLabel("2 步配对电脑", 16, colorText(), true));
        TextView obSteps = makeLabel("1. 在 Mac / Windows 打开 PolaClip → 设置 → 跨设备同步 → 扫码配对\n2. 点下方「扫码配对」对准电脑二维码一扫即连", 13, colorMuted(), false);
        obSteps.setLineSpacing(dp(3), 1f);
        obSteps.setPadding(0, dp(6), 0, dp(12));
        onboardCard.addView(obSteps);
        Button obScanBtn = makeButton("📷 扫码配对", true);
        obScanBtn.setOnClickListener(v -> startActivityForResult(new Intent(this, QrScanActivity.class), REQ_QR_SCAN));
        onboardCard.addView(obScanBtn);
        LinearLayout.LayoutParams obLp = (LinearLayout.LayoutParams) onboardCard.getLayoutParams();
        obLp.topMargin = dp(12);
        root.addView(onboardCard);

        // Status + primary actions
        LinearLayout statusCard = makePanel();
        enableSwitch = new Switch(this);
        enableSwitch.setText("后台无感同步");
        enableSwitch.setTextSize(16);
        enableSwitch.setTextColor(colorText());
        enableSwitch.setOnCheckedChangeListener((b, checked) -> {
            if (updatingUi) return;
            SyncPrefs.setEnabled(this, checked);
            ClipSyncService.startOrStop(this);
            refreshUi();
        });
        statusCard.addView(enableSwitch);

        statusView = makeLabel("", 13.5f, colorMuted(), false);
        statusView.setPadding(0, dp(6), 0, dp(2));
        statusCard.addView(statusView);
        devicesView = makeLabel("", 12.5f, colorMuted(), false);
        devicesView.setPadding(0, dp(2), 0, dp(12));
        statusCard.addView(devicesView);

        LinearLayout row1 = new LinearLayout(this);
        row1.setOrientation(LinearLayout.HORIZONTAL);
        Button btnScan = makeButton("📷 扫码配对", true);
        btnScan.setOnClickListener(v -> startActivityForResult(new Intent(this, QrScanActivity.class), REQ_QR_SCAN));
        LinearLayout.LayoutParams r1Left = new LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f);
        r1Left.rightMargin = dp(10);
        row1.addView(btnScan, r1Left);
        Button btnPaste = makeButton("粘贴配对码", false);
        btnPaste.setOnClickListener(v -> pastePairingCode());
        row1.addView(btnPaste, new LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f));
        statusCard.addView(row1);

        pushNowBtn = makeButton("⬆️ 立即发送当前剪贴板", false);
        pushNowBtn.setOnClickListener(v -> {
            OverlayClipboardReader.triggerReadAndPush(this);
            String tn = SyncPrefs.getTargetName(this);
            Toast.makeText(this, tn.isEmpty() ? "已发送当前剪贴板" : "已定向发送到 " + tn, Toast.LENGTH_SHORT).show();
        });
        statusCard.addView(pushNowBtn, fullWidth(10));
        root.addView(statusCard);

        // Online device ports
        TextView portsTitle = makeLabel("在线设备口  ·  点按筛选  ·  长按设为定向发送", 12, colorMuted(), true);
        portsTitle.setPadding(dp(4), dp(4), 0, dp(6));
        root.addView(portsTitle);
        HorizontalScrollView portsScroll = new HorizontalScrollView(this);
        portsScroll.setHorizontalScrollBarEnabled(false);
        portsRow = new LinearLayout(this);
        portsRow.setOrientation(LinearLayout.HORIZONTAL);
        portsRow.setGravity(Gravity.CENTER_VERTICAL);
        portsScroll.addView(portsRow);
        root.addView(portsScroll);
        targetHint = makeLabel("", 12, Color.parseColor("#D97706"), true);
        targetHint.setPadding(dp(4), dp(6), 0, 0);
        root.addView(targetHint);

        // Card stream
        TextView histTitle = makeLabel("照片栏  ·  点按复制  ·  长按发送到设备", 12, colorMuted(), true);
        histTitle.setPadding(dp(4), dp(14), 0, dp(10));
        root.addView(histTitle);
        historyBox = new LinearLayout(this);
        historyBox.setOrientation(LinearLayout.VERTICAL);
        historyBox.setClipChildren(false);
        root.addView(historyBox);

        // P0 sync policy
        LinearLayout policy = makePanel();
        ((LinearLayout.LayoutParams) policy.getLayoutParams()).topMargin = dp(18);
        nonClobberSwitch = new Switch(this);
        nonClobberSwitch.setText("远端仅进抽屉，不自动覆盖本机剪贴板");
        nonClobberSwitch.setTextSize(14.5f);
        nonClobberSwitch.setTextColor(colorText());
        nonClobberSwitch.setOnCheckedChangeListener((b, checked) -> {
            if (updatingUi) return;
            SyncPrefs.setRemoteOverwrite(this, !checked);
        });
        policy.addView(nonClobberSwitch);
        TextView policyNote = makeLabel("开启（默认）：别的设备复制的内容只出现在上方照片栏，点一下才复制，避免双机互相覆盖。关闭：收到即写入本机剪贴板。", 12, colorMuted(), false);
        policyNote.setPadding(0, dp(6), 0, 0);
        policy.addView(policyNote);
        root.addView(policy);

        // P0 OTP
        LinearLayout otp = makePanel();
        otpSwitch = new Switch(this);
        otpSwitch.setText("验证码直达电脑");
        otpSwitch.setTextSize(16);
        otpSwitch.setTextColor(colorText());
        otpSwitch.setOnCheckedChangeListener((b, checked) -> {
            if (updatingUi) return;
            SyncPrefs.setOtpPushEnabled(this, checked);
            refreshUi();
        });
        otp.addView(otpSwitch);
        TextView otpNote = makeLabel("识别短信 / App 通知里的 4–8 位验证码（验证码、动态码、校验码、code、OTP），立即推到电脑剪贴板；60 秒自动焚毁，不写入任何历史。", 12, colorMuted(), false);
        otpNote.setPadding(0, dp(6), 0, dp(6));
        otp.addView(otpNote);
        otpStatus = makeLabel("", 12.5f, colorMuted(), true);
        otp.addView(otpStatus);
        otpAccessBtn = makeButton("去开启通知使用权", true);
        otpAccessBtn.setOnClickListener(v -> {
            try {
                startActivity(OtpNotificationListenerService.accessSettingsIntent(this));
            } catch (Exception e) {
                startActivity(new Intent(Settings.ACTION_NOTIFICATION_LISTENER_SETTINGS));
            }
        });
        otp.addView(otpAccessBtn, fullWidth(8));
        root.addView(otp);

        // Auto-sync permissions
        LinearLayout permCard = makePanel();
        permSummaryView = makeLabel("", 14, colorText(), true);
        permCard.addView(permSummaryView);
        permBody = new LinearLayout(this);
        permBody.setOrientation(LinearLayout.VERTICAL);
        permBody.setPadding(0, dp(8), 0, 0);
        permOverlayView = makeLabel("", 12.5f, colorMuted(), false);
        permBody.addView(permOverlayView);
        Button btnOverlay = makeButton("1. 开启悬浮窗（1像素隐形读剪贴板）", false);
        btnOverlay.setOnClickListener(v ->
                startActivity(new Intent(Settings.ACTION_MANAGE_OVERLAY_PERMISSION, Uri.parse("package:" + getPackageName()))));
        LinearLayout.LayoutParams btnLp1 = fullWidth(6);
        btnLp1.bottomMargin = dp(10);
        permBody.addView(btnOverlay, btnLp1);
        permAccessView = makeLabel("", 12.5f, colorMuted(), false);
        permBody.addView(permAccessView);
        Button btnAccess = makeButton("2. 开启无障碍（微信复制自动感应）", false);
        btnAccess.setOnClickListener(v -> startActivity(new Intent(Settings.ACTION_ACCESSIBILITY_SETTINGS)));
        permBody.addView(btnAccess, fullWidth(6));
        permCard.addView(permBody);
        root.addView(permCard);

        // Connection details (collapsible)
        LinearLayout cfgCard = makePanel();
        cfgToggle = makeLabel("连接设置 ▸", 14, colorText(), true);
        cfgToggle.setOnClickListener(v -> {
            cfgExpanded = !cfgExpanded;
            cfgBody.setVisibility(cfgExpanded ? View.VISIBLE : View.GONE);
            cfgToggle.setText(cfgExpanded ? "连接设置 ▾" : "连接设置 ▸");
        });
        cfgCard.addView(cfgToggle);
        cfgBody = new LinearLayout(this);
        cfgBody.setOrientation(LinearLayout.VERTICAL);
        cfgBody.setVisibility(View.GONE);
        cfgBody.setPadding(0, dp(10), 0, 0);
        hubInput = new EditText(this);
        hubInput.setHint("Hub 地址，如 http://100.x.y.z:8765");
        hubInput.setTextColor(colorText());
        hubInput.setHintTextColor(colorMuted());
        cfgBody.addView(hubInput);
        tokenInput = new EditText(this);
        tokenInput.setHint("访问 Token");
        tokenInput.setTextColor(colorText());
        tokenInput.setHintTextColor(colorMuted());
        tokenInput.setInputType(InputType.TYPE_CLASS_TEXT | InputType.TYPE_TEXT_VARIATION_PASSWORD);
        cfgBody.addView(tokenInput);
        deviceInput = new EditText(this);
        deviceInput.setHint("设备名，如 z-fold8");
        deviceInput.setTextColor(colorText());
        deviceInput.setHintTextColor(colorMuted());
        cfgBody.addView(deviceInput);
        Button btnSave = makeButton("保存并重连", true);
        btnSave.setOnClickListener(v -> {
            SyncPrefs.setHubUrl(this, hubInput.getText().toString());
            SyncPrefs.setToken(this, tokenInput.getText().toString());
            SyncPrefs.setDeviceName(this, deviceInput.getText().toString());
            SyncPrefs.setEnabled(this, true);
            ClipSyncService.startOrStop(this);
            Toast.makeText(this, "已保存并重连", Toast.LENGTH_SHORT).show();
            refreshUi();
        });
        cfgBody.addView(btnSave, fullWidth(8));
        Button btnDiag = makeButton("复制诊断日志（不含 Token）", false);
        btnDiag.setOnClickListener(v -> {
            SyncEngine.get().writeClipboardText(SyncEngine.get().getDiagnosticReport(this));
            Toast.makeText(this, "已复制诊断日志", Toast.LENGTH_SHORT).show();
        });
        cfgBody.addView(btnDiag, fullWidth(8));
        cfgCard.addView(cfgBody);
        root.addView(cfgCard);

        setContentView(scroll);
    }

    private void pastePairingCode() {
        ClipboardManager cm = (ClipboardManager) getSystemService(CLIPBOARD_SERVICE);
        if (cm == null || !cm.hasPrimaryClip()) {
            Toast.makeText(this, "剪贴板为空", Toast.LENGTH_SHORT).show();
            return;
        }
        ClipData clip = cm.getPrimaryClip();
        CharSequence cs = (clip != null && clip.getItemCount() > 0) ? clip.getItemAt(0).coerceToText(this) : null;
        if (cs != null && SyncPrefs.parsePairing(cs.toString()) != null) {
            confirmPairing(cs.toString(), "配对成功，正在连接…");
        } else {
            Toast.makeText(this, "剪贴板中无有效配对码，建议直接点「扫码配对」", Toast.LENGTH_SHORT).show();
        }
    }

    // ------------------------------------------------------------------ dynamic UI

    private String keyOf(SyncEngine.DeviceInfo d) { return d.id.isEmpty() ? d.name : d.id; }
    private String keyOf(SyncEngine.ClipRecord r) { return r.deviceId.isEmpty() ? r.device : r.deviceId; }

    private List<SyncEngine.DeviceInfo> remoteDevices() {
        String selfId = SyncPrefs.getDeviceId(this);
        String selfName = SyncPrefs.getDeviceName(this);
        List<SyncEngine.DeviceInfo> out = new ArrayList<>();
        for (SyncEngine.DeviceInfo d : SyncEngine.get().getOnlineDevices()) {
            boolean self = !d.id.isEmpty() ? d.id.equalsIgnoreCase(selfId) : d.name.equalsIgnoreCase(selfName);
            if (!self) out.add(d);
        }
        return out;
    }

    private void refreshUi() {
        boolean configured = !SyncPrefs.getHubUrl(this).isEmpty() && !SyncPrefs.getToken(this).isEmpty();
        onboardCard.setVisibility(configured ? View.GONE : View.VISIBLE);

        updatingUi = true;
        enableSwitch.setChecked(SyncPrefs.isEnabled(this));
        nonClobberSwitch.setChecked(!SyncPrefs.isRemoteOverwrite(this));
        otpSwitch.setChecked(SyncPrefs.isOtpPushEnabled(this));
        if (!hubInput.hasFocus()) hubInput.setText(SyncPrefs.getHubUrl(this));
        if (!tokenInput.hasFocus()) tokenInput.setText(SyncPrefs.getToken(this));
        if (!deviceInput.hasFocus()) deviceInput.setText(SyncPrefs.getDeviceName(this));
        updatingUi = false;

        statusView.setText("状态：" + SyncEngine.get().getStatus());
        statusView.setTextColor(SyncEngine.get().isConnected() ? GREEN : colorMuted());

        List<SyncEngine.DeviceInfo> devs = SyncEngine.get().getOnlineDevices();
        if (devs.isEmpty()) {
            devicesView.setText("在线设备：暂无");
        } else {
            StringBuilder sb = new StringBuilder("在线设备：");
            for (int i = 0; i < devs.size(); i++) {
                if (i > 0) sb.append(" · ");
                sb.append(devs.get(i).name);
            }
            devicesView.setText(sb.toString());
        }

        // OTP access
        boolean otpAccess = OtpNotificationListenerService.isAccessGranted(this);
        if (otpAccess) {
            otpStatus.setText(SyncPrefs.isOtpPushEnabled(this) ? "✅ 通知使用权已开启 · 验证码监听运行中" : "✅ 通知使用权已开启 · 推送已暂停（开关关闭）");
            otpStatus.setTextColor(GREEN);
        } else {
            otpStatus.setText("⚪ 通知使用权未开启，验证码无法被识别");
            otpStatus.setTextColor(colorMuted());
        }
        otpAccessBtn.setVisibility(otpAccess ? View.GONE : View.VISIBLE);

        boolean overlayOk = Build.VERSION.SDK_INT < Build.VERSION_CODES.M || Settings.canDrawOverlays(this);
        boolean accOk = isAccessibilityEnabled();
        if (overlayOk && accOk) {
            permSummaryView.setText("✅ 微信内复制自动上传已就绪");
            permSummaryView.setTextColor(GREEN);
            permBody.setVisibility(View.GONE);
        } else {
            permSummaryView.setText("开启微信内复制自动上传（还差 " + ((!overlayOk && !accOk) ? "2" : "1") + " 项）");
            permSummaryView.setTextColor(colorText());
            permBody.setVisibility(View.VISIBLE);
            permOverlayView.setText(overlayOk ? "✅ 悬浮窗权限已开启" : "⚪ 悬浮窗权限未开启");
            permAccessView.setText(accOk ? "✅ 无障碍感应已开启" : "⚪ 无障碍感应未开启");
        }

        rebuildPorts();
        rebuildStream();
    }

    private void rebuildPorts() {
        portsRow.removeAllViews();
        List<SyncEngine.DeviceInfo> remotes = remoteDevices();
        // drop a stale filter / target when the device went offline
        boolean filterAlive = filterKey.isEmpty();
        boolean targetAlive = SyncPrefs.getTargetId(this).isEmpty() && SyncPrefs.getTargetName(this).isEmpty();
        for (SyncEngine.DeviceInfo d : remotes) {
            if (keyOf(d).equals(filterKey)) filterAlive = true;
            if (isTarget(d)) targetAlive = true;
        }
        if (!filterAlive) filterKey = "";
        if (!targetAlive) SyncPrefs.setTarget(this, "", "");

        portsRow.addView(makePort("全部", null, Color.parseColor("#6B7280"), filterKey.isEmpty(), false));
        for (SyncEngine.DeviceInfo d : remotes) {
            String label = platformGlyph(d.platform, d.name) + " " + d.name;
            portsRow.addView(makePort(label, d, platformColor(d.platform, d.name),
                    keyOf(d).equals(filterKey), isTarget(d)));
        }
        if (remotes.isEmpty()) {
            TextView none = makeLabel("  暂无其他在线设备", 12.5f, colorMuted(), false);
            portsRow.addView(none);
        }
        String tn = SyncPrefs.getTargetName(this);
        if (tn.isEmpty()) {
            targetHint.setVisibility(View.GONE);
            pushNowBtn.setText("⬆️ 立即发送当前剪贴板");
        } else {
            targetHint.setVisibility(View.VISIBLE);
            targetHint.setText("➤ 定向发送中：仅发给 " + tn + "（长按该设备口取消）");
            pushNowBtn.setText("➤ 发送当前剪贴板到 " + tn);
        }
    }

    private boolean isTarget(SyncEngine.DeviceInfo d) {
        String tid = SyncPrefs.getTargetId(this);
        String tn = SyncPrefs.getTargetName(this);
        if (!tid.isEmpty()) return tid.equalsIgnoreCase(d.id);
        return !tn.isEmpty() && tn.equalsIgnoreCase(d.name);
    }

    private View makePort(String label, final SyncEngine.DeviceInfo dev, int dot, boolean selected, boolean target) {
        TextView chip = new TextView(this);
        chip.setText((target ? "➤ " : "") + label);
        chip.setTextSize(13.5f);
        chip.setSingleLine(true);
        chip.setPadding(dp(14), dp(8), dp(14), dp(8));
        chip.setTextColor(selected ? Color.WHITE : colorText());
        chip.setTypeface(null, selected ? Typeface.BOLD : Typeface.NORMAL);
        GradientDrawable gd = new GradientDrawable();
        gd.setCornerRadius(dp(18));
        gd.setColor(selected ? (dev == null ? Color.parseColor("#4B5563") : darken(dot)) : colorPaper());
        gd.setStroke(dp(target ? 2 : 1), target ? Color.parseColor("#D97706") : (dev == null ? colorBorder() : dot));
        chip.setBackground(gd);
        LinearLayout.LayoutParams lp = new LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.WRAP_CONTENT, LinearLayout.LayoutParams.WRAP_CONTENT);
        lp.rightMargin = dp(8);
        chip.setLayoutParams(lp);
        chip.setOnClickListener(v -> {
            filterKey = (dev == null) ? "" : keyOf(dev);
            refreshUi();
        });
        if (dev != null) {
            chip.setOnLongClickListener(v -> {
                if (isTarget(dev)) {
                    SyncPrefs.setTarget(this, "", "");
                    Toast.makeText(this, "已恢复发送给所有设备", Toast.LENGTH_SHORT).show();
                } else {
                    SyncPrefs.setTarget(this, dev.id, dev.name);
                    Toast.makeText(this, "已设为定向发送：" + dev.name, Toast.LENGTH_SHORT).show();
                }
                refreshUi();
                return true;
            });
        }
        return chip;
    }

    private static int darken(int c) {
        if (c == Color.WHITE) return Color.parseColor("#6B7280");
        float[] hsv = new float[3];
        Color.colorToHSV(c, hsv);
        hsv[2] = Math.min(hsv[2], 0.62f);
        return Color.HSVToColor(hsv);
    }

    // ------------------------------------------------------------------ Polaroid stream

    private void rebuildStream() {
        historyBox.removeAllViews();
        List<SyncEngine.ClipRecord> all = SyncEngine.get().getHistory();
        List<SyncEngine.ClipRecord> items = new ArrayList<>();
        for (SyncEngine.ClipRecord r : all) {
            if (filterKey.isEmpty() || filterKey.equals(keyOf(r))) items.add(r);
        }
        if (items.isEmpty()) {
            LinearLayout empty = makePanel();
            empty.addView(makeLabel(filterKey.isEmpty()
                    ? "暂无照片，在电脑按 Cmd/Ctrl+C 即可冲洗出一张"
                    : "这台设备还没有新照片", 13, colorMuted(), false));
            historyBox.addView(empty);
            return;
        }

        LinearLayout[] cols;
        int[] heights;
        if (wide) {
            LinearLayout rowBox = new LinearLayout(this);
            rowBox.setOrientation(LinearLayout.HORIZONTAL);
            rowBox.setClipChildren(false);
            cols = new LinearLayout[]{newColumn(), newColumn()};
            LinearLayout.LayoutParams a = new LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f);
            a.rightMargin = dp(7);
            LinearLayout.LayoutParams b = new LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f);
            b.leftMargin = dp(7);
            rowBox.addView(cols[0], a);
            rowBox.addView(cols[1], b);
            historyBox.addView(rowBox);
            heights = new int[2];
        } else {
            cols = new LinearLayout[]{newColumn()};
            historyBox.addView(cols[0], new LinearLayout.LayoutParams(
                    LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT));
            heights = new int[1];
        }

        int idx = 0;
        for (SyncEngine.ClipRecord rec : items) {
            int c = 0;
            for (int k = 1; k < cols.length; k++) if (heights[k] < heights[c]) c = k; // masonry: shortest column
            View card = makeCard(rec, idx);
            LinearLayout.LayoutParams lp = new LinearLayout.LayoutParams(
                    LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT);
            lp.bottomMargin = dp(16);
            lp.topMargin = dp(2);
            lp.leftMargin = dp(6);   // room for the ±1.5° tilt and the card shadow
            lp.rightMargin = dp(6);
            cols[c].addView(card, lp);
            heights[c] += estimateHeight(rec);
            idx++;
        }
    }

    private LinearLayout newColumn() {
        LinearLayout l = new LinearLayout(this);
        l.setOrientation(LinearLayout.VERTICAL);
        l.setClipChildren(false);
        return l;
    }

    private int estimateHeight(SyncEngine.ClipRecord r) {
        if ("image".equals(r.kind)) return 190;
        if (SecretDetector.looksSecret(r.text)) return 120;
        if (isLink(r.text)) return 110;
        return 80 + Math.min(3, 1 + r.text.length() / 34) * 18;
    }

    private static boolean isLink(String t) {
        if (t == null) return false;
        String s = t.trim();
        return (s.startsWith("http://") || s.startsWith("https://")) && s.indexOf(' ') < 0 && s.indexOf('\n') < 0;
    }

    private View makeCard(final SyncEngine.ClipRecord rec, int index) {
        final boolean secret = "text".equals(rec.kind) && SecretDetector.looksSecret(rec.text);
        final boolean link = "text".equals(rec.kind) && !secret && isLink(rec.text);
        final PolaroidCard card = new PolaroidCard(this, isDark, platformColor(rec.platform, rec.device), colorBg());
        card.setRotation(index % 2 == 0 ? -1.5f : 1.5f); // gentle ±1.5° tilt

        LinearLayout inner = new LinearLayout(this);
        inner.setOrientation(LinearLayout.VERTICAL);
        inner.setPadding(dp(PolaroidCard.STRIP_W_DP + 8), dp(8), dp(8), dp(8));

        // ---- photo area ----
        final TextView body;
        if ("image".equals(rec.kind)) {
            FrameLayout photo = new FrameLayout(this);
            GradientDrawable g = new GradientDrawable(GradientDrawable.Orientation.TL_BR,
                    isDark ? new int[]{0xFF3D3A35, 0xFF26241F} : new int[]{0xFFCFC7B6, 0xFFA89F8C});
            g.setCornerRadius(dp(2));
            photo.setBackground(g);
            TextView t = makeLabel("📷\n" + rec.text, 12.5f, isDark ? 0xFFD8D1C2 : 0xFF4A4439, false);
            t.setGravity(Gravity.CENTER);
            photo.addView(t, new FrameLayout.LayoutParams(-1, -1, Gravity.CENTER));
            inner.addView(photo, new LinearLayout.LayoutParams(-1, dp(120)));
            body = t;
        } else if (secret) {
            FrameLayout back = new FrameLayout(this);
            GradientDrawable g = new GradientDrawable();
            g.setColor(isDark ? 0xFF1E1D1B : 0xFFE9E3D6); // photo face-down: bare card back
            g.setCornerRadius(dp(2));
            back.setBackground(g);
            back.setPadding(dp(8), dp(10), dp(8), dp(10));
            TextView stampTv = makeLabel("CONFIDENTIAL", 12, Color.parseColor("#C0392B"), true);
            stampTv.setTypeface(Typeface.create(Typeface.MONOSPACE, Typeface.BOLD));
            stampTv.setLetterSpacing(0.14f);
            stampTv.setPadding(dp(6), dp(2), dp(6), dp(2));
            GradientDrawable ring = new GradientDrawable();
            ring.setCornerRadius(dp(3));
            ring.setStroke(dp(2), Color.parseColor("#C0392B"));
            stampTv.setBackground(ring);
            stampTv.setRotation(-6f);
            back.addView(stampTv, new FrameLayout.LayoutParams(-2, -2, Gravity.TOP | Gravity.START));
            TextView mask = makeLabel("", 14, colorText(), false);
            mask.setTypeface(Typeface.MONOSPACE);
            mask.setMaxLines(2);
            mask.setEllipsize(TextUtils.TruncateAt.END);
            FrameLayout.LayoutParams mlp = new FrameLayout.LayoutParams(-1, -2, Gravity.BOTTOM);
            mlp.topMargin = dp(30);
            back.addView(mask, mlp);
            inner.addView(back, new LinearLayout.LayoutParams(-1, dp(86)));
            body = mask;
        } else if (link) {
            LinearLayout box = new LinearLayout(this);
            box.setOrientation(LinearLayout.VERTICAL);
            box.setPadding(dp(10), dp(12), dp(10), dp(12));
            GradientDrawable g = new GradientDrawable(GradientDrawable.Orientation.TL_BR,
                    new int[]{(0x14 << 24) | 0x2F6FEB, (0x05 << 24) | 0x2F6FEB});
            g.setCornerRadius(dp(2));
            box.setBackground(g);
            String url = rec.text.trim();
            String host = Uri.parse(url).getHost();
            TextView domain = makeLabel("🔗 " + (host == null ? url : host), 17, colorText(), true);
            domain.setSingleLine(true);
            domain.setEllipsize(TextUtils.TruncateAt.END);
            box.addView(domain);
            TextView full = makeLabel(url, 11, colorMuted(), false);
            full.setMaxLines(2);
            full.setEllipsize(TextUtils.TruncateAt.END);
            full.setPadding(0, dp(3), 0, 0);
            box.addView(full);
            inner.addView(box);
            body = full;
        } else {
            RuledTextView t = new RuledTextView(this, isDark);
            t.setTypeface(Typeface.MONOSPACE);
            t.setTextSize(12.5f);
            t.setTextColor(colorText());
            t.setLineSpacing(dp(3), 1f);
            t.setMaxLines(3);
            t.setEllipsize(TextUtils.TruncateAt.END);
            t.setText(rec.text);
            t.setPadding(dp(2), dp(2), dp(2), dp(4));
            inner.addView(t);
            body = t;
        }

        // ---- thick bottom edge: handwritten-feel caption ----
        LinearLayout cap = new LinearLayout(this);
        cap.setOrientation(LinearLayout.HORIZONTAL);
        cap.setGravity(Gravity.CENTER_VERTICAL);
        cap.setPadding(dp(2), dp(10), dp(2), dp(6));
        TextView who = makeLabel(platformGlyph(rec.platform, rec.device) + " " + rec.device, 14, colorMuted(), false);
        who.setTypeface(Typeface.create("cursive", Typeface.NORMAL));
        who.setSingleLine(true);
        who.setEllipsize(TextUtils.TruncateAt.END);
        cap.addView(who, new LinearLayout.LayoutParams(0, -2, 1f));
        String meta = new SimpleDateFormat("HH:mm", Locale.US).format(new Date(rec.timeMs));
        if ("text".equals(rec.kind) && !secret) meta += " · " + rec.text.length() + " 字";
        TextView when = makeLabel(meta, 12, colorMuted(), false);
        when.setTypeface(Typeface.create("cursive", Typeface.NORMAL));
        cap.addView(when);
        inner.addView(cap);
        card.addView(inner, 0, new FrameLayout.LayoutParams(-1, -2));

        // ---- secret mask state ----
        if (secret) {
            applySecretState(rec, body);
        }

        // ---- interactions ----
        card.setOnClickListener(v -> onCardTap(rec, card, body, secret));
        card.setOnLongClickListener(v -> {
            showSendMenu(rec);
            return true;
        });
        card.setOnTouchListener((v, ev) -> { // lift & straighten on press, settle on release
            int a = ev.getActionMasked();
            if (a == MotionEvent.ACTION_DOWN) {
                v.animate().rotation(0f).translationY(-dp(4)).setDuration(110).start();
            } else if (a == MotionEvent.ACTION_UP || a == MotionEvent.ACTION_CANCEL) {
                v.animate().rotation(index % 2 == 0 ? -1.5f : 1.5f).translationY(0f).setDuration(160).start();
            }
            return false;
        });

        playDevelopIfNew(rec, card);
        return card;
    }

    private void applySecretState(SyncEngine.ClipRecord rec, TextView mask) {
        Long until = revealedUntil.get(rec);
        if (until != null && until > System.currentTimeMillis()) {
            mask.setText(rec.text.length() > 120 ? rec.text.substring(0, 120) + "…" : rec.text);
        } else {
            revealedUntil.remove(rec);
            int n = Math.min(14, Math.max(6, rec.text.length()));
            StringBuilder sb = new StringBuilder();
            for (int i = 0; i < n; i++) sb.append('•');
            mask.setText(sb);
        }
    }

    private void onCardTap(SyncEngine.ClipRecord rec, PolaroidCard card, TextView body, boolean secret) {
        if ("image".equals(rec.kind)) {
            // Lazy: nothing was downloaded when the picture arrived; fetch it now, then paste-ready it via FileProvider.
            if (rec.clipId <= 0) {
                Toast.makeText(this, "这张图片无法再次获取", Toast.LENGTH_SHORT).show();
                return;
            }
            Toast.makeText(this, "正在取图…", Toast.LENGTH_SHORT).show();
            SyncEngine.get().fetchImage(this, rec.clipId, uri -> {
                if (uri == null) {
                    Toast.makeText(this, "取图失败（Hub 已清理或无法连接）", Toast.LENGTH_SHORT).show();
                } else {
                    SyncEngine.get().writeClipboardImage(this, uri);
                    card.flashCopied();
                    Toast.makeText(this, "图片已复制，可直接粘贴", Toast.LENGTH_SHORT).show();
                }
            });
            return;
        }
        if (secret) {
            Long until = revealedUntil.get(rec);
            boolean open = until != null && until > System.currentTimeMillis();
            if (!open) {
                // first tap: turn the print over for 3 seconds
                revealedUntil.put(rec, System.currentTimeMillis() + REVEAL_MS);
                applySecretState(rec, body);
                ui.postDelayed(() -> {
                    Long u = revealedUntil.get(rec);
                    if (u != null && u <= System.currentTimeMillis() + 50) {
                        revealedUntil.remove(rec);
                        refreshUi(); // cards may have been rebuilt meanwhile: re-mask from state
                    }
                }, REVEAL_MS + 60);
                return;
            }
        }
        SyncEngine.get().writeClipboardText(rec.text);
        card.flashCopied();
    }

    /** "吐片显影": a freshly arrived print starts as a grey-brown negative and develops to color in ~1.2s. */
    private void playDevelopIfNew(SyncEngine.ClipRecord rec, final View card) {
        if (developed.containsKey(rec)) return;
        developed.put(rec, Boolean.TRUE);
        if (System.currentTimeMillis() - rec.timeMs > 2500) return;
        final Paint p = new Paint();
        final ColorMatrix cm = new ColorMatrix();
        card.setLayerType(View.LAYER_TYPE_HARDWARE, p);
        card.setTranslationY(-dp(26));
        card.setAlpha(0f);
        card.animate().translationY(0f).alpha(1f).setDuration(220).start();
        ValueAnimator va = ValueAnimator.ofFloat(0f, 1f);
        va.setDuration(1200);
        va.addUpdateListener(a -> {
            float s = (float) a.getAnimatedValue();
            cm.setSaturation(s);
            // warm sepia cast fading out while the print develops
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

    /** Long-press: send this print to a specific online device (or everyone). */
    private void showSendMenu(final SyncEngine.ClipRecord rec) {
        if (!"text".equals(rec.kind)) return;
        final List<SyncEngine.DeviceInfo> remotes = remoteDevices();
        final List<String> labels = new ArrayList<>();
        labels.add("复制到本机");
        labels.add("发送给所有设备");
        for (SyncEngine.DeviceInfo d : remotes) labels.add("➤ 仅发送给 " + d.name);
        new AlertDialog.Builder(this)
                .setTitle("这张照片…")
                .setItems(labels.toArray(new String[0]), (dlg, which) -> {
                    if (which == 0) {
                        SyncEngine.get().writeClipboardText(rec.text);
                        Toast.makeText(this, "✓ COPIED", Toast.LENGTH_SHORT).show();
                    } else if (which == 1) {
                        SyncEngine.get().pushText(this, rec.text, "", "");
                        Toast.makeText(this, "已发送给所有设备", Toast.LENGTH_SHORT).show();
                    } else {
                        SyncEngine.DeviceInfo d = remotes.get(which - 2);
                        SyncEngine.get().pushText(this, rec.text, d.id, d.name);
                        Toast.makeText(this, "已仅发送给 " + d.name, Toast.LENGTH_SHORT).show();
                    }
                })
                .show();
    }

    private boolean isAccessibilityEnabled() {
        String enabled = Settings.Secure.getString(getContentResolver(), Settings.Secure.ENABLED_ACCESSIBILITY_SERVICES);
        return enabled != null && enabled.contains(getPackageName() + "/" + ClipAccessibilityService.class.getName());
    }

    private int dp(int v) {
        return Math.round(v * getResources().getDisplayMetrics().density);
    }
}
