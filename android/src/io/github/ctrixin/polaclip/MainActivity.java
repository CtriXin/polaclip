package io.github.ctrixin.polaclip;

import android.Manifest;
import android.app.Activity;
import android.app.AlertDialog;
import android.content.Intent;
import android.content.pm.PackageManager;
import android.content.res.Configuration;
import android.graphics.Color;
import android.graphics.Typeface;
import android.graphics.drawable.GradientDrawable;
import android.os.Build;
import android.os.Bundle;
import android.os.Handler;
import android.os.Looper;
import android.text.Editable;
import android.text.InputType;
import android.text.Spannable;
import android.text.SpannableString;
import android.text.TextWatcher;
import android.text.style.ForegroundColorSpan;
import android.view.Gravity;
import android.view.View;
import android.view.ViewOutlineProvider;
import android.view.inputmethod.EditorInfo;
import android.widget.Button;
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

/**
 * PolaClip home = the Polaroid Clipboard History &amp; Pinboard Workbench:
 * header (badge · live connection · 发送剪贴板 · ⚙) → live search → 最近 | 常用 | 密钥 | custom | + shelf tabs →
 * online device ports → rich Polaroid cards (1 column; 2-column masonry from sw600dp / Z Fold unfolded).
 * Tap a card for the detail sheet; the 📋 icon on a card copies instantly. All connection / OTP / pairing
 * configuration lives in {@link SettingsActivity}.
 */
public final class MainActivity extends Activity {
    private static final int REQ_QR_SCAN = 301;
    private static final String TAB_RECENT = "recent";
    private static final int PAGE = 40;

    private final Handler h = new Handler(Looper.getMainLooper());
    private Ui ui;
    private boolean wide;

    // state kept across rebuilds (fold / unfold, dark-mode switch)
    private String tab = TAB_RECENT;
    private String query = "";
    private String filterKey = "";
    private int shown = PAGE;

    private View statusDot;
    private TextView statusText;
    private Button sendBtn;
    private EditText searchInput;
    private TextView searchClear;
    private LinearLayout tabsRow;
    private LinearLayout portsRow;
    private TextView targetHint;
    private LinearLayout banner;
    private LinearLayout feedBox;
    private ScrollView feedScroll;

    private final SyncEngine.Listener syncListener = this::scheduleRefresh;
    private final Runnable refreshTask = this::refreshAll;

    // ------------------------------------------------------------------ lifecycle

    @Override
    protected void onCreate(Bundle savedInstanceState) {
        super.onCreate(savedInstanceState);
        SyncEngine.get().init(this);
        ui = new Ui(this);
        wide = getResources().getConfiguration().screenWidthDp >= 600;   // sw600dp: Fold unfolded / tablet
        handleDeepLink(getIntent());
        buildUi();
        requestNotifIfNeeded();
        if (SyncPrefs.isEnabled(this)) ClipSyncService.startOrStop(this);
    }

    @Override
    public void onConfigurationChanged(Configuration newConfig) {
        super.onConfigurationChanged(newConfig);
        ui = new Ui(this);
        wide = newConfig.screenWidthDp >= 600;
        buildUi();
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
        if (requestCode == REQ_QR_SCAN && resultCode == RESULT_OK && data != null) {
            String qr = data.getStringExtra(QrScanActivity.EXTRA_QR_TEXT);
            if (SyncPrefs.parsePairing(qr) == null && !PairingParser.isE2eeInvite(qr)) {
                Toast.makeText(this, "未识别到有效的 PolaClip 配对二维码", Toast.LENGTH_LONG).show();
            } else {
                PairingUi.confirmPairing(this, qr, "扫码配对成功，正在连接…", this::scheduleRefresh);
            }
        }
    }

    private void handleDeepLink(Intent intent) {
        if (intent == null || intent.getData() == null) return;
        final String raw = intent.getData().toString();
        intent.setData(null);   // consumed: a rotation / re-creation must not ask (or apply) again
        if (SyncPrefs.parsePairing(raw) == null && !PairingParser.isE2eeInvite(raw)) {
            Toast.makeText(this, "无效的配对链接", Toast.LENGTH_LONG).show();
            return;
        }
        PairingUi.confirmPairing(this, raw, "已完成配对，正在连接…", this::scheduleRefresh);
    }

    private void requestNotifIfNeeded() {
        if (Build.VERSION.SDK_INT >= 33
                && checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED) {
            requestPermissions(new String[]{Manifest.permission.POST_NOTIFICATIONS}, 100);
        }
    }

    // ------------------------------------------------------------------ static chrome

    private void buildUi() {
        FrameLayout frame = new FrameLayout(this);
        frame.setBackgroundColor(ui.bg());

        LinearLayout col = new LinearLayout(this);
        col.setOrientation(LinearLayout.VERTICAL);
        frame.addView(col, new FrameLayout.LayoutParams(-1, -1));

        col.addView(buildHeader());
        col.addView(buildSearch());

        HorizontalScrollView tabsScroll = new HorizontalScrollView(this);
        tabsScroll.setHorizontalScrollBarEnabled(false);
        tabsRow = new LinearLayout(this);
        tabsRow.setOrientation(LinearLayout.HORIZONTAL);
        tabsRow.setGravity(Gravity.CENTER_VERTICAL);
        tabsRow.setPadding(ui.dp(16), ui.dp(2), ui.dp(8), ui.dp(2));
        tabsScroll.addView(tabsRow);
        col.addView(tabsScroll, new LinearLayout.LayoutParams(-1, -2));

        HorizontalScrollView portsScroll = new HorizontalScrollView(this);
        portsScroll.setHorizontalScrollBarEnabled(false);
        portsRow = new LinearLayout(this);
        portsRow.setOrientation(LinearLayout.HORIZONTAL);
        portsRow.setGravity(Gravity.CENTER_VERTICAL);
        portsRow.setPadding(ui.dp(16), ui.dp(6), ui.dp(8), ui.dp(2));
        portsScroll.addView(portsRow);
        col.addView(portsScroll, new LinearLayout.LayoutParams(-1, -2));

        targetHint = ui.label("", 12, Color.parseColor("#D97706"), true);
        targetHint.setPadding(ui.dp(20), ui.dp(2), ui.dp(16), 0);
        col.addView(targetHint);

        banner = new LinearLayout(this);
        banner.setOrientation(LinearLayout.VERTICAL);
        banner.setPadding(ui.dp(16), ui.dp(8), ui.dp(16), 0);
        col.addView(banner, new LinearLayout.LayoutParams(-1, -2));

        feedScroll = new ScrollView(this);
        feedScroll.setClipToPadding(false);
        feedBox = new LinearLayout(this);
        feedBox.setOrientation(LinearLayout.VERTICAL);
        feedBox.setClipChildren(false);
        feedBox.setPadding(ui.dp(10), ui.dp(10), ui.dp(10), ui.dp(96));
        feedScroll.addView(feedBox);
        col.addView(feedScroll, new LinearLayout.LayoutParams(-1, 0, 1f));

        TextView fab = new TextView(this);
        fab.setText("＋");
        fab.setTextSize(26);
        fab.setTextColor(Color.WHITE);
        fab.setGravity(Gravity.CENTER);
        fab.setContentDescription("手动添加");
        GradientDrawable fg = new GradientDrawable();
        fg.setShape(GradientDrawable.OVAL);
        fg.setColor(Ui.VERMILION);
        fab.setBackground(fg);
        fab.setElevation(ui.dp(6));
        fab.setOnClickListener(v -> showAddDialog());
        FrameLayout.LayoutParams flp = new FrameLayout.LayoutParams(ui.dp(56), ui.dp(56), Gravity.BOTTOM | Gravity.END);
        flp.setMargins(0, 0, ui.dp(18), ui.dp(20));
        frame.addView(fab, flp);

        setContentView(frame);
    }

    private View buildHeader() {
        LinearLayout header = new LinearLayout(this);
        header.setOrientation(LinearLayout.HORIZONTAL);
        header.setGravity(Gravity.CENTER_VERTICAL);
        header.setPadding(ui.dp(16), ui.dp(12), ui.dp(8), ui.dp(6));

        ImageView badge = new ImageView(this);
        badge.setImageResource(R.mipmap.ic_launcher);   // R2-01 badge
        badge.setScaleType(ImageView.ScaleType.CENTER_CROP);
        badge.setBackground(ui.round(ui.paper(), 9, 0, 0));
        badge.setOutlineProvider(ViewOutlineProvider.BACKGROUND);
        badge.setClipToOutline(true);
        header.addView(badge, new LinearLayout.LayoutParams(ui.dp(38), ui.dp(38)));

        LinearLayout titles = new LinearLayout(this);
        titles.setOrientation(LinearLayout.VERTICAL);
        titles.setPadding(ui.dp(10), 0, ui.dp(6), 0);
        TextView title = ui.label("PolaClip", 22, ui.text(), true);
        title.setTypeface(Typeface.create("serif", Typeface.BOLD));
        titles.addView(title);
        LinearLayout st = new LinearLayout(this);
        st.setOrientation(LinearLayout.HORIZONTAL);
        st.setGravity(Gravity.CENTER_VERTICAL);
        statusDot = ui.dotView(ui.muted(), 8);
        ((LinearLayout.LayoutParams) statusDot.getLayoutParams()).rightMargin = ui.dp(6);
        st.addView(statusDot);
        statusText = ui.label("未连接", 12, ui.muted(), false);
        statusText.setSingleLine(true);
        statusText.setEllipsize(android.text.TextUtils.TruncateAt.END);
        st.addView(statusText);
        titles.addView(st);
        header.addView(titles, new LinearLayout.LayoutParams(0, -2, 1f));

        sendBtn = ui.button("发送剪贴板", 2);
        sendBtn.setTextSize(12.5f);
        sendBtn.setMinimumHeight(ui.dp(36));
        sendBtn.setPadding(ui.dp(12), ui.dp(6), ui.dp(12), ui.dp(6));
        sendBtn.setOnClickListener(v -> {
            if (!SyncPrefs.isEnabled(this)) {
                Toast.makeText(this, "同步未开启，点右上角 ⚙ 配对", Toast.LENGTH_SHORT).show();
                return;
            }
            OverlayClipboardReader.triggerReadAndPush(this);
            String tn = SyncPrefs.getTargetName(this);
            Toast.makeText(this, tn.isEmpty() ? "已发送当前剪贴板" : "已定向发送到 " + tn, Toast.LENGTH_SHORT).show();
        });
        header.addView(sendBtn, new LinearLayout.LayoutParams(-2, -2));

        TextView gear = new TextView(this);
        gear.setText("⚙");
        gear.setTextSize(22);
        gear.setTextColor(ui.text());
        gear.setGravity(Gravity.CENTER);
        gear.setContentDescription("设置");
        gear.setOnClickListener(v -> startActivity(new Intent(this, SettingsActivity.class)));
        header.addView(gear, new LinearLayout.LayoutParams(ui.dp(46), ui.dp(44)));
        return header;
    }

    private View buildSearch() {
        LinearLayout row = new LinearLayout(this);
        row.setOrientation(LinearLayout.HORIZONTAL);
        row.setGravity(Gravity.CENTER_VERTICAL);
        row.setBackground(ui.round(ui.paper(), 20, ui.border(), 1));
        row.setPadding(ui.dp(14), 0, ui.dp(6), 0);
        TextView icon = ui.label("🔍", 14, ui.muted(), false);
        row.addView(icon);
        searchInput = new EditText(this);
        searchInput.setHint("搜索文字 · 链接 · 标题 · 设备名");
        searchInput.setHintTextColor(ui.muted());
        searchInput.setTextColor(ui.text());
        searchInput.setTextSize(14);
        searchInput.setSingleLine(true);
        searchInput.setBackground(null);
        searchInput.setImeOptions(EditorInfo.IME_ACTION_SEARCH);
        searchInput.setInputType(InputType.TYPE_CLASS_TEXT);
        searchInput.setPadding(ui.dp(8), ui.dp(10), ui.dp(4), ui.dp(10));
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
        searchClear = ui.label("×", 22, ui.muted(), false);
        searchClear.setGravity(Gravity.CENTER);
        searchClear.setVisibility(query.isEmpty() ? View.GONE : View.VISIBLE);
        searchClear.setOnClickListener(v -> searchInput.setText(""));
        row.addView(searchClear, new LinearLayout.LayoutParams(ui.dp(40), ui.dp(40)));
        LinearLayout.LayoutParams lp = new LinearLayout.LayoutParams(-1, -2);
        lp.setMargins(ui.dp(16), ui.dp(4), ui.dp(16), ui.dp(8));
        row.setLayoutParams(lp);
        return row;
    }

    // ------------------------------------------------------------------ refresh pipeline

    private void scheduleRefresh() {
        h.removeCallbacks(refreshTask);
        h.postDelayed(refreshTask, 50);
    }

    private void refreshAll() {
        refreshHeader();
        rebuildTabs();
        rebuildPorts();
        rebuildBanner();
        rebuildFeed();
    }

    private void refreshHeader() {
        SyncEngine eng = SyncEngine.get();
        boolean connected = eng.isConnected();
        if (connected) {
            int n = Math.max(1, eng.getOnlineDevices().size());
            statusText.setText("已连接 · " + n + " 台设备");
            statusText.setTextColor(Ui.GREEN);
            statusDot.setBackground(ui.dot(Ui.GREEN));
        } else {
            String detail = eng.getStatus();
            boolean revoked = !SyncPrefs.getRevokedNote(this).isEmpty();
            statusText.setText("未连接" + (detail.isEmpty() || "未开启".equals(detail) ? "" : " · " + detail));
            statusText.setTextColor(revoked ? Ui.DANGER : ui.muted());
            statusDot.setBackground(ui.dot(revoked ? Ui.DANGER : ui.muted()));
        }
    }

    private void rebuildTabs() {
        tabsRow.removeAllViews();
        final PinboardStore st = SyncEngine.get().store();
        if (!TAB_RECENT.equals(tab) && st.group(tab) == null) tab = TAB_RECENT;
        tabsRow.addView(tabChip("最近", TAB_RECENT.equals(tab), Ui.BLUE, 0, null));
        for (final PinboardStore.Group g : st.groups()) {
            tabsRow.addView(tabChip(g.name, g.id.equals(tab), g.color, g.color, g));
        }
        TextView plus = ui.chip("+", false, Ui.BLUE);
        plus.setContentDescription("新建分组");
        plus.setOnClickListener(v -> showGroupDialog(null));
        tabsRow.addView(plus);
    }

    private TextView tabChip(String name, boolean selected, int accent, int dotColor, final PinboardStore.Group g) {
        TextView c = ui.chip(name, selected, accent);
        if (!selected && dotColor != 0) {
            SpannableString sp = new SpannableString("● " + name);
            sp.setSpan(new ForegroundColorSpan(dotColor), 0, 1, Spannable.SPAN_EXCLUSIVE_EXCLUSIVE);
            c.setText(sp);
        }
        final String id = g == null ? TAB_RECENT : g.id;
        c.setOnClickListener(v -> {
            tab = id;
            shown = PAGE;
            rebuildTabs();
            rebuildFeed();
            feedScroll.scrollTo(0, 0);
        });
        if (g != null) c.setOnLongClickListener(v -> { showGroupMenu(g); return true; });
        return c;
    }

    private void rebuildPorts() {
        portsRow.removeAllViews();
        List<SyncEngine.DeviceInfo> remotes = SyncEngine.get().getRemoteDevices(this);
        boolean filterAlive = filterKey.isEmpty();
        boolean targetAlive = SyncPrefs.getTargetId(this).isEmpty() && SyncPrefs.getTargetName(this).isEmpty();
        for (SyncEngine.DeviceInfo d : remotes) {
            if (keyOf(d).equals(filterKey)) filterAlive = true;
            if (isTarget(d)) targetAlive = true;
        }
        if (!filterAlive && SyncEngine.get().isConnected()) filterKey = "";
        if (!targetAlive && SyncEngine.get().isConnected()) SyncPrefs.setTarget(this, "", "");

        portsRow.addView(port("全部", null, filterKey.isEmpty(), false));
        // keep a device filter usable even while it is briefly offline: show it as a chip too
        for (SyncEngine.DeviceInfo d : remotes) {
            portsRow.addView(port(Ui.platformGlyph(d.platform, d.name) + " " + d.name, d, keyOf(d).equals(filterKey), isTarget(d)));
        }
        if (remotes.isEmpty()) {
            TextView none = ui.label(SyncEngine.get().isConnected() ? "暂无其他在线设备" : "未连接 · 显示本机历史", 12, ui.muted(), false);
            none.setPadding(ui.dp(4), 0, ui.dp(10), 0);
            portsRow.addView(none);
        }
        TextView refresh = ui.chip("↻ 刷新", false, Ui.BLUE);
        refresh.setOnClickListener(v -> {
            if (!SyncPrefs.isEnabled(this)) {
                Toast.makeText(this, "同步未开启，点 ⚙ 配对", Toast.LENGTH_SHORT).show();
                return;
            }
            SyncEngine.get().refreshHistory(this, true);
            Toast.makeText(this, "正在从主机拉取最近的剪贴…", Toast.LENGTH_SHORT).show();
        });
        portsRow.addView(refresh);

        String tn = SyncPrefs.getTargetName(this);
        if (tn.isEmpty()) {
            targetHint.setVisibility(View.GONE);
            sendBtn.setText("发送剪贴板");
        } else {
            targetHint.setVisibility(View.VISIBLE);
            targetHint.setText("➤ 定向发送中：仅发给 " + tn + "（长按该设备取消）");
            sendBtn.setText("发给 " + (tn.length() > 6 ? tn.substring(0, 6) + "…" : tn));
        }
    }

    private String keyOf(SyncEngine.DeviceInfo d) { return d.id.isEmpty() ? d.name : d.id; }

    private boolean isTarget(SyncEngine.DeviceInfo d) {
        String tid = SyncPrefs.getTargetId(this);
        String tn = SyncPrefs.getTargetName(this);
        if (!tid.isEmpty()) return tid.equalsIgnoreCase(d.id);
        return !tn.isEmpty() && tn.equalsIgnoreCase(d.name);
    }

    private View port(String label, final SyncEngine.DeviceInfo dev, boolean selected, boolean target) {
        int accent = dev == null ? Color.parseColor("#4B5563") : Ui.darken(Ui.platformColor(dev.platform));
        TextView chip = ui.chip((target ? "➤ " : "") + label, selected, accent);
        if (target) chip.setBackground(ui.round(selected ? accent : ui.chipBg(), 18, Color.parseColor("#D97706"), 2));
        chip.setOnClickListener(v -> {
            filterKey = (dev == null) ? "" : keyOf(dev);
            shown = PAGE;
            rebuildPorts();
            rebuildFeed();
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
                rebuildPorts();
                return true;
            });
        }
        return chip;
    }

    private void rebuildBanner() {
        banner.removeAllViews();
        String revoked = SyncPrefs.getRevokedNote(this);
        boolean paired = SyncPrefs.isPaired(this);
        if (!revoked.isEmpty() && !SyncPrefs.isEnabled(this)) {
            LinearLayout p = ui.panel();
            p.setBackground(ui.round(ui.dark ? Color.parseColor("#3A2724") : Color.parseColor("#FBE9E6"), 12, Ui.DANGER, 1));
            p.addView(ui.label("⛔ " + revoked, 14, Ui.DANGER, true));
            TextView sub = ui.label("同步已停止，不会再自动重连。下方是本机已保存的历史；到设置里重新配对即可恢复。", 12.5f, ui.muted(), false);
            sub.setPadding(0, ui.dp(4), 0, ui.dp(8));
            p.addView(sub);
            Button b = ui.button("⚙ 重新配对", 1);
            b.setOnClickListener(v -> startActivity(new Intent(this, SettingsActivity.class)));
            p.addView(b);
            banner.addView(p);
        } else if (!paired) {
            LinearLayout p = ui.panel();
            p.addView(ui.label("还没有连接电脑", 15, ui.text(), true));
            TextView sub = ui.label("同一 Wi-Fi 下的 Mac 会自动出现在设置里，输入它显示的 6 位配对码即可；也可以扫码配对。未连接时仍可手动记录并收藏文字。", 12.5f, ui.muted(), false);
            sub.setLineSpacing(ui.dp(2), 1f);
            sub.setPadding(0, ui.dp(4), 0, ui.dp(10));
            p.addView(sub);
            LinearLayout row = new LinearLayout(this);
            Button scan = ui.button("📷 扫码配对", 1);
            scan.setOnClickListener(v -> startActivityForResult(new Intent(this, QrScanActivity.class), REQ_QR_SCAN));
            LinearLayout.LayoutParams a = new LinearLayout.LayoutParams(0, -2, 1f);
            a.rightMargin = ui.dp(8);
            row.addView(scan, a);
            Button lan = ui.button("🔎 发现局域网主机", 0);
            lan.setOnClickListener(v -> startActivity(new Intent(this, SettingsActivity.class)));
            row.addView(lan, new LinearLayout.LayoutParams(0, -2, 1f));
            p.addView(row);
            banner.addView(p);
        }
    }

    // ------------------------------------------------------------------ the Polaroid feed

    private static final class Entry {
        final ClipItem item;
        final PinboardStore.Pin pin;
        Entry(ClipItem item, PinboardStore.Pin pin) { this.item = item; this.pin = pin; }
    }

    private List<Entry> collect() {
        PinboardStore st = SyncEngine.get().store();
        List<Entry> out = new ArrayList<>();
        if (TAB_RECENT.equals(tab)) {
            for (ClipItem it : PinboardStore.filter(st.history(), query, filterKey)) out.add(new Entry(it, null));
        } else {
            for (PinboardStore.Pin p : st.filterPins(tab, query, filterKey)) out.add(new Entry(p.item, p));
        }
        return out;
    }

    private void rebuildFeed() {
        feedBox.removeAllViews();
        final PinboardStore st = SyncEngine.get().store();
        List<Entry> entries = collect();
        if (entries.isEmpty()) {
            feedBox.addView(emptyState());
            return;
        }
        LinearLayout[] cols;
        int[] heights;
        if (wide) {
            LinearLayout rowBox = new LinearLayout(this);
            rowBox.setOrientation(LinearLayout.HORIZONTAL);
            rowBox.setClipChildren(false);
            cols = new LinearLayout[]{newColumn(), newColumn()};
            LinearLayout.LayoutParams a = new LinearLayout.LayoutParams(0, -2, 1f);
            a.rightMargin = ui.dp(5);
            LinearLayout.LayoutParams b = new LinearLayout.LayoutParams(0, -2, 1f);
            b.leftMargin = ui.dp(5);
            rowBox.addView(cols[0], a);
            rowBox.addView(cols[1], b);
            feedBox.addView(rowBox);
            heights = new int[2];
        } else {
            cols = new LinearLayout[]{newColumn()};
            feedBox.addView(cols[0], new LinearLayout.LayoutParams(-1, -2));
            heights = new int[1];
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
        };

        int total = entries.size();
        int limit = Math.min(total, shown);
        for (int i = 0; i < limit; i++) {
            Entry e = entries.get(i);
            int c = 0;
            for (int k = 1; k < cols.length; k++) if (heights[k] < heights[c]) c = k;   // masonry: shortest column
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
            lp.setMargins(ui.dp(6), ui.dp(2), ui.dp(6), ui.dp(16));   // room for the tilt + elevation
            cols[c].addView(card, lp);
            heights[c] += estimateHeight(e.item);
        }
        if (total > limit) {
            Button more = ui.button("显示更多（还有 " + (total - limit) + " 条）", 0);
            more.setOnClickListener(v -> { shown += PAGE; rebuildFeed(); });
            feedBox.addView(more, ui.fullWidth(4));
        }
    }

    private LinearLayout newColumn() {
        LinearLayout l = new LinearLayout(this);
        l.setOrientation(LinearLayout.VERTICAL);
        l.setClipChildren(false);
        return l;
    }

    private int estimateHeight(ClipItem r) {
        if (r.isImage()) return 200;
        if (r.isSecret()) return 150;
        if (r.isLink()) return 140;
        return 100 + Math.min(4, 1 + r.text.length() / 34) * 18;
    }

    private View emptyState() {
        LinearLayout p = ui.panel();
        p.setGravity(Gravity.CENTER_HORIZONTAL);
        p.setPadding(ui.dp(20), ui.dp(26), ui.dp(20), ui.dp(22));
        PinboardStore.Group g = SyncEngine.get().store().group(tab);
        String title, body;
        if (!query.trim().isEmpty()) {
            title = "没有匹配「" + query.trim() + "」的内容";
            body = "试试更短的关键词，或换一个分组 / 设备再找。";
        } else if (g != null) {
            title = "「" + g.name + "」还没有收藏";
            body = "点开任意一张卡片 → 收藏到常驻分组，常用的文字、链接和密钥就会一直待在这里。也可以直接手动添加。";
        } else if (!filterKey.isEmpty()) {
            title = "这台设备还没有新照片";
            body = "在它上面复制点什么，会立刻冲洗出一张。";
        } else {
            title = "还没有拍立贴";
            body = "复制一段文字、链接，或分享一张截图给 PolaClip，它就会在这里冲洗出来。也可以点下方「＋ 手动添加」写一条。";
        }
        TextView icon = ui.label("📷", 34, ui.muted(), false);
        icon.setGravity(Gravity.CENTER);
        p.addView(icon);
        TextView t = ui.label(title, 16, ui.text(), true);
        t.setGravity(Gravity.CENTER);
        t.setPadding(0, ui.dp(8), 0, ui.dp(6));
        p.addView(t);
        TextView b = ui.label(body, 13, ui.muted(), false);
        b.setGravity(Gravity.CENTER);
        b.setLineSpacing(ui.dp(3), 1f);
        p.addView(b);
        Button add = ui.button("＋ 手动添加", 2);
        add.setOnClickListener(v -> showAddDialog());
        LinearLayout.LayoutParams lp = new LinearLayout.LayoutParams(-2, -2);
        lp.topMargin = ui.dp(14);
        lp.gravity = Gravity.CENTER_HORIZONTAL;
        p.addView(add, lp);
        LinearLayout.LayoutParams plp = (LinearLayout.LayoutParams) p.getLayoutParams();
        plp.setMargins(ui.dp(6), ui.dp(6), ui.dp(6), 0);
        return p;
    }

    // ------------------------------------------------------------------ dialogs

    private void showAddDialog() {
        final PinboardStore st = SyncEngine.get().store();
        final PinboardStore.Group inGroup = TAB_RECENT.equals(tab) ? null : st.group(tab);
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
                .setTitle("手动添加")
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
        Toast.makeText(this, send ? "已保存并发送" : (group != null ? "已收藏到「" + group.name + "」" : "已保存"), Toast.LENGTH_SHORT).show();
        scheduleRefresh();
    }

    private void showGroupMenu(final PinboardStore.Group g) {
        List<String> items = new ArrayList<>();
        if (!g.builtin) items.add("重命名");
        items.add("更改标签颜色");
        if (!g.builtin) items.add("删除分组（连同其中的收藏）");
        final String[] arr = items.toArray(new String[0]);
        new AlertDialog.Builder(this)
                .setTitle("分组「" + g.name + "」")
                .setItems(arr, (d, which) -> {
                    String s = arr[which];
                    if (s.startsWith("重命名") || s.startsWith("更改")) showGroupDialog(g);
                    else confirmDeleteGroup(g);
                })
                .show();
    }

    private void confirmDeleteGroup(final PinboardStore.Group g) {
        int n = SyncEngine.get().store().pinsIn(g.id).size();
        new AlertDialog.Builder(this)
                .setTitle("删除分组「" + g.name + "」？")
                .setMessage(n > 0 ? "其中的 " + n + " 条收藏会一并移除（不影响最近历史）。" : "这个分组是空的。")
                .setPositiveButton("删除", (d, w) -> {
                    SyncEngine.get().store().removeGroup(g.id);
                    SyncEngine.get().scheduleSave();
                    if (g.id.equals(tab)) tab = TAB_RECENT;
                    scheduleRefresh();
                })
                .setNegativeButton("取消", null)
                .show();
    }

    /** New group (existing == null) or rename / recolour. */
    private void showGroupDialog(final PinboardStore.Group existing) {
        final PinboardStore st = SyncEngine.get().store();
        final int[] chosen = {existing != null ? existing.color : PinboardStore.PALETTE[2]};
        LinearLayout box = new LinearLayout(this);
        box.setOrientation(LinearLayout.VERTICAL);
        box.setPadding(ui.dp(22), ui.dp(8), ui.dp(22), 0);
        final EditText name = new EditText(this);
        name.setHint("分组名称，如「工作」「地址」");
        name.setSingleLine(true);
        name.setText(existing != null ? existing.name : "");
        name.setEnabled(existing == null || !existing.builtin);
        box.addView(name);
        TextView lbl = ui.label("标签颜色", 12, ui.muted(), true);
        lbl.setPadding(0, ui.dp(12), 0, ui.dp(6));
        box.addView(lbl);
        final LinearLayout sw = new LinearLayout(this);
        sw.setOrientation(LinearLayout.HORIZONTAL);
        final List<View> dots = new ArrayList<>();
        for (final int c : PinboardStore.PALETTE) {
            View dv = new View(this);
            LinearLayout.LayoutParams lp = new LinearLayout.LayoutParams(ui.dp(34), ui.dp(34));
            lp.rightMargin = ui.dp(10);
            sw.addView(dv, lp);
            dots.add(dv);
            dv.setOnClickListener(v -> { chosen[0] = c; paintSwatches(dots, chosen[0]); });
        }
        paintSwatches(dots, chosen[0]);
        box.addView(sw);
        new AlertDialog.Builder(this)
                .setTitle(existing == null ? "新建分组" : "编辑分组")
                .setView(box)
                .setPositiveButton("保存", (d, w) -> {
                    if (existing == null) {
                        PinboardStore.Group g = st.addGroup(name.getText().toString(), chosen[0]);
                        if (g == null) {
                            Toast.makeText(this, "名称为空 / 重复，或分组已达上限", Toast.LENGTH_SHORT).show();
                            return;
                        }
                        tab = g.id;
                    } else if (!st.updateGroup(existing.id, name.getText().toString(), chosen[0])) {
                        Toast.makeText(this, "名称为空或与其他分组重复", Toast.LENGTH_SHORT).show();
                        return;
                    }
                    SyncEngine.get().scheduleSave();
                    shown = PAGE;
                    scheduleRefresh();
                })
                .setNegativeButton("取消", null)
                .show();
    }

    private void paintSwatches(List<View> dots, int selected) {
        for (int i = 0; i < dots.size(); i++) {
            int c = PinboardStore.PALETTE[i];
            GradientDrawable gd = new GradientDrawable();
            gd.setShape(GradientDrawable.OVAL);
            gd.setColor(c);
            if (c == selected) gd.setStroke(ui.dp(3), ui.text());
            dots.get(i).setBackground(gd);
        }
    }
}
