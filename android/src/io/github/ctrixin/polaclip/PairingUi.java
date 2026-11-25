package io.github.ctrixin.polaclip;

import android.app.Activity;
import android.app.AlertDialog;
import android.graphics.Typeface;
import android.os.Handler;
import android.os.Looper;
import android.view.Gravity;
import android.view.View;
import android.widget.LinearLayout;
import android.widget.TextView;
import android.widget.Toast;

/**
 * Protocol v3 pairing dialogs (§8.2): every source — deep link, QR scan, paste, LAN host — goes through ONE
 * confirmation dialog; nothing is applied until the user confirms, and joining only finishes after the owner types
 * the 6-digit SAS this phone shows. Legacy {@code polaclip://e2ee}, {@code polaclip://pair} and {@code clipsync://}
 * codes are refused with 「该配对码来自旧版本」.
 */
final class PairingUi {
    private PairingUi() {}

    private static AlertDialog pairingDialog;

    /** True when {@code raw} is something the pairing entry points should react to (v3 invite or a legacy code). */
    static boolean looksLikePairing(String raw) {
        return raw != null && (V3Crypto.PairUri.parse(raw) != null || V3Crypto.PairUri.isLegacy(raw));
    }

    static void handleIncoming(final Activity act, final String raw, final Runnable after) {
        final V3Crypto.PairUri u = V3Crypto.PairUri.parse(raw);
        if (u == null) {
            Toast.makeText(act, V3Crypto.PairUri.isLegacy(raw) ? V3Pairing.LEGACY_LINK : "无效的配对链接（需要 polaclip://v3/pair 邀请）",
                    Toast.LENGTH_LONG).show();
            return;
        }
        long now = System.currentTimeMillis() / 1000L;
        if (u.exp <= now) {
            Toast.makeText(act, "此邀请已过期，请在电脑上重新打开「添加设备」", Toast.LENGTH_LONG).show();
            return;
        }
        if (pairingDialog != null && pairingDialog.isShowing()) pairingDialog.dismiss();
        boolean replaces = SyncPrefs.isPaired(act);
        pairingDialog = new AlertDialog.Builder(act)
                .setTitle("加入「" + (u.name.isEmpty() ? "PolaClip 主机" : u.name) + "」的同步组？")
                .setMessage(V3Pairing.confirmMessage(u, replaces, now))
                .setPositiveButton("确认加入", (d, w) -> {
                    SyncEngine.get().join(act, V3Pairing.Joiner.forUri(u, SyncPrefs.getDeviceName(act), "android"));
                    showSasDialog(act, after);
                })
                .setNegativeButton("取消", null)
                .show();
    }

    /** {@code mode = "lan"}: a v3 host found on the same Wi-Fi with its pairing window open. */
    static void confirmLanHost(final Activity act, final LanDiscovery.Host host, final Runnable after) {
        final String base = host.baseUrl();
        if (base == null) {
            Toast.makeText(act, "该主机地址尚未解析，请稍后再试", Toast.LENGTH_SHORT).show();
            return;
        }
        if (!host.pairOpen) {
            Toast.makeText(act, "请先在「" + host.name + "」上点击「添加设备」打开配对窗口", Toast.LENGTH_LONG).show();
            return;
        }
        new AlertDialog.Builder(act)
                .setTitle("连接「" + host.name + "」？")
                .setMessage(V3Pairing.confirmLanMessage(host.name, base, SyncPrefs.isPaired(act)))
                .setPositiveButton("确认连接", (d, w) -> {
                    SyncEngine.get().join(act, V3Pairing.Joiner.forLanHost(base, SyncPrefs.getDeviceName(act), "android"));
                    showSasDialog(act, after);
                })
                .setNegativeButton("取消", null)
                .show();
    }

    /** Large 6-digit SAS for the owner to type; closes itself on success / failure. */
    static void showSasDialog(final Activity act, final Runnable after) {
        final Ui ui = new Ui(act);
        LinearLayout box = new LinearLayout(act);
        box.setOrientation(LinearLayout.VERTICAL);
        box.setGravity(Gravity.CENTER_HORIZONTAL);
        box.setPadding(ui.dp(20), ui.dp(6), ui.dp(20), ui.dp(4));

        final TextView hint = ui.label("正在连接主机…", 13f, ui.muted(), false);
        hint.setGravity(Gravity.CENTER);
        box.addView(hint);

        // Crisp vermilion-accented Polaroid card container around the 6-digit code
        LinearLayout card = new LinearLayout(act);
        card.setOrientation(LinearLayout.VERTICAL);
        card.setGravity(Gravity.CENTER_HORIZONTAL);
        card.setPadding(ui.dp(18), ui.dp(14), ui.dp(18), ui.dp(15));
        card.setBackground(ui.round(ui.surface(), 16, Ui.withAlpha(Ui.CORAL, 110), 1.3f));
        ui.softCardShadow(card, 4);

        TextView cap = ui.label("本机 6 位校验码", 11.5f, Ui.CORAL, true);
        cap.setLetterSpacing(0.06f);
        card.addView(cap);
        final TextView sas = ui.label("··· ···", 40f, ui.text(), true);
        sas.setTypeface(Typeface.MONOSPACE, Typeface.BOLD);
        sas.setLetterSpacing(0.08f);
        sas.setGravity(Gravity.CENTER);
        sas.setPadding(0, ui.dp(8), 0, ui.dp(9));
        card.addView(sas);
        card.addView(ui.vermilionDash(28, 3f));

        LinearLayout.LayoutParams clp = new LinearLayout.LayoutParams(-1, -2);
        clp.topMargin = ui.dp(12);
        box.addView(card, clp);

        TextView step1 = ui.label("① 在电脑的「添加新设备」窗口输入上方 6 位数字", 12.5f, ui.muted(), false);
        step1.setPadding(ui.dp(2), ui.dp(14), 0, 0);
        box.addView(step1);
        TextView step2 = ui.label("② 核对通过后自动完成加密绑定", 12.5f, ui.muted(), false);
        step2.setPadding(ui.dp(2), ui.dp(6), 0, 0);
        box.addView(step2);

        final TextView foot = ui.label("校验码只用于确认这台手机，主机上输入即可，无需复制。", 11.5f, ui.faint(), false);
        foot.setGravity(Gravity.CENTER);
        foot.setPadding(0, ui.dp(10), 0, 0);
        box.addView(foot);

        final AlertDialog dlg = new AlertDialog.Builder(act)
                .setTitle("请在主机上输入校验码")
                .setView(box)
                .setNegativeButton("取消配对", (d, w) -> SyncEngine.get().cancelJoin())
                .setCancelable(false)
                .create();
        dlg.show();
        final Handler h = new Handler(Looper.getMainLooper());
        h.post(new Runnable() {
            @Override public void run() {
                if (!dlg.isShowing() || act.isFinishing()) return;
                SyncEngine eng = SyncEngine.get();
                String code = eng.joinerSas();
                String status = eng.joinStatus();
                if (code != null) {
                    sas.setText(V3Crypto.formatSas(code));
                    hint.setText("校验码已生成 · 等待电脑核对");
                } else if (status == null) {
                    dlg.dismiss();
                    boolean ok = SyncPrefs.isPaired(act);
                    String msg = eng.lastActionMessage();
                    Toast.makeText(act, ok ? "已加入同步组，正在连接…" : (msg == null ? "配对未完成" : msg), Toast.LENGTH_LONG).show();
                    if (after != null) after.run();
                    return;
                } else if (eng.joinFailed()) {
                    dlg.dismiss();
                    Toast.makeText(act, status, Toast.LENGTH_LONG).show();
                    if (after != null) after.run();
                    return;
                } else {
                    hint.setText(status);
                }
                h.postDelayed(this, 300);
            }
        });
    }

    static View spacer(Ui ui, int dp) {
        View v = new View(ui.ctx);
        v.setLayoutParams(new LinearLayout.LayoutParams(1, ui.dp(dp)));
        return v;
    }
}
