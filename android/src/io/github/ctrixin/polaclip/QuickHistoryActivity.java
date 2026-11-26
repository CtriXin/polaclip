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
import android.widget.ImageView;
import android.widget.LinearLayout;
import android.widget.ScrollView;
import android.widget.TextView;
import java.util.ArrayList;
import java.util.List;

/**
 * Floating quick-history popup (notification / Quick Settings tile / app shortcut):
 * unified Dieter Rams ceramic-white / deep-obsidian bottom sheet with zero Emoji and Polaroid Vermilion accent.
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
        scrim.setBackgroundColor(Color.parseColor("#78000000"));
        scrim.setOnClickListener(v -> dismiss());
        root.addView(scrim, new FrameLayout.LayoutParams(-1, -1));

        LinearLayout sheet = new LinearLayout(this);
        sheet.setOrientation(LinearLayout.VERTICAL);
        sheet.setPadding(ui.dp(16), ui.dp(10), ui.dp(16), ui.dp(14));
        float r = ui.dp(22);
        GradientDrawable bg = new GradientDrawable();
        bg.setColor(ui.bg());
        bg.setCornerRadii(new float[]{r, r, r, r, 0, 0, 0, 0});
        sheet.setBackground(bg);
        sheet.setElevation(ui.dp(12));
        sheet.setClickable(true);

        View grab = new View(this);
        grab.setBackground(ui.round(ui.border(), 3, 0, 0));
        LinearLayout.LayoutParams glp = new LinearLayout.LayoutParams(ui.dp(38), ui.dp(4));
        glp.gravity = Gravity.CENTER_HORIZONTAL;
        glp.bottomMargin = ui.dp(10);
        sheet.addView(grab, glp);

        // Title row
        LinearLayout title = new LinearLayout(this);
        title.setOrientation(LinearLayout.HORIZONTAL);
        title.setGravity(Gravity.CENTER_VERTICAL);
        TextView name = ui.label("PolaClip", 17.5f, ui.text(), true);
        name.setLetterSpacing(-0.02f);
        title.addView(name);
        statusDot = ui.dotView(ui.muted(), 7);
        ((LinearLayout.LayoutParams) statusDot.getLayoutParams()).setMargins(ui.dp(10), 0, ui.dp(5), 0);
        title.addView(statusDot);
        statusText = ui.label("", 12f, ui.muted(), false);
        statusText.setSingleLine(true);
        title.addView(statusText, new LinearLayout.LayoutParams(0, -2, 1f));

        TextView open = ui.label("打开", 13f, Ui.VERMILION, true);
        open.setPadding(ui.dp(10), ui.dp(6), ui.dp(10), ui.dp(6));
        open.setOnClickListener(v -> {
            startActivity(new Intent(this, MainActivity.class).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK));
            dismiss();
        });
        title.addView(open);

        LinearLayout close = ui.iconBtn(R.drawable.ic_close, 32, 15, ui.muted(), ui.surface(), ui.border(), "关闭");
        close.setOnClickListener(v -> dismiss());
        title.addView(close);
        sheet.addView(title);

        // Search
        LinearLayout sr = new LinearLayout(this);
        sr.setOrientation(LinearLayout.HORIZONTAL);
        sr.setGravity(Gravity.CENTER_VERTICAL);
        sr.setBackground(ui.round(ui.surface(), 19, ui.border(), 1));
        sr.setPadding(ui.dp(12), 0, ui.dp(6), 0);
        ImageView sic = ui.icon(R.drawable.ic_search, 16, ui.muted());
        sr.addView(sic);
        EditText et = new EditText(this);
        et.setHint("搜索剪贴历史");
        et.setHintTextColor(ui.faint());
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
        LinearLayout clear = ui.iconBtn(R.drawable.ic_close, 30, 13, ui.muted(), Color.TRANSPARENT, 0, "清除");
        clear.setOnClickListener(v -> et.setText(""));
        sr.addView(clear);
        sheet.addView(sr, ui.fullWidth(10));

        // Tabs
        HorizontalScrollView ts = new HorizontalScrollView(this);
        ts.setHorizontalScrollBarEnabled(false);
        tabsRow = new LinearLayout(this);
        tabsRow.setOrientation(LinearLayout.HORIZONTAL);
        ts.addView(tabsRow);
        sheet.addView(ts, ui.fullWidth(8));

        // List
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

        sheet.setTranslationY(ui.dp(70));
        sheet.setAlpha(0f);
        sheet.animate().translationY(0).alpha(1f).setDuration(180).start();
        rebuildTabs();
        rebuildList();
    }

    private void refresh() {
        SyncEngine eng = SyncEngine.get();
        if (eng.isConnected()) {
            boolean e2ee = SyncPrefs.isE2eeActive(this);
            statusDot.setBackground(ui.dot(ui.green()));
            statusText.setText((e2ee ? "E2EE · " : "已连接 · ") + Math.max(1, eng.getOnlineDevices().size()) + "台");
            statusText.setTextColor(ui.green());
        } else {
            statusDot.setBackground(ui.dot(ui.faint()));
            statusText.setText("未连接 · 本机历史");
            statusText.setTextColor(ui.muted());
        }
        rebuildList();
    }

    private void rebuildTabs() {
        tabsRow.removeAllViews();
        addTab("最近", TAB_RECENT, R.drawable.ic_clock);
        addTab("常用", PinboardStore.GROUP_FAV, R.drawable.ic_star);
        addTab("密钥", PinboardStore.GROUP_SECRET, R.drawable.ic_lock);
    }

    private void addTab(String label, final String id, int iconRes) {
        LinearLayout c = ui.pillChip(iconRes, 0, label, id.equals(tab), Ui.VERMILION, Color.WHITE, 0);
        c.setOnClickListener(v -> { tab = id; rebuildTabs(); rebuildList(); });
        tabsRow.addView(c);
    }

    private void rebuildList() {
        if (list == null) return;
        list.removeAllViews();
        PinboardStore st = SyncEngine.get().store();
        final ClipCards.Callbacks cb = new ClipCards.Callbacks() {
            @Override public void onOpen(ClipItem item, PinboardStore.Pin pin, PolaroidCard card) {
                boolean secret = item.isSecret() || (pin != null && pin.isSecretPin());
                if (secret) ClipDetailSheet.show(QuickHistoryActivity.this, item, pin, QuickHistoryActivity.this::rebuildList);
                else copyAndClose(item, card);
            }
            @Override public void onQuickCopy(ClipItem item, PolaroidCard card) { copyAndClose(item, card); }
            @Override public void onSecretCopy(ClipItem item, PinboardStore.Pin pin, PolaroidCard card) {
                final String remark = pin != null ? pin.title : "";
                SecretCopyGate.authorize(QuickHistoryActivity.this, () -> {
                    ClipActions.copyConcealed(QuickHistoryActivity.this, item.text, remark);
                    card.flashCopied();
                    h.postDelayed(QuickHistoryActivity.this::dismiss, 360);
                });
            }
        };
        int n = 0;
        int cap = query.trim().isEmpty() ? LATEST : 30;
        List<Object[]> rows = new ArrayList<>();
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
                    : (TAB_RECENT.equals(tab) ? "还没有拍立贴 · 复制点什么试试" : "这里还没有收藏"),
                    13f, ui.muted(), false);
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
            lp.setMargins(ui.dp(2), ui.dp(2), ui.dp(2), ui.dp(10));
            list.addView(card, lp);
        }
    }

    private void copyAndClose(ClipItem it, final PolaroidCard card) {
        if (it.isSecret()) {
            SecretCopyGate.authorize(this, () -> {
                ClipActions.copyConcealed(this, it.text, "");
                card.flashCopied();
                h.postDelayed(this::dismiss, 360);
            });
            return;
        }
        ClipActions.copyItem(this, it, ok -> {
            if (!ok) return;
            card.flashCopied();
            h.postDelayed(this::dismiss, 360);
        });
    }

    @Override
    protected void onActivityResult(int requestCode, int resultCode, android.content.Intent data) {
        super.onActivityResult(requestCode, resultCode, data);
        SecretCopyGate.onActivityResult(requestCode, resultCode);
    }
}
