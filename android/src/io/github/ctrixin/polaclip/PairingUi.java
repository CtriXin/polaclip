package io.github.ctrixin.polaclip;

import android.app.Activity;
import android.app.AlertDialog;
import android.text.InputType;
import android.view.Gravity;
import android.view.View;
import android.widget.EditText;
import android.widget.LinearLayout;
import android.widget.TextView;
import android.widget.Toast;
import java.util.List;

/** Pairing dialogs shared by the main screen (deep links / QR / paste) and Settings (QR / paste / LAN PIN / E2EE). */
final class PairingUi {
    private PairingUi() {}

    private static AlertDialog pairingDialog;

    /**
     * EVERY way a pairing payload can arrive (polaclip://e2ee?..., polaclip://pair?..., clipsync://...,
     * http(s)://host/#pair=token, QR scan, pasted code) goes through this confirmation dialog.
     * Nothing is applied until the user explicitly confirms: a hostile link or QR must never silently
     * re-point this phone's clipboard sync.
     */
    static void confirmPairing(final Activity act, final String raw, final String successToast, final Runnable after) {
        if (PairingParser.isE2eeInvite(raw)) {
            final RelayCrypto.RoomConfig cfg = PairingParser.parseE2ee(raw);
            if (cfg == null) {
                Toast.makeText(act, "无效的 E2EE 房间邀请码（缺少或格式错误的房间参数）", Toast.LENGTH_LONG).show();
                return;
            }
            confirmApplyE2ee(act, "确认加入端到端加密房间？", cfg, successToast, after);
            return;
        }
        final String[] parsed = SyncPrefs.parsePairing(raw);
        if (parsed == null) {
            Toast.makeText(act, "无效的配对码", Toast.LENGTH_LONG).show();
            return;
        }
        confirmApply(act, "确认配对到同步主机？", parsed[0], parsed[1], successToast, after);
    }

    /** Shows {@link PairingParser#confirmE2eeMessage} and applies the E2EE room only on 「确认加入」. */
    static void confirmApplyE2ee(final Activity act, String title, final RelayCrypto.RoomConfig cfg,
                                 final String successToast, final Runnable after) {
        if (act.isFinishing()) return;
        if (pairingDialog != null && pairingDialog.isShowing()) pairingDialog.dismiss();
        String msg = PairingParser.confirmE2eeMessage(cfg, SyncPrefs.currentTargetSummary(act), SyncPrefs.isPaired(act));
        pairingDialog = new AlertDialog.Builder(act)
                .setTitle(title)
                .setMessage(msg)
                .setPositiveButton("确认加入", (d, which) -> {
                    SyncPrefs.applyE2eePairing(act, cfg);
                    ClipSyncService.startOrStop(act);
                    Toast.makeText(act, successToast, Toast.LENGTH_SHORT).show();
                    if (after != null) after.run();
                })
                .setNegativeButton("取消", null)
                .show();
    }

    /** Shows {@link PairingParser#confirmMessage} and applies {hubs, token} only on 「确认配对」. */
    static void confirmApply(final Activity act, String title, final String hubs, final String token,
                             final String successToast, final Runnable after) {
        if (act.isFinishing()) return;
        if (pairingDialog != null && pairingDialog.isShowing()) pairingDialog.dismiss();
        String msg = PairingParser.confirmMessage(hubs, SyncPrefs.currentTargetSummary(act), SyncPrefs.isPaired(act));
        pairingDialog = new AlertDialog.Builder(act)
                .setTitle(title)
                .setMessage(msg)
                .setPositiveButton("确认配对", (d, which) -> {
                    SyncPrefs.applyPairing(act, hubs, token);
                    ClipSyncService.startOrStop(act);
                    Toast.makeText(act, successToast, Toast.LENGTH_SHORT).show();
                    if (after != null) after.run();
                })
                .setNegativeButton("取消", null)
                .show();
    }

    /**
     * LAN auto-discovery pairing: the user picked a discovered host and types the 6-digit PIN shown on it.
     * The exchange (POST /api/pair/exchange) runs off the UI thread; the dialog stays open on a wrong PIN.
     */
    static void showPinDialog(final Activity act, final LanPairing.Host host, final Runnable after) {
        final Ui ui = new Ui(act);
        final List<String> bases = host.baseUrls();
        if (bases.isEmpty()) {
            Toast.makeText(act, "该主机地址尚未解析，请稍后再试", Toast.LENGTH_SHORT).show();
            return;
        }
        LinearLayout box = new LinearLayout(act);
        box.setOrientation(LinearLayout.VERTICAL);
        box.setPadding(ui.dp(22), ui.dp(8), ui.dp(22), 0);
        TextView hint = ui.label("在「" + host.name + "」上打开 PolaClip → 设置 → 跨设备同步，输入显示的 6 位数字配对码。\n"
                + "地址：" + bases.get(0).replace("http://", "") + "（局域网直连，无需 IP / Tailscale）", 13, ui.muted(), false);
        hint.setLineSpacing(ui.dp(3), 1f);
        box.addView(hint);
        final EditText pin = new EditText(act);
        pin.setHint("000 000");
        pin.setInputType(InputType.TYPE_CLASS_NUMBER);
        pin.setTextSize(26);
        pin.setLetterSpacing(0.25f);
        pin.setSingleLine(true);
        pin.setGravity(Gravity.CENTER);
        pin.setFilters(new android.text.InputFilter[]{new android.text.InputFilter.LengthFilter(7)});
        box.addView(pin, ui.fullWidth(12));
        final TextView err = ui.label("", 12.5f, Ui.DANGER, true);
        err.setPadding(0, ui.dp(6), 0, 0);
        box.addView(err);

        final AlertDialog dlg = new AlertDialog.Builder(act)
                .setTitle("连接 " + host.name)
                .setView(box)
                .setPositiveButton("连接", null)
                .setNegativeButton("取消", null)
                .create();
        dlg.show();
        pin.requestFocus();
        final android.widget.Button ok = dlg.getButton(AlertDialog.BUTTON_POSITIVE);
        ok.setOnClickListener(v -> {
            final String digits = LanPairing.normalizePin(pin.getText().toString());
            if (digits.length() != 6) {
                err.setText("请输入 6 位数字配对码");
                return;
            }
            ok.setEnabled(false);
            err.setTextColor(ui.muted());
            err.setText("正在与 " + host.name + " 配对…");
            new Thread(() -> {
                final LanPairing.Result r = LanPairing.exchange(bases, digits, 6000);
                act.runOnUiThread(() -> {
                    if (act.isFinishing() || act.isDestroyed()) return;
                    if (r.status == LanPairing.Status.OK) {
                        // The PIN only proves the host answered; the user still confirms the exact address it returned
                        // (a spoofed Bonjour name could otherwise relay the PIN and hand back its own hub).
                        dlg.dismiss();
                        confirmApply(act, "确认连接「" + host.name + "」？", r.hubs, r.token, "已连接 " + host.name, after);
                    } else {
                        ok.setEnabled(true);
                        err.setTextColor(Ui.DANGER);
                        err.setText(LanPairing.describe(r.status, host.name));
                    }
                });
            }, "PolaClipPair").start();
        });
    }

    static View spacer(Ui ui, int dp) {
        View v = new View(ui.ctx);
        v.setLayoutParams(new LinearLayout.LayoutParams(1, ui.dp(dp)));
        return v;
    }
}
