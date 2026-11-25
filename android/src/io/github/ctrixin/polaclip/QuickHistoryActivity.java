package io.github.ctrixin.polaclip;

import android.app.Activity;
import android.content.Intent;
import android.graphics.Color;
import android.graphics.drawable.GradientDrawable;
import android.os.Bundle;
import android.os.Handler;
import android.os.Looper;
import android.text.Editable;
import android.text.InputType;
import android.text.TextWatcher;
import android.util.DisplayMetrics;
import android.view.Gravity;
import android.view.View;
import android.view.WindowManager;
import android.widget.EditText;
import android.widget.FrameLayout;
import android.widget.HorizontalScrollView;
import android.widget.LinearLayout;
import android.widget.ScrollView;
import android.widget.TextView;
import java.util.ArrayList;
import java.util.List;

/**
 * Floating quick-history popup, launched from the persistent notification, the Quick Settings tile or the app
 * shortcut. A translucent bottom sheet over whatever app is in front (WeChat / Chrome / Feishu): the latest
 * 12 Polaroid cards + search + 最近 / 常用 / 密钥 tabs. Tap any card to copy it and drop straight back to the app
 * underneath; long-press for the full detail sheet.
 */
public final class QuickHistoryActivity extends Activity {
    private static final int LATEST = 12;
    private static final String TAB_RECENT = "recent";

    private final Handler h = new Handler(Looper.getMainLooper());
    private Ui ui;
    private String tab = TAB_RECENT;
    private String query = "";
    private LinearLayout tabsRow;
    private LinearLayout list;
    private TextView statusText;
    private View statusDot;
    private boolean closing = false;

    private final SyncEngine.Listener syncListener = this::refresh;

    private static final class Capped extends ScrollView {
        private final int maxPx;
        Capped(android.content.Context c, int maxPx) { super(c); this.maxPx = maxPx; }
        @Override protected void onMeasure(int w, int hh) {
            super.onMeasure(w, MeasureSpec.makeMeasureSpec(maxPx, MeasureSpec.AT_MOST));
        }
    }

    @Override
    protected void onCreate(Bundle savedInstanceState) {
        super.onCreate(savedInstanceState);
        SyncEngine.get().init(this);
        ui = new Ui(this);
        getWindow().setSoftInputMode(WindowManager.LayoutParams.SOFT_INPUT_ADJUST_RESIZE
                | WindowManager.LayoutParams.SOFT_INPUT_STATE_HIDDEN);
        build();
    }

    @Override
    protected void onNewIntent(Intent intent) {
        super.onNewIntent(intent);
        tab = TAB_RECENT;
        query = "";
        build();
        refresh();
    }

    @Override
    protected void onResume() {
        super.onResume();
        SyncEngine.get().addListener(syncListener);
        refresh();
        SyncEngine.get().refreshHistory(this, false);
    }

    @Override
    protected void onPause() {
        SyncEngine.get().removeListener(syncListener);
        super.onPause();
    }

    @Override
    protected void onDestroy() {
        h.removeCallbacksAndMessages(null);
        super.onDestroy();
    }

    private void dismiss() {
        if (closing) return;
        closing = true;
        finish();
        overridePendingTransition(0, android.R.anim.fade_out);
    }

    private void build() {
        DisplayMetrics dm = getResources().getDisplayMetrics();
        FrameLayout root = new FrameLayout(this);

        View scrim = new View(this);
        scrim.setBackgroundColor(Color.parseColor("#88000000"));
        scrim.setOnClickListener(v -> dismiss());
        root.addView(scrim, new FrameLayout.LayoutParams(-1, -1));

        LinearLayout sheet = new LinearLayout(this);
        sheet.setOrientation(LinearLayout.VERTICAL);
        sheet.setPadding(ui.dp(14), ui.dp(8), ui.dp(14), ui.dp(12));
        float r = ui.dp(22);
        GradientDrawable bg = new GradientDrawable();
        bg.setColor(ui.sheet());
        bg.setCornerRadii(new float[]{r, r, r, r, 0, 0, 0, 0});
        sheet.setBackground(bg);
        sheet.setElevation(ui.dp(12));
        sheet.setClickable(true);   // swallow taps so they do not reach the scrim

        View grab = new View(this);
        grab.setBackground(ui.round(ui.border(), 3, 0, 0));
        LinearLayout.LayoutParams glp = new LinearLayout.LayoutParams(ui.dp(40), ui.dp(4));
        glp.gravity = Gravity.CENTER_HORIZONTAL;
        glp.bottomMargin = ui.dp(8);
        sheet.addView(grab, glp);

        // title row
        LinearLayout title = new LinearLayout(this);
        title.setOrientation(LinearLayout.HORIZONTAL);
        title.setGravity(Gravity.CENTER_VERTICAL);
        TextView name = ui.label("PolaClip", 18, ui.text(), true);
        name.setTypeface(android.graphics.Typeface.create("serif", android.graphics.Typeface.BOLD));
        title.addView(name);
        statusDot = ui.dotView(ui.muted(), 8);
        ((LinearLayout.LayoutParams) statusDot.getLayoutParams()).setMargins(ui.dp(10), 0, ui.dp(5), 0);
        title.addView(statusDot);
        statusText = ui.label("", 12, ui.muted(), false);
        statusText.setSingleLine(true);
        title.addView(statusText, new LinearLayout.LayoutParams(0, -2, 1f));
        TextView open = ui.label("打开 ›", 13, Ui.BLUE, true);
        open.setPadding(ui.dp(10), ui.dp(6), ui.dp(10), ui.dp(6));
        open.setOnClickListener(v -> {
            startActivity(new Intent(this, MainActivity.class).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK));
            dismiss();
        });
        title.addView(open);
        TextView close = ui.label("✕", 17, ui.muted(), false);
        close.setPadding(ui.dp(10), ui.dp(6), ui.dp(2), ui.dp(6));
        close.setOnClickListener(v -> dismiss());
        title.addView(close);
        sheet.addView(title);

        // search
        LinearLayout sr = new LinearLayout(this);
        sr.setOrientation(LinearLayout.HORIZONTAL);
        sr.setGravity(Gravity.CENTER_VERTICAL);
        sr.setBackground(ui.round(ui.paper(), 18, ui.border(), 1));
        sr.setPadding(ui.dp(12), 0, ui.dp(6), 0);
        sr.addView(ui.label("🔍", 13, ui.muted(), false));
        EditText et = new EditText(this);
        et.setHint("搜索剪贴历史");
        et.setHintTextColor(ui.muted());
        et.setTextColor(ui.text());
        et.setTextSize(14);
        et.setSingleLine(true);
        et.setBackground(null);
        et.setInputType(InputType.TYPE_CLASS_TEXT);
        et.setPadding(ui.dp(8), ui.dp(8), ui.dp(4), ui.dp(8));
        et.setText(query);
        et.addTextChangedListener(new TextWatcher() {
            @Override public void beforeTextChanged(CharSequence s, int a, int b, int c) {}
            @Override public void onTextChanged(CharSequence s, int a, int b, int c) {}
            @Override public void afterTextChanged(Editable e) { query = e.toString(); rebuildList(); }
        });
        sr.addView(et, new LinearLayout.LayoutParams(0, -2, 1f));
        TextView clear = ui.label("×", 20, ui.muted(), false);
        clear.setPadding(ui.dp(10), 0, ui.dp(10), 0);
        clear.setOnClickListener(v -> et.setText(""));
        sr.addView(clear);
        LinearLayout.LayoutParams slp = ui.fullWidth(8);
        sheet.addView(sr, slp);

        // tabs
        HorizontalScrollView ts = new HorizontalScrollView(this);
        ts.setHorizontalScrollBarEnabled(false);
        tabsRow = new LinearLayout(this);
        tabsRow.setOrientation(LinearLayout.HORIZONTAL);
        ts.addView(tabsRow);
        sheet.addView(ts, ui.fullWidth(8));

        // list (capped so a short history gives a short sheet)
        Capped scroll = new Capped(this, (int) (dm.heightPixels * 0.56f));
        scroll.setClipToPadding(false);
        list = new LinearLayout(this);
        list.setOrientation(LinearLayout.VERTICAL);
        list.setClipChildren(false);
        list.setPadding(ui.dp(2), ui.dp(8), ui.dp(2), ui.dp(4));
        scroll.addView(list);
        sheet.addView(scroll, new LinearLayout.LayoutParams(-1, -2));

        FrameLayout.LayoutParams flp = new FrameLayout.LayoutParams(Math.min(dm.widthPixels, ui.dp(560)), -2,
                Gravity.BOTTOM | Gravity.CENTER_HORIZONTAL);
        root.addView(sheet, flp);
        setContentView(root);

        sheet.setTranslationY(ui.dp(80));
        sheet.setAlpha(0f);
        sheet.animate().translationY(0).alpha(1f).setDuration(190).start();
        rebuildTabs();
        rebuildList();
    }

    private void refresh() {
        SyncEngine eng = SyncEngine.get();
        if (eng.isConnected()) {
            statusDot.setBackground(ui.dot(Ui.GREEN));
            statusText.setText("已连接 · " + Math.max(1, eng.getOnlineDevices().size()) + " 台设备");
            statusText.setTextColor(Ui.GREEN);
        } else {
            statusDot.setBackground(ui.dot(ui.muted()));
            statusText.setText("未连接 · 本机历史");
            statusText.setTextColor(ui.muted());
        }
        rebuildList();
    }

    private void rebuildTabs() {
        tabsRow.removeAllViews();
        addTab("最近", TAB_RECENT, Ui.BLUE);
        addTab("常用", PinboardStore.GROUP_FAV, PinboardStore.PALETTE[1]);
        addTab("密钥", PinboardStore.GROUP_SECRET, PinboardStore.PALETTE[0]);
    }

    private void addTab(String label, final String id, int accent) {
        TextView c = ui.chip(label, id.equals(tab), accent);
        c.setOnClickListener(v -> { tab = id; rebuildTabs(); rebuildList(); });
        tabsRow.addView(c);
    }

    private void rebuildList() {
        if (list == null) return;
        list.removeAllViews();
        PinboardStore st = SyncEngine.get().store();
        final ClipCards.Callbacks cb = new ClipCards.Callbacks() {
            @Override public void onOpen(ClipItem item, PinboardStore.Pin pin, PolaroidCard card) { copyAndClose(item, card); }
            @Override public void onQuickCopy(ClipItem item, PolaroidCard card) { copyAndClose(item, card); }
        };
        int n = 0;
        int cap = query.trim().isEmpty() ? LATEST : 30;
        List<Object[]> rows = new ArrayList<>();   // {ClipItem, Pin|null}
        if (TAB_RECENT.equals(tab)) {
            for (ClipItem it : PinboardStore.filter(st.history(), query, "")) {
                if (rows.size() >= cap) break;
                rows.add(new Object[]{it, null});
            }
        } else {
            for (PinboardStore.Pin p : st.filterPins(tab, query, "")) {
                if (rows.size() >= cap) break;
                rows.add(new Object[]{p.item, p});
            }
        }
        if (rows.isEmpty()) {
            TextView t = ui.label(!query.trim().isEmpty() ? "没有匹配的内容"
                    : (TAB_RECENT.equals(tab) ? "还没有拍立贴 · 复制点什么试试" : "这里还没有收藏 · 在 PolaClip 里点卡片 → 收藏到常驻分组"),
                    13, ui.muted(), false);
            t.setGravity(Gravity.CENTER);
            t.setPadding(0, ui.dp(26), 0, ui.dp(26));
            list.addView(t);
            return;
        }
        for (Object[] r : rows) {
            final ClipItem it = (ClipItem) r[0];
            final PinboardStore.Pin pin = (PinboardStore.Pin) r[1];
            View card = ClipCards.build(ui, it, pin, null, true, n++, cb);
            card.setOnLongClickListener(v -> {
                ClipDetailSheet.show(this, it, pin, this::rebuildList);
                return true;
            });
            LinearLayout.LayoutParams lp = new LinearLayout.LayoutParams(-1, -2);
            lp.setMargins(ui.dp(4), ui.dp(2), ui.dp(4), ui.dp(10));
            list.addView(card, lp);
        }
    }

    private void copyAndClose(ClipItem it, final PolaroidCard card) {
        ClipActions.copyItem(this, it, ok -> {
            if (!ok) return;
            card.flashCopied();
            h.postDelayed(this::dismiss, 380);
        });
    }
}
