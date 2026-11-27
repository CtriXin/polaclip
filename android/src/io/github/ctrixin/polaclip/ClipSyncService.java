package io.github.ctrixin.polaclip;

import android.app.Notification;
import android.app.NotificationChannel;
import android.app.NotificationManager;
import android.app.PendingIntent;
import android.app.Service;
import android.content.ClipboardManager;
import android.content.Context;
import android.content.Intent;
import android.content.pm.ServiceInfo;
import android.database.ContentObserver;
import android.database.Cursor;
import android.net.ConnectivityManager;
import android.net.Network;
import android.net.Uri;
import android.os.Build;
import android.os.Handler;
import android.os.IBinder;
import android.os.Looper;
import android.provider.MediaStore;
import java.io.ByteArrayOutputStream;
import java.io.InputStream;

public final class ClipSyncService extends Service {
    public static final String ACTION_PUSH_NOW = "io.github.ctrixin.polaclip.PUSH_NOW";
    public static final String ACTION_COPY_LATEST = "io.github.ctrixin.polaclip.COPY_LATEST";
    /** §4.7 / §11.1 oversize prompt actions ({@code op} = compress | lan | ignore). */
    public static final String ACTION_OVERSIZE = "io.github.ctrixin.polaclip.OVERSIZE";
    private static final String NOTICE_CHANNEL_ID = "polaclip_notice";
    private static final int OVERSIZE_NOTIF_ID = 1002;
    private static final String CHANNEL_ID = "polaclip_sync";
    private static final int NOTIF_ID = 1001;

    private ClipboardManager clipboard;
    private ConnectivityManager connectivityManager;
    private ConnectivityManager.NetworkCallback networkCallback;
    private ContentObserver screenshotObserver;
    private volatile long lastScreenshotMediaId = -1;
    private final Handler mainHandler = new Handler(Looper.getMainLooper());
    private boolean sawInitialNetwork = false;
    private Network lastNetwork = null;
    private final Runnable reconnectTask = () -> SyncEngine.get().reconnectNow(this);
    private final Runnable checkScreenshotTask = this::scanLatestScreenshotAsync;
    private final ClipboardManager.OnPrimaryClipChangedListener clipListener =
            () -> OverlayClipboardReader.triggerReadAndPush(this);
    private final SyncEngine.Listener syncListener = this::updateNotification;

    public static void startOrStop(Context ctx) {
        Intent i = new Intent(ctx, ClipSyncService.class);
        if (SyncPrefs.isEnabled(ctx)) {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                ctx.startForegroundService(i);
            } else {
                ctx.startService(i);
            }
        } else {
            ctx.stopService(i);
        }
    }

    @Override
    public void onCreate() {
        super.onCreate();
        createChannel();
        Notification n = buildNotification("连接中…");
        if (Build.VERSION.SDK_INT >= 34) {
            startForeground(NOTIF_ID, n, ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC);
        } else {
            startForeground(NOTIF_ID, n);
        }
        clipboard = (ClipboardManager) getSystemService(CLIPBOARD_SERVICE);
        if (clipboard != null) {
            try { clipboard.addPrimaryClipChangedListener(clipListener); } catch (Exception ignored) {}
        }
        SyncEngine.get().init(this);
        SyncEngine.get().pruneExpiredImages(this);
        SyncEngine.get().addListener(syncListener);
        registerNetworkWatcher();
        registerScreenshotWatcher();
    }

    private void registerScreenshotWatcher() {
        try {
            screenshotObserver = new ContentObserver(mainHandler) {
                @Override public void onChange(boolean selfChange, Uri uri) {
                    if (!SyncPrefs.isAutoSyncScreenshots(ClipSyncService.this)) return;
                    if (!SyncPrefs.isEnabled(ClipSyncService.this) || !SyncPrefs.isOutboundSyncEnabled(ClipSyncService.this)) return;
                    mainHandler.removeCallbacks(checkScreenshotTask);
                    mainHandler.postDelayed(checkScreenshotTask, 450);
                }
            };
            getContentResolver().registerContentObserver(MediaStore.Images.Media.EXTERNAL_CONTENT_URI, true, screenshotObserver);
        } catch (Exception ignored) {}
    }

    private void scanLatestScreenshotAsync() {
        new Thread(() -> {
            if (!SyncPrefs.isAutoSyncScreenshots(this) || !SyncPrefs.isEnabled(this) || !SyncPrefs.isOutboundSyncEnabled(this)) return;
            boolean relative = Build.VERSION.SDK_INT >= 29;
            String[] proj = {MediaStore.Images.Media._ID, MediaStore.Images.Media.MIME_TYPE,
                    MediaStore.Images.Media.DATE_ADDED,
                    relative ? MediaStore.Images.Media.RELATIVE_PATH : MediaStore.Images.Media.DATA,
                    MediaStore.Images.Media.BUCKET_DISPLAY_NAME, MediaStore.Images.Media.SIZE};
            try (Cursor c = getContentResolver().query(
                    MediaStore.Images.Media.EXTERNAL_CONTENT_URI, proj, null, null,
                    MediaStore.Images.Media.DATE_ADDED + " DESC")) {
                if (c == null || !c.moveToFirst()) return;
                long id = c.getLong(0);
                if (id == lastScreenshotMediaId) return;
                String mime = c.getString(1);
                long addedSec = c.getLong(2);
                String path = c.getString(3);
                String album = c.getString(4);
                long size = c.getLong(5);
                long nowSec = System.currentTimeMillis() / 1000L;
                if (Math.abs(nowSec - addedSec) > 15) return;
                if (!ScreenshotSource.matches(path, relative, album)) return;
                if (size <= 0 || size > V3Crypto.MAX_RAW_BYTES) return;
                lastScreenshotMediaId = id;
                Uri itemUri = Uri.withAppendedPath(MediaStore.Images.Media.EXTERNAL_CONTENT_URI, String.valueOf(id));
                try (InputStream in = getContentResolver().openInputStream(itemUri)) {
                    if (in == null) return;
                    ByteArrayOutputStream out = new ByteArrayOutputStream();
                    byte[] buf = new byte[16384];
                    int n, total = 0;
                    while ((n = in.read(buf)) > 0) {
                        total += n;
                        if (total > V3Crypto.MAX_RAW_BYTES) return;
                        out.write(buf, 0, n);
                    }
                    byte[] data = out.toByteArray();
                    if (data.length > 0) {
                        SyncEngine.get().pushImage(this, data, mime == null ? "image/png" : mime);
                    }
                }
            } catch (Exception ignored) {}
        }, "PolaScreenshotSync").start();
    }

    private void registerNetworkWatcher() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.N) return;
        try {
            connectivityManager = (ConnectivityManager) getSystemService(CONNECTIVITY_SERVICE);
            if (connectivityManager == null) return;
            networkCallback = new ConnectivityManager.NetworkCallback() {
                @Override
                public void onAvailable(Network network) {
                    Network prev = lastNetwork;
                    lastNetwork = network;
                    if (!sawInitialNetwork) {
                        sawInitialNetwork = true;
                        return;
                    }
                    // Same default network re-announced while the stream is healthy: nothing to do.
                    // A different network (Wi-Fi <-> cellular <-> VPN) kills the old TCP stream silently,
                    // so reconnect right away instead of waiting for the read timeout.
                    if (network.equals(prev) && SyncEngine.get().isConnected()) return;
                    mainHandler.removeCallbacks(reconnectTask);
                    mainHandler.postDelayed(reconnectTask, 300);
                }

                @Override
                public void onLost(Network network) {
                    if (network.equals(lastNetwork)) lastNetwork = null;
                    mainHandler.removeCallbacks(reconnectTask);
                    mainHandler.postDelayed(reconnectTask, 1200);
                }
            };
            connectivityManager.registerDefaultNetworkCallback(networkCallback);
        } catch (Exception ignored) {}
    }

    @Override
    public int onStartCommand(Intent intent, int flags, int startId) {
        if (intent != null && ACTION_PUSH_NOW.equals(intent.getAction())) {
            OverlayClipboardReader.triggerReadAndPush(this);
            return START_STICKY;
        }
        if (intent != null && ACTION_COPY_LATEST.equals(intent.getAction())) {
            copyLatestFromNotification();
            return SyncPrefs.isEnabled(this) ? START_STICKY : START_NOT_STICKY;
        }
        if (intent != null && ACTION_OVERSIZE.equals(intent.getAction())) {
            NotificationManager nm = (NotificationManager) getSystemService(NOTIFICATION_SERVICE);
            if (nm != null) nm.cancel(OVERSIZE_NOTIF_ID);
            SyncEngine.get().resolveOversize(this, intent.getStringExtra("op"));
            return SyncPrefs.isEnabled(this) ? START_STICKY : START_NOT_STICKY;
        }
        if (!SyncPrefs.isEnabled(this)) {
            stopSelf();
            return START_NOT_STICKY;
        }
        SyncEngine.get().start(this);
        updateNotification();
        return START_STICKY;
    }

    @Override
    public void onDestroy() {
        mainHandler.removeCallbacks(reconnectTask);
        mainHandler.removeCallbacks(checkScreenshotTask);
        if (screenshotObserver != null) {
            try { getContentResolver().unregisterContentObserver(screenshotObserver); } catch (Exception ignored) {}
            screenshotObserver = null;
        }
        if (connectivityManager != null && networkCallback != null && Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
            try { connectivityManager.unregisterNetworkCallback(networkCallback); } catch (Exception ignored) {}
        }
        SyncEngine.get().removeListener(syncListener);
        SyncEngine.get().stop();
        SyncEngine.get().flushStore();
        if (clipboard != null) {
            try { clipboard.removePrimaryClipChangedListener(clipListener); } catch (Exception ignored) {}
        }
        super.onDestroy();
    }

    /**
     * Non-blocking §4.7 / §11.1 prompt (never a modal, never contains clip content):
     * [压缩后发送] [仅发送给同一 Wi-Fi 的设备] (only when a LAN peer is reachable) [忽略].
     */
    static void notifyOversize(Context ctx, String message, boolean canCompress, boolean canLan) {
        try {
            NotificationManager nm = (NotificationManager) ctx.getSystemService(NOTIFICATION_SERVICE);
            if (nm == null) return;
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                nm.createNotificationChannel(new NotificationChannel(NOTICE_CHANNEL_ID, "同步提示", NotificationManager.IMPORTANCE_DEFAULT));
            }
            int piFlags = PendingIntent.FLAG_UPDATE_CURRENT | PendingIntent.FLAG_IMMUTABLE;
            Notification.Builder b = Build.VERSION.SDK_INT >= Build.VERSION_CODES.O
                    ? new Notification.Builder(ctx, NOTICE_CHANNEL_ID) : new Notification.Builder(ctx);
            b.setContentTitle("未发送到其他设备").setContentText(message).setStyle(new Notification.BigTextStyle().bigText(message))
                    .setSmallIcon(android.R.drawable.stat_notify_error).setAutoCancel(true);
            String[][] ops = {{"compress", "压缩后发送"}, {"lan", "仅发送给同一 Wi-Fi 的设备"}, {"ignore", "忽略"}};
            int req = 10;
            for (String[] op : ops) {
                if (op[0].equals("compress") && !canCompress) continue;
                if (op[0].equals("lan") && !canLan) continue;
                Intent i = new Intent(ctx, ClipSyncService.class).setAction(ACTION_OVERSIZE).putExtra("op", op[0]);
                b.addAction(new Notification.Action.Builder(null, op[1], PendingIntent.getService(ctx, req++, i, piFlags)).build());
            }
            nm.notify(OVERSIZE_NOTIF_ID, b.build());
        } catch (Exception ignored) {}
    }

    @Override
    public IBinder onBind(Intent intent) { return null; }

    private void updateNotification() {
        NotificationManager nm = (NotificationManager) getSystemService(NOTIFICATION_SERVICE);
        if (nm != null) nm.notify(NOTIF_ID, buildNotification(SyncEngine.get().getStatus()));
    }

    private void copyLatestFromNotification() {
        mainHandler.post(() -> {
            java.util.List<ClipItem> hist = SyncEngine.get().store().history();
            if (hist.isEmpty()) {
                android.widget.Toast.makeText(this, "暂无可复制的历史记录", android.widget.Toast.LENGTH_SHORT).show();
                return;
            }
            ClipItem latest = hist.get(0);
            if (SyncEngine.isEffectiveSecret(this, latest)) {
                Intent quick = new Intent(this, QuickHistoryActivity.class)
                        .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK | Intent.FLAG_ACTIVITY_CLEAR_TOP);
                startActivity(quick);
                android.widget.Toast.makeText(this, "密钥需在快速历史中验证后复制", android.widget.Toast.LENGTH_SHORT).show();
                return;
            }
            ClipActions.copyItem(this, latest, ok -> {
                if (ok) android.widget.Toast.makeText(this, "已复制最近一条", android.widget.Toast.LENGTH_SHORT).show();
            });
            if (!latest.isImage()) {
                android.widget.Toast.makeText(this, "已复制最近一条", android.widget.Toast.LENGTH_SHORT).show();
            }
        });
    }

    private Notification buildNotification(String text) {
        int piFlags = PendingIntent.FLAG_UPDATE_CURRENT | PendingIntent.FLAG_IMMUTABLE;
        // Tapping the notification pops the quick-history sheet over whatever app is in front.
        Intent quick = new Intent(this, QuickHistoryActivity.class)
                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK | Intent.FLAG_ACTIVITY_CLEAR_TOP);
        PendingIntent openPi = PendingIntent.getActivity(this, 0, quick, piFlags);
        PendingIntent homePi = PendingIntent.getActivity(this, 2,
                new Intent(this, MainActivity.class).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK), piFlags);
        Intent pushIntent = new Intent(this, ClipSyncService.class).setAction(ACTION_PUSH_NOW);
        PendingIntent pushPi = PendingIntent.getService(this, 1, pushIntent, piFlags);
        Intent copyIntent = new Intent(this, ClipSyncService.class).setAction(ACTION_COPY_LATEST);
        PendingIntent copyPi = PendingIntent.getService(this, 3, copyIntent, piFlags);

        SyncEngine eng = SyncEngine.get();
        boolean connected = eng.isConnected();
        boolean hasLan = SyncEngine.ROUTE_LAN_DIRECT.equals(eng.getLastRoute());
        if (!hasLan) {
            for (SyncEngine.DeviceInfo d : eng.getRemoteDevices(this)) {
                if (!d.lanUrl.isEmpty()) { hasLan = true; break; }
            }
        }
        String title;
        if (connected) {
            int n = Math.max(1, eng.getOnlineDevices().size());
            boolean e2ee = SyncPrefs.isE2eeActive(this);
            title = hasLan
                    ? "PolaClip · ⚡ 局域网直连（" + n + " 台）"
                    : "PolaClip · " + (e2ee ? "E2EE 在线" : "在线") + "（" + n + " 台）";
        } else {
            title = "PolaClip 跨设备同步";
        }

        // Privacy-safe latest arrival summary (zero plaintext / secret exposure on lock screen).
        java.util.List<ClipItem> hist = eng.store().history();
        String body = text;
        if (connected) {
            if (!hist.isEmpty()) {
                ClipItem latest = hist.get(0);
                String who = (latest.device != null && !latest.device.isEmpty()) ? latest.device : "本机";
                String rel = ClipFormat.relativeTime(System.currentTimeMillis(), latest.timeMs);
                String kindLabel;
                if (SyncEngine.isEffectiveSecret(this, latest)) kindLabel = "密钥（已隐匿）";
                else if (latest.isImage()) kindLabel = "图片";
                else if (latest.isLink()) kindLabel = "链接";
                else kindLabel = "文本";
                body = "最近：来自 " + who + " 的" + kindLabel + (rel.isEmpty() ? "" : " · " + rel);
            } else {
                body = "点击呼出快速历史，或展开一键发送本机剪贴板";
            }
        }

        Notification.Builder b = Build.VERSION.SDK_INT >= Build.VERSION_CODES.O
                ? new Notification.Builder(this, CHANNEL_ID)
                : new Notification.Builder(this);
        b.setContentTitle(title)
                .setContentText(body)
                .setSmallIcon(android.R.drawable.ic_menu_share)
                .setOngoing(true)
                .setVisibility(Notification.VISIBILITY_PRIVATE)
                .setContentIntent(openPi);
        if (!hist.isEmpty()) {
            b.addAction(new Notification.Action.Builder(null, "复制最近一条", copyPi).build());
        }
        b.addAction(new Notification.Action.Builder(null, "发送剪贴板", pushPi).build());
        b.addAction(new Notification.Action.Builder(null, "打开主页", homePi).build());
        return b.build();
    }

    private void createChannel() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            NotificationChannel ch = new NotificationChannel(CHANNEL_ID, "跨设备剪贴板同步", NotificationManager.IMPORTANCE_MIN);
            ch.setShowBadge(false);
            NotificationManager nm = (NotificationManager) getSystemService(NOTIFICATION_SERVICE);
            if (nm != null) nm.createNotificationChannel(ch);
        }
    }
}
