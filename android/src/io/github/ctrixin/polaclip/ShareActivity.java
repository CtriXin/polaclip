package io.github.ctrixin.polaclip;

import android.app.Activity;
import android.content.Intent;
import android.net.Uri;
import android.os.Bundle;
import android.widget.Toast;
import android.app.AlertDialog;
import java.io.ByteArrayOutputStream;
import java.io.InputStream;

public final class ShareActivity extends Activity {
    @Override
    protected void onCreate(Bundle savedInstanceState) {
        super.onCreate(savedInstanceState);
        Intent intent = getIntent();
        if (intent != null && Intent.ACTION_SEND.equals(intent.getAction())) {
            String type = intent.getType();
            if (type != null && type.startsWith("text/")) {
                String text = intent.getStringExtra(Intent.EXTRA_TEXT);
                if (ShareIntake.confirmText(text,
                        send -> new AlertDialog.Builder(this).setTitle("发送文本")
                                .setMessage("文本将以端到端加密发送到当前同步组。是否继续？")
                                .setNegativeButton("取消", (d, w) -> finish())
                                .setPositiveButton("发送", (d, w) -> send.run())
                                .setOnCancelListener(d -> finish())
                                .show(),
                        value -> {
                            SyncEngine.get().pushText(this, value);
                            Toast.makeText(this, "已发送到 PolaClip", Toast.LENGTH_SHORT).show();
                            finish();
                        })) return;
            } else if (type != null && type.startsWith("image/")) {
                Uri uri = intent.getParcelableExtra(Intent.EXTRA_STREAM);
                if (uri == null || !ShareIntake.acceptsUriScheme(uri.getScheme())) {
                    Toast.makeText(this, "仅支持应用内分享的图片", Toast.LENGTH_SHORT).show();
                } else {
                    byte[] raw = null;
                    boolean oversize = false;
                    try (InputStream is = getContentResolver().openInputStream(uri)) {
                        if (is != null) {
                            ByteArrayOutputStream baos = new ByteArrayOutputStream();
                            byte[] buf = new byte[8192];
                            int n;
                            while ((n = is.read(buf)) > 0) {
                                if (baos.size() + n > V3Crypto.MAX_RAW_BYTES) { oversize = true; break; }
                                baos.write(buf, 0, n);
                            }
                            if (!oversize) raw = baos.toByteArray();
                        }
                    } catch (Exception ignored) {}
                    if (raw == null || !ShareIntake.acceptsRawSize(raw.length)) {
                        Toast.makeText(this, oversize ? "图片过大，未发送" : "无法读取图片", Toast.LENGTH_LONG).show();
                    } else {
                        final byte[] image = raw;
                        new AlertDialog.Builder(this).setTitle("发送图片")
                                .setMessage("图片将以端到端加密发送到当前同步组。是否继续？")
                                .setNegativeButton("取消", (d, w) -> finish())
                                .setPositiveButton("发送", (d, w) -> {
                                    SyncEngine.get().pushImage(this, image, type);
                                    Toast.makeText(this, "图片已发送到 PolaClip", Toast.LENGTH_SHORT).show();
                                    finish();
                                })
                                .setOnCancelListener(d -> finish())
                                .show();
                        return;                 // stay alive until the confirmation dialog resolves
                    }
                }
            }
        }
        finish();
    }
}
