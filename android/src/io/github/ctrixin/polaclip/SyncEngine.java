package io.github.ctrixin.polaclip;

import android.content.ClipData;
import android.content.ClipboardManager;
import android.content.Context;
import android.os.Handler;
import android.os.Looper;
import android.util.Base64;
import org.json.JSONArray;
import org.json.JSONObject;
import java.io.BufferedReader;
import java.io.File;
import java.io.InputStreamReader;
import java.io.OutputStream;
import java.net.HttpURLConnection;
import java.net.URL;
import java.net.URLEncoder;
import java.nio.charset.StandardCharsets;
import java.security.MessageDigest;
import java.util.ArrayList;
import java.util.LinkedHashSet;
import java.util.List;
import java.util.Map;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicBoolean;
import java.util.concurrent.atomic.AtomicLong;

public final class SyncEngine {
    public static final String ROUTE_LAN_PREFERRED = "lan_preferred";
    public static final String ROUTE_LAN_DIRECT = "lan_direct";
    public static final String ROUTE_E2EE_RELAY = "e2ee_relay";

    public static final class DeviceInfo {
        public final String id;
        public final String name;
        public final String platform;
        public final String lanUrl;

        public DeviceInfo(String id, String name, String platform) {
            this(id, name, platform, "");
        }

        public DeviceInfo(String id, String name, String platform, String lanUrl) {
            this.id = id;
            this.name = name;
            this.platform = platform;
            this.lanUrl = lanUrl == null ? "" : lanUrl;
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

    public interface Listener {
        void onStateChanged();
    }

    /** Result of an on-demand image fetch, always delivered on the main thread. */
    public interface ImageCallback {
        void onImage(android.net.Uri contentUri); // null = failed / too large / hub unreachable
    }

    private static final int MAX_IMAGE_BYTES = 10 * 1024 * 1024;
    private static final int MAX_SEEN_NONCES = 256;

    private static final class PendingItem {
        final String kind;
        final String text;
        final byte[] imgBytes;
        final String mime;
        final String targetId;
        final String targetName;
        PendingItem(String kind, String text, byte[] imgBytes, String mime, String targetId, String targetName) {
            this.kind = kind;
            this.text = text;
            this.imgBytes = imgBytes;
            this.mime = mime;
            this.targetId = targetId;
            this.targetName = targetName;
        }
    }

    private static final SyncEngine INSTANCE = new SyncEngine();
    public static SyncEngine get() { return INSTANCE; }

    private final Handler main = new Handler(Looper.getMainLooper());
    private final ExecutorService io = Executors.newCachedThreadPool();
    /** Echo-only de-duplication (A -> B -> A is re-sent) + the never-sync skip list for copied pairing codes. */
    private final EchoGuard echo = new EchoGuard();
    private final LinkedHashSet<String> seenNonces = new LinkedHashSet<>();
    private final List<Listener> listeners = new ArrayList<>();
    private final List<DeviceInfo> onlineDevices = new ArrayList<>();
    private final List<PendingItem> pendingOutbound = new ArrayList<>();
    private final List<String> diagLogs = new ArrayList<>();

    private final AtomicLong generation = new AtomicLong(0);
    private volatile boolean running = false;
    private volatile String status = "未开启";
    private volatile boolean connected = false;
    private volatile String activeHub = "";
    private volatile String lastRoute = ROUTE_LAN_PREFERRED;
    private volatile long lastClipId = 0;
    private volatile long lastPullAt = 0;
    private volatile PinboardStore store;
    private final Runnable saveTask = () -> io.execute(() -> { PinboardStore st = store; if (st != null) st.save(); });
    private volatile HttpURLConnection currentConn = null;
    private volatile Thread sseThread = null;
    private Context appCtx;
    private volatile ImageCache imageCache;
    private volatile LastOtp lastOtp = null;

    public LastOtp getLastOtp() { return lastOtp; }

    public void clearLastOtp() {
        lastOtp = null;
        notifyListeners();
    }

    /** Records an extracted OTP in RAM for the top banner and optionally pushes it to paired desktops. */
    public void recordDetectedOtp(Context ctx, String code, String source, boolean pushToRemote) {
        if (code == null || code.isEmpty()) return;
        Context c = ctx.getApplicationContext();
        init(c);
        boolean push = pushToRemote && SyncPrefs.isEnabled(c);
        lastOtp = new LastOtp(code, source, System.currentTimeMillis(), push, false);
        notifyListeners();
        if (push) pushOtp(c, code);
    }

    private SyncEngine() {}

    private void logDiag(String msg) {
        String ts = new java.text.SimpleDateFormat("HH:mm:ss", java.util.Locale.US).format(new java.util.Date());
        synchronized (diagLogs) {
            diagLogs.add("[" + ts + "] " + msg);
            if (diagLogs.size() > 40) diagLogs.remove(0);
        }
    }

    public String getDiagnosticReport(Context ctx) {
        RelayCrypto.RoomConfig e2ee = SyncPrefs.getE2eeConfig(ctx);
        StringBuilder sb = new StringBuilder();
        sb.append("PolaClip Android (io.github.ctrixin.polaclip)\n");
        sb.append("device=").append(SyncPrefs.getDeviceName(ctx))
          .append(" id=").append(SyncPrefs.getDeviceId(ctx).substring(0, 8)).append("\n");
        sb.append("enabled=").append(SyncPrefs.isEnabled(ctx))
          .append(" connected=").append(connected)
          .append(" status=").append(status).append("\n");
        sb.append("e2ee=").append(e2ee != null)
          .append(" room=").append(e2ee == null ? "-" : e2ee.roomPrefix() + "…")
          .append(" route=").append(lastRoute)
          .append(" e2eeKeySealed=").append(SyncPrefs.isE2eeKeySealed(ctx)).append("\n");
        sb.append("activeHub=").append(activeHub.isEmpty() ? "-" : activeHub).append("\n");
        sb.append("candidates=").append(SyncPrefs.getHubUrl(ctx)).append("\n");
        sb.append("lastClipId=").append(lastClipId)
          .append(" hubInstance=").append(SyncPrefs.getHubInstance(ctx).isEmpty() ? "-" : "set").append("\n");
        sb.append("tokenSealed=").append(SyncPrefs.isTokenSealed(ctx))
          .append(" syncSecrets=").append(SyncPrefs.isSyncSecrets(ctx)).append("\n");
        sb.append("--- recent logs ---\n");
        synchronized (diagLogs) {
            for (String line : diagLogs) sb.append(line).append("\n");
        }
        return sb.toString();
    }

    public String getLastRoute() { return lastRoute; }

    public String getRouteLabel(Context ctx) {
        if (!SyncPrefs.isE2eeActive(ctx)) return "局域网 / 主机直连";
        if (ROUTE_LAN_DIRECT.equals(lastRoute)) return "局域网直连";
        if (ROUTE_E2EE_RELAY.equals(lastRoute)) return "E2EE 加密中继";
        return "局域网优先 · E2EE 中继兜底";
    }

    public void reconnectNow(Context ctx) {
        if (!SyncPrefs.isEnabled(ctx)) return;
        logDiag("network change -> reconnect");
        start(ctx);
    }

    public void addListener(Listener l) {
        synchronized (listeners) {
            if (!listeners.contains(l)) listeners.add(l);
        }
    }

    public void removeListener(Listener l) {
        synchronized (listeners) { listeners.remove(l); }
    }

    private void notifyListeners() {
        main.post(() -> {
            List<Listener> copy;
            synchronized (listeners) { copy = new ArrayList<>(listeners); }
            for (Listener l : copy) l.onStateChanged();
        });
    }

    public String getStatus() {
        if (!running && appCtx != null && !SyncPrefs.isEnabled(appCtx)) {
            String note = SyncPrefs.getRevokedNote(appCtx);
            if (!note.isEmpty()) return note;
        }
        return status;
    }

    public boolean isConnected() { return connected; }

    public List<DeviceInfo> getOnlineDevices() {
        synchronized (onlineDevices) { return new ArrayList<>(onlineDevices); }
    }

    /**
     * Idempotent: remembers the application context and loads the persisted pinboard / recent history
     * ({@code files/polaclip_board.json}, private app storage). Call from every entry point (activities, services).
     */
    public synchronized void init(Context ctx) {
        if (appCtx == null) appCtx = ctx.getApplicationContext();
        // Sealed with a non-exportable Android Keystore AES-GCM key; a legacy plaintext board is migrated on load.
        if (store == null) store = new PinboardStore(new File(appCtx.getFilesDir(), "polaclip_board.json"),
                KeystoreKeys.box(KeystoreKeys.ALIAS_STORE));
    }

    public PinboardStore store() {
        PinboardStore s = store;
        if (s == null) throw new IllegalStateException("SyncEngine.init(ctx) not called");
        return s;
    }

    public boolean isSelf(Context ctx, DeviceInfo d) {
        String selfId = SyncPrefs.getDeviceId(ctx);
        String selfName = SyncPrefs.getDeviceName(ctx);
        return !d.id.isEmpty() ? d.id.equalsIgnoreCase(selfId) : d.name.equalsIgnoreCase(selfName);
    }

    /** Online devices other than this phone. */
    public List<DeviceInfo> getRemoteDevices(Context ctx) {
        List<DeviceInfo> out = new ArrayList<>();
        for (DeviceInfo d : getOnlineDevices()) if (!isSelf(ctx, d)) out.add(d);
        return out;
    }

    /** Recent history, newest first (max 120, no one-time codes). */
    public List<ClipItem> getHistory() {
        PinboardStore s = store;
        return s == null ? new ArrayList<ClipItem>() : s.history();
    }

    /** Coalesced background save after any change to history / pins / groups. */
    public void scheduleSave() {
        main.removeCallbacks(saveTask);
        main.postDelayed(saveTask, 700);
    }

    /** Synchronous save for lifecycle points (activity pause, service stop). */
    public void flushStore() {
        main.removeCallbacks(saveTask);
        PinboardStore st = store;
        if (st != null && st.isDirty()) st.save();
    }

    public static String hashOf(String kind, byte[] raw) { return computeHash(kind, raw); }

    private boolean markNonceSeen(String nonce) {
        if (nonce == null || nonce.isEmpty()) return true;
        synchronized (seenNonces) {
            if (!seenNonces.add(nonce)) return false;
            while (seenNonces.size() > MAX_SEEN_NONCES) {
                java.util.Iterator<String> it = seenNonces.iterator();
                if (it.hasNext()) { it.next(); it.remove(); } else break;
            }
            return true;
        }
    }

    public synchronized void start(Context ctx) {
        init(ctx);
        stop();
        if (!SyncPrefs.isEnabled(appCtx)) {
            status = "未开启";
            connected = false;
            notifyListeners();
            return;
        }
        final RelayCrypto.RoomConfig e2ee = SyncPrefs.getE2eeConfig(appCtx);
        List<String> hubs;
        String tok;
        if (e2ee != null) {
            hubs = java.util.Collections.singletonList(e2ee.roomBaseUrl());
            tok = e2ee.roomAuth;
        } else {
            hubs = orderedHubs(appCtx);
            tok = SyncPrefs.getToken(appCtx);
        }
        if (hubs.isEmpty() || tok.isEmpty()) {
            status = "请扫码或粘贴邀请码";
            connected = false;
            notifyListeners();
            return;
        }
        final long myGen = generation.incrementAndGet();
        running = true;
        status = e2ee != null ? "正在连接 E2EE 房间…" : "连接中…";
        connected = false;
        notifyListeners();
        final String dev = SyncPrefs.getDeviceName(appCtx);
        final String devId = SyncPrefs.getDeviceId(appCtx);
        logDiag("start gen=" + myGen + " e2ee=" + (e2ee != null) + " hubs=" + hubs.size());
        Thread t = new Thread(() -> sseLoop(myGen, hubs, tok, dev, devId, e2ee), "PolaClipSSE-" + myGen);
        t.setDaemon(true);
        sseThread = t;
        t.start();
    }

    public synchronized void stop() {
        generation.incrementAndGet();
        running = false;
        connected = false;
        HttpURLConnection c = currentConn;
        currentConn = null;
        if (c != null) {
            io.execute(() -> { try { c.disconnect(); } catch (Exception ignored) {} });
        }
        // Wake a loop that is sleeping between reconnects so it sees the new generation and exits at once.
        Thread old = sseThread;
        sseThread = null;
        if (old != null && old != Thread.currentThread()) old.interrupt();
        synchronized (onlineDevices) { onlineDevices.clear(); }
        status = "未开启";
        notifyListeners();
    }

    public void pushText(Context ctx, String text) {
        Context c0 = ctx.getApplicationContext();
        pushText(ctx, text, SyncPrefs.getTargetId(c0), SyncPrefs.getTargetName(c0));
    }

    /** Targeted push: only the device matching targetId / targetName receives it (empty = everyone). */
    public void pushText(Context ctx, String text, String targetId, String targetName) {
        pushText(ctx, text, targetId, targetName, false);
    }

    /**
     * {@code force}: an explicit user action (send-to-device button) skips the echo guard that otherwise swallows a
     * text this phone just copied / received. @return false when nothing was sent (empty, too big, sync off, echo).
     */
    public boolean pushText(Context ctx, String text, String targetId, String targetName, boolean force) {
        if (text == null || text.trim().isEmpty()) return false;
        Context c = ctx.getApplicationContext();
        byte[] raw = text.getBytes(StandardCharsets.UTF_8);
        if (raw.length > MAX_IMAGE_BYTES) return false;
        String hash = computeHash("text", raw);
        long now = System.currentTimeMillis();
        if (echo.isSkipped(hash, now)) return false;           // a pairing code / PIN PolaClip itself copied
        if (isSecretBlocked(c, text)) {
            // Secrets never leave this phone unless 「同步密钥」 is on: keep it (masked, memory-only) in local history.
            if (echo.shouldPush(hash, now, force)) {
                init(c);
                addHistory(new ClipItem("text", text, SyncPrefs.getDeviceName(c), SyncPrefs.getDeviceId(c), "android",
                        hash, now, 0, 0));
                logDiag("secret kept local (sync secrets off)");
            }
            return false;
        }
        if (!SyncPrefs.isEnabled(c)) return false;
        if (!echo.shouldPush(hash, now, force)) return false;

        io.execute(() -> sendPayload(c, "text", text, null, null, targetId, targetName, 0, true));
        return true;
    }

    /** True when {@code text} looks like a password / key and the user has not opted into syncing secrets. */
    public static boolean isSecretBlocked(Context ctx, String text) {
        return SecretDetector.looksSecret(text) && !SyncPrefs.isSyncSecrets(ctx.getApplicationContext());
    }

    /**
     * P0 OTP push: kind="otp", ttl_seconds=60. The code is NEVER written to local history,
     * never queued for retry (it would outlive its TTL) and never logged.
     */
    public void pushOtp(Context ctx, String code) {
        if (code == null || code.isEmpty()) return;
        Context c = ctx.getApplicationContext();
        if (!SyncPrefs.isEnabled(c) || !SyncPrefs.isOtpPushEnabled(c)) return;
        String tid = SyncPrefs.getTargetId(c), tname = SyncPrefs.getTargetName(c);
        io.execute(() -> sendPayload(c, "otp", code, null, null, tid, tname, 60, false));
    }

    public void pushImage(Context ctx, byte[] bytes, String mime) {
        Context c = ctx.getApplicationContext();
        pushImage(ctx, bytes, mime, SyncPrefs.getTargetId(c), SyncPrefs.getTargetName(c), false);
    }

    public boolean pushImage(Context ctx, byte[] bytes, String mime, String tid, String tname, boolean force) {
        if (bytes == null || bytes.length == 0 || bytes.length > MAX_IMAGE_BYTES) return false;
        Context c = ctx.getApplicationContext();
        if (!SyncPrefs.isEnabled(c)) return false;
        String hash = computeHash("image", bytes);
        if (!echo.shouldPush(hash, System.currentTimeMillis(), force)) return false;
        String finalMime = (mime == null || mime.isEmpty()) ? "image/png" : mime;
        io.execute(() -> sendPayload(c, "image", null, bytes, finalMime, tid, tname, 0, true));
        return true;
    }

    private List<String> orderedHubs(Context ctx) {
        List<String> list = candidateHubs(SyncPrefs.getHubUrl(ctx));
        String last = SyncPrefs.getLastWorkingHub(ctx);
        if (!last.isEmpty()) {
            int idx = list.indexOf(last);
            if (idx > 0) {
                list.remove(idx);
                list.add(0, last);
            }
        }
        return list;
    }

    private void flushPendingOutbound(Context ctx) {
        List<PendingItem> batch;
        synchronized (pendingOutbound) {
            if (pendingOutbound.isEmpty()) return;
            batch = new ArrayList<>(pendingOutbound);
            pendingOutbound.clear();
        }
        logDiag("flushing " + batch.size() + " queued item(s)");
        for (PendingItem item : batch) {
            io.execute(() -> sendPayload(ctx, item.kind, item.text, item.imgBytes, item.mime, item.targetId, item.targetName, 0, false));
        }
    }

    private void sendPayload(Context ctx, String kind, String text, byte[] imgBytes, String mime,
                             String targetId, String targetName, int ttlSeconds, boolean enqueueOnFail) {
        init(ctx);
        RelayCrypto.RoomConfig e2ee = SyncPrefs.getE2eeConfig(ctx);
        if (e2ee != null) {
            sendE2eePayload(ctx, e2ee, kind, text, imgBytes, mime, targetId, targetName, ttlSeconds, enqueueOnFail);
            return;
        }
        List<String> targets = new ArrayList<>();
        if (!activeHub.isEmpty()) targets.add(activeHub);
        for (String h : orderedHubs(ctx)) {
            if (!targets.contains(h)) targets.add(h);
        }
        String tok = SyncPrefs.getToken(ctx);
        String dev = SyncPrefs.getDeviceName(ctx);
        String devId = SyncPrefs.getDeviceId(ctx);
        if (targets.isEmpty() || tok.isEmpty()) return;

        try {
            JSONObject obj = new JSONObject();
            obj.put("kind", kind);
            obj.put("device", dev);
            obj.put("device_id", devId);
            obj.put("platform", "android");
            if ("text".equals(kind) || "otp".equals(kind)) {
                obj.put("text", text);
            } else {
                obj.put("mime", mime);
                obj.put("data_base64", Base64.encodeToString(imgBytes, Base64.NO_WRAP));
            }
            if (targetId != null && !targetId.isEmpty()) obj.put("target_device_id", targetId);
            if (targetName != null && !targetName.isEmpty()) obj.put("target_device", targetName);
            if (ttlSeconds > 0) obj.put("ttl_seconds", ttlSeconds);
            if ("otp".equals(kind)) obj.put("ephemeral", true);
            byte[] body = obj.toString().getBytes(StandardCharsets.UTF_8);

            for (String base : targets) {
                int code = postClip(base, body, tok, dev, devId, ttlSeconds, "otp".equals(kind), 6000, 10000);
                if (code == 401) {
                    logDiag("push " + kind + " HTTP 401 -> stop");
                    handleRevoked(generation.get(), "unauthorized");
                    return;
                }
                if (code >= 200 && code < 300) {
                    activeHub = base;
                    SyncPrefs.setLastWorkingHub(ctx, base);
                    if (!"otp".equals(kind)) recordOwnPush(ctx, kind, text, imgBytes, mime, dev, devId);
                    return;
                }
                logDiag("push " + kind + " to " + base + " HTTP " + code);
            }
            enqueueOutboundIfNeeded(kind, text, imgBytes, mime, targetId, targetName, enqueueOnFail);
        } catch (Exception ignored) {}
    }

    /** E2EE outbound: encrypt once with AES-256-GCM, attempt 250ms LAN direct delivery, fallback to Sydney relay. */
    private void sendE2eePayload(Context ctx, RelayCrypto.RoomConfig cfg, String kind, String text, byte[] imgBytes,
                                 String mime, String targetId, String targetName, int ttlSeconds, boolean enqueueOnFail) {
        String dev = SyncPrefs.getDeviceName(ctx);
        String devId = SyncPrefs.getDeviceId(ctx);
        try {
            RelayCrypto.InnerPayload inner;
            if ("otp".equals(kind)) inner = RelayCrypto.InnerPayload.otp(text, ttlSeconds > 0 ? ttlSeconds : 60);
            else if ("image".equals(kind)) inner = RelayCrypto.InnerPayload.image(imgBytes, mime);
            else inner = RelayCrypto.InnerPayload.text(text);

            RelayCrypto.EnvelopeResult env = RelayCrypto.makeEnvelope(
                    inner, cfg.roomId, cfg.e2eeKey, dev, devId, targetId, targetName);
            markNonceSeen(env.nonce);

            // 1. Try 250ms LAN fast path in parallel if peers advertised usable lan_url
            List<RelayCrypto.PeerLan> peers = new ArrayList<>();
            for (DeviceInfo d : getRemoteDevices(ctx)) {
                peers.add(new RelayCrypto.PeerLan(d.id, d.name, d.lanUrl));
            }
            List<String> lanUrls = RelayCrypto.planLanUrls(targetId, targetName, peers, "");
            if (!lanUrls.isEmpty() && tryLanDirectAll(lanUrls, env.jsonBytes, cfg.roomAuth, dev, devId)) {
                lastRoute = ROUTE_LAN_DIRECT;
                logDiag("e2ee push " + kind + " via LAN direct (" + lanUrls.size() + " peer)");
                if (!"otp".equals(kind)) recordOwnPush(ctx, kind, text, imgBytes, mime, dev, devId);
                notifyListeners();
                return;
            }

            // 2. Fallback seamlessly to the blind E2EE relay
            String base = cfg.roomBaseUrl();
            int code = postClip(base, env.jsonBytes, cfg.roomAuth, dev, devId, ttlSeconds, "otp".equals(kind), 6000, 12000);
            if (code == 401) {
                logDiag("e2ee push " + kind + " HTTP 401 -> stop");
                handleRevoked(generation.get(), "unauthorized");
                return;
            }
            if (code >= 200 && code < 300) {
                activeHub = base;
                lastRoute = ROUTE_E2EE_RELAY;
                SyncPrefs.setLastWorkingHub(ctx, base);
                logDiag("e2ee push " + kind + " via relay");
                if (!"otp".equals(kind)) recordOwnPush(ctx, kind, text, imgBytes, mime, dev, devId);
                notifyListeners();
                return;
            }
            logDiag("e2ee push " + kind + " relay HTTP " + code);
            enqueueOutboundIfNeeded(kind, text, imgBytes, mime, targetId, targetName, enqueueOnFail);
        } catch (Exception e) {
            logDiag("e2ee push err: " + e.getClass().getSimpleName());
            enqueueOutboundIfNeeded(kind, text, imgBytes, mime, targetId, targetName, enqueueOnFail);
        }
    }

    private boolean tryLanDirectAll(List<String> urls, byte[] body, String auth, String dev, String devId) {
        if (urls.size() == 1) {
            return RelayCrypto.postLanDirect(urls.get(0), body, auth, dev, devId, RelayCrypto.LAN_FAST_TIMEOUT_MS);
        }
        CountDownLatch latch = new CountDownLatch(urls.size());
        AtomicBoolean allOk = new AtomicBoolean(true);
        for (String u : urls) {
            io.execute(() -> {
                try {
                    if (!RelayCrypto.postLanDirect(u, body, auth, dev, devId, RelayCrypto.LAN_FAST_TIMEOUT_MS)) {
                        allOk.set(false);
                    }
                } finally {
                    latch.countDown();
                }
            });
        }
        try {
            boolean done = latch.await(RelayCrypto.LAN_FAST_TIMEOUT_MS + 100L, TimeUnit.MILLISECONDS);
            return done && allOk.get();
        } catch (InterruptedException e) {
            return false;
        }
    }

    private int postClip(String base, byte[] body, String tok, String dev, String devId,
                         int ttlSeconds, boolean ephemeral, int connectMs, int readMs) {
        HttpURLConnection conn = null;
        try {
            conn = (HttpURLConnection) new URL(base + "/api/clip").openConnection();
            conn.setRequestMethod("POST");
            conn.setConnectTimeout(connectMs);
            conn.setReadTimeout(readMs);
            conn.setDoOutput(true);
            conn.setFixedLengthStreamingMode(body.length);
            conn.setRequestProperty("Authorization", "Bearer " + tok);
            conn.setRequestProperty("Content-Type", "application/json");
            conn.setRequestProperty("X-Device", dev);
            conn.setRequestProperty("X-Device-Id", devId);
            conn.setRequestProperty("X-Platform", "android");
            if (ttlSeconds > 0) conn.setRequestProperty("X-TTL-Seconds", String.valueOf(ttlSeconds));
            if (ephemeral) conn.setRequestProperty("X-Ephemeral", "1");
            try (OutputStream os = conn.getOutputStream()) {
                os.write(body);
            }
            return conn.getResponseCode();
        } catch (Exception e) {
            return -1;
        } finally {
            if (conn != null) conn.disconnect();
        }
    }

    private void enqueueOutboundIfNeeded(String kind, String text, byte[] imgBytes, String mime,
                                         String targetId, String targetName, boolean enqueueOnFail) {
        if (!enqueueOnFail) return;
        synchronized (pendingOutbound) {
            pendingOutbound.add(new PendingItem(kind, text, imgBytes, mime, targetId, targetName));
            if (pendingOutbound.size() > 3) pendingOutbound.remove(0);
        }
        logDiag("queued outbound " + kind + " for retry");
    }

    private boolean isCurrent(long gen) {
        return running && generation.get() == gen;
    }

    private void sseLoop(long gen, List<String> hubs, String tok, String dev, String devId,
                         RelayCrypto.RoomConfig e2ee) {
        int idx = 0;
        long backoffMs = 1000;
        final boolean e2eeMode = (e2ee != null);
        while (isCurrent(gen)) {
            String base = hubs.get(idx % hubs.size());
            idx++;
            HttpURLConnection conn = null;
            try {
                // E2EE mode MUST NOT send meta=1 (otherwise the relay strips ciphertext from SSE frames).
                String q = "device=" + URLEncoder.encode(dev, "UTF-8")
                        + "&device_id=" + URLEncoder.encode(devId, "UTF-8")
                        + "&platform=android"
                        + (e2eeMode ? "" : "&meta=1");
                if (lastClipId > 0) q += "&since=" + lastClipId;
                conn = (HttpURLConnection) new URL(base + "/api/events?" + q).openConnection();
                conn.setRequestMethod("GET");
                conn.setConnectTimeout(6000);
                conn.setReadTimeout(35000);
                conn.setRequestProperty("Authorization", "Bearer " + tok);
                if (!isCurrent(gen)) break;
                currentConn = conn;
                if (!isCurrent(gen)) { conn.disconnect(); break; }

                int code = conn.getResponseCode();
                if (!isCurrent(gen)) break;
                if (code == 401) {
                    logDiag("SSE " + base + " HTTP 401 -> stop, re-pair needed");
                    handleRevoked(gen, "unauthorized");
                    break;
                }
                if (code != 200) {
                    logDiag("SSE " + base + " HTTP " + code);
                    connected = false;
                    status = "HTTP " + code;
                    notifyListeners();
                    sleepQuiet(gen, 4000);
                    continue;
                }

                backoffMs = 1000;
                activeHub = base;
                if (appCtx != null) SyncPrefs.setLastWorkingHub(appCtx, base);
                connected = true;
                status = e2eeMode ? "E2EE 已连接" : "已连接";
                logDiag("SSE connected " + (e2eeMode ? "e2ee:" + e2ee.roomPrefix() : base));
                notifyListeners();
                if (appCtx != null) flushPendingOutbound(appCtx);
                lastPullAt = System.currentTimeMillis();
                io.execute(() -> { if (isCurrent(gen)) pullHistoryNow(); });

                try (BufferedReader br = new BufferedReader(new InputStreamReader(conn.getInputStream(), StandardCharsets.UTF_8))) {
                    String evType = "";
                    String line;
                    while (isCurrent(gen) && (line = br.readLine()) != null) {
                        if (line.startsWith("event:")) {
                            evType = line.substring(6).trim();
                        } else if (line.startsWith("data:")) {
                            if (!isCurrent(gen)) break;
                            handleEvent(gen, evType, line.substring(5).trim(), dev, devId, e2ee);
                        } else if (line.isEmpty()) {
                            evType = "";
                        }
                    }
                }
            } catch (Exception e) {
                if (isCurrent(gen)) {
                    logDiag("SSE err (" + (e2eeMode ? "e2ee" : base) + "): " + e.getClass().getSimpleName());
                    connected = false;
                    status = "重连中…";
                    notifyListeners();
                }
            } finally {
                if (conn != null) try { conn.disconnect(); } catch (Exception ignored) {}
                if (currentConn == conn) currentConn = null;
            }
            if (isCurrent(gen)) {
                long wait = (hubs.size() > 1 && idx % hubs.size() != 0) ? 400 : backoffMs;
                sleepQuiet(gen, wait);
                if (idx % hubs.size() == 0) {
                    backoffMs = Math.min(backoffMs * 2, 15000);
                }
            }
        }
    }

    private void handleEvent(long gen, String type, String data, String localDev, String localDevId,
                             RelayCrypto.RoomConfig e2ee) {
        try {
            if (!isCurrent(gen)) return;
            if ("ready".equals(type)) {
                JSONObject obj = new JSONObject(data);
                updateDevices(obj.optJSONArray("devices"), e2ee != null);
                noteHubInstance(obj.optString("instance_id", ""));
                lastClipId = obj.optLong("latest_id", 0);
            } else if ("devices".equals(type)) {
                updateDevices(new JSONArray(data), e2ee != null);
            } else if ("revoked".equals(type)) {
                JSONObject obj = new JSONObject(data);
                String target = obj.optString("device_id", "");
                if (!target.isEmpty() && !target.equalsIgnoreCase(localDevId)) return;
                handleRevoked(gen, obj.optString("reason", "kicked_by_host"));
            } else if ("clip".equals(type)) {
                JSONObject obj = new JSONObject(data);
                long cid = obj.optLong("id", 0);
                if (cid > lastClipId) lastClipId = cid;
                String kind = obj.optString("kind", "");

                if ("e2ee".equals(kind)) {
                    if (e2ee == null) {
                        logDiag("e2ee clip #" + cid + " ignored (no local key)");
                        return;
                    }
                    handleIncomingE2ee(obj, e2ee, localDev, localDevId);
                    return;
                }

                // Security: in E2EE mode a blind relay must NEVER inject plaintext clips.
                if (e2ee != null) {
                    logDiag("plaintext clip #" + cid + " rejected in E2EE mode");
                    return;
                }

                String dev = obj.optString("device", "");
                String devId = obj.optString("device_id", "");
                String hash = obj.optString("hash", "");
                String plat = obj.optString("platform", "");
                if (isSelfSender(devId, dev, localDevId, localDev)) return;
                if (!isAddressedToMe(obj.optString("target_device_id", ""), obj.optString("target_device", ""), localDevId, localDev)) return;
                if ("otp".equals(kind)) {
                    String code = obj.optString("text", "").trim();
                    if (!code.isEmpty()) {
                        lastOtp = new LastOtp(code, dev, System.currentTimeMillis(), false, true);
                        if (appCtx != null && SyncPrefs.isRemoteOverwrite(appCtx)) writeClipboardText(code);
                        notifyListeners();
                    }
                    return;
                }

                long now = System.currentTimeMillis();
                if (!echo.acceptInbound(hash, now)) return;
                long hubTime = ClipFormat.parseIso8601(obj.optString("created_at", ""), now);

                if ("text".equals(kind)) {
                    String text = obj.optString("text", "");
                    if (!text.isEmpty()) {
                        ClipItem item = new ClipItem("text", text, dev, devId, plat, hash, now, cid, 0);
                        if (!addRemoteLive(item, hubTime)) return;
                        if (appCtx != null && SyncPrefs.isRemoteOverwrite(appCtx)) writeClipboardRemoteText(text);
                    }
                } else if ("image".equals(kind)) {
                    int size = (int) Math.min(Integer.MAX_VALUE, obj.optLong("size_bytes", 0));
                    ClipItem item = new ClipItem("image", ClipItem.imagePlaceholder(size), dev, devId, plat, hash, now, cid, size);
                    if (!addRemoteLive(item, hubTime)) return;
                    if (appCtx != null && SyncPrefs.isRemoteOverwrite(appCtx) && cid > 0) {
                        fetchImage(appCtx, item, uri -> { if (uri != null) writeClipboardImage(appCtx, uri); });
                    }
                }
            }
        } catch (Exception ignored) {}
    }

    private void handleIncomingE2ee(JSONObject obj, RelayCrypto.RoomConfig e2ee, String localDev, String localDevId) {
        long cid = obj.optLong("id", 0);
        String nonce = obj.optString("nonce", "");
        String ct = obj.optString("ciphertext", "");
        if (nonce.isEmpty() || ct.isEmpty()) {
            logDiag("e2ee clip #" + cid + " missing nonce/ciphertext");
            return;
        }
        if (!markNonceSeen(nonce)) return;
        RelayCrypto.InnerPayload inner;
        try {
            inner = RelayCrypto.decryptInner(nonce, ct, e2ee.e2eeKey);
        } catch (Exception e) {
            logDiag("e2ee clip #" + cid + " decrypt failed");
            return;
        }
        String dev = obj.optString("device", "");
        String devId = obj.optString("device_id", "");
        String plat = obj.optString("platform", "");
        if (isSelfSender(devId, dev, localDevId, localDev)) return;
        if (!isAddressedToMe(obj.optString("target_device_id", ""), obj.optString("target_device", ""), localDevId, localDev)) return;
        if ("otp".equals(inner.kind) || obj.optBoolean("ephemeral", false)) {
            if ("otp".equals(inner.kind) && inner.text != null && !inner.text.trim().isEmpty()) {
                String code = inner.text.trim();
                lastOtp = new LastOtp(code, dev, System.currentTimeMillis(), false, true);
                if (appCtx != null && SyncPrefs.isRemoteOverwrite(appCtx)) writeClipboardText(code);
                notifyListeners();
            }
            return;
        }

        long now = System.currentTimeMillis();
        long hubTime = ClipFormat.parseIso8601(obj.optString("created_at", ""), now);

        if ("text".equals(inner.kind)) {
            String text = inner.text == null ? "" : inner.text;
            if (text.isEmpty()) return;
            String hash = computeHash("text", text.getBytes(StandardCharsets.UTF_8));
            if (!echo.acceptInbound(hash, now)) return;
            ClipItem item = new ClipItem("text", text, dev, devId, plat, hash, now, cid, 0);
            if (!addRemoteLive(item, hubTime)) return;
            if (appCtx != null && SyncPrefs.isRemoteOverwrite(appCtx)) writeClipboardRemoteText(text);
        } else if ("image".equals(inner.kind)) {
            byte[] img = inner.contentBytes();
            if (img == null || img.length == 0 || img.length > MAX_IMAGE_BYTES) return;
            String hash = computeHash("image", img);
            if (!echo.acceptInbound(hash, now)) return;
            cacheImageBytes(appCtx, hash, inner.mime, img);
            ClipItem item = new ClipItem("image", ClipItem.imagePlaceholder(img.length), dev, devId, plat, hash, now, cid, img.length);
            if (!addRemoteLive(item, hubTime)) return;
            if (appCtx != null && SyncPrefs.isRemoteOverwrite(appCtx)) {
                fetchImage(appCtx, item, uri -> { if (uri != null) writeClipboardImage(appCtx, uri); });
            }
        }
    }

    private boolean isSelfSender(String devId, String dev, String localDevId, String localDev) {
        return !devId.isEmpty() ? devId.equalsIgnoreCase(localDevId) : dev.equalsIgnoreCase(localDev);
    }

    private boolean isAddressedToMe(String targetId, String targetName, String localDevId, String localDev) {
        if ((targetId == null || targetId.isEmpty()) && (targetName == null || targetName.isEmpty())) return true;
        if (targetId != null && !targetId.isEmpty()) return targetId.equalsIgnoreCase(localDevId);
        return targetName != null && targetName.equalsIgnoreCase(localDev);
    }

    private void cacheImageBytes(Context ctx, String hash, String mime, byte[] img) {
        if (ctx == null || img == null) return;
        try {
            String ext = mime != null && (mime.contains("jpeg") || mime.contains("jpg")) ? ".jpg" : ".png";
            String k = hashKey(hash);
            if (k != null) imageCache(ctx).put("img-" + k + ext, img);
        } catch (Exception ignored) {}
    }

    private void updateDevices(JSONArray arr, boolean e2eeMode) {
        if (arr == null) return;
        List<DeviceInfo> list = new ArrayList<>();
        for (int i = 0; i < arr.length(); i++) {
            JSONObject d = arr.optJSONObject(i);
            if (d != null) {
                list.add(new DeviceInfo(
                        d.optString("id"),
                        d.optString("name"),
                        d.optString("platform"),
                        d.optString("lan_url", "")));
            }
        }
        synchronized (onlineDevices) {
            onlineDevices.clear();
            onlineDevices.addAll(list);
        }
        if (connected) {
            status = (e2eeMode ? "E2EE 已连接 · " : "已连接 · ") + Math.max(1, list.size()) + " 台在线";
        }
        notifyListeners();
    }

    private boolean addRemoteLive(ClipItem item, long hubTime) {
        PinboardStore st = store;
        if (st == null || item == null || item.isOtp()) return false;
        if (!st.addRemoteLive(item, hubTime)) return false;
        scheduleSave();
        notifyListeners();
        return true;
    }

    private void noteHubInstance(String instance) {
        Context c = appCtx;
        if (c == null || instance == null || instance.isEmpty()) return;
        String known = SyncPrefs.getHubInstance(c);
        if (instance.equals(known)) return;
        if (!known.isEmpty()) {
            logDiag("hub instance changed -> reset clip ids");
            lastClipId = 0;
            echo.reset();
            PinboardStore st = store;
            if (st != null) { st.forgetHubIds(); scheduleSave(); }
        }
        SyncPrefs.setHubInstance(c, instance);
    }

    /**
     * Called by {@link SyncPrefs#applyPairing} / {@link SyncPrefs#applyE2eePairing} / {@link SyncPrefs#clearPairing}:
     * a new (or no) hub/room must not inherit the old one's active address, queued outbound clips, clip-id cursor or echo state.
     */
    public void resetForNewPairing() {
        activeHub = "";
        lastClipId = 0;
        lastRoute = ROUTE_LAN_PREFERRED;
        synchronized (pendingOutbound) { pendingOutbound.clear(); }
        synchronized (seenNonces) { seenNonces.clear(); }
        echo.reset();
        PinboardStore st = store;
        if (st != null) { st.forgetHubIds(); scheduleSave(); }
        logDiag("pairing changed -> cleared active hub, queue, clip cursor");
    }

    private void addHistory(ClipItem item) {
        PinboardStore st = store;
        if (st == null || item == null || item.isOtp()) return;
        st.addHistory(item);
        scheduleSave();
        notifyListeners();
    }

    /** What this phone just sent: recorded in history (never one-time codes); an image keeps a local preview copy. */
    private void recordOwnPush(Context ctx, String kind, String text, byte[] img, String mime, String dev, String devId) {
        long now = System.currentTimeMillis();
        if ("text".equals(kind)) {
            addHistory(new ClipItem("text", text, dev, devId, "android",
                    computeHash("text", text.getBytes(StandardCharsets.UTF_8)), now, 0, 0));
        } else if ("image".equals(kind) && img != null) {
            String hash = computeHash("image", img);
            try {
                String ext = mime != null && (mime.contains("jpeg") || mime.contains("jpg")) ? ".jpg" : ".png";
                String k = hashKey(hash);
                if (k != null) imageCache(ctx).put("local-" + k + ext, img);
            } catch (Exception ignored) {}
            addHistory(new ClipItem("image", ClipItem.imagePlaceholder(img.length), dev, devId, "android", hash, now, 0, img.length));
        }
    }

    /**
     * Saves a note typed by hand into the local recent list; {@code send} also pushes it to the paired devices.
     * @return the stored item, or null when the text is blank.
     */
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

    // ------------------------------------------------------------------ revoked / kick / leave / history pull

    private void handleRevoked(long gen, String reason) {
        Context c = appCtx;
        String note = "token_reset".equals(reason) ? "已被主机断开连接（Token 已重置，请重新配对）"
                : "unauthorized".equals(reason) ? "Token 无效或已被撤销（HTTP 401），请重新配对" : "已被主机断开连接";
        logDiag("revoked by hub: " + reason);
        if (c != null) {
            SyncPrefs.setEnabled(c, false);
            SyncPrefs.setRevokedNote(c, note);
        }
        generation.incrementAndGet();
        running = false;
        connected = false;
        status = note;
        synchronized (onlineDevices) { onlineDevices.clear(); }
        HttpURLConnection cur = currentConn;
        if (cur != null) io.execute(() -> { try { cur.disconnect(); } catch (Exception ignored) {} });
        notifyListeners();
        if (c != null) main.post(() -> ClipSyncService.startOrStop(c));
    }

    /** 「退出同步并清除配对」: forget hub + token + E2EE key + sticky target, stop sync. Local history / pins are kept. */
    public void leaveSync(Context ctx) {
        Context c = ctx.getApplicationContext();
        SyncPrefs.clearPairing(c);
        stop();
        ClipSyncService.startOrStop(c);
        logDiag("left sync group");
        notifyListeners();
    }

    public interface MessageCallback { void onMessage(boolean ok, String message); }

    public void kickDevice(Context ctx, DeviceInfo d, MessageCallback cb) {
        final Context c = ctx.getApplicationContext();
        io.execute(() -> {
            int n = HubApi.kick(hubCandidates(c), SyncPrefs.getToken(c), d.id, d.name, 6000);
            final boolean ok = n > 0;
            final String msg;
            if (n > 0) msg = "已断开 " + d.name;
            else if (n == 0) msg = d.name + " 已不在线或不能断开";
            else if (n == HubApi.KICK_UNSUPPORTED) msg = "该服务器版本不支持断开设备";
            else if (n == HubApi.KICK_UNAUTHORIZED) msg = "鉴权失效，无法断开";
            else if (n == HubApi.KICK_UNREACHABLE) msg = "未连接到服务器，无法断开";
            else msg = "断开 " + d.name + " 失败";
            logDiag("kick " + d.name + " -> " + n);
            main.post(() -> cb.onMessage(ok, msg));
        });
    }

    private List<String> hubCandidates(Context c) {
        List<String> hubs = new ArrayList<>();
        if (!activeHub.isEmpty()) hubs.add(activeHub);
        RelayCrypto.RoomConfig e2ee = SyncPrefs.getE2eeConfig(c);
        if (e2ee != null) {
            String u = e2ee.roomBaseUrl();
            if (!hubs.contains(u)) hubs.add(u);
            return hubs;
        }
        for (String h : orderedHubs(c)) if (!hubs.contains(h)) hubs.add(h);
        return hubs;
    }

    public void refreshHistory(Context ctx, boolean force) {
        final Context c = ctx.getApplicationContext();
        init(c);
        if (!SyncPrefs.isEnabled(c) || (!force && System.currentTimeMillis() - lastPullAt < 20_000L)) return;
        lastPullAt = System.currentTimeMillis();
        io.execute(this::pullHistoryNow);
    }

    private void pullHistoryNow() {
        Context c = appCtx;
        PinboardStore st = store;
        if (c == null || st == null) return;
        RelayCrypto.RoomConfig e2ee = SyncPrefs.getE2eeConfig(c);
        if (e2ee != null) {
            pullE2eeHistoryNow(c, st, e2ee);
            return;
        }
        List<String> hubs = hubCandidates(c);
        String tok = SyncPrefs.getToken(c);
        if (hubs.isEmpty() || tok.isEmpty()) return;
        try {
            List<ClipItem> items = HubApi.fetchHistory(hubs, tok, 8000);
            int added = st.mergeRemote(items);
            lastPullAt = System.currentTimeMillis();
            logDiag("history pull: " + items.size() + " clips, " + added + " new");
            scheduleSave();
            notifyListeners();
        } catch (Exception e) {
            logDiag("history pull failed: " + e.getClass().getSimpleName());
        }
    }

    /** Pulls recent E2EE envelopes from {@code /api/history} + {@code /api/history/{id}/raw} and decrypts locally. */
    private void pullE2eeHistoryNow(Context c, PinboardStore st, RelayCrypto.RoomConfig e2ee) {
        try {
            String base = e2ee.roomBaseUrl();
            List<HubApi.E2eeHistoryMeta> metas = HubApi.fetchE2eeHistoryMeta(base, e2ee.roomAuth, 8000);
            List<ClipItem> decoded = new ArrayList<>();
            int limit = Math.min(metas.size(), 12);
            for (int i = 0; i < limit; i++) {
                HubApi.E2eeHistoryMeta meta = metas.get(i);
                try {
                    Map<String, Object> env = HubApi.fetchE2eeEnvelope(base, e2ee.roomAuth, meta.id, 8000);
                    if (!"e2ee".equals(MiniJson.str(env, "kind", ""))) continue;
                    String nonce = MiniJson.str(env, "nonce", "");
                    String ct = MiniJson.str(env, "ciphertext", "");
                    if (nonce.isEmpty() || ct.isEmpty()) continue;
                    RelayCrypto.InnerPayload inner = RelayCrypto.decryptInner(nonce, ct, e2ee.e2eeKey);
                    if ("otp".equals(inner.kind)) continue;
                    if ("text".equals(inner.kind) && inner.text != null && !inner.text.isEmpty()) {
                        String hash = computeHash("text", inner.text.getBytes(StandardCharsets.UTF_8));
                        decoded.add(new ClipItem("text", inner.text, meta.device, meta.deviceId, meta.platform,
                                hash, meta.timeMs, meta.id, 0));
                    } else if ("image".equals(inner.kind)) {
                        byte[] img = inner.contentBytes();
                        if (img != null && img.length > 0 && img.length <= MAX_IMAGE_BYTES) {
                            String hash = computeHash("image", img);
                            cacheImageBytes(c, hash, inner.mime, img);
                            decoded.add(new ClipItem("image", ClipItem.imagePlaceholder(img.length),
                                    meta.device, meta.deviceId, meta.platform, hash, meta.timeMs, meta.id, img.length));
                        }
                    }
                } catch (Exception ignored) {
                    // wrong key / evicted / corrupted entry: skip quietly
                }
            }
            int added = st.mergeRemote(decoded);
            lastPullAt = System.currentTimeMillis();
            logDiag("e2ee history pull: " + decoded.size() + " decrypted, " + added + " new");
            scheduleSave();
            notifyListeners();
        } catch (Exception e) {
            logDiag("e2ee history pull failed: " + e.getClass().getSimpleName());
        }
    }

    private ImageCache imageCache(Context ctx) {
        ImageCache c = imageCache;
        if (c == null) {
            synchronized (this) {
                if (imageCache == null) {
                    imageCache = new ImageCache(new File(ctx.getApplicationContext().getCacheDir(), "sync_images"), 12, 48L * 1024 * 1024);
                }
                c = imageCache;
            }
        }
        return c;
    }

    public void clearImageCache(Context ctx) {
        try { imageCache(ctx).clear(); } catch (Exception ignored) {}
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

    public void fetchImage(Context ctx, ClipItem it, ImageCallback cb) {
        final Context c = ctx.getApplicationContext();
        File local = cachedImageFile(c, it);
        if (local != null) {
            android.net.Uri u = null;
            try { u = FileProvider.uriFor(c, local); } catch (Exception ignored) {}
            final android.net.Uri uu = u;
            main.post(() -> cb.onImage(uu));
            return;
        }
        if (it.clipId <= 0) { main.post(() -> cb.onImage(null)); return; }
        final long clipId = it.clipId;
        final String hash = it.hash;
        io.execute(() -> {
            android.net.Uri result = null;
            try {
                result = downloadImage(c, imageCache(c), clipId, hash);
            } catch (Exception e) {
                logDiag("fetch img #" + clipId + " fail: " + e.getClass().getSimpleName());
            }
            final android.net.Uri out = result;
            main.post(() -> cb.onImage(out));
        });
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

    private android.net.Uri downloadImage(Context c, ImageCache cache, long clipId, String expectedHash) throws Exception {
        RelayCrypto.RoomConfig e2ee = SyncPrefs.getE2eeConfig(c);
        if (e2ee != null) {
            Map<String, Object> env = HubApi.fetchE2eeEnvelope(e2ee.roomBaseUrl(), e2ee.roomAuth, clipId, 15000);
            if (!"e2ee".equals(MiniJson.str(env, "kind", ""))) return null;
            RelayCrypto.InnerPayload inner = RelayCrypto.decryptInner(
                    MiniJson.str(env, "nonce", ""), MiniJson.str(env, "ciphertext", ""), e2ee.e2eeKey);
            if (!"image".equals(inner.kind)) return null;
            byte[] img = inner.contentBytes();
            if (img == null || img.length == 0 || img.length > MAX_IMAGE_BYTES) return null;
            String got = computeHash("image", img);
            if (expectedHash != null && !expectedHash.isEmpty() && !expectedHash.equalsIgnoreCase(got)) {
                logDiag("e2ee raw " + clipId + " hash mismatch -> dropped");
                return null;
            }
            String ext = inner.mime != null && (inner.mime.contains("jpeg") || inner.mime.contains("jpg")) ? ".jpg" : ".png";
            return FileProvider.uriFor(c, cache.put("img-" + hashKey(got) + ext, img));
        }

        List<String> hubs = new ArrayList<>();
        if (!activeHub.isEmpty()) hubs.add(activeHub);
        for (String h : orderedHubs(c)) if (!hubs.contains(h)) hubs.add(h);
        String tok = SyncPrefs.getToken(c);
        if (hubs.isEmpty() || tok.isEmpty()) return null;
        for (String base : hubs) {
            HttpURLConnection conn = null;
            try {
                conn = (HttpURLConnection) new URL(base + "/api/history/" + clipId + "/raw").openConnection();
                conn.setConnectTimeout(6000);
                conn.setReadTimeout(15000);
                conn.setRequestProperty("Authorization", "Bearer " + tok);
                if (conn.getResponseCode() != 200) continue;
                long declared = conn.getContentLengthLong();
                if (declared > MAX_IMAGE_BYTES) return null;
                java.io.ByteArrayOutputStream bos = new java.io.ByteArrayOutputStream();
                byte[] buf = new byte[16 * 1024];
                int n;
                try (java.io.InputStream in = conn.getInputStream()) {
                    while ((n = in.read(buf)) > 0) {
                        bos.write(buf, 0, n);
                        if (bos.size() > MAX_IMAGE_BYTES) return null;
                    }
                }
                if (bos.size() == 0) return null;
                byte[] img = bos.toByteArray();
                String got = computeHash("image", img);
                if (expectedHash != null && !expectedHash.isEmpty() && !expectedHash.equalsIgnoreCase(got)) {
                    logDiag("raw " + clipId + " hash mismatch -> dropped");
                    return null;
                }
                String ct = conn.getContentType() == null ? "" : conn.getContentType().toLowerCase(java.util.Locale.ROOT);
                String ext = ct.contains("jpeg") || ct.contains("jpg") ? ".jpg" : ".png";
                String k = hashKey(got);
                return FileProvider.uriFor(c, cache.put("img-" + k + ext, img));
            } catch (java.io.IOException e) {
                logDiag("raw " + clipId + " via " + base + ": " + e.getClass().getSimpleName());
            } finally {
                if (conn != null) conn.disconnect();
            }
        }
        return null;
    }

    public void writeClipboardImage(Context ctx, android.net.Uri uri) {
        if (ctx == null || uri == null) return;
        final Context app = ctx.getApplicationContext();
        main.post(() -> {
            ClipData clip = ClipData.newUri(app.getContentResolver(), "PolaClip", uri);
            if (!setPrimaryClipSafe(app, clip)) {
                writeViaOverlayFallback(app, clip);
            }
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
     * (never touches secrets or bare URLs), and suppresses echo on both the raw and stripped hashes so the cleaned
     * text never bounces back to the desktop.
     */
    public void writeClipboardRemoteText(String text) {
        if (appCtx == null || text == null) return;
        suppressEcho(text);
        String out = text;
        if (SyncPrefs.isAutoStripMarkdown(appCtx)
                && !SecretDetector.looksSecret(text)
                && !ClipFormat.isLink(text)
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
        final boolean sensitive = SecretDetector.looksSecret(text);
        main.post(() -> {
            ClipData clip = ClipActions.plainClip(text, sensitive);
            if (!setPrimaryClipSafe(app, clip)) {
                writeViaOverlayFallback(app, clip);
            }
        });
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

    private static List<String> candidateHubs(String raw) {
        List<String> out = new ArrayList<>();
        if (raw == null) return out;
        for (String p : raw.split(",")) {
            String s = p.trim().replaceAll("/+$", "");
            if (!s.isEmpty()) out.add(s);
        }
        return out;
    }

    private void sleepQuiet(long gen, long ms) {
        long end = System.currentTimeMillis() + ms;
        while (isCurrent(gen)) {
            long left = end - System.currentTimeMillis();
            if (left <= 0) return;
            try { Thread.sleep(Math.min(left, 500)); } catch (InterruptedException e) { return; }
        }
    }
}
