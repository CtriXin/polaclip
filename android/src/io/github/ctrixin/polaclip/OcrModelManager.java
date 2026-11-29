package io.github.ctrixin.polaclip;

import android.content.Context;
import android.os.Handler;
import android.os.Looper;
import java.io.BufferedInputStream;
import java.io.File;
import java.io.FileInputStream;
import java.io.FileOutputStream;
import java.io.IOException;
import java.net.HttpURLConnection;
import java.net.URL;
import java.security.MessageDigest;
import java.util.zip.ZipEntry;
import java.util.zip.ZipInputStream;

public final class OcrModelManager {
    public static final String URL = "https://polaclip.evilsngx.ccwu.cc/downloads/models/ppocrv4-mobile-zh-en-v1.zip";
    public static final long PACK_BYTES = OcrModelMetadata.BYTES;
    public static final String PACK_SHA256 = OcrModelMetadata.SHA256;
    private static final String DIR = "ocr_models/ppocrv4";
    private static final String ZIP = "ocr_models/ppocrv4-mobile-zh-en-v1.zip";
    private OcrModelManager() {}
    private static final Handler MAIN = new Handler(Looper.getMainLooper());
    private static final java.util.concurrent.atomic.AtomicBoolean BUSY = new java.util.concurrent.atomic.AtomicBoolean();
    public static final class Download {
        private volatile boolean cancelled;
        private volatile HttpURLConnection connection;
        public void cancel() { cancelled = true; HttpURLConnection c = connection; if (c != null) c.disconnect(); }
        private void check() throws IOException { if (cancelled) throw new IOException("下载已取消"); }
    }
    public static File dir(Context c) { return new File(c.getFilesDir(), DIR); }
    public static boolean isInstalled(Context c) {
        File d = dir(c);
        return new File(d, "ch_PP-OCRv4_det_infer.onnx").isFile()
                && new File(d, "ch_PP-OCRv4_rec_infer.onnx").isFile()
                && new File(d, "ppocr_keys_v1.txt").isFile();
    }
    public interface Callback { void onProgress(long done, long total); void onComplete(File dir); void onError(Exception e); }
    public static Download download(Context context, Callback callback) {
        final Context c = context.getApplicationContext();
        Download download = new Download();
        if (!BUSY.compareAndSet(false, true)) {
            MAIN.post(() -> { if (callback != null) callback.onError(new IOException("已有模型下载任务，请稍后重试")); });
            return download;
        }
        new Thread(() -> {
            File tmp = new File(c.getFilesDir(), "ocr_models/.download.part");
            try {
                File parent = tmp.getParentFile(); if (!parent.mkdirs() && !parent.isDirectory()) throw new IOException("model directory");
                HttpURLConnection conn = (HttpURLConnection) new URL(URL).openConnection();
                download.connection = conn; download.check();
                conn.setConnectTimeout(15000); conn.setReadTimeout(30000); conn.setInstanceFollowRedirects(true);
                conn.connect();
                if (conn.getResponseCode() != HttpURLConnection.HTTP_OK) throw new IOException("HTTP " + conn.getResponseCode());
                long contentLength = conn.getContentLengthLong();
                if (contentLength > 0 && contentLength != PACK_BYTES) throw new IOException("unexpected model pack length");
                try (BufferedInputStream in = new BufferedInputStream(conn.getInputStream());
                     FileOutputStream out = new FileOutputStream(tmp)) {
                    byte[] buf = new byte[64 * 1024]; long done = 0; int n;
                    while ((n = in.read(buf)) >= 0) {
                        download.check();
                        if (Thread.currentThread().isInterrupted()) throw new InterruptedException();
                        out.write(buf, 0, n); done += n;
                        if (done > PACK_BYTES) throw new IOException("model pack exceeds expected length");
                        final long progress = done; if (callback != null) MAIN.post(() -> { if (!download.cancelled) callback.onProgress(progress, PACK_BYTES); });
                    }
                } finally { conn.disconnect(); }
                if (tmp.length() != PACK_BYTES || !PACK_SHA256.equalsIgnoreCase(sha256(tmp))) throw new IOException("model pack SHA-256 mismatch");
                download.check();
                File target = new File(c.getFilesDir(), ZIP); File targetParent = target.getParentFile();
                if (!targetParent.exists() && !targetParent.mkdirs()) throw new IOException("model zip directory");
                if (!tmp.renameTo(target)) throw new IOException("atomic model pack move");
                unpack(target, dir(c));
                if (target.isFile()) target.delete();
                MAIN.post(() -> { if (callback != null && !download.cancelled) callback.onComplete(dir(c)); });
            } catch (Exception e) {
                if (tmp.isFile()) tmp.delete();
                MAIN.post(() -> { if (callback != null && !download.cancelled) callback.onError(e); });
            } finally {
                HttpURLConnection connection = download.connection; if (connection != null) connection.disconnect();
                BUSY.set(false);
            }
        }, "PolaOcrModelDownload").start();
        return download;
    }
    private static void unpack(File zip, File destination) throws Exception {
        File staging = new File(destination.getParentFile(), ".ppocrv4-staging");
        delete(staging); if (!staging.mkdirs()) throw new IOException("staging directory");
        try (ZipInputStream in = new ZipInputStream(new FileInputStream(zip))) {
            ZipEntry entry; byte[] buf = new byte[64 * 1024];
            while ((entry = in.getNextEntry()) != null) {
                String name = new File(entry.getName()).getName();
                if (!name.equals("ch_PP-OCRv4_det_infer.onnx") && !name.equals("ch_PP-OCRv4_rec_infer.onnx")
                        && !name.equals("ppocr_keys_v1.txt") && !name.equals("LICENSE-Apache-2.0.txt")
                        && !name.equals("NOTICE.txt")) continue;
                File out = new File(staging, name);
                try (FileOutputStream os = new FileOutputStream(out)) { int n; while ((n = in.read(buf)) > 0) os.write(buf, 0, n); }
            }
        }
        if (!new File(staging, "ch_PP-OCRv4_det_infer.onnx").isFile() || !new File(staging, "ch_PP-OCRv4_rec_infer.onnx").isFile()
                || !new File(staging, "ppocr_keys_v1.txt").isFile())
            throw new IOException("incomplete model pack");
        delete(destination); if (!staging.renameTo(destination)) throw new IOException("atomic model directory move");
    }
    public static String sha256(File file) throws Exception {
        MessageDigest digest = MessageDigest.getInstance("SHA-256");
        try (FileInputStream in = new FileInputStream(file)) { byte[] b = new byte[64 * 1024]; int n; while ((n = in.read(b)) > 0) digest.update(b, 0, n); }
        StringBuilder s = new StringBuilder(); for (byte b : digest.digest()) s.append(String.format("%02x", b)); return s.toString();
    }
    public static void deleteCached(Context c) {
        if (BUSY.get()) throw new IllegalStateException("模型下载中，请先取消下载");
        delete(new File(c.getFilesDir(), "ocr_models"));
    }
    private static void delete(File f) { if (!f.exists()) return; if (f.isDirectory()) { File[] files = f.listFiles(); if (files != null) for (File x : files) delete(x); } f.delete(); }
}
