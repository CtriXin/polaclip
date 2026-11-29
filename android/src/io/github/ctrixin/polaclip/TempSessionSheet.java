package io.github.ctrixin.polaclip;

import android.app.Activity;
import android.app.AlertDialog;
import android.content.ClipData;
import android.content.ClipboardManager;
import android.content.Context;
import android.content.Intent;
import android.graphics.Bitmap;
import android.graphics.Color;
import android.text.InputType;
import android.view.Gravity;
import android.view.View;
import android.widget.EditText;
import android.widget.ImageView;
import android.widget.LinearLayout;
import android.widget.ScrollView;
import android.widget.TextView;
import android.widget.Toast;
import com.google.zxing.BarcodeFormat;
import com.google.zxing.EncodeHintType;
import com.google.zxing.MultiFormatWriter;
import com.google.zxing.common.BitMatrix;
import java.util.EnumMap;
import java.util.Map;

/** Tactile Polaroid-styled temporary room dialog, intentionally independent of permanent sync settings. */
public final class TempSessionSheet {
    private static final int REQ_SCAN = 301;
    private TempSessionSheet() {}

    public static void show(Activity activity) {
        TempSessionManager manager = TempSessionManager.get();
        manager.init(activity);
        Ui ui = new Ui(activity);
        LinearLayout body = new LinearLayout(activity); body.setOrientation(LinearLayout.VERTICAL);
        body.setPadding(ui.dp(20), ui.dp(8), ui.dp(20), ui.dp(4));
        ScrollView scroll = new ScrollView(activity); scroll.addView(body);
        TextView title = ui.label("🤝 临时互联", 21, ui.text(), true); body.addView(title);
        TextView intro = ui.label("不影响当前永久同步组 · 纯内存端到端加密 · 到期自动焚毁", 12, ui.muted(), false);
        intro.setPadding(0, ui.dp(5), 0, ui.dp(14)); body.addView(intro);
        AlertDialog dialog = new AlertDialog.Builder(activity).setTitle("临时会话房间").setView(scroll).setNegativeButton("完成", null).create();
        Runnable[] rebuild = new Runnable[1];
        TempSessionManager.Listener listener = () -> rebuild[0].run();
        rebuild[0] = () -> {
            body.removeAllViews(); body.addView(title); body.addView(intro);
            if (manager.isActive()) buildActive(activity, dialog, body, ui, manager, rebuild[0]);
            else buildIdle(activity, body, ui, manager, rebuild[0]);
        };
        manager.addListener(listener);
        dialog.setOnDismissListener(d -> manager.removeListener(listener));
        rebuild[0].run(); dialog.show();
    }

    private static void buildIdle(Activity a, LinearLayout body, Ui ui, TempSessionManager m, Runnable refresh) {
        body.addView(ui.label("房间时长", 12, ui.muted(), true));
        LinearLayout durations = new LinearLayout(a); durations.setGravity(Gravity.CENTER_VERTICAL); durations.setPadding(0, ui.dp(6), 0, ui.dp(10));
        TextView half = pill(a, ui, "30 分钟", true), two = pill(a, ui, "2 小时", false);
        LinearLayout.LayoutParams d1 = new LinearLayout.LayoutParams(0, -2, 1); d1.rightMargin = ui.dp(8);
        durations.addView(half, d1); durations.addView(two, new LinearLayout.LayoutParams(0, -2, 1)); body.addView(durations);
        final int[] ttl = {1800};
        half.setOnClickListener(v -> { ttl[0] = 1800; half.setTextColor(Color.WHITE); half.setBackground(ui.round(Ui.EMERALD, 20, 0, 0)); two.setTextColor(ui.text()); two.setBackground(ui.round(ui.surface(), 20, ui.border(), 1)); });
        two.setOnClickListener(v -> { ttl[0] = 7200; two.setTextColor(Color.WHITE); two.setBackground(ui.round(Ui.EMERALD, 20, 0, 0)); half.setTextColor(ui.text()); half.setBackground(ui.round(ui.surface(), 20, ui.border(), 1)); });
        LinearLayout create = ui.actionButton(R.drawable.ic_plus, "发起临时房间", 2); create.setOnClickListener(v -> m.createSession(a, ttl[0])); body.addView(create, ui.fullWidth(4));
        body.addView(ui.label("输入 6 位代码加入", 12, ui.muted(), true), ui.fullWidth(14));
        LinearLayout codeRow = new LinearLayout(a); codeRow.setGravity(Gravity.CENTER_VERTICAL);
        EditText code = input(a, "XXX-XXX", InputType.TYPE_CLASS_TEXT);
        LinearLayout.LayoutParams clp = new LinearLayout.LayoutParams(0, -2, 1); clp.rightMargin = ui.dp(8);
        codeRow.addView(code, clp);
        TextView join = pill(a, ui, "加入", false); join.setOnClickListener(v -> m.joinByCode(a, code.getText().toString())); codeRow.addView(join); body.addView(codeRow, ui.fullWidth(6));
        body.addView(ui.label("粘贴链接 / 扫码加入", 12, ui.muted(), true), ui.fullWidth(12));
        LinearLayout linkRow = new LinearLayout(a); linkRow.setGravity(Gravity.CENTER_VERTICAL);
        EditText link = input(a, "polaclip://temp?...", InputType.TYPE_CLASS_TEXT | InputType.TYPE_TEXT_VARIATION_URI);
        LinearLayout.LayoutParams llp = new LinearLayout.LayoutParams(0, -2, 1); llp.rightMargin = ui.dp(8);
        linkRow.addView(link, llp);
        TextView paste = pill(a, ui, "粘贴", false); paste.setOnClickListener(v -> { ClipboardManager cm = (ClipboardManager) a.getSystemService(Context.CLIPBOARD_SERVICE); if (cm != null && cm.hasPrimaryClip()) link.setText(cm.getPrimaryClip().getItemAt(0).coerceToText(a)); });
        LinearLayout.LayoutParams plp = new LinearLayout.LayoutParams(-2, -2); plp.rightMargin = ui.dp(8);
        linkRow.addView(paste, plp);
        TextView scan = pill(a, ui, "扫码", false); scan.setOnClickListener(v -> a.startActivityForResult(new Intent(a, QrScanActivity.class), REQ_SCAN)); linkRow.addView(scan); body.addView(linkRow, ui.fullWidth(6));
        TextView joinLink = pill(a, ui, "加入链接", false); joinLink.setOnClickListener(v -> m.joinByLink(a, link.getText().toString())); body.addView(joinLink, ui.fullWidth(10));
        status(body, ui, m);
    }

    private static void buildActive(Activity a, AlertDialog dialog, LinearLayout body, Ui ui, TempSessionManager m, Runnable refresh) {
        TextView status = ui.label("● 临时互联进行中 · 剩余 " + remaining(m.getExpiresAt()) + " 分钟", 13, Ui.EMERALD, true); body.addView(status);
        TextView code = ui.label(TempCrypto.formatCode(m.getCode()), 38, ui.text(), true); code.setGravity(Gravity.CENTER); code.setTypeface(android.graphics.Typeface.MONOSPACE, android.graphics.Typeface.BOLD); code.setPadding(0, ui.dp(12), 0, ui.dp(4));
        code.setOnClickListener(v -> copy(a, TempCrypto.formatCode(m.getCode()), "代码已复制")); body.addView(code);
        if (!m.getInviteLink().isEmpty()) { ImageView qr = new ImageView(a); Bitmap bitmap = qr(m.getInviteLink(), 440); if (bitmap != null) { qr.setImageBitmap(bitmap); qr.setPadding(ui.dp(8), ui.dp(8), ui.dp(8), ui.dp(8)); qr.setBackgroundColor(Color.WHITE); body.addView(qr, new LinearLayout.LayoutParams(-1, ui.dp(190))); } }
        TextView copy = pill(a, ui, "复制临时链接", false); copy.setOnClickListener(v -> copy(a, m.getInviteLink(), "临时链接已复制")); body.addView(copy, ui.fullWidth(8));
        body.addView(ui.label("在线成员", 12, ui.muted(), true), ui.fullWidth(12));
        for (TempSessionManager.Member member : m.getMembers()) {
            TextView row = ui.label((member.online ? "● " : "○ ") + member.name + (member.host ? " · 房主" : "") + "  " + member.platform, 13, member.online ? Ui.EMERALD : ui.muted(), member.host);
            row.setPadding(ui.dp(10), ui.dp(7), ui.dp(10), ui.dp(7)); body.addView(row);
        }
        LinearLayout send = ui.actionButton(R.drawable.ic_send, "发送当前剪贴板", 1); send.setOnClickListener(v -> sendClipboard(a, m)); body.addView(send, ui.fullWidth(12));
        android.widget.Switch toggle = new android.widget.Switch(a); toggle.setText("双向自动同步（自动拦截密钥）"); toggle.setTextColor(ui.text()); toggle.setChecked(m.isAutoBidirectional()); toggle.setOnCheckedChangeListener((button, checked) -> m.setAutoBidirectional(checked)); ui.styleSwitch(toggle); body.addView(toggle, ui.fullWidth(12));
        if (m.isHost()) { TextView extend = pill(a, ui, "续期 2 小时", false); extend.setOnClickListener(v -> m.extendSession(a, 7200)); body.addView(extend, ui.fullWidth(10)); }
        TextView close = pill(a, ui, m.isHost() ? "关闭房间" : "退出房间", false); close.setTextColor(Ui.DANGER); close.setOnClickListener(v -> { m.leaveOrClose(); dialog.dismiss(); }); body.addView(close, ui.fullWidth(10));
        status(body, ui, m);
    }

    private static void sendClipboard(Activity a, TempSessionManager m) {
        ClipboardManager cm = (ClipboardManager) a.getSystemService(Context.CLIPBOARD_SERVICE);
        if (cm == null || !cm.hasPrimaryClip()) { Toast.makeText(a, "剪贴板里没有内容", Toast.LENGTH_SHORT).show(); return; }
        ClipData data = cm.getPrimaryClip(); CharSequence text = data.getItemAt(0).coerceToText(a); if (text == null || text.length() == 0) { Toast.makeText(a, "剪贴板里没有文本", Toast.LENGTH_SHORT).show(); return; }
        m.sendText(a, text.toString(), true); Toast.makeText(a, "剪贴板文本已发送", Toast.LENGTH_SHORT).show();
    }

    private static void status(LinearLayout body, Ui ui, TempSessionManager m) { if (!m.getStatusMessage().isEmpty()) body.addView(ui.label(m.getStatusMessage(), 12, ui.muted(), false)); if (!m.getLastError().isEmpty()) body.addView(ui.label(m.getLastError(), 12, Ui.DANGER, false)); }
    private static EditText input(Activity a, String hint, int type) { EditText e = new EditText(a); e.setHint(hint); e.setSingleLine(true); e.setInputType(type); e.setPadding(16, 10, 16, 10); return e; }
    private static TextView pill(Activity a, Ui ui, String text, boolean selected) { TextView t = ui.label(text, 13, selected ? Color.WHITE : ui.text(), true); t.setGravity(Gravity.CENTER); t.setPadding(ui.dp(12), ui.dp(9), ui.dp(12), ui.dp(9)); t.setBackground(ui.round(selected ? Ui.EMERALD : ui.surface(), 20, selected ? 0 : ui.border(), selected ? 0 : 1)); return t; }
    private static void copy(Activity a, String text, String message) { ClipboardManager cm = (ClipboardManager) a.getSystemService(Context.CLIPBOARD_SERVICE); if (cm != null) cm.setPrimaryClip(ClipData.newPlainText("PolaClip", text)); Toast.makeText(a, message, Toast.LENGTH_SHORT).show(); }
    private static int remaining(long expiry) { return Math.max(0, (int) Math.ceil((expiry - System.currentTimeMillis()) / 60000.0)); }
    private static Bitmap qr(String value, int size) { try { Map<EncodeHintType, Object> hints = new EnumMap<>(EncodeHintType.class); hints.put(EncodeHintType.MARGIN, 1); BitMatrix matrix = new MultiFormatWriter().encode(value, BarcodeFormat.QR_CODE, size, size, hints); Bitmap b = Bitmap.createBitmap(size, size, Bitmap.Config.ARGB_8888); for (int x = 0; x < size; x++) for (int y = 0; y < size; y++) b.setPixel(x, y, matrix.get(x, y) ? Color.BLACK : Color.WHITE); return b; } catch (Exception e) { return null; } }
}
