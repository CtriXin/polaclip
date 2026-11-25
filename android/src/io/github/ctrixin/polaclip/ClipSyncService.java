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
import android.net.ConnectivityManager;
import android.net.Network;
import android.os.Build;
import android.os.Handler;
import android.os.IBinder;
import android.os.Looper;

public final class ClipSyncService extends Service {
    public static final String ACTION_PUSH_NOW = "io.github.ctrixin.polaclip.PUSH_NOW";
    private static final String CHANNEL_ID = "polaclip_sync";
    private static final int NOTIF_ID = 1001;

    private ClipboardManager clipboard;
    private ConnectivityManager connectivityManager;
    private ConnectivityManager.NetworkCallback networkCallback;
    private final Handler mainHandler = new Handler(Looper.getMainLooper());
    private boolean sawInitialNetwork = false;
    private Network lastNetwork = null;
    private final Runnable reconnectTask = () -> SyncEngine.get().reconnectNow(this);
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
        SyncEngine.get().clearImageCache(this);   // startup sweep of lazily fetched remote images
        SyncEngine.get().addListener(syncListener);
        registerNetworkWatcher();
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

    @Override
    public IBinder onBind(Intent intent) { return null; }

    private void updateNotification() {
        NotificationManager nm = (NotificationManager) getSystemService(NOTIFICATION_SERVICE);
        if (nm != null) nm.notify(NOTIF_ID, buildNotification(SyncEngine.get().getStatus()));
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

        Notification.Builder b = Build.VERSION.SDK_INT >= Build.VERSION_CODES.O
                ? new Notification.Builder(this, CHANNEL_ID)
                : new Notification.Builder(this);
        return b.setContentTitle("PolaClip 跨设备同步")
                .setContentText(text)
                .setSmallIcon(android.R.drawable.ic_menu_share)
                .setOngoing(true)
                .setContentIntent(openPi)
                .addAction(new Notification.Action.Builder(null, "发送剪贴板", pushPi).build())
                .addAction(new Notification.Action.Builder(null, "打开 PolaClip", homePi).build())
                .build();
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
