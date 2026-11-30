package io.github.ctrixin.polaclip;

import android.app.Activity;
import android.app.AlertDialog;
import android.content.Context;
import android.content.Intent;
import android.content.pm.PackageInfo;
import android.net.Uri;
import android.os.Build;
import android.os.SystemClock;
import android.provider.Settings;
import android.view.Gravity;
import android.widget.LinearLayout;
import android.widget.ProgressBar;
import android.widget.TextView;
import android.widget.Toast;
import java.io.File;
import java.io.FileInputStream;
import java.io.FileOutputStream;
import java.io.InputStream;
import java.net.HttpURLConnection;
import java.net.URL;
import java.util.Collections;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;

/** Four-hour throttled Android update check with streamed download and exact SHA-256 verification. */
public final class AppUpdater {
    public interface Listener { void onUpdaterChanged(); }

    private static final String MANIFEST_URL = "https://polaclip.evilsngx.ccwu.cc/downloads/updates.json";
    private static final long CHECK_INTERVAL_MS = 4L * 60 * 60 * 1000;
    private static final long INSTALL_GRACE_MS = 15L * 60 * 1000;
    private static final AppUpdater INSTANCE = new AppUpdater();
    public static AppUpdater get() { return INSTANCE; }

    private final ExecutorService io = Executors.newSingleThreadExecutor();
    private final java.util.List<Listener> listeners = new java.util.ArrayList<>();
    private volatile AppUpdaterCore.Artifact artifact;
    private volatile boolean checking, downloading;
    private volatile long lastCheck;
    private volatile long received, total;
    private volatile long stagingProtectedUntil;
    private volatile String error = "";

    private AppUpdater() {}

    public void addListener(Listener l) { synchronized (listeners) { if (!listeners.contains(l)) listeners.add(l); } }
    public void removeListener(Listener l) { synchronized (listeners) { listeners.remove(l); } }
    public boolean hasUpdate() { return artifact != null; }
    public AppUpdaterCore.Artifact getArtifact() { return artifact; }
    public boolean isChecking() { return checking; }
    public boolean isDownloading() { return downloading; }
    public long getReceivedBytes() { return received; }
    public long getTotalBytes() { return total; }
    public String getError() { return error; }

    static File stagingDir(Context context) {
        return new File(context.getFilesDir(), CacheHealthManager.APK_DIR);
    }

    // Cache cleanup holds this updater's monitor while checking and deleting staged files.
    boolean isStagingInUse() {
        return downloading || SystemClock.elapsedRealtime() < stagingProtectedUntil;
    }

    public void check(Context context, boolean userInitiated) {
        final Context app = context.getApplicationContext();
        long now = System.currentTimeMillis();
        if (!userInitiated && (checking || downloading || now - lastCheck < CHECK_INTERVAL_MS)) return;
        if (checking) return;
        checking = true; error = ""; notifyChanged();
        io.execute(() -> {
            try {
                HttpURLConnection c = (HttpURLConnection) new URL(MANIFEST_URL).openConnection();
                c.setConnectTimeout(8000); c.setReadTimeout(15000); c.setUseCaches(false);
                if (c.getResponseCode() != 200) throw new java.io.IOException("HTTP " + c.getResponseCode());
                try (InputStream in = c.getInputStream()) {
                    AppUpdaterCore.Artifact a = AppUpdaterCore.parseAndroid(new String(V3Net.readAll(in, 2 * 1024 * 1024), java.nio.charset.StandardCharsets.UTF_8));
                    if (a == null || a.latestBuild < 0 || !AppUpdaterCore.validSha256(a.sha256) || !a.url.startsWith("https://")) throw new java.io.IOException("invalid manifest");
                    PackageInfo pi = app.getPackageManager().getPackageInfo(app.getPackageName(), 0);
                    long currentBuild = Build.VERSION.SDK_INT >= 28 ? pi.getLongVersionCode() : pi.versionCode;
                    String currentVersion = pi.versionName == null ? "0" : pi.versionName;
                    artifact = AppUpdaterCore.isNewer(a.latestVersion, a.latestBuild, currentVersion, currentBuild) ? a : null;
                } finally { c.disconnect(); }
                lastCheck = System.currentTimeMillis();
            } catch (Exception e) { if (userInitiated) error = "无法连接更新服务"; }
            checking = false; notifyChanged();
        });
    }

    public void show(Activity activity, boolean checkNow) {
        if (checkNow) { check(activity, true); return; }
        showDialog(activity);
    }

    public void showDialog(Activity activity) {
        AppUpdaterCore.Artifact a = artifact;
        if (a == null) {
            Toast.makeText(activity, error.isEmpty() ? "当前已是最新版本" : error, Toast.LENGTH_SHORT).show();
            return;
        }
        LinearLayout box = new LinearLayout(activity); box.setOrientation(LinearLayout.VERTICAL); box.setPadding(28, 4, 28, 0);
        TextView notes = new TextView(activity); notes.setText(a.notes.isEmpty() ? "包含临时互联与 Android 稳定性改进。" : a.notes); notes.setTextSize(14); box.addView(notes);
        ProgressBar progress = new ProgressBar(activity, null, android.R.attr.progressBarStyleHorizontal); progress.setMax(1000); progress.setVisibility(downloading ? ProgressBar.VISIBLE : ProgressBar.GONE); box.addView(progress);
        TextView state = new TextView(activity); state.setTextSize(12); state.setGravity(Gravity.START); box.addView(state);
        Listener live = () -> activity.runOnUiThread(() -> {
            if (activity.isFinishing() || (Build.VERSION.SDK_INT >= 17 && activity.isDestroyed())) return;
            long denominator = total > 0 ? total : (a.sizeBytes > 0 ? a.sizeBytes : 1);
            int pct = (int) Math.max(0, Math.min(1000, received * 1000L / denominator));
            progress.setProgress(pct);
            if (downloading) state.setText(formatBytes(received) + " / " + formatBytes(denominator) + " · " + (pct / 10) + "%");
        });
        addListener(live);
        AlertDialog dialog = new AlertDialog.Builder(activity).setTitle("发现 Android 更新 · " + a.latestVersion + " (" + a.latestBuild + ")")
                .setView(box).setNegativeButton("稍后", null).setPositiveButton("自动下载并安装", null).create();
        dialog.setOnDismissListener(d -> removeListener(live));
        dialog.setOnShowListener(x -> dialog.getButton(AlertDialog.BUTTON_POSITIVE).setOnClickListener(v -> {
            downloadAndInstall(activity, dialog, progress, state);
        }));
        dialog.show();
    }

    public synchronized void downloadAndInstall(Activity activity, AlertDialog dialog, ProgressBar progress, TextView state) {
        final AppUpdaterCore.Artifact a = artifact;
        if (a == null || downloading) return;
        downloading = true; received = 0; total = a.sizeBytes; progress.setVisibility(ProgressBar.VISIBLE); notifyChanged();
        io.execute(() -> {
            File dir = stagingDir(activity);
            File apk = new File(dir, "PolaClip-update.apk");
            if (!CacheHealthManager.isManagedDir(dir) || java.nio.file.Files.isSymbolicLink(apk.toPath())) {
                downloading = false;
                error = "更新安装包路径无效";
                activity.runOnUiThread(() -> { state.setText(error); notifyChanged(); });
                return;
            }
            try {
                if (!dir.isDirectory() && !dir.mkdirs() && !dir.isDirectory()) throw new java.io.IOException("mkdir");
                HttpURLConnection c = (HttpURLConnection) new URL(a.url).openConnection(); c.setConnectTimeout(10000); c.setReadTimeout(120000);
                if (c.getResponseCode() != 200) throw new java.io.IOException("download HTTP " + c.getResponseCode());
                total = c.getContentLengthLong() > 0 ? c.getContentLengthLong() : a.sizeBytes;
                try (InputStream in = c.getInputStream(); FileOutputStream out = new FileOutputStream(apk)) {
                    byte[] buf = new byte[64 * 1024]; int n;
                    while ((n = in.read(buf)) >= 0) if (n > 0) { out.write(buf, 0, n); received += n; notifyChanged(); }
                } finally { c.disconnect(); }
                String actual;
                try (InputStream in = new FileInputStream(apk)) { actual = AppUpdaterCore.sha256Hex(in); }
                if (!actual.equalsIgnoreCase(a.sha256)) throw new java.io.IOException("SHA-256 校验失败");
                activity.runOnUiThread(() -> {
                    stagingProtectedUntil = SystemClock.elapsedRealtime() + INSTALL_GRACE_MS;
                    downloading = false; state.setText("已下载并通过 SHA-256 校验");
                    if (Build.VERSION.SDK_INT >= 26 && !activity.getPackageManager().canRequestPackageInstalls()) {
                        activity.startActivity(new Intent(Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES, Uri.parse("package:" + activity.getPackageName())));
                        dialog.dismiss(); return;
                    }
                    try {
                        Uri uri = FileProvider.uriFor(activity, apk);
                        Intent install = new Intent(Intent.ACTION_VIEW).setDataAndType(uri, "application/vnd.android.package-archive")
                                .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION | Intent.FLAG_ACTIVITY_NEW_TASK);
                        activity.startActivity(install); dialog.dismiss();
                    } catch (Exception e) { state.setText("无法拉起系统安装器"); }
                    notifyChanged();
                });
            } catch (Exception e) {
                apk.delete(); downloading = false; error = e.getMessage() == null ? "下载失败" : e.getMessage();
                activity.runOnUiThread(() -> { state.setText(error); notifyChanged(); });
            }
        });
    }

    private void notifyChanged() { synchronized (listeners) { for (Listener l : new java.util.ArrayList<>(listeners)) l.onUpdaterChanged(); } }

    private static String formatBytes(long bytes) {
        if (bytes >= 1024L * 1024L) return String.format(java.util.Locale.ROOT, "%.1f MB", bytes / 1048576.0);
        return String.format(java.util.Locale.ROOT, "%.0f KB", bytes / 1024.0);
    }
}
