package io.github.ctrixin.polaclip;

import android.content.ClipData;
import android.content.ClipboardManager;
import android.content.Context;
import android.graphics.Bitmap;
import android.graphics.BitmapFactory;
import android.os.Handler;
import android.os.Looper;
import android.os.SystemClock;
import android.widget.Toast;
import java.io.ByteArrayOutputStream;
import java.io.File;
import java.nio.charset.StandardCharsets;
import java.security.MessageDigest;
import java.util.ArrayList;
import java.util.Collections;
import java.util.HashSet;
import java.util.List;
import java.util.Map;
import java.util.Set;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;
import java.util.function.LongConsumer;

/**
 * Android adapter around the pure-Java Protocol v3 engine {@link V3Sync}: clipboard writes (Markdown auto-strip,
 * sensitive flags, ephemeral auto-clear), the encrypted pinboard / history, echo-only dedup, OTP banner, oversize
 * prompts and the sealed credential store. All wire behaviour (E2EE envelopes, HMAC request signing, pairing,
 * mailbox / epoch, LAN fast path, quota) lives in {@link V3Sync} and is covered by the JVM Gate 1 / Gate 2 suites.
 */
public final class SyncEngine {
    public static final String ROUTE_LAN_DIRECT = V3Sync.ROUTE_LAN_DIRECT;
    public static final String ROUTE_E2EE_RELAY = V3Sync.ROUTE_RELAY;

    public static final class DeviceInfo {
        public final String id;
        public final String name;
        public final String platform;
        public final String lanUrl;
        public final String role;
        public final boolean relayReportedLeft;
        public final boolean incompatiblePinSync;

        public DeviceInfo(String id, String name, String platform, String lanUrl, String role) {
            this(id, name, platform, lanUrl, role, false, false);
        }

        private DeviceInfo(String id, String name, String platform, String lanUrl, String role, boolean relayReportedLeft) {
            this(id, name, platform, lanUrl, role, relayReportedLeft, false);
        }

        private DeviceInfo(String id, String name, String platform, String lanUrl, String role,
                           boolean relayReportedLeft, boolean incompatiblePinSync) {
            this.relayReportedLeft = relayReportedLeft;
            this.incompatiblePinSync = incompatiblePinSync;
            this.id = id;
            this.name = name;
            this.platform = platform == null ? "" : platform;
            this.lanUrl = lanUrl == null ? "" : lanUrl;
            this.role = role == null ? "member" : role;
        }
    }

    /** Latest verification code held in RAM only (never persisted to disk / PinboardStore). */
    public static final class LastOtp {
        public final String code;
        public final String source;
        public final long timeMs;
        public final boolean pushedToRemote;
        public final boolean fromRemote;

        public LastOtp(String code, String source, long timeMs, boolean pushedToRemote, boolean fromRemote) {
            this.code = code;
            this.source = source == null ? "" : source;
            this.timeMs = timeMs;
            this.pushedToRemote = pushedToRemote;
            this.fromRemote = fromRemote;
        }
    }

    public interface Listener { void onStateChanged(); }

    /** Result of an on-demand image fetch, always delivered on the main thread. */
    public interface ImageCallback { void onImage(android.net.Uri contentUri); }

    public interface MessageCallback { void onMessage(boolean ok, String message); }

    private static final SyncEngine INSTANCE = new SyncEngine();
    private static final long CACHE_SWEEP_INTERVAL_MS = 15L * 60 * 1000;
    public static SyncEngine get() { return INSTANCE; }

    private final Handler main = new Handler(Looper.getMainLooper());
    private final ExecutorService io = Executors.newCachedThreadPool();
    private final ExecutorService pinIo = Executors.newSingleThreadExecutor();
    private final ExecutorService cacheIo = Executors.newSingleThreadExecutor();
    /** Echo-only de-duplication (A -> B -> A is re-sent) + the never-sync skip list for copied pairing codes. */
    private final EchoGuard echo = new EchoGuard();
    private final List<Listener> listeners = new ArrayList<>();
    private final List<String> diagLogs = new ArrayList<>();

    private volatile PinboardStore store;
    private volatile PinSyncAgent pinAgent;
    private final Runnable saveTask = () -> io.execute(() -> {
        PinboardStore st = store;
        if (st != null) {
            st.save();
            pinIo.execute(() -> pinSyncImport(st));          // §18.8.4: local pin edits queue the debounced delta push
        }
    });
    private Context appCtx;
    private volatile ImageCache imageCache;
    private long lastCacheSweep = -1;
    private volatile LastOtp lastOtp = null;
    private volatile V3Sync sync;
    private volatile int pinQuarantineCount;
    private volatile String pinQuarantinePeer = "";
    private volatile int pinLimitPending;
    private volatile boolean running;
    private long lastNoticeSeq;

    /** An image refused by the §4.7 pre-check, kept in RAM only until the user picks 压缩 / 仅 Wi-Fi / 忽略. */
    private volatile byte[] oversizeBytes;
    private volatile String oversizeMime, oversizeTarget;

    private SyncEngine() {}

    // ------------------------------------------------------------------ init / v3 host

    /**
     * Idempotent: remembers the application context, migrates v2 state (§15.3), loads the sealed v3 group and the
     * split encrypted store ({@code files/pinboard2.pcv} vault + {@code files/history.pcv} history; the legacy
     * combined {@code polaclip_board.json} is migrated once and left untouched).
     */
    public synchronized void init(Context ctx) {
        if (appCtx == null) appCtx = ctx.getApplicationContext();
        SyncPrefs.migrateNotSecretOverrides(appCtx);
        if (store == null) {
            File dir = appCtx.getFilesDir();
            File historyFile = new File(dir, "history.pcv");
            File vaultFile = new File(dir, "pinboard2.pcv");
            File legacyFile = new File(dir, "polaclip_board.json");
            // Ciphertext on disk + missing Keystore alias must LOCK, never silently re-key (getOrCreate would
            // mint a fresh key whose first save overwrites the still-good vault).
            boolean sealedOnDisk = isSealedFile(historyFile) || isSealedFile(vaultFile) || isSealedFile(legacyFile);
            imageCache(appCtx);
            store = new PinboardStore(historyFile, vaultFile, legacyFile,
                    KeystoreKeys.boxGuarded(KeystoreKeys.ALIAS_STORE, sealedOnDisk));
            store.setImageCacheClearer(() -> clearImageCache(appCtx),
                    () -> CacheHealthManager.clearAllTemporaryCaches(Collections.singletonList(imageCache(appCtx).dir())));
            if (store.isLocked()) logDiag("pinboard locked: " + store.getLockReason());
            if (store.applyRetention(SyncPrefs.getRetentionPolicy(appCtx), appVersionName(appCtx))) {
                logDiag("retention policy wiped local store");
                store.save();
            } else if (store.isDirty()) {
                store.save();   // legacy split / id migration pending
            }
        }
        if (sync == null) {
            if (SyncPrefs.migrateLegacy(appCtx)) logDiag("v2 pairing found -> wiped (upgrade to v3)");
            sync = new V3Sync(new Host(), "android", SyncPrefs.getDeviceName(appCtx), SyncPrefs.loadGroup(appCtx));
        }
        if (pinAgent == null) {
            // §18 PinSync: the shadow + quarantine live in files/pinsync.pcv, sealed like the vault.
            final File pinFile = new File(appCtx.getFilesDir(), "pinsync.pcv");
            final SecretBox box = KeystoreKeys.boxGuarded(KeystoreKeys.ALIAS_STORE, pinFile.isFile());
            pinAgent = new PinSyncAgent(
                    (body, target) -> {
                        V3Sync s = sync;
                        V3Sync.Group g = s == null ? null : s.group();
                        if (g == null || !pinAgent.hasIdentity(g.deviceId) || !pinAgent.matchesEpoch(g.epoch))
                            return new V3Sync.SendResult(V3Sync.Outcome.FAILED, null, null);
                        return s.sendControl(g, "pin", body, target);
                    },
                    new PinSyncAgent.Persister() {
                        @Override public byte[] load() {
                            try {
                                if (!pinFile.isFile()) return null;
                                byte[] raw = java.nio.file.Files.readAllBytes(pinFile.toPath());
                                return SecretBox.isSealed(raw) ? box.open(raw) : raw;
                            } catch (Exception e) { return null; }
                        }
                        @Override public void save(byte[] blob) {
                            java.nio.file.Path temp = null;
                            try {
                                temp = java.nio.file.Files.createTempFile(pinFile.toPath().getParent(), "pinsync-", ".tmp");
                                java.nio.file.Files.write(temp, box.seal(blob));
                                java.nio.file.Files.move(temp, pinFile.toPath(),
                                        java.nio.file.StandardCopyOption.ATOMIC_MOVE,
                                        java.nio.file.StandardCopyOption.REPLACE_EXISTING);
                            } catch (Exception e) {
                                logDiag("could not persist pinsync metadata");
                            } finally {
                                if (temp != null) {
                                    try { java.nio.file.Files.deleteIfExists(temp); } catch (Exception ignored) {}
                                }
                            }
                        }
                    },
                    (delayMs, r) -> main.postDelayed(() -> pinIo.execute(r), delayMs),
                    new PinSyncAgent.Sink() {
                        @Override public void applyState(Map<String, Object> shadow) {
                            PinboardStore st = store;
                            if (st != null && !st.isLocked() && currentGroup() != null) {
                                st.applyPinSyncState(shadow);
                                st.save();
                            }
                            notifyListeners();
                        }
                        @Override public void onQuarantine(int count, String deviceName) {
                            pinQuarantineCount = count;
                            pinQuarantinePeer = deviceName;
                            notifyListeners();
                        }
                        @Override public void onLimitExceeded(int count) {
                            pinLimitPending += count;
                            notifyListeners();
                        }
                        @Override public void log(String m) { logDiag(m); }
                    }, () -> SyncPrefs.isOutboundSyncEnabled(appCtx) && currentGroup() != null && !store.isLocked(),
                    () -> SyncPrefs.isPinSyncSecrets(appCtx), () -> !store.isLocked());
            pinIo.execute(() -> pinSyncImport(store));
        } else if (currentGroup() != null && !store.isLocked() && !pinAgent.isRestored()) {
            pinIo.execute(() -> pinSyncImport(store));
        }
    }

    void onPinboardUnlocked() {
        pinIo.execute(() -> pinSyncImport(store));
    }

    private Set<String> onlinePinPeers(V3Sync sync) {
        Set<String> present = new HashSet<>();
        for (V3Sync.Device device : sync.onlineDevices()) present.add(device.id);
        return present;
    }

    private void updatePinPeers(PinSyncAgent agent, V3Sync.Group group, Set<String> present,
                                boolean connected, long now) {
        Set<String> active = new HashSet<>();
        for (V3Crypto.RosterEntry entry : group.roster) if (!entry.deviceId.equals(group.deviceId)) active.add(entry.deviceId);
        agent.updatePeers(group.epoch, active, present, connected, now);
    }

    /** Diff the pinboard into the PinSync shadow (queues the debounced delta push, §18.8.4). */
    private void pinSyncImport(PinboardStore st) {
        PinSyncAgent a = pinAgent;
        V3Sync s = sync;
        V3Sync.Group g = s == null ? null : s.group();
        if (a == null || g == null || st.isLocked()) return;
        long now = System.currentTimeMillis();
        a.setSelf(g.deviceId, s.deviceName);
        updatePinPeers(a, g, onlinePinPeers(s), s.connected, now);
        a.restore(st.pinSyncRecords());
        a.setK(SyncPrefs.isPinSyncSecrets(appCtx), now);
        a.importLocal(st.pinSyncRecords(), now);
    }

    private static boolean isSealedFile(File f) {
        try {
            if (!f.isFile()) return false;
            byte[] head = new byte[SecretBox.MAGIC.length];
            java.io.FileInputStream in = new java.io.FileInputStream(f);
            int n = in.read(head);
            in.close();
            return n == head.length && SecretBox.isSealed(head);
        } catch (Exception e) {
            return false;
        }
    }

    private static String appVersionName(Context c) {
        try {
            android.content.pm.PackageInfo pi = c.getPackageManager().getPackageInfo(c.getPackageName(), 0);
            return pi.versionName != null ? pi.versionName : "dev";
        } catch (Exception e) {
            return "dev";
        }
    }

    private V3Sync sync() {
        V3Sync s = sync;
        if (s == null) throw new IllegalStateException("SyncEngine.init(ctx) not called");
        return s;
    }

    public V3Sync.Group currentGroup() {
        V3Sync s = sync;
        return s == null ? null : s.group();
    }

    private final class Host implements V3Sync.Host {
        @Override public boolean persist(V3Sync.Group g) {
            Context c = appCtx;
            if (c == null) return true;
            boolean ok = SyncPrefs.saveGroup(c, g);
            if (!ok) {
                logDiag("Keystore seal failed: credentials not persisted");
                V3Sync s = sync;
                if (s != null) {
                    s.notice = "安全存储失败，未能保存同步凭据";
                    s.noticeSeq++;
                }
            }
            return ok;
        }

        @Override public void onText(String text, V3Sync.Sender s) {
            long now = System.currentTimeMillis();
            String hash = computeHash("text", text.getBytes(StandardCharsets.UTF_8));
            if (!echo.acceptInbound(hash, now)) return;
            ClipItem item = new ClipItem("text", text, s.name, s.id, s.platform == null ? "" : s.platform, hash, now, 0, 0);
            if (!addRemoteLive(item, now)) return;
            Context c = appCtx;
            if (c != null && SyncPrefs.isRemoteOverwrite(c)) writeClipboardRemoteText(text);
        }

        @Override public void onImage(byte[] raw, String mime, V3Sync.Sender s) {
            long now = System.currentTimeMillis();
            String hash = computeHash("image", raw);
            if (!echo.acceptInbound(hash, now)) return;
            Context c = appCtx;
            ClipItem item = new ClipItem("image", ClipItem.imagePlaceholder(raw.length), s.name, s.id,
                    s.platform == null ? "" : s.platform, hash, now, 0, raw.length);
            if (!recordReceivedImage(c, item, mime, raw)) return;
            if (c != null && SyncPrefs.isRemoteOverwrite(c)) fetchImage(c, item, uri -> { if (uri != null) writeClipboardImage(c, uri); });
        }

        @Override public void onEphemeral(String text, boolean otp, int ttlSeconds, V3Sync.Sender s) {
            String code = text.trim();
            if (code.isEmpty()) return;
            if (otp) lastOtp = new LastOtp(code, s.name, System.currentTimeMillis(), false, true);
            Context c = appCtx;
            if (c != null && SyncPrefs.isRemoteOverwrite(c)) writeEphemeral(code, ttlSeconds);
            notifyListeners();
        }

        @Override public void onControl(String kind, byte[] raw, boolean directed, V3Sync.Sender s, String instanceId) {
            if (!"pin".equals(kind)) return;
            PinSyncAgent a = pinAgent;
            if (a == null) return;
            pinIo.execute(() -> {
                V3Sync engine = sync;
                V3Sync.Group current = engine == null ? null : engine.group();
                if (current == null || !current.roomId.equals(s.roomId) || current.epoch != s.epoch
                        || !current.inRoster(s.id) || store.isLocked()) return;
                if (!a.isRestored() || !a.hasIdentity(current.deviceId)) pinSyncImport(store);
                long now = System.currentTimeMillis();
                updatePinPeers(a, current, onlinePinPeers(engine), engine.connected, now);
                a.onMessage(raw, s.id, s.name, instanceId, directed, now);
            });
        }

        @Override public void onReady() {
            PinSyncAgent a = pinAgent;
            if (a != null) pinIo.execute(a::connected);                     // §18.8.4 T1
        }

        @Override public void onChanged() {
            V3Sync s = sync;
            if (s != null && s.noticeSeq != lastNoticeSeq) {
                lastNoticeSeq = s.noticeSeq;
                final String m = s.notice;
                final Context c = appCtx;
                if (c != null && m != null) main.post(() -> Toast.makeText(c, m, Toast.LENGTH_LONG).show());
            }
            PinSyncAgent a = pinAgent;
            V3Sync.Group g = s == null ? null : s.group();
            if (a != null && g != null) {
                Set<String> present = onlinePinPeers(s);
                boolean connected = s.connected;
                pinIo.execute(() -> {
                    V3Sync.Group current = currentGroup();
                    if (current == null || !current.deviceId.equals(g.deviceId) || store.isLocked()) return;
                    if (!a.isRestored() || !a.hasIdentity(current.deviceId)) pinSyncImport(store);
                    else updatePinPeers(a, current, present, connected, System.currentTimeMillis());
                });
            }
            notifyListeners();
        }

        @Override public void onWiped(String message) {
            Context c = appCtx;
            if (c == null) return;
            PinSyncAgent a = pinAgent;
            clearImageCache(c);
            boolean eraseSecretPins = V3Sync.KICKED_NOTICE.equals(message) && SyncPrefs.isPinSyncSecrets(c);
            SyncPrefs.setPinSyncSecrets(c, false);
            pinQuarantineCount = 0;
            pinQuarantinePeer = "";
            pinLimitPending = 0;
            if (a != null) pinIo.execute(() -> {
                a.onLeft();
                if (eraseSecretPins && store != null) {
                    store.clearSecretPins();
                }
            });
            SyncPrefs.setEnabled(c, false);
            if (message != null) SyncPrefs.setRevokedNote(c, message);
            SyncPrefs.setTarget(c, "", "");
            running = false;
            main.post(() -> ClipSyncService.startOrStop(c));
        }

        @Override public void log(String message) { logDiag(message); }
    }

    // ------------------------------------------------------------------ state for the UI

    public LastOtp getLastOtp() { return lastOtp; }

    public void clearLastOtp() {
        lastOtp = null;
        notifyListeners();
    }

    /** Records an extracted OTP in RAM for the top banner and optionally pushes it as a v3 ephemeral OTP. */
    public void recordDetectedOtp(Context ctx, String code, String source, boolean pushToRemote) {
        if (code == null || code.isEmpty()) return;
        Context c = ctx.getApplicationContext();
        init(c);
        boolean push = pushToRemote && SyncPrefs.isEnabled(c) && SyncPrefs.isPaired(c);
        lastOtp = new LastOtp(code, source, System.currentTimeMillis(), push, false);
        notifyListeners();
        if (push) pushOtp(c, code);
    }

    private void logDiag(String msg) {
        String ts = new java.text.SimpleDateFormat("HH:mm:ss", java.util.Locale.US).format(new java.util.Date());
        synchronized (diagLogs) {
            diagLogs.add("[" + ts + "] " + msg);
            if (diagLogs.size() > 40) diagLogs.remove(0);
        }
    }

    /** Never contains keys, secrets, clip content or full ids. */
    public String getDiagnosticReport(Context ctx) {
        init(ctx);
        StringBuilder sb = new StringBuilder();
        sb.append("PolaClip Android (io.github.ctrixin.polaclip) · Protocol v3\n");
        V3Sync.Group g = currentGroup();
        sb.append("device=").append(SyncPrefs.getDeviceName(ctx)).append(" id=")
                .append(g == null ? "-" : g.deviceId.substring(0, 8) + "…").append("\n");
        sb.append("enabled=").append(SyncPrefs.isEnabled(ctx)).append(" sealed=").append(SyncPrefs.isGroupSealed(ctx))
                .append(" syncSecrets=").append(SyncPrefs.isSyncSecrets(ctx)).append("\n");
        PinboardStore st = store;
        if (st != null) sb.append("pinboard locked=").append(st.isLocked()).append("\n");
        for (String line : sync().diagnostics()) sb.append(line).append("\n");
        sb.append("--- recent logs ---\n");
        synchronized (diagLogs) { for (String line : diagLogs) sb.append(line).append("\n"); }
        return sb.toString();
    }

    public String getLastRoute() { V3Sync s = sync; return s == null ? "" : s.lastRoute; }

    /** 「⚡ 局域网直连」 / 「☁️ E2EE 加密中继」 / 「跨网络暂不可用」. */
    public String getRouteLabel(Context ctx) {
        V3Sync s = sync;
        if (s == null) return "";
        if (s.crossNetworkUnavailable) return V3Sync.CROSS_NETWORK_UNAVAILABLE + (V3Sync.ROUTE_LAN_DIRECT.equals(s.lastRoute) ? " · " + V3Sync.LABEL_LAN_DIRECT : "");
        String l = V3Sync.routeLabel(s.lastRoute);
        return l.isEmpty() ? V3Sync.LABEL_LAN_DIRECT + "优先 · " + V3Sync.LABEL_RELAY + "兜底" : l;
    }

    /** Online devices other than this phone that advertise a LAN endpoint (「N 台可达」). */
    public int lanPeerCount(Context ctx) {
        int n = 0;
        for (DeviceInfo d : getRemoteDevices(ctx)) if (!d.lanUrl.isEmpty()) n++;
        return n;
    }

    /**
     * Split transport-route label for Settings: line 0 = 发送 (LAN direct for reachable peers, relay for the
     * rest), line 1 = 接收 (always the E2EE relay — the phone opens no listening port).
     */
    public String[] getRouteLines(Context ctx) {
        V3Sync s = sync;
        return V3Sync.routeLines(lanPeerCount(ctx), s != null && s.connected);
    }

    public boolean isCrossNetworkUnavailable() { V3Sync s = sync; return s != null && s.crossNetworkUnavailable; }

    public void reconnectNow(Context ctx) {
        init(ctx);
        if (!SyncPrefs.isEnabled(ctx)) return;
        logDiag("network change -> reconnect");
        sync().networkChanged();
        start(ctx);
    }

    public void addListener(Listener l) { synchronized (listeners) { if (!listeners.contains(l)) listeners.add(l); } }

    public void removeListener(Listener l) { synchronized (listeners) { listeners.remove(l); } }

    private void notifyListeners() {
        main.post(() -> {
            List<Listener> copy;
            synchronized (listeners) { copy = new ArrayList<>(listeners); }
            for (Listener l : copy) l.onStateChanged();
        });
    }

    public String getStatus() {
        Context c = appCtx;
        if (c != null && !SyncPrefs.isEnabled(c)) {
            String note = SyncPrefs.getRevokedNote(c);
            if (!note.isEmpty()) return note;
            return SyncPrefs.isPaired(c) ? "未开启" : "未配对";
        }
        V3Sync s = sync;
        if (s == null) return "未开启";
        if (s.connected) return s.state + " · " + Math.max(1, s.onlineDevices().size()) + " 台在线";
        return s.state;
    }

    public boolean isConnected() { V3Sync s = sync; return s != null && s.connected; }

    public boolean isOwner() { V3Sync s = sync; return s != null && s.isOwner(); }

    /** Online roster devices (names from the owner-signed roster only, S4). */
    public List<DeviceInfo> getOnlineDevices() {
        List<DeviceInfo> out = new ArrayList<>();
        V3Sync s = sync;
        if (s == null) return out;
        for (V3Sync.Device d : s.onlineDevices()) out.add(new DeviceInfo(d.id, d.name, d.platform, d.lanUrl, d.role,
                false, pinAgent != null && pinAgent.incompatiblePeer(d.id)));
        return out;
    }

    public List<DeviceInfo> getSettingsDevices() {
        List<DeviceInfo> devices = getOnlineDevices();
        V3Sync s = sync;
        V3Sync.Group g = s == null ? null : s.group();
        if (g == null || !g.isOwner()) return devices;
        java.util.Set<String> reported = s.relayReportedLeft();
        devices.removeIf(d -> reported.contains(d.id));
        for (V3Crypto.RosterEntry entry : g.roster) {
            if (reported.contains(entry.deviceId)) {
                devices.add(new DeviceInfo(entry.deviceId, entry.name, entry.platform, "", entry.role, true,
                        pinAgent != null && pinAgent.incompatiblePeer(entry.deviceId)));
            }
        }
        return devices;
    }

    public PinboardStore store() {
        PinboardStore s = store;
        if (s == null) throw new IllegalStateException("SyncEngine.init(ctx) not called");
        return s;
    }

    public boolean isSelf(Context ctx, DeviceInfo d) {
        V3Sync.Group g = currentGroup();
        return g != null && d.id.equals(g.deviceId);
    }

    /** Online devices other than this phone. */
    public List<DeviceInfo> getRemoteDevices(Context ctx) {
        List<DeviceInfo> out = new ArrayList<>();
        for (DeviceInfo d : getOnlineDevices()) if (!isSelf(ctx, d)) out.add(d);
        return out;
    }

    public List<ClipItem> getHistory() {
        PinboardStore s = store;
        return s == null ? new ArrayList<ClipItem>() : s.history();
    }

    public void scheduleSave() {
        main.removeCallbacks(saveTask);
        main.postDelayed(saveTask, 700);
    }

    public void flushStore() {
        main.removeCallbacks(saveTask);
        PinboardStore st = store;
        if (st != null && st.isDirty()) st.save();
        if (st != null) pinIo.execute(() -> pinSyncImport(st));   // capture the final pin diff before pause
    }

    public static String hashOf(String kind, byte[] raw) { return computeHash(kind, raw); }

    // ------------------------------------------------------------------ lifecycle

    public synchronized void start(Context ctx) {
        init(ctx);
        V3Sync s = sync();
        s.deviceName = SyncPrefs.getDeviceName(appCtx);
        if (!SyncPrefs.isEnabled(appCtx) || s.group() == null) {
            s.stop();
            running = false;
            notifyListeners();
            return;
        }
        running = true;
        s.start();
        notifyListeners();
    }

    public synchronized void stop() {
        running = false;
        V3Sync s = sync;
        if (s != null) s.stop();
        notifyListeners();
    }

    /** History arrives through the signed SSE {@code since} catch-up (§10.4); kept for API compatibility. */
    public void refreshHistory(Context ctx, boolean force) {
        init(ctx);
        if (force && SyncPrefs.isEnabled(ctx)) reconnectNow(ctx);
    }

    // ------------------------------------------------------------------ outbound

    public void pushText(Context ctx, String text) {
        Context c0 = ctx.getApplicationContext();
        pushText(ctx, text, SyncPrefs.getTargetId(c0), SyncPrefs.getTargetName(c0));
    }

    public void pushText(Context ctx, String text, String targetId, String targetName) {
        pushText(ctx, text, targetId, targetName, false);
    }

    /**
     * {@code force}: an explicit user action (send-to-device button) skips the echo guard that otherwise swallows a
     * text this phone just copied / received. @return false when nothing was sent (empty, sync off, echo, secret).
     */
    public boolean pushText(Context ctx, String text, String targetId, String targetName, boolean force) {
        if (text == null || text.trim().isEmpty()) return false;
        Context c = ctx.getApplicationContext();
        init(c);
        byte[] raw = text.getBytes(StandardCharsets.UTF_8);
        String hash = computeHash("text", raw);
        long now = System.currentTimeMillis();
        if (echo.isSkipped(hash, now)) return false;           // a pairing link PolaClip itself copied
        if (isSecretBlocked(c, text)) {
            // Secrets never leave this phone unless 「同步密钥」 is on: keep it (masked, memory-only) in local history.
            if (echo.shouldPush(hash, now, force)) {
                addHistory(new ClipItem("text", text, SyncPrefs.getDeviceName(c), SyncPrefs.getDeviceId(c), "android", hash, now, 0, 0));
                logDiag("secret kept local (sync secrets off)");
            }
            return false;
        }
        TempSessionManager temp = TempSessionManager.get();
        if (temp.isActive() && temp.isAutoBidirectional()) temp.sendText(c, text, false);
        if (!SyncPrefs.isEnabled(c) || currentGroup() == null) return false;
        if (!force && !SyncPrefs.isOutboundSyncEnabled(c)) return false;
        if (!echo.shouldPush(hash, now, force)) return false;
        final String target = targetId == null || targetId.isEmpty() ? null : targetId;
        io.execute(() -> {
            V3Sync.SendResult r = sync().send("text", null, raw, target, 0, false);
            logDiag("push text -> " + r);
            if (r.sent()) recordOwnPush(c, "text", text, null, null);
        });
        return true;
    }

    /** True when {@code text} looks like a password / key and the user has not opted into syncing secrets.
     *  Pure HTTP/HTTPS links are exempt to match macOS {@code ClipStore.classify} (never silently drop URLs). */
    public static boolean isSecretBlocked(Context ctx, String text) {
        if (ClipFormat.isLink(text)) return false;
        return SecretDetector.looksSecret(text) && !SyncPrefs.isSyncSecrets(ctx.getApplicationContext());
    }

    /** Effective secret check respecting both the global mask toggle and the user's explicit 「这不是密码」 override. */
    public static boolean isEffectiveSecret(Context ctx, ClipItem it) {
        return it != null && it.isSecret() && SyncPrefs.isMaskSecrets(ctx) && !SyncPrefs.isUnhiddenSecret(ctx, it.text);
    }

    /**
     * OTP: {@code meta_kind="text"}, {@code ephemeral=true}, {@code ttl_seconds=60}, inner {@code kind="otp"}. Never
     * written to local history, never queued, never logged.
     */
    public void pushOtp(Context ctx, String code) {
        if (code == null || code.isEmpty()) return;
        Context c = ctx.getApplicationContext();
        init(c);
        if (!SyncPrefs.isEnabled(c) || !SyncPrefs.isOutboundSyncEnabled(c) || !SyncPrefs.isOtpPushEnabled(c) || currentGroup() == null) return;
        String tid = SyncPrefs.getTargetId(c);
        final String target = tid.isEmpty() ? null : tid;
        final byte[] raw = code.getBytes(StandardCharsets.UTF_8);
        io.execute(() -> logDiag("push otp -> " + sync().send("otp", null, raw, target, 60, false).outcome));
    }

    public void pushImage(Context ctx, byte[] bytes, String mime) {
        Context c = ctx.getApplicationContext();
        pushImage(ctx, bytes, mime, SyncPrefs.getTargetId(c), SyncPrefs.getTargetName(c), false);
    }

    public boolean pushImage(Context ctx, byte[] bytes, String mime, String tid, String tname, boolean force) {
        if (bytes == null || bytes.length == 0) return false;
        Context c = ctx.getApplicationContext();
        init(c);
        TempSessionManager temp = TempSessionManager.get();
        if (temp.isActive() && temp.isAutoBidirectional()) temp.sendImage(c, bytes, mime, false);
        if (!SyncPrefs.isEnabled(c) || currentGroup() == null) return false;
        if (!force && !SyncPrefs.isOutboundSyncEnabled(c)) return false;
        String hash = computeHash("image", bytes);
        if (!echo.shouldPush(hash, System.currentTimeMillis(), force)) return false;
        final String m = normalizeMime(mime);
        final String target = tid == null || tid.isEmpty() ? null : tid;
        io.execute(() -> sendImage(c, bytes, m, target, false));
        return true;
    }

    static String normalizeMime(String mime) {
        String m = mime == null ? "" : mime.toLowerCase(java.util.Locale.ROOT).trim();
        if (m.equals("image/jpg")) m = "image/jpeg";
        return V3Crypto.IMAGE_MIMES.contains(m) ? m : "image/png";
    }

    private void sendImage(Context c, byte[] bytes, String mime, String target, boolean lanOnly) {
        V3Sync.SendResult r = sync().send("image", mime, bytes, target, 0, lanOnly);
        logDiag("push image -> " + r);
        if (r.sent()) {
            recordOwnPush(c, "image", null, bytes, mime);
        } else if (r.outcome == V3Sync.Outcome.TOO_LARGE) {
            // §4.7 / §11.1: non-blocking prompt with [压缩后发送] [仅发送给同一 Wi-Fi 的设备] [忽略]; nothing is retried.
            oversizeBytes = bytes;
            oversizeMime = mime;
            oversizeTarget = target;
            boolean lan = hasLanPeer(target);
            String msg = sync().lastActionMessage;
            main.post(() -> ClipSyncService.notifyOversize(c, msg == null ? "图片超过同步上限，未发送" : msg, true, lan));
        }
    }

    private boolean hasLanPeer(String target) {
        for (DeviceInfo d : getOnlineDevices()) {
            if (!d.lanUrl.isEmpty() && (target == null || d.id.equals(target)) && !isSelf(appCtx, d)) return true;
        }
        return false;
    }

    /** Oversize prompt actions: {@code compress} / {@code lan} / {@code ignore} (only on explicit user action). */
    public void resolveOversize(Context ctx, String op) {
        final byte[] b = oversizeBytes;
        final String mime = oversizeMime, target = oversizeTarget;
        oversizeBytes = null;
        if (b == null || "ignore".equals(op)) return;
        final Context c = ctx.getApplicationContext();
        io.execute(() -> {
            if ("lan".equals(op)) { sendImage(c, b, mime, target, true); return; }
            byte[] jpeg = compressToFit(b, sync().relayLimits == null ? V3Crypto.MAX_RAW_BYTES : sync().relayLimits.maxImage);
            if (jpeg == null) {
                main.post(() -> Toast.makeText(c, "压缩后仍超过上限，未发送", Toast.LENGTH_LONG).show());
                return;
            }
            sendImage(c, jpeg, "image/jpeg", target, false);   // a still-too-large result prompts again, no loop
        });
    }

    static byte[] compressToFit(byte[] img, long limit) {
        try {
            Bitmap bm = BitmapFactory.decodeByteArray(img, 0, img.length);
            if (bm == null) return null;
            int w = bm.getWidth(), h = bm.getHeight();
            for (int step = 0; step < 6; step++) {
                double scale = Math.pow(0.8, step);
                Bitmap s = step == 0 ? bm : Bitmap.createScaledBitmap(bm, Math.max(1, (int) (w * scale)), Math.max(1, (int) (h * scale)), true);
                ByteArrayOutputStream bos = new ByteArrayOutputStream();
                s.compress(Bitmap.CompressFormat.JPEG, 82, bos);
                if (bos.size() <= limit) return bos.toByteArray();
            }
        } catch (Throwable ignored) {}
        return null;
    }

    // ------------------------------------------------------------------ owner / member actions

    public void join(Context ctx, V3Pairing.Joiner j) {
        init(ctx);
        final Context c = ctx.getApplicationContext();
        sync().deviceName = SyncPrefs.getDeviceName(c);
        sync().join(j, (ok, msg) -> {
            if (ok) {
                SyncPrefs.setRevokedNote(c, "");
                SyncPrefs.setTarget(c, "", "");
                SyncPrefs.setEnabled(c, true);
                main.post(() -> ClipSyncService.startOrStop(c));
            }
            notifyListeners();
        });
    }

    public void cancelJoin() { V3Sync s = sync; if (s != null) s.cancelJoin(); }
    public String joinerSas() { V3Sync s = sync; return s == null ? null : s.joinerSas; }
    public String joinStatus() { V3Sync s = sync; return s == null ? null : s.joinStatus; }
    public boolean joinFailed() { V3Sync s = sync; return s != null && !s.joining && s.joinStatus != null; }
    public String lastActionMessage() { V3Sync s = sync; return s == null ? null : s.lastActionMessage; }

    /** Owner: create a single-owner relay group on {@code relay} (admin token only for {@code -rooms=token} relays). */
    public void createGroup(Context ctx, String relay, String adminToken, MessageCallback cb) {
        init(ctx);
        final Context c = ctx.getApplicationContext();
        sync().deviceName = SyncPrefs.getDeviceName(c);
        io.execute(() -> {
            V3Sync.CreateResult r = sync().createGroup(relay, adminToken);
            boolean ok = r == V3Sync.CreateResult.OK;
            if (ok) {
                SyncPrefs.setRevokedNote(c, "");
                SyncPrefs.setTarget(c, "", "");
                SyncPrefs.setEnabled(c, true);
                main.post(() -> ClipSyncService.startOrStop(c));
            }
            String msg = sync().lastActionMessage;
            main.post(() -> cb.onMessage(ok, msg == null ? r.toString() : msg));
        });
    }

    public void openPairingWindow(MessageCallback cb) {
        io.execute(() -> {
            boolean ok = sync().openPairingWindow();
            String msg = sync().pairingMessage;
            main.post(() -> cb.onMessage(ok, msg));
        });
    }

    public void enterSas(String input, MessageCallback cb) {
        io.execute(() -> {
            boolean ok = sync().enterSas(input);
            String msg = sync().pairingMessage;
            main.post(() -> cb.onMessage(ok, msg));
        });
    }

    public void closePairingWindow() { io.execute(() -> sync().closePairingWindow()); }

    public String pairingInviteUri() { V3Sync s = sync; return s == null ? "" : s.inviteUri; }

    public V3Pairing.Window pairingWindow() { V3Sync s = sync; return s == null ? null : s.pairingWindow(); }

    public String pairingMessage() { V3Sync s = sync; return s == null ? null : s.pairingMessage; }

    /** §7.3: non-null while a SAS-matched joiner waits for the owner's allow / deny. */
    public String pendingPairLabel() { V3Sync s = sync; return s == null ? null : s.pendingPairLabel(); }

    public void confirmPairSas(boolean allow, MessageCallback cb) {
        io.execute(() -> {
            boolean ok = sync().confirmPairSas(allow);
            String msg = sync().pairingMessage;
            main.post(() -> cb.onMessage(ok, msg));
        });
    }

    // ------------------------------------------------------------------ PinSync (§18) state for the UI

    public void onOutboundSyncChanged() {
        PinSyncAgent a = pinAgent;
        if (a != null) pinIo.execute(() -> a.onOutboundChanged(System.currentTimeMillis()));
    }

    /** 「同步密钥分组」opt-in (scope k): secret pins sync only to peers that also opted in (§18.2). */
    public boolean isPinSyncSecrets() {
        Context c = appCtx;
        return c != null && SyncPrefs.isPinSyncSecrets(c);
    }

    public void setPinSyncSecrets(Context ctx, boolean on) {
        SyncPrefs.setPinSyncSecrets(ctx, on);
        PinSyncAgent a = pinAgent;
        if (a != null) pinIo.execute(() -> a.setK(on, System.currentTimeMillis()));   // T3: re-announce
        notifyListeners();
    }

    /** §18.9 bulk-delete gate state for the confirmation banner: {count, peer} or null. */
    public Map<String, Object> pinQuarantine() {
        if (pinQuarantineCount <= 0) return null;
        Map<String, Object> m = new java.util.LinkedHashMap<>();
        m.put("count", (long) pinQuarantineCount);
        m.put("peer", pinQuarantinePeer);
        return m;
    }

    public int consumePinLimitNotice() {
        int n = pinLimitPending;
        pinLimitPending = 0;
        return n;
    }

    /** The user's [删除] / [保留] decision on the §18.9 gate. */
    public void resolvePinQuarantine(boolean delete) {
        pinQuarantineCount = 0;
        pinQuarantinePeer = "";
        PinSyncAgent a = pinAgent;
        if (a != null) pinIo.execute(() -> a.resolveQuarantine(delete, System.currentTimeMillis()));
        notifyListeners();
    }

    /** Owner kick = revoke + epoch rotation (§6.4). */
    public void kickDevice(Context ctx, DeviceInfo d, MessageCallback cb) {
        io.execute(() -> {
            boolean ok = sync().kick(d.id);
            String msg = sync().lastActionMessage;
            logDiag("kick -> " + ok);
            main.post(() -> cb.onMessage(ok, msg == null ? (ok ? "已断开 " + d.name : "断开失败") : msg));
        });
    }

    /** 「退出同步并清除配对」: member self-revokes on the relay; owner dissolves the group locally. History is kept. */
    public void leaveSync(Context ctx) {
        init(ctx);
        final Context c = ctx.getApplicationContext();
        io.execute(() -> {
            sync().leave();
            SyncPrefs.setRevokedNote(c, "");
            main.post(() -> ClipSyncService.startOrStop(c));
            notifyListeners();
        });
        logDiag("left sync group");
    }

    /** A new (or no) group must not inherit the old one's echo state. */
    public void resetForNewPairing() {
        echo.reset();
        logDiag("pairing changed -> cleared echo state");
    }

    // ------------------------------------------------------------------ history / images

    private void addHistory(ClipItem item) {
        PinboardStore st = store;
        if (st == null || item == null || item.isOtp()) return;
        st.addHistory(item);
        scheduleSave();
        notifyListeners();
    }

    private boolean addRemoteLive(ClipItem item, long time) {
        PinboardStore st = store;
        if (st == null || item == null || item.isOtp()) return false;
        if (!st.addRemoteLive(item, time)) return false;
        scheduleSave();
        notifyListeners();
        return true;
    }

    /** What this phone just sent: recorded in history (never one-time codes); an image keeps a local preview copy. */
    private void recordOwnPush(Context ctx, String kind, String text, byte[] img, String mime) {
        long now = System.currentTimeMillis();
        String dev = SyncPrefs.getDeviceName(ctx), devId = SyncPrefs.getDeviceId(ctx);
        if ("text".equals(kind)) {
            addHistory(new ClipItem("text", text, dev, devId, "android", computeHash("text", text.getBytes(StandardCharsets.UTF_8)), now, 0, 0));
        } else if ("image".equals(kind) && img != null) {
            String hash = computeHash("image", img);
            synchronized (store()) {
                try {
                    String k = hashKey(hash);
                    if (k != null) putCachedImage(ctx, "local-" + k + ext(mime), img);
                } catch (Exception ignored) {}
                addHistory(new ClipItem("image", ClipItem.imagePlaceholder(img.length), dev, devId, "android", hash, now, 0, img.length));
            }
        }
    }

    /** Saves a note typed by hand into the local recent list; {@code send} also pushes it. */
    public ClipItem addLocalNote(Context ctx, String text, boolean send) {
        if (text == null || text.trim().isEmpty()) return null;
        init(ctx);
        String body = text.trim();
        ClipItem it = new ClipItem("text", body, SyncPrefs.getDeviceName(ctx), SyncPrefs.getDeviceId(ctx), "android",
                computeHash("text", body.getBytes(StandardCharsets.UTF_8)), System.currentTimeMillis(), 0, 0);
        addHistory(it);
        if (send) pushText(ctx, body, SyncPrefs.getTargetId(ctx), SyncPrefs.getTargetName(ctx), true);
        return it;
    }

    private static String ext(String mime) {
        return mime != null && (mime.contains("jpeg") || mime.contains("jpg")) ? ".jpg" : ".png";
    }

    private boolean recordReceivedImage(Context ctx, ClipItem item, String mime, byte[] img) {
        PinboardStore st = store;
        if (st == null) return false;
        synchronized (st) {
            try {
                String key = hashKey(item.hash);
                if (ctx != null && key != null) putCachedImage(ctx, "img-" + key + ext(mime), img);
            } catch (Exception ignored) {}
            return addRemoteLive(item, item.timeMs);
        }
    }

    private void putCachedImage(Context ctx, String filename, byte[] img) throws java.io.IOException {
        ImageCache cache = imageCache(ctx);
        PinboardStore st = store();
        if (st.isLocked()) {
            // A locked vault cannot tell us which existing images belong to pins.
            cache.put(filename, img, null);
        } else {
            cache.put(filename, img, imagePaths(cache.dir(), st.pinnedImages()));
        }
    }

    private ImageCache imageCache(Context ctx) {
        ImageCache c = imageCache;
        if (c == null) {
            synchronized (this) {
                if (imageCache == null) {
                    imageCache = new ImageCache(new File(ctx.getApplicationContext().getFilesDir(),
                            CacheHealthManager.IMAGE_DIR), 24, CacheHealthManager.MAX_BYTES);
                }
                c = imageCache;
            }
        }
        return c;
    }

    public void clearImageCache(Context ctx) {
        ImageCache cache = imageCache(ctx);
        PinboardStore st = store();
        synchronized (st) {
            if (st.isLocked()) return;
            CacheHealthManager.clearAllTemporaryCaches(Collections.singletonList(cache.dir()),
                    imagePaths(cache.dir(), st.pinnedImages()));
        }
    }

    synchronized void scheduleCacheCleanup(Context context, boolean applyNewRetention) {
        long elapsed = SystemClock.elapsedRealtime();
        if (!applyNewRetention && lastCacheSweep >= 0 && elapsed - lastCacheSweep < CACHE_SWEEP_INTERVAL_MS) return;
        lastCacheSweep = elapsed;
        Context app = context.getApplicationContext();
        cacheIo.execute(() -> maintainTemporaryCache(app, false));
    }

    void clearTemporaryCaches(Context context, MessageCallback callback) {
        Context app = context.getApplicationContext();
        cacheIo.execute(() -> {
            boolean cleared = maintainTemporaryCache(app, true);
            main.post(() -> callback.onMessage(cleared, cleared ? "已清理临时缓存与未常驻的最近记录" : "部分缓存或最近记录暂时无法清理"));
        });
    }

    void readTemporaryCacheBytes(Context context, LongConsumer callback) {
        Context app = context.getApplicationContext();
        cacheIo.execute(() -> {
            long bytes = temporaryCacheBytes(app);
            main.post(() -> callback.accept(bytes));
        });
    }

    private long temporaryCacheBytes(Context context) {
        ImageCache cache = imageCache(context);
        PinboardStore st = store();
        AppUpdater updater = AppUpdater.get();
        synchronized (st) {
            synchronized (updater) {
                return CacheHealthManager.totalCacheBytes(managedCacheDirs(context, cache, st, true),
                        imagePaths(cache.dir(), st.pinnedImages()));
            }
        }
    }

    private boolean maintainTemporaryCache(Context context, boolean manual) {
        ImageCache cache = imageCache(context);
        PinboardStore st = store();
        AppUpdater updater = AppUpdater.get();
        int days = SyncPrefs.getCacheRetentionDays(context);
        int removed;
        boolean cleared = true;
        synchronized (st) {
            long now = System.currentTimeMillis();
            long cutoff = manual ? Long.MAX_VALUE : CacheHealthManager.retentionCutoff(days, now);
            removed = st.expireUnpinnedHistory(cutoff, now);
            Set<String> pinned = imagePaths(cache.dir(), st.pinnedImages());
            synchronized (updater) {
                boolean stagingInUse = updater.isStagingInUse();
                List<File> dirs = managedCacheDirs(context, cache, st, !stagingInUse);
                if (manual) {
                    boolean deleted = CacheHealthManager.clearAllTemporaryCaches(dirs, pinned);
                    cleared = deleted && !st.isLocked() && !stagingInUse;
                } else {
                    CacheHealthManager.runAutomaticCleanup(dirs, cache.dir(), imagePaths(cache.dir(), st.history()),
                            days, CacheHealthManager.MAX_BYTES, now, pinned);
                }
            }
            if (!manual && !st.isLocked()) removed += removeUncachedImages(context, st);
            if (!st.isLocked() && !st.saveHistoryOnly()) {
                logDiag("cache cleanup could not persist recent history");
                cleared = false;
            }
        }
        if (removed > 0) notifyListeners();
        return cleared;
    }

    private static List<File> managedCacheDirs(Context context, ImageCache cache, PinboardStore st, boolean includeApks) {
        List<File> dirs = new ArrayList<>(2);
        if (!st.isLocked()) dirs.add(cache.dir());
        if (includeApks) dirs.add(AppUpdater.stagingDir(context));
        return dirs;
    }

    private static Set<String> imagePaths(File dir, List<ClipItem> items) {
        Set<String> paths = new HashSet<>();
        for (ClipItem item : items) {
            if (!item.isImage()) continue;
            String key = hashKey(item.hash);
            if (key == null) continue;
            for (String prefix : new String[]{"local-", "img-"}) {
                paths.add(new File(dir, prefix + key + ".png").getAbsolutePath());
                paths.add(new File(dir, prefix + key + ".jpg").getAbsolutePath());
            }
        }
        return paths;
    }

    /** Removes uncached image placeholders so evicted/expired shells never clutter the feed. */
    public void pruneExpiredImages(Context ctx) {
        pruneUncachedImages(ctx);
    }

    /**
     * Prunes history image entries whose local cached file is no longer present (e.g. evicted by the 24-file / 30 MB
     * LRU cache). Returns the number of removed items so the UI can show a concise notice.
     */
    public int pruneUncachedImages(Context ctx) {
        PinboardStore st = store;
        if (st == null || ctx == null) return 0;
        int removed;
        synchronized (st) {
            removed = st.isLocked() ? 0 : removeUncachedImages(ctx, st);
        }
        if (removed > 0) {
            scheduleSave();
            notifyListeners();
        }
        return removed;
    }

    private int removeUncachedImages(Context ctx, PinboardStore st) {
        long cutoff = System.currentTimeMillis() - 10_000L;
        int removed = 0;
        for (ClipItem it : st.history()) {
            if (it.isImage() && it.timeMs < cutoff && st.groupsOf(it).isEmpty()
                    && cachedImageFile(ctx, it) == null && st.removeHistory(it)) removed++;
        }
        return removed;
    }

    public File cachedImageFile(Context ctx, ClipItem it) {
        try {
            ImageCache cache = imageCache(ctx);
            String k = hashKey(it.hash);
            if (k == null) return null;
            File f = cache.peek("local-" + k + ".png");
            if (f == null) f = cache.peek("local-" + k + ".jpg");
            if (f == null) f = cache.peek("img-" + k + ".png");
            if (f == null) f = cache.peek("img-" + k + ".jpg");
            return f;
        } catch (Exception e) {
            return null;
        }
    }

    /** v3 images arrive whole (E2EE, binary-framed) and are cached locally; there is no plaintext /raw download. */
    public void fetchImage(Context ctx, ClipItem it, ImageCallback cb) {
        final Context c = ctx.getApplicationContext();
        File local = cachedImageFile(c, it);
        android.net.Uri u = null;
        if (local != null) {
            try {
                u = FileProvider.uriFor(c, local);
            } catch (Exception e) {
                logDiag("FileProvider.uriFor failed: " + e.getMessage());
            }
        }
        final android.net.Uri uu = u;
        main.post(() -> cb.onImage(uu));
    }

    static String hashKey(String hash) {
        if (hash == null || hash.length() < 16) return null;
        String k = hash.substring(0, Math.min(32, hash.length())).toLowerCase(java.util.Locale.ROOT);
        for (int i = 0; i < k.length(); i++) {
            char ch = k.charAt(i);
            if (!((ch >= '0' && ch <= '9') || (ch >= 'a' && ch <= 'f'))) return null;
        }
        return k;
    }

    // ------------------------------------------------------------------ clipboard

    public void writeClipboardImage(Context ctx, android.net.Uri uri) {
        if (ctx == null || uri == null) return;
        final Context app = ctx.getApplicationContext();
        main.post(() -> {
            ClipData clip = ClipData.newUri(app.getContentResolver(), "PolaClip", uri);
            if (!setPrimaryClipSafe(app, clip)) writeViaOverlayFallback(app, clip);
        });
    }

    public void suppressEcho(String text) {
        if (text != null) echo.wroteClipboard(computeHash("text", text.getBytes(StandardCharsets.UTF_8)));
    }

    public void skipLocal(String text) {
        if (text == null) return;
        String h = computeHash("text", text.getBytes(StandardCharsets.UTF_8));
        echo.skip(h, System.currentTimeMillis());
        echo.wroteClipboard(h);
    }

    /**
     * Remote text -> phone clipboard. Strips Markdown automatically when {@link SyncPrefs#isAutoStripMarkdown} is on
     * (never touches secrets or bare URLs), and suppresses echo on both the raw and stripped hashes.
     */
    public void writeClipboardRemoteText(String text) {
        if (appCtx == null || text == null) return;
        suppressEcho(text);
        String out = text;
        if (SyncPrefs.isAutoStripMarkdown(appCtx) && !SecretDetector.looksSecret(text) && !ClipFormat.isLink(text)
                && MarkdownStripper.containsMarkdown(text)) {
            String cleaned = MarkdownStripper.strip(text);
            if (!cleaned.trim().isEmpty()) out = cleaned;
        }
        writeClipboardText(out);
    }

    public void writeClipboardText(String text) {
        if (appCtx == null || text == null) return;
        final Context app = appCtx;
        suppressEcho(text);
        final boolean sensitive = !ClipFormat.isLink(text) && SecretDetector.looksSecret(text);
        main.post(() -> {
            ClipData clip = ClipActions.plainClip(text, sensitive);
            if (!setPrimaryClipSafe(app, clip)) writeViaOverlayFallback(app, clip);
        });
    }

    /** Records a clip received from the in-memory temporary session. */
    public void receiveTempText(Context ctx, String text, String sender, String platform) {
        if (ctx == null || text == null || text.isEmpty()) return;
        Context c = ctx.getApplicationContext();
        long now = System.currentTimeMillis();
        String hash = computeHash("text", text.getBytes(StandardCharsets.UTF_8));
        if (!addRemoteLive(new ClipItem("text", text, sender, "temp-" + sender, platform, hash, now, 0, 0), now)) return;
        if (SyncPrefs.isRemoteOverwrite(c)) writeClipboardRemoteText(text);
    }

    /** Records an image received from the in-memory temporary session and keeps its local preview cache. */
    public void receiveTempImage(Context ctx, byte[] bytes, String sender, String platform, String mime) {
        if (ctx == null || bytes == null || bytes.length == 0) return;
        Context c = ctx.getApplicationContext();
        long now = System.currentTimeMillis();
        String hash = computeHash("image", bytes);
        ClipItem item = new ClipItem("image", ClipItem.imagePlaceholder(bytes.length), sender, "temp-" + sender,
                platform, hash, now, 0, bytes.length);
        if (!recordReceivedImage(c, item, mime, bytes)) return;
        if (SyncPrefs.isRemoteOverwrite(c)) fetchImage(c, item, uri -> { if (uri != null) writeClipboardImage(c, uri); });
    }

    /** OTP / ephemeral text: IS_SENSITIVE clip, cleared after {@code ttl_seconds} if it is still ours (§4.6-8). */
    private void writeEphemeral(String text, int ttlSeconds) {
        final Context app = appCtx;
        if (app == null) return;
        suppressEcho(text);
        main.post(() -> {
            ClipData clip = ClipActions.plainClip(text, true);
            if (!setPrimaryClipSafe(app, clip)) writeViaOverlayFallback(app, clip);
        });
        main.postDelayed(() -> {
            try {
                ClipboardManager cm = (ClipboardManager) app.getSystemService(Context.CLIPBOARD_SERVICE);
                if (cm == null) return;
                ClipData cur = cm.getPrimaryClip();
                if (cur == null || cur.getItemCount() == 0) return;     // unreadable in background: leave the user's clipboard
                CharSequence t = cur.getItemAt(0).getText();
                if (t == null || !text.equals(t.toString())) return;
                if (android.os.Build.VERSION.SDK_INT >= 28) cm.clearPrimaryClip();
                else cm.setPrimaryClip(ClipData.newPlainText("", ""));
                logDiag("ephemeral clip cleared after ttl");
            } catch (Exception ignored) {}
        }, Math.max(1, ttlSeconds) * 1000L);
    }

    private boolean setPrimaryClipSafe(Context app, ClipData clip) {
        try {
            ClipboardManager cm = (ClipboardManager) app.getSystemService(Context.CLIPBOARD_SERVICE);
            if (cm == null) return false;
            cm.setPrimaryClip(clip);
            logDiag("wrote clipboard ok");
            return true;
        } catch (Exception e) {
            logDiag("direct clipboard write err: " + e.getClass().getSimpleName());
            return false;
        }
    }

    /** Fallback for strict OEM ROMs that reject background setPrimaryClip without window focus. */
    private void writeViaOverlayFallback(Context app, ClipData clip) {
        if (android.os.Build.VERSION.SDK_INT >= android.os.Build.VERSION_CODES.M
                && !android.provider.Settings.canDrawOverlays(app)) return;
        android.view.WindowManager wm = (android.view.WindowManager) app.getSystemService(Context.WINDOW_SERVICE);
        if (wm == null) return;
        final android.view.View tiny = new android.view.View(app);
        tiny.setAlpha(0f);
        int type = android.os.Build.VERSION.SDK_INT >= android.os.Build.VERSION_CODES.O
                ? android.view.WindowManager.LayoutParams.TYPE_APPLICATION_OVERLAY
                : android.view.WindowManager.LayoutParams.TYPE_PHONE;
        android.view.WindowManager.LayoutParams lp = new android.view.WindowManager.LayoutParams(
                1, 1, type,
                android.view.WindowManager.LayoutParams.FLAG_NOT_TOUCH_MODAL
                        | android.view.WindowManager.LayoutParams.FLAG_WATCH_OUTSIDE_TOUCH
                        | android.view.WindowManager.LayoutParams.FLAG_ALT_FOCUSABLE_IM,
                android.graphics.PixelFormat.TRANSLUCENT);
        lp.gravity = android.view.Gravity.TOP | android.view.Gravity.START;
        try {
            wm.addView(tiny, lp);
        } catch (Exception e) {
            return;
        }
        tiny.postDelayed(() -> {
            try {
                setPrimaryClipSafe(app, clip);
            } finally {
                try { wm.removeViewImmediate(tiny); } catch (Exception ignored) {}
            }
        }, 55);
    }

    private static String computeHash(String kind, byte[] raw) {
        try {
            MessageDigest md = MessageDigest.getInstance("SHA-256");
            md.update((kind + "\0").getBytes(StandardCharsets.UTF_8));
            md.update(raw);
            byte[] sum = md.digest();
            StringBuilder sb = new StringBuilder(sum.length * 2);
            for (byte b : sum) sb.append(String.format("%02x", b));
            return sb.toString();
        } catch (Exception e) {
            return "";
        }
    }
}
