package io.github.ctrixin.polaclip;

import android.app.Activity;
import android.app.AlertDialog;
import android.content.Intent;
import android.net.Uri;
import android.os.Bundle;
import android.widget.Toast;
import java.util.ArrayList;
import java.util.List;

public final class ShareActivity extends Activity {
    @Override
    protected void onCreate(Bundle savedInstanceState) {
        super.onCreate(savedInstanceState);
        Intent intent = getIntent();
        if (intent == null) { finish(); return; }
        String action = intent.getAction();
        String type = intent.getType();

        if (Intent.ACTION_SEND.equals(action)) {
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
                    List<Uri> single = new ArrayList<>();
                    single.add(uri);
                    confirmAndSendImages(single, type);
                    return;
                }
            }
        } else if (Intent.ACTION_SEND_MULTIPLE.equals(action) && type != null && type.startsWith("image/")) {
            ArrayList<Uri> rawUris = intent.getParcelableArrayListExtra(Intent.EXTRA_STREAM);
            List<Uri> valid = new ArrayList<>();
            if (rawUris != null) {
                for (Uri u : rawUris) {
                    if (u != null && ShareIntake.acceptsUriScheme(u.getScheme())) valid.add(u);
                }
            }
            if (valid.isEmpty()) {
                Toast.makeText(this, "未找到可分享的图片", Toast.LENGTH_SHORT).show();
            } else {
                confirmAndSendImages(valid, type);
                return;
            }
        }
        finish();
    }

    private void confirmAndSendImages(final List<Uri> uris, final String hintedMime) {
        final int count = uris.size();
        String title = count > 1 ? "发送 " + count + " 张图片" : "发送图片";
        String msg = count > 1
                ? "这 " + count + " 张图片将以端到端加密依次发送到当前同步组。是否继续？"
                : "图片将以端到端加密发送到当前同步组。是否继续？";
        new AlertDialog.Builder(this).setTitle(title)
                .setMessage(msg)
                .setNegativeButton("取消", (d, w) -> finish())
                .setPositiveButton("发送", (d, w) -> {
                    Toast.makeText(this, count > 1 ? "正在加密发送 " + count + " 张图片…" : "正在发送图片…", Toast.LENGTH_SHORT).show();
                    final android.content.Context app = getApplicationContext();
                    new Thread(() -> {
                        int sent = 0;
                        for (Uri u : uris) {
                            ImageSendHelper.EncodedImage enc = ImageSendHelper.readAndFit(app, u, hintedMime);
                            if (enc != null) {
                                SyncEngine.get().pushImage(app, enc.bytes, enc.mime);
                                sent++;
                            }
                        }
                        final int okCount = sent;
                        runOnUiThread(() -> {
                            Toast.makeText(app, okCount > 0 ? "已发送 " + okCount + " 张图片到 PolaClip" : "无法读取图片", Toast.LENGTH_LONG).show();
                            finish();
                        });
                    }, "PolaClipShareImages").start();
                })
                .setOnCancelListener(d -> finish())
                .show();
    }
}
