package io.github.ctrixin.polaclip;

import android.content.Context;
import android.content.Intent;
import android.net.Uri;
import android.widget.Toast;
import java.io.File;

final class PolaCastBridge {
    private static final String PACKAGE = "io.github.ctrixin.polacast";
    static boolean installed(Context ctx) {
        try { ctx.getPackageManager().getPackageInfo(PACKAGE, 0); return true; }
        catch (android.content.pm.PackageManager.NameNotFoundException e) { return false; }
    }
    static void speak(Context ctx, String text) {
        if (text == null || text.trim().isEmpty()) { Toast.makeText(ctx, "请先选择文字", Toast.LENGTH_SHORT).show(); return; }
        try {
            ctx.startActivity(new Intent(Intent.ACTION_SEND).setPackage(PACKAGE).setType("text/plain")
                    .putExtra(Intent.EXTRA_TEXT, text).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK));
        } catch (Exception e) {
            try {
                ctx.startActivity(new Intent(Intent.ACTION_VIEW, new Uri.Builder().scheme("polacast").authority("speak")
                        .appendQueryParameter("text", text).build()).setPackage(PACKAGE).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK));
            } catch (Exception unavailable) { Toast.makeText(ctx, "请先安装拍立播", Toast.LENGTH_SHORT).show(); }
        }
    }
    static void sendImage(Context ctx, File image) {
        try {
            Uri uri = FileProvider.uriFor(ctx, image);
            Intent intent = new Intent(Intent.ACTION_SEND).setPackage(PACKAGE).setType("image/*")
                    .putExtra(Intent.EXTRA_STREAM, uri).addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION | Intent.FLAG_ACTIVITY_NEW_TASK);
            intent.setClipData(android.content.ClipData.newRawUri("image", uri));
            ctx.startActivity(intent);
        } catch (Exception e) { Toast.makeText(ctx, "无法发送到拍立播", Toast.LENGTH_SHORT).show(); }
    }
}
