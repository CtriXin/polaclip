package io.github.ctrixin.polaclip;

import android.animation.ValueAnimator;
import android.app.Activity;
import android.content.Intent;
import android.graphics.Color;
import android.graphics.PorterDuff;
import android.graphics.drawable.GradientDrawable;
import android.os.Bundle;
import android.os.Handler;
import android.os.Looper;
import android.text.Editable;
import android.text.InputType;
import android.text.TextWatcher;
import android.util.DisplayMetrics;
import android.view.Gravity;
import android.view.MotionEvent;
import android.view.View;
import android.view.WindowManager;
import android.view.animation.DecelerateInterpolator;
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
 * interactive 2-detent draggable bottom sheet (Half ↔ Full Screen, drag down or tap scrim to dismiss).
 */
public final class QuickHistoryActivity extends Activity {
    private static final int LATEST = 16;
    private static final String TAB_RECENT = "recent";

    private final Handler h = new Handler(Looper.getMainLooper());
    private Ui ui;
    private String tab = TAB_RECENT;
    private String query = "";
    private LinearLayout tabsRow;
    private LinearLayout list;
    private TextView statusText;
    private View statusDot;
    private ImageView statusBolt;
    private View scrim;
    private LinearLayout sheet;
    private FrameLayout.LayoutParams sheetLp;
    private int halfHeightPx;
    private int fullHeightPx;
    private boolean expanded = false;
    private boolean closing = false;
    private ValueAnimator heightAnim;

    private final SyncEngine.Listener syncListener = this::refresh;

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
        if (heightAnim != null) { heightAnim.cancel(); heightAnim = null; }
        if (sheet != null && scrim != null) {
            float targetY = Math.max(ui.dp(180), sheet.getHeight() * 0.65f);
            scrim.animate().alpha(0f).setDuration(150).start();
            sheet.animate()
                    .translationY(targetY)
                    .alpha(0f)
                    .setDuration(160)
                    .setInterpolator(new DecelerateInterpolator(1.5f))
                    .withEndAction(() -> {
                        finish();
                        overridePendingTransition(0, 0);
                    })
                    .start();
        } else {
            finish();
            overridePendingTransition(0, android.R.anim.fade_out);
        }
    }

    private void animateSheetState(int targetHeight, boolean isExpanded) {
        expanded = isExpanded;
        if (heightAnim != null) heightAnim.cancel();
        final int startH = sheetLp.height;
        heightAnim = ValueAnimator.ofInt(startH, targetHeight);
        heightAnim.setDuration(200);
        heightAnim.setInterpolator(new DecelerateInterpolator(1.8f));
        heightAnim.addUpdateListener(anim -> {
            if (sheet == null || sheetLp == null) return;
            sheetLp.height = (Integer) anim.getAnimatedValue();
            sheet.setLayoutParams(sheetLp);
        });
        heightAnim.start();
        sheet.animate().translationY(0f).setDuration(200).setInterpolator(new DecelerateInterpolator(1.8f)).start();
        scrim.animate().alpha(1f).setDuration(180).start();
    }

    private void build() {
        DisplayMetrics dm = getResources().getDisplayMetrics();
        halfHeightPx = Math.round(dm.heightPixels * 0.64f);
        fullHeightPx = Math.round(dm.heightPixels * 0.92f);
        expanded = false;

        FrameLayout root = new FrameLayout(this);

        scrim = new View(this);
        scrim.setBackgroundColor(Color.parseColor("#88000000"));
        scrim.setClickable(true);
        scrim.setFocusable(true);
        scrim.setOnClickListener(v -> dismiss());
        root.addView(scrim, new FrameLayout.LayoutParams(-1, -1));

        sheet = new LinearLayout(this);
        sheet.setOrientation(LinearLayout.VERTICAL);
        sheet.setPadding(ui.dp(16), ui.dp(6), ui.dp(16), ui.dp(14));
        float r = ui.dp(22);
        GradientDrawable bg = new GradientDrawable();
        bg.setColor(ui.bg());
        bg.setCornerRadii(new float[]{r, r, r, r, 0, 0, 0, 0});
        sheet.setBackground(bg);
        sheet.setElevation(ui.dp(14));
        sheet.setClickable(true);

        // Generous draggable top handle + header zone (drag UP -> full screen, drag DOWN -> half / dismiss, tap -> toggle)
        LinearLayout dragZone = new LinearLayout(this);
        dragZone.setOrientation(LinearLayout.VERTICAL);
        dragZone.setPadding(0, ui.dp(4), 0, ui.dp(2));

        FrameLayout grabWrap = new FrameLayout(this);
        grabWrap.setPadding(0, ui.dp(4), 0, ui.dp(10));
        View grab = new View(this);
        grab.setBackground(ui.round(ui.dark ? Color.parseColor("#44FFFFFF") : Color.parseColor("#33191816"), 3, 0, 0));
        grabWrap.addView(grab, new FrameLayout.LayoutParams(ui.dp(42), ui.dp(4.5f), Gravity.CENTER));
        dragZone.addView(grabWrap, new LinearLayout.LayoutParams(-1, -2));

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
        statusBolt = ui.icon(R.drawable.ic_bolt, 12.5f, Ui.EMERALD);
        ((LinearLayout.LayoutParams) statusBolt.getLayoutParams()).setMargins(ui.dp(8), 0, ui.dp(4), 0);
        statusBolt.setVisibility(View.GONE);
        title.addView(statusBolt);
        statusText = ui.label("", 12f, ui.muted(), true);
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
        dragZone.addView(title);

        attachSheetDragGesture(dragZone, grabWrap);
        sheet.addView(dragZone, new LinearLayout.LayoutParams(-1, -2));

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

        // Flexible ScrollView fills remaining height smoothly as user drags between half & full screen
        ScrollView scroll = new ScrollView(this);
        scroll.setClipToPadding(false);
        scroll.setVerticalScrollBarEnabled(false);
        list = new LinearLayout(this);
        list.setOrientation(LinearLayout.VERTICAL);
        list.setClipChildren(false);
        list.setClipToPadding(false);
        list.setPadding(ui.dp(2), ui.dp(10), ui.dp(2), ui.dp(12));
        scroll.addView(list);
        LinearLayout.LayoutParams slp = new LinearLayout.LayoutParams(-1, 0, 1f);
        slp.topMargin = ui.dp(6);
        sheet.addView(scroll, slp);

        sheetLp = new FrameLayout.LayoutParams(Math.min(dm.widthPixels, ui.dp(560)), halfHeightPx,
                Gravity.BOTTOM | Gravity.CENTER_HORIZONTAL);
        root.addView(sheet, sheetLp);
        setContentView(root);

        scrim.setAlpha(0f);
        scrim.animate().alpha(1f).setDuration(180).start();
        sheet.setTranslationY(ui.dp(90));
        sheet.setAlpha(0f);
        sheet.animate().translationY(0f).alpha(1f).setDuration(200)
                .setInterpolator(new DecelerateInterpolator(1.6f)).start();
        rebuildTabs();
        rebuildList();
    }

    private void attachSheetDragGesture(View dragZone, View grabWrap) {
        final float[] downY = new float[1];
        final float[] lastY = new float[1];
        final float[] lastDy = new float[1];
        final int[] startH = new int[1];
        final boolean[] moved = new boolean[1];

        View.OnTouchListener listener = (v, ev) -> {
            switch (ev.getActionMasked()) {
                case MotionEvent.ACTION_DOWN:
                    if (heightAnim != null) { heightAnim.cancel(); heightAnim = null; }
                    downY[0] = ev.getRawY();
                    lastY[0] = downY[0];
                    lastDy[0] = 0f;
                    startH[0] = sheetLp.height;
                    moved[0] = false;
                    return true;
                case MotionEvent.ACTION_MOVE:
                    float rawY = ev.getRawY();
                    float totalDy = rawY - downY[0];
                    lastDy[0] = rawY - lastY[0];
                    lastY[0] = rawY;
                    if (Math.abs(totalDy) > ui.dp(6)) moved[0] = true;

                    float desiredH = startH[0] - totalDy;
                    if (desiredH >= halfHeightPx) {
                        int clampedH = Math.min(fullHeightPx, Math.round(desiredH));
                        sheetLp.height = clampedH;
                        sheet.setLayoutParams(sheetLp);
                        sheet.setTranslationY(0f);
                        scrim.setAlpha(1f);
                    } else {
                        if (sheetLp.height != halfHeightPx) {
                            sheetLp.height = halfHeightPx;
                            sheet.setLayoutParams(sheetLp);
                        }
                        float extraDown = halfHeightPx - desiredH;
                        sheet.setTranslationY(Math.max(0f, extraDown));
                        float fade = Math.max(0.15f, 1f - extraDown / Math.max(1f, halfHeightPx * 0.75f));
                        scrim.setAlpha(fade);
                    }
                    return true;
                case MotionEvent.ACTION_UP:
                case MotionEvent.ACTION_CANCEL:
                    if (!moved[0]) {
                        // Tapping the grab handle toggles between half-sheet and full-screen smoothly
                        animateSheetState(expanded ? halfHeightPx : fullHeightPx, !expanded);
                        return true;
                    }
                    float transY = sheet.getTranslationY();
                    float endDy = ev.getRawY() - downY[0];
                    if (transY > ui.dp(72) || (transY > ui.dp(24) && lastDy[0] > ui.dp(8))) {
                        dismiss();
                    } else if (sheetLp.height > (halfHeightPx + fullHeightPx) / 2 || (endDy < -ui.dp(42) && lastDy[0] < 0)) {
                        animateSheetState(fullHeightPx, true);
                    } else {
                        animateSheetState(halfHeightPx, false);
                    }
                    return true;
                default:
                    return false;
            }
        };
        dragZone.setOnTouchListener(listener);
        grabWrap.setOnTouchListener(listener);
    }

    private void refresh() {
        SyncEngine eng = SyncEngine.get();
        if (eng.isConnected()) {
            boolean e2ee = SyncPrefs.isE2eeActive(this);
            boolean hasLan = SyncEngine.ROUTE_LAN_DIRECT.equals(eng.getLastRoute());
            if (!hasLan) {
                for (SyncEngine.DeviceInfo d : eng.getRemoteDevices(this)) {
                    if (!d.lanUrl.isEmpty()) { hasLan = true; break; }
                }
            }
            int n = Math.max(1, eng.getOnlineDevices().size());
            if (hasLan) {
                statusDot.setVisibility(View.GONE);
                statusBolt.setVisibility(View.VISIBLE);
                statusBolt.setColorFilter(Ui.EMERALD, PorterDuff.Mode.SRC_IN);
                statusText.setText("局域网 · " + n + "台");
            } else {
                statusBolt.setVisibility(View.GONE);
                statusDot.setVisibility(View.VISIBLE);
                statusDot.setBackground(ui.dot(ui.green()));
                statusText.setText((e2ee ? "E2EE · " : "已连接 · ") + n + "台");
            }
            statusText.setTextColor(ui.green());
        } else {
            statusBolt.setVisibility(View.GONE);
            statusDot.setVisibility(View.VISIBLE);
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
