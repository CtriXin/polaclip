package io.github.ctrixin.polaclip;

import java.io.IOException;
import java.io.InputStream;
import java.net.HttpURLConnection;
import java.net.Proxy;
import java.net.URL;
import java.security.MessageDigest;
import java.text.SimpleDateFormat;
import java.util.ArrayList;
import java.util.Collections;
import java.util.Date;
import java.util.HashMap;
import java.util.Iterator;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.HashSet;
import java.util.Set;
import java.util.concurrent.ConcurrentHashMap;
import java.util.TimeZone;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicInteger;
import java.util.concurrent.atomic.AtomicLong;

/**
 * PolaClip Sync Protocol v3 engine (PROTOCOL_V3.md v3.0-rc3) — pure Java, no Android classes, so the exact same code
 * runs on the phone and in the JVM Gate 2 interop test against the real Go {@code polaclip-relay}.
 *
 * <p>Member: invite / LAN pairing (commit → reveal → 6-digit SAS → encrypted grant), signed SSE, mailbox-first
 * catch-up ({@code ready.epoch} / {@code roster_rev}), current-epoch-only receive, 64-bit replay window, content
 * dedup, revoked → wipe, LAN fast path (encrypted {@code lan_hint} + 250 ms {@code /api/lan/hello}) with relay
 * fallback, §4.7 pre-send quota check, {@code 429 quota} never retried.
 *
 * <p>Owner (relay group): {@code room/init}, invite slot + SSE {@code pair} / {@code respond}, SAS entry (3 attempts),
 * enroll + roster mailbox, atomic kick with epoch rotation + rekey mailbox, leave-triggered rotation.
 */
public final class V3Sync {
    public static final String ROUTE_LAN_DIRECT = "lan_direct";
    public static final String ROUTE_RELAY = "e2ee_relay";
    public static final String LABEL_LAN_DIRECT = "⚡ 局域网直连";
    public static final String LABEL_RELAY = "☁️ E2EE 加密中继";
    public static final String CROSS_NETWORK_UNAVAILABLE = "跨网络暂不可用";
    public static final String UPGRADE_NOTICE = "PolaClip 已升级为端到端加密，请重新配对";
    public static final String KICKED_NOTICE = "已被移出该组，需要重新配对";

    // ------------------------------------------------------------------ state model

    public static final class Member {
        public String deviceId, name, platform, createdAt, revokedAt;
        public byte[] deviceSecret;
    }

    public static final class Group {
        public String roomId, deviceId, ownerDeviceId, relay = "", hub = "";
        public byte[] deviceSecret, groupSecret, ownerSecret;
        public long epoch, rosterRev;
        public List<V3Crypto.RosterEntry> roster = new ArrayList<>();
        public List<Member> members = new ArrayList<>();
        public List<String> revoked = new ArrayList<>();
        public boolean relayClosed;

        public boolean isOwner() { return ownerSecret != null && deviceId.equals(ownerDeviceId); }
        public V3Crypto.GroupKeys groupKeys() { return V3Crypto.groupKeys(roomId, groupSecret, epoch); }
        public V3Crypto.DeviceKeys deviceKeys() { return V3Crypto.deviceKeys(roomId, deviceId, deviceSecret); }
        public V3Crypto.OwnerKeys ownerKeys() { return ownerSecret == null ? null : V3Crypto.ownerKeys(roomId, ownerSecret); }

        public List<Member> activeMembers() {
            List<Member> out = new ArrayList<>();
            for (Member m : members) if (m.revokedAt == null) out.add(m);
            return out;
        }

        public String nameOf(String id) {
            for (V3Crypto.RosterEntry r : roster) if (r.deviceId.equals(id)) return r.name;
            return null;
        }

        public boolean inRoster(String id) { return nameOf(id) != null; }

        public Group copy() { return fromJson(toJson()); }

        /** Secret material: callers MUST seal it (AndroidKeyStore {@link SecretBox}) before it touches disk (§12). */
        public String toJson() {
            StringBuilder s = new StringBuilder("{\"v\":3,\"room_id\":").append(V3Crypto.jsonString(roomId))
                    .append(",\"device_id\":").append(V3Crypto.jsonString(deviceId))
                    .append(",\"device_secret\":").append(V3Crypto.jsonString(V3Crypto.b64u(deviceSecret)))
                    .append(",\"group_secret\":").append(V3Crypto.jsonString(V3Crypto.b64u(groupSecret)))
                    .append(",\"key_epoch\":").append(epoch).append(",\"roster_rev\":").append(rosterRev)
                    .append(",\"roster\":").append(V3Crypto.rosterJson(roster))
                    .append(",\"owner_device_id\":").append(V3Crypto.jsonString(ownerDeviceId))
                    .append(",\"relay\":").append(V3Crypto.jsonString(relay)).append(",\"hub\":").append(V3Crypto.jsonString(hub))
                    .append(",\"relay_closed\":").append(relayClosed);
            if (ownerSecret != null) s.append(",\"owner_secret\":").append(V3Crypto.jsonString(V3Crypto.b64u(ownerSecret)));
            s.append(",\"members\":[");
            for (int i = 0; i < members.size(); i++) {
                Member m = members.get(i);
                if (i > 0) s.append(',');
                s.append("{\"device_id\":").append(V3Crypto.jsonString(m.deviceId)).append(",\"name\":").append(V3Crypto.jsonString(m.name))
                        .append(",\"platform\":").append(V3Crypto.jsonString(m.platform))
                        .append(",\"device_secret\":").append(V3Crypto.jsonString(V3Crypto.b64u(m.deviceSecret)))
                        .append(",\"created_at\":").append(V3Crypto.jsonString(m.createdAt == null ? "" : m.createdAt))
                        .append(",\"revoked_at\":").append(m.revokedAt == null ? "null" : V3Crypto.jsonString(m.revokedAt)).append('}');
            }
            s.append("],\"revoked\":[");
            for (int i = 0; i < revoked.size(); i++) { if (i > 0) s.append(','); s.append(V3Crypto.jsonString(revoked.get(i))); }
            return s.append("]}").toString();
        }

        public static Group fromJson(String json) {
            Map<String, Object> o = V3Crypto.parseObject(json);
            if (o == null || !Long.valueOf(3).equals(V3Crypto.jlong(o.get("v")))) return null;
            Group g = new Group();
            g.roomId = str(o, "room_id");
            g.deviceId = str(o, "device_id");
            g.ownerDeviceId = str(o, "owner_device_id");
            g.relay = str(o, "relay");
            g.hub = str(o, "hub");
            g.deviceSecret = V3Crypto.b64uDecode(str(o, "device_secret"), 32);
            g.groupSecret = V3Crypto.b64uDecode(str(o, "group_secret"), 32);
            if (o.get("owner_secret") instanceof String) g.ownerSecret = V3Crypto.b64uDecode((String) o.get("owner_secret"), 32);
            Long e = V3Crypto.jlong(o.get("key_epoch")), r = V3Crypto.jlong(o.get("roster_rev"));
            g.roster = V3Crypto.rosterFrom(o.get("roster"));
            g.relayClosed = Boolean.TRUE.equals(o.get("relay_closed"));
            if (!V3Crypto.isHex32(g.roomId) || !V3Crypto.isHex32(g.deviceId) || !V3Crypto.isHex32(g.ownerDeviceId) || g.relay == null
                    || g.hub == null || g.deviceSecret == null || g.groupSecret == null || e == null || r == null || g.roster == null) return null;
            g.epoch = e;
            g.rosterRev = r;
            for (Object mo : MiniJson.asArray(o.get("members"))) {
                Map<String, Object> mm = MiniJson.asObject(mo);
                Member m = new Member();
                m.deviceId = str(mm, "device_id");
                m.name = str(mm, "name");
                m.platform = str(mm, "platform");
                m.deviceSecret = V3Crypto.b64uDecode(str(mm, "device_secret"), 32);
                m.createdAt = str(mm, "created_at");
                m.revokedAt = mm.get("revoked_at") instanceof String ? (String) mm.get("revoked_at") : null;
                if (m.deviceId == null || m.deviceSecret == null) return null;
                g.members.add(m);
            }
            for (Object x : MiniJson.asArray(o.get("revoked"))) if (x instanceof String) g.revoked.add((String) x);
            return g;
        }

        private static String str(Map<String, Object> o, String k) {
            Object v = o.get(k);
            return v instanceof String ? (String) v : null;
        }
    }

    public static final class Device {
        public final String id, name, platform, role, lanUrl;
        Device(String id, String name, String platform, String role, String lanUrl) {
            this.id = id; this.name = name; this.platform = platform; this.role = role; this.lanUrl = lanUrl;
        }
    }

    public static final class Sender {
        public final String id, name, platform;
        public final String roomId;
        public final long epoch;
        Sender(String id, String name, String platform, String roomId, long epoch) {
            this.id = id; this.name = name; this.platform = platform;
            this.roomId = roomId; this.epoch = epoch;
        }
    }

    public static final class Limits {
        public String profile = "private";
        public long maxText = V3Crypto.MAX_RAW_BYTES, maxImage = V3Crypto.MAX_RAW_BYTES, maxDevices;
        public long fetchedMs;
    }

    public enum Outcome { SENT, TOO_LARGE, QUOTA, STALE, FAILED }

    public static final class SendResult {
        public final Outcome outcome;
        public final String route, limit;
        SendResult(Outcome o, String route, String limit) { outcome = o; this.route = route; this.limit = limit; }
        public boolean sent() { return outcome == Outcome.SENT; }
        @Override public String toString() { return outcome + (route == null ? "" : ":" + route) + (limit == null ? "" : ":" + limit); }
    }

    public interface Host {
        /** Persist (sealed) or wipe ({@code null}) the group credentials; false = the sealed write failed. */
        boolean persist(Group g);
        void onText(String text, Sender s);
        void onImage(byte[] raw, String mime, Sender s);
        /** OTP ({@code inner.kind = otp}) or ephemeral text: clipboard is cleared after {@code ttlSeconds} (§4.6-8). */
        void onEphemeral(String text, boolean otp, int ttlSeconds, Sender s);
        /**
         * Control-plane inner (§18.2 {@code pin}): never touches clipboard / history / {@code lastSentSha}.
         * {@code directed} = the envelope was targeted at this device.
         */
        default void onControl(String kind, byte[] raw, boolean directed, Sender s) {}
        default void onControl(String kind, byte[] raw, boolean directed, Sender s, String instanceId) {
            onControl(kind, raw, directed, s);
        }
        /** SSE {@code ready} handled and mailbox applied (§18.8.4 T1). */
        default void onReady() {}
        void onChanged();
        void onWiped(String message);
        void log(String message);
    }

    // ------------------------------------------------------------------ fields

    private final Host host;
    public final String platform;
    public volatile String deviceName;
    private volatile Group group;
    private Group leavingGroup;  // guarded by writeLock
    private final Object writeLock = new Object();
    private final AtomicLong nextClipMailboxFetchNs = new AtomicLong(Long.MIN_VALUE);
    private final Set<String> relayReportedLeft = ConcurrentHashMap.newKeySet();
    public final V3Crypto.Clock clock = new V3Crypto.Clock();
    private volatile V3Crypto.ReplayGuard replay = new V3Crypto.ReplayGuard();
    private final V3Crypto.ContentDedup dedup = new V3Crypto.ContentDedup();
    private final String instanceId = V3Crypto.b64u(V3Crypto.random(8));
    private final AtomicLong seq = new AtomicLong(0);
    private final ExecutorService exec = Executors.newCachedThreadPool(r -> {
        Thread t = new Thread(r, "PolaClipV3");
        t.setDaemon(true);
        return t;
    });

    private final AtomicInteger generation = new AtomicInteger();
    private volatile HttpURLConnection streamConn;
    private volatile String lastStreamId;
    private volatile boolean reconnectImmediately;
    private int authFailures;

    public volatile String state = "未开启";
    public volatile boolean connected;
    public volatile boolean crossNetworkUnavailable;
    public volatile Limits relayLimits;
    public volatile String lastRoute = "";
    public volatile String lastActionMessage;
    public volatile String clockSkewNotice;
    /** Non-blocking user notice (§11.1 quota / size copy); {@link #noticeSeq} increments on every new notice. */
    public volatile String notice;
    public volatile long noticeSeq;
    public volatile boolean lanDirectEnabled = true;
    /** URL of this device's own direct inbox, reported as an encrypted lan_hint. Phones leave it empty (§1.3). */
    public volatile String lanListenUrl = "";
    private volatile List<Map<String, Object>> relayDevices = new ArrayList<>();
    private volatile List<Device> online = new ArrayList<>();
    private final Map<String, long[]> probeCache = new HashMap<>();       // id -> {ok, untilMs}, url in probeUrl
    private final Map<String, String> probeUrl = new HashMap<>();
    private final Map<String, List<Long>> freshnessFailures = new HashMap<>();
    private volatile String clockSkewSenderId;
    private volatile String catchUpBoot;
    private volatile long catchUpSeq = -1L;
    private final Map<String, Long> lastQuotaNotice = new HashMap<>();
    private static final long LAST_SENT_DEBOUNCE_MS = 10_000L;
    private volatile String lastSentSha;
    private volatile long lastSentAtMs;

    // owner pairing
    private volatile V3Pairing.Window window;
    private volatile String inviteSid = "";
    public volatile String inviteUri = "";
    private final Map<String, String> relayWaits = new HashMap<>();
    public volatile String pairingMessage;

    // joiner
    public volatile String joinerSas;
    public volatile String joinStatus;
    public volatile boolean joining;
    private volatile V3Pairing.Joiner joiner;

    // direct inbox nonce cache
    private final LinkedHashMap<String, Long> inboxNonces = new LinkedHashMap<>();

    public V3Sync(Host host, String platform, String deviceName, Group initial) {
        this.host = host;
        this.platform = platform;
        this.deviceName = deviceName;
        this.group = initial;
    }

    public Group group() { return group; }
    public boolean hasGroup() { return group != null; }
    public boolean isOwner() { Group g = group; return g != null && g.isOwner(); }
    public String deviceId() { Group g = group; return g == null ? "" : g.deviceId; }
    public List<Device> onlineDevices() { return online; }
    public Set<String> relayReportedLeft() { return new HashSet<>(relayReportedLeft); }

    private void log(String m) { try { host.log(m); } catch (Exception ignored) {} }
    private void changed() { try { host.onChanged(); } catch (Exception ignored) {} }

    /** @return false when the sealed credential write failed — callers must not report success then (Audit #8). */
    private boolean setGroup(Group g) {
        Group previous = group;
        if (previous == null || !previous.roomId.equals(g.roomId) || !previous.deviceId.equals(g.deviceId)) {
            relayReportedLeft.clear();
            nextClipMailboxFetchNs.set(Long.MIN_VALUE);
        } else {
            relayReportedLeft.removeIf(id -> !g.inRoster(id));
        }
        group = g;
        boolean persisted = host.persist(g);
        rebuildOnline();
        return persisted;
    }

    public static String routeLabel(String route) {
        if (ROUTE_LAN_DIRECT.equals(route)) return LABEL_LAN_DIRECT;
        if (ROUTE_RELAY.equals(route)) return LABEL_RELAY;
        return "";
    }

    /**
     * Split 发送 / 接收 route label (Settings): sending prefers verified LAN peers and falls back to the E2EE
     * relay for the rest; receiving always goes through the relay since the phone opens no listening port.
     * {@code lanPeers} = online peers advertising a LAN endpoint, {@code sseConnected} = live SSE to the relay.
     */
    public static String[] routeLines(int lanPeers, boolean sseConnected) {
        String send;
        if (lanPeers > 0) {
            send = "发送：" + LABEL_LAN_DIRECT + "（" + lanPeers + " 台可达）· 其余经 ☁️ 加密中继";
        } else {
            send = sseConnected ? "发送：" + LABEL_RELAY : "发送：等待中继连接…";
        }
        String recv = sseConnected
                ? "接收：☁️ 加密中继（手机不开放监听端口，全程端到端加密）"
                : "接收：等待中继连接（端到端加密）";
        return new String[]{send, recv};
    }

    static String nowIso() {
        SimpleDateFormat f = new SimpleDateFormat("yyyy-MM-dd'T'HH:mm:ss'Z'", Locale.US);
        f.setTimeZone(TimeZone.getTimeZone("UTC"));
        return f.format(new Date());
    }

    static String cleanName(String name, String fallback) {
        String t = name == null ? "" : name.trim();
        StringBuilder out = new StringBuilder();
        for (int i = 0; i < t.length(); ) {
            int cp = t.codePointAt(i);
            String ch = new String(Character.toChars(cp));
            if (V3Crypto.utf8(out.toString() + ch).length > V3Crypto.MAX_PAIR_NAME) break;
            out.append(ch);
            i += Character.charCount(cp);
        }
        return out.length() == 0 ? fallback : out.toString();
    }

    // ------------------------------------------------------------------ endpoints

    V3Net.Endpoint relayEndpoint(Group g) {
        if (g == null || g.relay.isEmpty()) return null;
        V3Net.Endpoint ep = new V3Net.Endpoint(g.relay, "/r/" + g.roomId, g.deviceId, g.deviceKeys().relayAuth, clock);
        V3Crypto.OwnerKeys ok = g.ownerKeys();
        if (ok != null) ep.ownerKey = ok.authRelay;
        return ep;
    }

    V3Net.Endpoint hubEndpoint(Group g) {
        if (g == null || g.hub.isEmpty()) return null;
        return new V3Net.Endpoint(g.hub, "", g.deviceId, g.deviceKeys().lanAuth, clock);
    }

    V3Net.Endpoint controlEndpoint(Group g) {
        return (!g.relay.isEmpty() && !g.relayClosed) ? relayEndpoint(g) : hubEndpoint(g);
    }

    // ------------------------------------------------------------------ relay health / limits (§4.7, §10.5, §15.3)

    /** Fetches {@code /api/health}; rejects anything but {@code protocol: 3}. */
    public boolean refreshRelayHealth(String base) {
        try {
            Map<String, Object> o = V3Net.health(base, clock, 6000);
            Long p = V3Crypto.jlong(o.get("protocol"));
            if (p == null || p != 3) {
                state = "中继版本过旧（需要 Protocol v3），请升级 polaclip-relay";
                crossNetworkUnavailable = false;
                changed();
                return false;
            }
            Limits l = new Limits();
            if (o.get("profile") instanceof String) l.profile = (String) o.get("profile");
            Map<String, Object> lim = MiniJson.asObject(o.get("limits"));
            long t = nz(V3Crypto.jlong(lim.get("max_text_bytes"))), i = nz(V3Crypto.jlong(lim.get("max_image_bytes")));
            l.maxText = t > 0 ? Math.min(t, V3Crypto.MAX_RAW_BYTES) : V3Crypto.MAX_RAW_BYTES;
            l.maxImage = i > 0 ? Math.min(i, V3Crypto.MAX_RAW_BYTES) : V3Crypto.MAX_RAW_BYTES;
            l.maxDevices = nz(V3Crypto.jlong(lim.get("max_devices_per_room")));
            l.fetchedMs = System.currentTimeMillis();
            relayLimits = l;
            crossNetworkUnavailable = false;
            return true;
        } catch (IOException e) {
            crossNetworkUnavailable = true;
            return false;
        }
    }

    private static long nz(Long v) { return v == null ? 0 : v; }

    public void clearRelayLimitsForTest() { relayLimits = null; }

    // ------------------------------------------------------------------ lifecycle

    public void start() {
        int gen = generation.incrementAndGet();
        closeStream();
        if (group == null) { state = "未配对"; connected = false; changed(); return; }
        state = "连接中…";
        Thread t = new Thread(() -> runStream(gen), "PolaClipV3SSE-" + gen);
        t.setDaemon(true);
        t.start();
    }

    private void resetCatchUpAndSkew() {
        catchUpBoot = null;
        catchUpSeq = -1L;
        synchronized (freshnessFailures) { freshnessFailures.clear(); }
        clockSkewSenderId = null;
        clockSkewNotice = null;
    }

    public void stop() {
        generation.incrementAndGet();
        closeStream();
        resetCatchUpAndSkew();
        connected = false;
        state = "未开启";
        relayDevices = new ArrayList<>();
        online = new ArrayList<>();
        changed();
    }

    private void closeStream() {
        HttpURLConnection c = streamConn;
        streamConn = null;
        if (c != null) exec.execute(() -> { try { c.disconnect(); } catch (Exception ignored) {} });
    }

    private boolean current(int gen) { return generation.get() == gen; }

    private void sleepGen(int gen, long ms) {
        long end = System.currentTimeMillis() + ms;
        while (current(gen)) {
            long left = end - System.currentTimeMillis();
            if (left <= 0) return;
            try { Thread.sleep(Math.min(left, 200)); } catch (InterruptedException e) { return; }
        }
    }

    public void wipe(String message) {
        synchronized (writeLock) {
            generation.incrementAndGet();
            closeStream();
            group = null;
            relayReportedLeft.clear();
            nextClipMailboxFetchNs.set(Long.MIN_VALUE);
            host.persist(null);
            replay = new V3Crypto.ReplayGuard();
            lastStreamId = null;
            resetCatchUpAndSkew();
            window = null;
            pendingPairSession = null;
            pendingPairLabel = null;
            inviteUri = "";
            connected = false;
            state = message == null ? "未配对" : message;
            relayDevices = new ArrayList<>();
            online = new ArrayList<>();
        }
        log("group wiped: " + message);
        try { host.onWiped(message); } catch (Exception ignored) {}
        changed();
    }

    boolean handleRevokedResponse(String roomId, String deviceId, V3Net.Response response) {
        return response.status == 403 && "revoked".equals(response.error())
                && wipeRevokedMember(roomId, deviceId, KICKED_NOTICE);
    }

    private boolean wipeRevokedMember(String roomId, String deviceId, String message) {
        synchronized (writeLock) {
            Group g = group;
            if (g == null || g.isOwner() || !g.roomId.equals(roomId) || !g.deviceId.equals(deviceId)
                    || leavingGroup != null && leavingGroup.roomId.equals(roomId) && leavingGroup.deviceId.equals(deviceId)) return false;
            wipe(message);
            return true;
        }
    }

    // ------------------------------------------------------------------ event stream (relay or owner hub)

    private void runStream(int gen) {
        long backoff = 5000;
        while (current(gen)) {
            Group g = group;
            if (g == null) return;
            boolean useRelay = !g.relay.isEmpty() && !g.relayClosed;
            V3Net.Endpoint ep = useRelay ? relayEndpoint(g) : hubEndpoint(g);
            if (ep == null) {
                connected = false;
                state = g.relay.isEmpty() ? "需要填写中继地址" : CROSS_NETWORK_UNAVAILABLE;
                changed();
                return;
            }
            if (useRelay) {
                Limits l = relayLimits;
                if (l == null || System.currentTimeMillis() - l.fetchedMs > 3_600_000L) {
                    boolean ok = refreshRelayHealth(g.relay);
                    if (!ok && !crossNetworkUnavailable) { connected = false; changed(); return; }   // protocol ≠ 3: stop
                    if (!ok) {
                        connected = false;
                        state = CROSS_NETWORK_UNAVAILABLE;
                        changed();
                        sleepGen(gen, backoff);
                        backoff = Math.min(backoff * 2, 300_000);
                        continue;
                    }
                }
            }
            Map<String, String> extra = new HashMap<>();
            extra.put("Accept", "text/event-stream");
            String lan = lanListenUrl;
            if (lan != null && !lan.isEmpty()) {
                try { extra.put("X-Pola-Lan-Hint", V3Crypto.sealLanHint(g.groupKeys().content, g.roomId, g.epoch, g.deviceId, lan, null)); }
                catch (V3Crypto.V3Exception ignored) {}
            }
            String since = lastStreamId == null ? "0:0" : lastStreamId;
            String query = "since=" + V3Crypto.PairUri.pct(since);
            HttpURLConnection c = null;
            try {
                c = ep.open("GET", "events", query, null, 8000, 45000, extra);
                streamConn = c;
                if (!current(gen)) { c.disconnect(); return; }
                int code = c.getResponseCode();
                if (code != 200) {
                    V3Net.Response r = new V3Net.Response(code, V3Net.readAll(c.getErrorStream(), 8192), new HashMap<>());
                    String err = r.error();
                    if (handleRevokedResponse(g.roomId, g.deviceId, r)) return;
                    if (code == 401 && "stale_ts".equals(err)) {
                        String st = c.getHeaderField("X-Pola-Server-Ts");
                        if (st != null) try { clock.update(Long.parseLong(st.trim()), System.currentTimeMillis(), System.currentTimeMillis()); } catch (NumberFormatException ignored) {}
                        authFailures++;
                        if (authFailures <= 1) continue;
                        clockSkewSenderId = null;
                        clockSkewNotice = "本机时间与同步服务器相差约 " + Math.max(1, Math.abs(clock.offset()) / 60) + " 分钟，同步已暂停；请开启自动对时";
                    }
                    if (code == 401) {
                        authFailures++;
                        connected = false;
                        state = "凭据无效";
                        changed();
                        if (authFailures >= 5) { lastActionMessage = "凭据无效，请重新配对"; return; }
                        sleepGen(gen, Math.min(30_000L << Math.min(authFailures - 1, 6), 1_800_000L));
                        continue;
                    }
                    log("stream HTTP " + code + " " + err);
                    if (useRelay) crossNetworkUnavailable = true;
                    connected = false;
                    state = useRelay ? CROSS_NETWORK_UNAVAILABLE : "HTTP " + code;
                    changed();
                    sleepGen(gen, backoff);
                    backoff = Math.min(backoff * 2, 300_000);
                    continue;
                }
                authFailures = 0;
                backoff = 5000;
                if (useRelay) crossNetworkUnavailable = false;
                connected = true;
                state = useRelay ? "E2EE 已连接" : "已连接局域网主机";
                changed();
                log("stream connected " + (useRelay ? "relay" : "hub"));
                final V3Net.Endpoint fep = ep;
                final boolean via = useRelay;
                try (InputStream in = c.getInputStream()) {
                    V3Net.readEvents(in, (type, data) -> current(gen) && handleEvent(type, data, fep, via));
                }
                if (reconnectImmediately) { reconnectImmediately = false; continue; }
            } catch (Exception e) {
                if (!current(gen)) return;
                log("stream error: " + e.getClass().getSimpleName());
                if (useRelay) crossNetworkUnavailable = true;
                connected = false;
                state = useRelay ? CROSS_NETWORK_UNAVAILABLE : "连接中…";
                changed();
            } finally {
                if (c != null) try { c.disconnect(); } catch (Exception ignored) {}
                if (streamConn == c) streamConn = null;
            }
            if (!current(gen)) return;
            if (reconnectImmediately) { reconnectImmediately = false; continue; }
            if (connected) {
                connected = false;
                state = "连接中…";
                changed();
            }
            sleepGen(gen, backoff);
            backoff = Math.min(backoff * 2, 300_000);
        }
    }

    /** Returns false to end this stream. */
    boolean handleEvent(String type, String data, V3Net.Endpoint ep, boolean viaRelay) {
        Group g = group;
        if (g == null) return false;
        Map<String, Object> o = V3Crypto.parseObject(data);
        switch (type) {
            case "ready": {
                Long st = o == null ? null : V3Crypto.jlong(o.get("server_ts"));
                if (st != null) {
                    long now = System.currentTimeMillis();
                    clock.update(st, now, now);
                    if (Math.abs(clock.offset()) <= 300 && clockSkewSenderId == null && clockSkewNotice != null) {
                        clockSkewNotice = null;
                        changed();
                    }
                }
                setCatchUpCursor(o == null ? null : (o.get("latest_id") instanceof String ? (String) o.get("latest_id") : null));
                updateDevices(g, o, viaRelay);
                Long e = o == null ? null : V3Crypto.jlong(o.get("epoch")), rev = o == null ? null : V3Crypto.jlong(o.get("roster_rev"));
                // §4.6-2: mailbox first, before any clip / history of this stream.
                if ((e != null && e > g.epoch) || (rev != null && rev > g.rosterRev)) {
                    long before = g.epoch;
                    fetchMailbox(ep);
                    Group g2 = group;
                    if (g2 == null) return false;
                    if (g2.epoch != before) { reconnectImmediately = true; return false; }
                }
                try { host.onReady(); } catch (Exception ignored) {}   // §18.8.4 T1: PinSync announces after ready
                return true;
            }
            case "clip": {
                String clipId = (o != null && o.get("id") instanceof String) ? (String) o.get("id") : null;
                if (clipId != null) lastStreamId = clipId;
                boolean isCatchUp = consumeCatchUpCheck(clipId);
                receiveWithCatchUp(V3Crypto.utf8(data), viaRelay ? ROUTE_RELAY : "lan_hub", isCatchUp);
                return group != null;
            }
            case "devices": {
                updateDevices(g, o, viaRelay);
                return true;
            }
            case "mailbox": {
                long before = g.epoch;
                fetchMailbox(ep);
                Group g2 = group;
                if (g2 == null) return false;
                if (g2.epoch != before) { reconnectImmediately = true; return false; }
                return true;
            }
            case "revoked": {
                String reason = o == null ? "" : MiniJson.str(o, "reason", "");
                if ("closed".equals(reason)) {
                    synchronized (writeLock) {
                        if (group == null || !group.roomId.equals(g.roomId)) return false;
                        Group c = group.copy();
                        c.relayClosed = true;
                        if (!setGroup(c)) log("relay-closed state could not be persisted");
                    }
                    lastActionMessage = "中继已关闭此组，跨网络同步不可用";
                    crossNetworkUnavailable = true;
                    changed();
                    return false;
                }
                if (o == null || !g.deviceId.equals(MiniJson.str(o, "device_id", ""))) return true;
                return !wipeRevokedMember(g.roomId, g.deviceId,
                        "left".equals(reason) ? "已退出同步组" : KICKED_NOTICE);
            }
            case "pair": {
                if (g.isOwner() && o != null) exec.execute(() -> handleRelayPair(o, ep));
                return true;
            }
            default:
                return true;
        }
    }

    private void updateDevices(Group observed, Map<String, Object> event, boolean viaRelay) {
        if (event == null) return;
        synchronized (writeLock) {
            Group g = group;
            if (g == null || !g.roomId.equals(observed.roomId) || !g.deviceId.equals(observed.deviceId)) return;
            String left = viaRelay ? MiniJson.str(event, "left", "") : "";
            if (g.isOwner() && !left.equals(g.ownerDeviceId) && g.inRoster(left)) relayReportedLeft.add(left);

            Object raw = event.get("devices");
            if (raw instanceof List) {
                List<Map<String, Object>> list = new ArrayList<>();
                Set<String> listed = new HashSet<>();
                for (Object x : MiniJson.asArray(raw)) {
                    Map<String, Object> device = MiniJson.asObject(x);
                    if (device == null) continue;
                    list.add(device);
                    listed.add(MiniJson.str(device, "device_id", ""));
                    if (Boolean.TRUE.equals(device.get("online"))) {
                        relayReportedLeft.remove(MiniJson.str(device, "device_id", ""));
                    }
                }
                if (g.isOwner()) {
                    for (V3Crypto.RosterEntry member : g.roster) {
                        if (!member.deviceId.equals(g.ownerDeviceId) && !listed.contains(member.deviceId))
                            relayReportedLeft.add(member.deviceId);
                        else if (listed.contains(member.deviceId)) relayReportedLeft.remove(member.deviceId);
                    }
                }
                relayDevices = list;
                rebuildOnline();
            }
        }
        changed();
    }

    /** Names come only from the owner-signed roster (S4); relay {@code role} is untrusted. */
    private void rebuildOnline() {
        Group g = group;
        if (g == null) { online = new ArrayList<>(); return; }
        byte[] content = g.groupKeys().content;
        Map<String, Map<String, Object>> on = new HashMap<>();
        for (Map<String, Object> d : relayDevices) {
            if (Boolean.TRUE.equals(d.get("online")) && d.get("device_id") instanceof String) on.put((String) d.get("device_id"), d);
        }
        List<Device> out = new ArrayList<>();
        for (V3Crypto.RosterEntry r : g.roster) {
            Map<String, Object> d = on.get(r.deviceId);
            if (d == null) continue;
            String url = null;
            Object hint = d.get("lan_hint");
            if (hint instanceof String && !((String) hint).isEmpty()) {
                try { url = V3Crypto.sanitizeLanUrl(V3Crypto.openLanHint(content, g.roomId, g.epoch, r.deviceId, (String) hint)); }
                catch (V3Crypto.V3Exception ignored) {}
            }
            out.add(new Device(r.deviceId, r.name, r.platform, r.role, url));
        }
        online = out;
    }

    // ------------------------------------------------------------------ mailbox (§6.5)

    /** §6.5 — the owner also reads its own mailbox: it mailed itself the rekey, so a stale local copy
     *  (e.g. after a data restore) recovers the newest epoch instead of being stuck. (Audit #8) */
    public void fetchMailbox(V3Net.Endpoint ep) {
        Group g = group;
        if (g == null) return;
        if (ep == null) ep = controlEndpoint(g);
        if (ep == null) return;
        try {
            V3Net.Response r = ep.get("mailbox");
            if (r.status == 410) { lastActionMessage = "离线过久，需要重新配对"; state = "离线过久，需要重新配对"; changed(); return; }
            if (handleRevokedResponse(g.roomId, g.deviceId, r)) return;
            Map<String, Object> o = r.json();
            if (r.status != 200 || o == null) return;
            List<V3Crypto.MailboxMsg> msgs = new ArrayList<>();
            for (Object m : MiniJson.asArray(o.get("messages"))) {
                V3Crypto.MailboxMsg mm = V3Crypto.MailboxMsg.from(m);
                if (mm != null) msgs.add(mm);
            }
            applyMailbox(msgs);
        } catch (IOException e) {
            log("mailbox fetch failed: " + e.getClass().getSimpleName());
        }
    }

    /** Applies the newest rekey (drops the old epoch keys, §3.3), then a newer roster for the resulting epoch. */
    public void applyMailbox(List<V3Crypto.MailboxMsg> msgs) {
        synchronized (writeLock) {
            Group g0 = group;
            if (g0 == null) return;
            Group g = g0.copy();
            byte[] wrap = g.deviceKeys().wrap;
            List<V3Crypto.MailboxPlain> opened = new ArrayList<>();
            for (V3Crypto.MailboxMsg m : msgs) {
                if (!m.roomId.equals(g.roomId) || !m.deviceId.equals(g.deviceId)) continue;
                try {
                    V3Crypto.MailboxPlain p = V3Crypto.checkMailboxPlain(m, m.open(wrap), g.ownerDeviceId, g.deviceId);
                    if (p != null) opened.add(p);
                } catch (V3Crypto.V3Exception ignored) {}
            }
            boolean changedAny = false;
            V3Crypto.MailboxPlain rk = null;
            for (V3Crypto.MailboxPlain p : opened) if (p.kind.equals("rekey") && p.keyEpoch > g.epoch && (rk == null || p.keyEpoch > rk.keyEpoch)) rk = p;
            if (rk != null) {
                g.groupSecret = rk.groupSecret;
                g.epoch = rk.keyEpoch;
                g.rosterRev = rk.rosterRev;
                g.roster = new ArrayList<>(rk.roster);
                changedAny = true;
                log("rekey applied -> epoch " + g.epoch);
            }
            V3Crypto.MailboxPlain rs = null;
            for (V3Crypto.MailboxPlain p : opened) if (p.kind.equals("roster") && p.keyEpoch == g.epoch && p.rosterRev > g.rosterRev && (rs == null || p.rosterRev > rs.rosterRev)) rs = p;
            if (rs != null) {
                g.rosterRev = rs.rosterRev;
                g.roster = new ArrayList<>(rs.roster);
                changedAny = true;
            }
            if (changedAny) {
                if (g.isOwner()) {
                    g.roster.removeIf(r -> g.revoked.contains(r.deviceId));
                    for (Member member : g.activeMembers()) {
                        if (!g.inRoster(member.deviceId)) {
                            member.revokedAt = nowIso();
                            if (!g.revoked.contains(member.deviceId)) g.revoked.add(member.deviceId);
                        }
                    }
                }
                if (!setGroup(g)) log("mailbox-derived credentials could not be persisted");
                synchronized (probeCache) { probeCache.clear(); }
                changed();
            }
        }
    }

    // ------------------------------------------------------------------ receive (§4.6)

    /** Parses a stream id of the form {@code <boot>:<non-negative-seq>}; returns null if malformed. */
    public static String[] parseStreamId(String id) {
        if (id == null) return null;
        int colon = id.indexOf(':');
        if (colon <= 0 || colon == id.length() - 1) return null;
        String boot = id.substring(0, colon);
        try {
            long seq = Long.parseLong(id.substring(colon + 1));
            if (seq < 0) return null;
            return new String[]{boot, Long.toString(seq)};
        } catch (NumberFormatException ignored) {
            return null;
        }
    }

    private void setCatchUpCursor(String latestId) {
        String[] parsed = parseStreamId(latestId);
        if (parsed == null) {
            catchUpBoot = null;
            catchUpSeq = -1L;
            return;
        }
        catchUpBoot = parsed[0];
        catchUpSeq = Long.parseLong(parsed[1]);
    }

    private boolean consumeCatchUpCheck(String clipId) {
        String boot = catchUpBoot;
        long maxSeq = catchUpSeq;
        if (boot == null || maxSeq < 0 || clipId == null) return false;
        String[] parsed = parseStreamId(clipId);
        if (parsed == null) return false;
        String b = parsed[0];
        long seq = Long.parseLong(parsed[1]);
        if (!boot.equals(b)) { catchUpBoot = null; catchUpSeq = -1L; return false; }
        if (seq <= maxSeq) {
            if (seq == maxSeq) { catchUpBoot = null; catchUpSeq = -1L; }
            return true;
        }
        catchUpBoot = null;
        catchUpSeq = -1L;
        return false;
    }

    private void receiveWithCatchUp(byte[] body, String via, boolean isCatchUp) {
        Group g = group;
        V3Crypto.Envelope e = V3Crypto.Envelope.parse(body);
        if (g == null || e == null || !e.roomId.equals(g.roomId)) return;
        if (e.keyEpoch > g.epoch) {
            long now = System.nanoTime();
            long next = nextClipMailboxFetchNs.get();
            if (now >= next && nextClipMailboxFetchNs.compareAndSet(next, now + TimeUnit.SECONDS.toNanos(10))) {
                fetchMailbox(null);
            }
        }
        receive(body, via, isCatchUp);
    }

    /** §4.6 receiver rules. Returns true when the clip was delivered to the host. */
    public boolean receive(byte[] body, String via) {
        return receive(body, via, false);
    }

    public boolean receive(byte[] body, String via, boolean isCatchUp) {
        Group g = group;
        V3Crypto.Envelope e = V3Crypto.Envelope.parse(body);
        if (g == null || e == null || !e.roomId.equals(g.roomId)) return false;
        if (e.keyEpoch != g.epoch) return false;                                  // only the current epoch (S3)
        if (e.senderDeviceId.equals(g.deviceId)) return false;                    // §4.6-6
        if (!g.inRoster(e.senderDeviceId)) return false;                          // §4.6-3
        if (!e.targetDeviceId.isEmpty() && !e.targetDeviceId.equals(g.deviceId)) return false;
        byte[] inner;
        try {
            inner = e.open(g.groupKeys().content);                                // GCM verify authenticates ts/AAD first
        } catch (V3Crypto.V3Exception ex) {
            return false;                                                         // silent drop (counted only)
        }
        V3Crypto.Inner in;
        try {
            in = V3Crypto.parseInner(inner, e.metaKind, e.ephemeral);
        } catch (V3Crypto.V3Exception ex) {
            return false;                                                         // silent drop (counted only)
        }
        long now = clock.now();
        long skew = e.ts - now;
        boolean isPastHistoryCatchUp = isCatchUp && !e.ephemeral && ("text".equals(in.kind) || "image".equals(in.kind));
        if (skew > 300) { noteFreshnessFailure(e.senderDeviceId, skew); return false; }
        if (skew < -300) {
            if (isPastHistoryCatchUp) {
                if (skew < -86_400L) return false;
            } else {
                noteFreshnessFailure(e.senderDeviceId, skew);
                return false;
            }
        } else {
            clearFreshnessFailure(e.senderDeviceId);
        }
        if (!replay.accept(e.senderDeviceId, e.instanceId, e.seq)) return false;  // §4.6-4
        if ("leave".equals(in.kind)) return receiveLeave(g, e, in.raw);
        boolean markerCleared = relayReportedLeft.remove(e.senderDeviceId);
        if (markerCleared) changed();
        boolean pin = "pin".equals(in.kind);
        if (!pin && dedup.seen(in.kind, in.sha256, System.currentTimeMillis())) return false;  // §4.4 (never PinSync, §18)
        String name = g.nameOf(e.senderDeviceId);
        String plat = null;
        for (V3Crypto.RosterEntry r : g.roster) if (r.deviceId.equals(e.senderDeviceId)) plat = r.platform;
        Sender s = new Sender(e.senderDeviceId, name == null ? "设备" : name, plat, e.roomId, e.keyEpoch);
        if (ROUTE_LAN_DIRECT.equals(via)) lastRoute = ROUTE_LAN_DIRECT;
        else if (!ROUTE_LAN_DIRECT.equals(lastRoute)) lastRoute = via;
        switch (in.kind) {
            case "pin":
                if (in.raw.length > PinSyncCore.PIN_MAX_MSG_BYTES) return false;  // §18.2
                host.onControl(in.kind, in.raw, !e.targetDeviceId.isEmpty(), s, e.instanceId);
                break;
            case "otp":
                host.onEphemeral(V3Crypto.str(in.raw), true, Math.max(1, e.ttlSeconds), s);
                break;
            case "text": {
                String text = V3Crypto.str(in.raw);
                if (text.isEmpty()) return false;
                if (e.ephemeral) host.onEphemeral(text, false, e.ttlSeconds, s); else host.onText(text, s);
                break;
            }
            case "image":
                if (in.raw.length == 0) return false;
                host.onImage(in.raw, in.mime, s);
                break;
            default:
                return false;
        }
        changed();
        return true;
    }

    private boolean receiveLeave(Group g, V3Crypto.Envelope e, byte[] raw) {
        if (!g.isOwner() || !g.ownerDeviceId.equals(e.targetDeviceId) || e.ttlSeconds != 60) return false;
        Map<String, Object> payload = V3Crypto.parseObject(raw);
        if (payload == null || !Long.valueOf(3).equals(V3Crypto.jlong(payload.get("v")))
                || !e.senderDeviceId.equals(payload.get("device_id"))
                || !Long.valueOf(e.keyEpoch).equals(V3Crypto.jlong(payload.get("epoch")))) return false;
        String proof = MiniJson.str(payload, "proof", "");
        if (V3Crypto.b64uDecode(proof, 32) == null) return false;
        for (Member member : g.activeMembers()) {
            if (!e.senderDeviceId.equals(member.deviceId) || member.deviceId.equals(g.ownerDeviceId)) continue;
            byte[] wrap = V3Crypto.deviceKeys(g.roomId, member.deviceId, member.deviceSecret).wrap;
            String expected = V3Crypto.leaveProof(wrap, g.roomId, member.deviceId, e.keyEpoch);
            if (!MessageDigest.isEqual(V3Crypto.utf8(expected), V3Crypto.utf8(proof))) return false;
            return rotate(member.deviceId, g);
        }
        return false;
    }

    private void noteFreshnessFailure(String sender, long skew) {
        long now = System.currentTimeMillis();
        List<Long> list;
        synchronized (freshnessFailures) {
            list = freshnessFailures.get(sender);
            if (list == null) { list = new ArrayList<>(); freshnessFailures.put(sender, list); }
            list.removeIf(t -> now - t >= 600_000L);
            list.add(now);
        }
        log("freshness failure skew=" + skew + "s");
        if (list.size() >= 2) {
            Group g = group;
            String name = g == null ? null : g.nameOf(sender);
            clockSkewSenderId = sender;
            clockSkewNotice = "“" + (name == null ? "设备" : name) + "”的时间与本机相差约 " + Math.max(1, Math.abs(skew) / 60)
                    + " 分钟，部分内容未同步；请开启两台设备的自动对时";
            changed();
        }
    }

    private void clearFreshnessFailure(String sender) {
        synchronized (freshnessFailures) { freshnessFailures.remove(sender); }
        if (clockSkewNotice != null && sender.equals(clockSkewSenderId)) {
            clockSkewNotice = null;
            clockSkewSenderId = null;
            changed();
        }
    }

    // ------------------------------------------------------------------ send (§4, §4.7, §9.4)

    public V3Crypto.Envelope makeEnvelope(String kind, String mime, byte[] raw, String target, int ttl) throws V3Crypto.V3Exception {
        return makeEnvelope(group, kind, mime, raw, target, ttl);
    }

    private V3Crypto.Envelope makeEnvelope(Group g, String kind, String mime, byte[] raw, String target, int ttl)
            throws V3Crypto.V3Exception {
        if (g == null) throw new V3Crypto.V3Exception("no_group");
        boolean ephemeral = "otp".equals(kind) || ttl > 0;
        V3Crypto.Envelope e = new V3Crypto.Envelope();
        e.roomId = g.roomId;
        e.keyEpoch = g.epoch;
        e.senderDeviceId = g.deviceId;
        e.instanceId = instanceId;
        e.seq = seq.incrementAndGet();
        e.ts = clock.now();
        e.metaKind = "image".equals(kind) ? "image" : "text";
        e.ephemeral = ephemeral;
        e.ttlSeconds = ephemeral ? (ttl > 0 ? Math.min(ttl, V3Crypto.MAX_TTL_SECONDS) : 60) : 0;
        e.targetDeviceId = target == null ? "" : target;
        byte[] inner = V3Crypto.buildInner(kind, mime, raw, 0);
        if (!"image".equals(kind)) {
            Limits l = relayLimits;
            long cap = g.relay.isEmpty() || l == null ? 0 : l.maxText;
            inner = V3Crypto.buildInner(kind, mime, raw, V3Crypto.paddedLength(inner.length, cap));
        }
        e.seal(g.groupKeys().content, V3Crypto.random(12), inner);
        return e;
    }

    private void notifyQuota(String key, String message) {
        long now = System.currentTimeMillis();
        synchronized (lastQuotaNotice) {
            Long last = lastQuotaNotice.get(key);
            if (last != null && now - last < 60_000L) return;
            lastQuotaNotice.put(key, now);
        }
        lastActionMessage = message;
        notice = message;
        noticeSeq++;
        changed();
    }

    /**
     * One clip to every device (or one target): LAN direct in parallel, then the relay. {@code kind} is
     * {@code text | otp | image}. Never retried on {@code 429 quota}. {@code lanOnly} = 「仅发送给同一 Wi-Fi 的设备」.
     */
    public SendResult send(String kind, String mime, byte[] raw, String target, int ttl, boolean lanOnly) {
        Group g = group;
        if (g == null) return new SendResult(Outcome.FAILED, null, null);
        String what = "image".equals(kind) ? "图片" : "文本";
        if (raw.length > V3Crypto.MAX_RAW_BYTES) {
            notifyQuota("max_raw_" + kind, what + " " + V3Net.formatSize(raw.length) + "，超过同步上限 12 MB，未发送到其他设备");
            return new SendResult(Outcome.TOO_LARGE, null, "max_raw");
        }
        String sha = V3Crypto.b64u(V3Crypto.sha256(raw));
        long nowMs = System.currentTimeMillis();
        if (target == null && sha.equals(lastSentSha) && nowMs - lastSentAtMs <= LAST_SENT_DEBOUNCE_MS) {
            return new SendResult(Outcome.SENT, lastRoute, null);   // §4.4 SHOULD (short debounce; allow re-copy after 10 s)
        }
        boolean relayAllowed = !lanOnly && !g.relay.isEmpty() && !g.relayClosed;
        Limits l = relayLimits;
        if (relayAllowed && l != null) {
            long cap = "image".equals(kind) ? l.maxImage : l.maxText;
            if (raw.length > cap) {   // §4.7 pre-check: before encryption, no network, no truncation, no retry
                String lanHint = lanPeers(target).isEmpty() ? "" : "（同一 Wi-Fi 下可发送更大的图片：可选「仅发送给同一 Wi-Fi 的设备」）";
                notifyQuota("precheck_" + kind, what + " " + V3Net.formatSize(raw.length) + "，超过中继上限 " + V3Net.formatSize(cap)
                        + "，未发送到其他设备。" + V3Net.WIFI_OR_SELF_HOST + lanHint);
                return new SendResult(Outcome.TOO_LARGE, null, kind);
            }
        }
        V3Crypto.Envelope env;
        try { env = makeEnvelope(kind, mime, raw, target, ttl); } catch (V3Crypto.V3Exception ex) { return new SendResult(Outcome.FAILED, null, null); }
        if (target == null) {
            lastSentSha = sha;
            lastSentAtMs = nowMs;
        }
        byte[] body = env.toBytes();
        int lanOk = postLan(body, target);
        if (target != null && lanOk > 0) { lastRoute = ROUTE_LAN_DIRECT; changed(); return new SendResult(Outcome.SENT, ROUTE_LAN_DIRECT, null); }
        if (relayAllowed) {
            V3Net.Endpoint ep = relayEndpoint(g);
            SendResult r = postClip(env, ep);
            if (r.outcome == Outcome.STALE) {     // §11 409: mailbox, re-encrypt at the new epoch, resend once
                fetchMailbox(ep);
                Group g2 = group;
                if (g2 != null && g2.epoch != env.keyEpoch) {
                    try { r = postClip(makeEnvelope(kind, mime, raw, target, ttl), relayEndpoint(g2)); } catch (V3Crypto.V3Exception ignored) {}
                }
            }
            if (r.outcome == Outcome.SENT) {
                lastRoute = lanOk > 0 ? ROUTE_LAN_DIRECT : ROUTE_RELAY;
                changed();
                return new SendResult(Outcome.SENT, lastRoute, null);
            }
            if (r.outcome == Outcome.QUOTA) return lanOk > 0 ? new SendResult(Outcome.SENT, ROUTE_LAN_DIRECT, null) : r;
            if (r.outcome == Outcome.FAILED && group != null) { crossNetworkUnavailable = true; changed(); }
        } else if (!g.isOwner() && !g.hub.isEmpty() && !(target != null && lanOk > 0)) {
            SendResult r = postClip(env, hubEndpoint(g));
            if (r.sent()) { lastRoute = "lan_hub"; return r; }
        }
        if (lanOk > 0) { lastRoute = ROUTE_LAN_DIRECT; changed(); return new SendResult(Outcome.SENT, ROUTE_LAN_DIRECT, null); }
        return new SendResult(Outcome.FAILED, null, null);
    }

    /**
     * Control-plane send (§18.2): ephemeral {@code kind} body (e.g. {@code "pin"}) with ttl 60 s under
     * {@code meta_kind:"text"}. Unlike {@link #send} it never updates {@code lastSentSha}, never runs §4.4
     * clip dedup, never surfaces §11.1 quota notices and never retries a {@code 429}; a {@code 409} refreshes
     * the mailbox once and reports STALE so the caller can re-announce at the new epoch.
     */
    public SendResult sendControl(String kind, byte[] raw, String target) {
        return sendControl(group, kind, raw, target);
    }

    SendResult sendControl(Group g, String kind, byte[] raw, String target) {
        if (g == null || group != g || (target != null && !g.inRoster(target))
                || raw.length > PinSyncCore.PIN_MAX_MSG_BYTES) return new SendResult(Outcome.FAILED, null, null);
        V3Crypto.Envelope env;
        try { env = makeEnvelope(g, kind, null, raw, target, PinSyncCore.PIN_TTL_SECONDS); }
        catch (V3Crypto.V3Exception ex) { return new SendResult(Outcome.FAILED, null, null); }
        byte[] body = env.toBytes();
        int lanOk = postLan(body, target);
        if (target != null && lanOk > 0) return new SendResult(Outcome.SENT, ROUTE_LAN_DIRECT, null);
        boolean relayAllowed = !g.relay.isEmpty() && !g.relayClosed;
        if (relayAllowed) {
            V3Net.Endpoint ep = relayEndpoint(g);
            SendResult r = postClipQuiet(env, ep);
            if (r.outcome == Outcome.STALE) {          // §18.10: fetch mailbox, then caller sends a digest
                fetchMailbox(ep);
                if (group != null && group.epoch != env.keyEpoch) return r;
            }
            if (r.outcome == Outcome.QUOTA) return lanOk > 0 ? new SendResult(Outcome.SENT, ROUTE_LAN_DIRECT, null) : r;
            if (r.outcome == Outcome.SENT) return new SendResult(Outcome.SENT, lanOk > 0 ? ROUTE_LAN_DIRECT : ROUTE_RELAY, null);
            if (r.outcome == Outcome.FAILED) return lanOk > 0 ? new SendResult(Outcome.SENT, ROUTE_LAN_DIRECT, null) : r;
        } else if (!g.isOwner() && !g.hub.isEmpty() && !(target != null && lanOk > 0)) {
            SendResult r = postClipQuiet(env, hubEndpoint(g));
            if (r.sent()) return r;
        }
        return lanOk > 0 ? new SendResult(Outcome.SENT, ROUTE_LAN_DIRECT, null) : new SendResult(Outcome.FAILED, null, null);
    }

    /** {@link #postClip} without user-facing quota notices (§18.10: PinSync 429s are counted, never toasted). */
    private SendResult postClipQuiet(V3Crypto.Envelope env, V3Net.Endpoint ep) {
        if (ep == null) return new SendResult(Outcome.FAILED, null, null);
        try {
            V3Net.Response r = ep.call("POST", "clip", "", env.toBytes(), false, false, 60000);
            if (r.status == 200) return new SendResult(Outcome.SENT, ep.prefix.isEmpty() ? "lan_hub" : ROUTE_RELAY, null);
            if (r.isQuota()) return new SendResult(Outcome.QUOTA, ep.prefix.isEmpty() ? "lan_hub" : ROUTE_RELAY, r.quotaLimit());
            if (r.status == 409 && "stale_epoch".equals(r.error())) return new SendResult(Outcome.STALE, ep.prefix.isEmpty() ? "lan_hub" : ROUTE_RELAY, null);
            if (handleRevokedResponse(env.roomId, env.senderDeviceId, r)) return new SendResult(Outcome.FAILED, null, null);
            return new SendResult(Outcome.FAILED, ep.prefix.isEmpty() ? "lan_hub" : ROUTE_RELAY, null);
        } catch (IOException e) {
            return new SendResult(Outcome.FAILED, ep.prefix.isEmpty() ? "lan_hub" : ROUTE_RELAY, null);
        }
    }

    private SendResult postClip(V3Crypto.Envelope env, V3Net.Endpoint ep) {
        if (ep == null) return new SendResult(Outcome.FAILED, null, null);
        try {
            V3Net.Response r = ep.call("POST", "clip", "", env.toBytes(), false, false, 60000);
            if (r.status == 200) return new SendResult(Outcome.SENT, ep.prefix.isEmpty() ? "lan_hub" : ROUTE_RELAY, null);
            if (r.isQuota()) {
                String limit = r.quotaLimit();
                Limits l = relayLimits;
                notifyQuota(limit, V3Net.quotaMessage(limit, l == null ? 0 : l.maxDevices));
                Group g = group;
                if (g != null && !g.relay.isEmpty()) { final String base = g.relay; exec.execute(() -> refreshRelayHealth(base)); }
                return new SendResult(Outcome.QUOTA, null, limit);
            }
            if (r.status == 409 && "stale_epoch".equals(r.error())) return new SendResult(Outcome.STALE, null, null);
            if (handleRevokedResponse(env.roomId, env.senderDeviceId, r)) return new SendResult(Outcome.FAILED, null, null);
            log("POST clip -> " + r.status + " " + r.error());
            return new SendResult(Outcome.FAILED, null, null);
        } catch (IOException e) {
            log("POST clip failed: " + e.getClass().getSimpleName());
            // A relay may refuse an oversize body by Content-Length before reading it (§10.5.2) and close the
            // connection mid-upload. Refresh the published limits: if this envelope exceeds them, it is a quota
            // refusal (shown once, never retried), not a network failure.
            Group g = group;
            if (g != null && !ep.prefix.isEmpty() && env.ciphertextDecodedLength() > 256 * 1024 && refreshRelayHealth(g.relay)) {
                Limits l = relayLimits;
                boolean image = "image".equals(env.metaKind);
                long cap = (image ? l.maxImage : l.maxText) + V3Crypto.ENVELOPE_OVERHEAD;
                if (env.ciphertextDecodedLength() > cap) {
                    String limit = image ? "max_image_bytes" : "max_text_bytes";
                    notifyQuota(limit, V3Net.quotaMessage(limit, l.maxDevices));
                    return new SendResult(Outcome.QUOTA, null, limit);
                }
            }
            return new SendResult(Outcome.FAILED, null, null);
        }
    }

    // ------------------------------------------------------------------ LAN fast path (§9.3, §9.4)

    private List<Device> lanPeers(String target) {
        List<Device> out = new ArrayList<>();
        Group g = group;
        for (Device d : online) {
            if (g != null && d.id.equals(g.deviceId)) continue;
            if (d.lanUrl != null && (target == null || d.id.equals(target))) out.add(d);
        }
        return out;
    }

    private List<Device> probedPeers(String target) {
        Group g = group;
        List<Device> out = new ArrayList<>();
        if (!lanDirectEnabled || g == null) return out;
        byte[] mac = g.groupKeys().groupMac;
        for (Device d : lanPeers(target)) {
            long now = System.currentTimeMillis();
            synchronized (probeCache) {
                long[] c = probeCache.get(d.id);
                if (c != null && d.lanUrl.equals(probeUrl.get(d.id)) && c[1] > now) {
                    if (c[0] == 1) out.add(d);
                    continue;
                }
            }
            boolean ok = hello(d.lanUrl, mac, g.roomId, d.id);
            synchronized (probeCache) {
                probeCache.put(d.id, new long[]{ok ? 1 : 0, now + (ok ? 30_000L : 60_000L)});
                probeUrl.put(d.id, d.lanUrl);
            }
            if (ok) out.add(d);
        }
        return out;
    }

    public void networkChanged() { synchronized (probeCache) { probeCache.clear(); } }

    /** {@code GET {lan_url}/api/lan/hello?n=} with a 250 ms timeout; verifies the group-MAC proof (§9.3). */
    public static boolean hello(String url, byte[] groupMac, String roomId, String peerId) {
        String n = V3Crypto.b64u(V3Crypto.random(16));
        HttpURLConnection c = null;
        try {
            c = (HttpURLConnection) new URL(url + "/api/lan/hello?n=" + n).openConnection(Proxy.NO_PROXY);
            c.setConnectTimeout(250);
            c.setReadTimeout(250);
            if (c.getResponseCode() != 200) return false;
            Map<String, Object> o = V3Crypto.parseObject(V3Net.readAll(c.getInputStream(), 4096));
            Object proof = o == null ? null : o.get("proof");
            return proof instanceof String && V3Crypto.equal(V3Crypto.utf8((String) proof),
                    V3Crypto.utf8(V3Crypto.lanHelloProof(groupMac, roomId, peerId, n)));
        } catch (Exception e) {
            return false;
        } finally {
            if (c != null) c.disconnect();
        }
    }

    private int postLan(byte[] body, String target) {
        List<Device> peers = probedPeers(target);
        if (peers.isEmpty()) return 0;
        Group g = group;
        if (g == null) return 0;
        byte[] mac = g.groupKeys().groupMac;
        AtomicInteger ok = new AtomicInteger();
        CountDownLatch latch = new CountDownLatch(peers.size());
        for (Device d : peers) {
            exec.execute(() -> {
                try {
                    V3Net.Endpoint ep = new V3Net.Endpoint(d.lanUrl, "", g.deviceId, mac, clock);
                    ep.grp = true;
                    if (ep.call("POST", "clip", "", body, false, false, 5000).status == 200) ok.incrementAndGet();
                } catch (Exception ignored) {
                } finally {
                    latch.countDown();
                }
            });
        }
        try { latch.await(6, TimeUnit.SECONDS); } catch (InterruptedException ignored) {}
        return ok.get();
    }

    // ------------------------------------------------------------------ direct inbox (§9.5; desktops / tests — phones do not run one)

    /** Serves {@code /api/health}, {@code /api/lan/hello}, {@code POST /api/clip}; everything else 404. */
    public V3Pairing.Answer handleDirect(String method, String path, String rawQuery, Map<String, String> headers, byte[] body) {
        Group g = group;
        if (g == null) return new V3Pairing.Answer(404, V3Pairing.err("not_found"));
        if ("GET".equals(method) && "/api/health".equals(path)) {
            return new V3Pairing.Answer(200, V3Crypto.utf8("{\"ok\":true,\"service\":\"polaclip-inbox\",\"protocol\":3,\"ts\":" + clock.now() + "}"));
        }
        if ("GET".equals(method) && "/api/lan/hello".equals(path)) {
            String q = rawQuery == null ? "" : rawQuery;
            if (!q.startsWith("n=") || q.indexOf('&') >= 0 || V3Crypto.b64uDecode(q.substring(2), 16) == null) {
                return new V3Pairing.Answer(400, V3Pairing.err("bad_request"));
            }
            String proof = V3Crypto.lanHelloProof(g.groupKeys().groupMac, g.roomId, g.deviceId, q.substring(2));
            return new V3Pairing.Answer(200, V3Crypto.utf8("{\"proof\":\"" + proof + "\"}"));
        }
        if (!"POST".equals(method) || !"/api/clip".equals(path)) return new V3Pairing.Answer(404, V3Pairing.err("not_found"));
        V3Pairing.Answer rejected = new V3Pairing.Answer(400, V3Crypto.utf8("{\"error\":\"rejected\"}"));
        Map<String, String> h = new HashMap<>();
        for (Map.Entry<String, String> e : headers.entrySet()) h.put(e.getKey().toLowerCase(Locale.ROOT), e.getValue());
        String dev = h.get("x-pola-device"), ts = h.get("x-pola-ts"), nonce = h.get("x-pola-nonce"), sig = h.get("x-pola-sig");
        if (!"3".equals(h.get("x-pola-ver")) || !"grp".equals(h.get("x-pola-auth")) || dev == null || ts == null || nonce == null || sig == null) return rejected;
        if (!V3Crypto.isHex32(dev) || dev.equals(g.deviceId) || !g.inRoster(dev) || V3Crypto.b64uDecode(nonce, 16) == null) return rejected;
        long t;
        try { t = Long.parseLong(ts); } catch (NumberFormatException e) { return rejected; }
        if (!V3Crypto.skewOk(t, clock.now())) return rejected;
        String key = dev + ":" + nonce;
        synchronized (inboxNonces) {
            long now = System.currentTimeMillis();
            Iterator<Map.Entry<String, Long>> it = inboxNonces.entrySet().iterator();
            while (it.hasNext()) if (it.next().getValue() < now) it.remove();
            if (inboxNonces.containsKey(key)) return rejected;
            byte[] want = V3Crypto.hmac(g.groupKeys().groupMac, V3Crypto.canonical(V3Crypto.LABEL_REQ, "POST", path, rawQuery, dev, t, nonce, body));
            if (!V3Crypto.equal(want, V3Crypto.b64uDecode(sig, 32))) return rejected;
            inboxNonces.put(key, now + 120_000L);
        }
        if (!"ok".equals(V3Crypto.classifyEnvelopeStrict(body))) return rejected;
        V3Crypto.Envelope e = V3Crypto.Envelope.parse(body);
        if (e == null || !e.senderDeviceId.equals(dev)) return rejected;
        return receive(body, ROUTE_LAN_DIRECT) ? new V3Pairing.Answer(200, V3Crypto.utf8("{\"ok\":true}")) : rejected;
    }

    // ================================================================== owner (§6.2–§6.6, §7, §10.1)

    public enum CreateResult { OK, NEEDS_RELAY, ADMIN_REQUIRED, QUOTA, PROTOCOL_MISMATCH, UNREACHABLE, FAILED }

    /** Creates a single-owner relay group ({@code room/init}). The relay comes from Settings / {@link RelayConfig}. */
    public CreateResult createGroup(String relay, String adminToken) {
        String base = V3Crypto.normalizeBase(relay);
        if (base == null) { lastActionMessage = RelayConfig.MISSING_RELAY_NOTICE; return CreateResult.NEEDS_RELAY; }
        if (!refreshRelayHealth(base)) {
            lastActionMessage = crossNetworkUnavailable ? "无法连接中继（" + CROSS_NETWORK_UNAVAILABLE + "）" : state;
            return crossNetworkUnavailable ? CreateResult.UNREACHABLE : CreateResult.PROTOCOL_MISMATCH;
        }
        Group g = new Group();
        g.roomId = V3Crypto.randomHex32();
        g.deviceId = V3Crypto.randomHex32();
        g.deviceSecret = V3Crypto.random(32);
        g.groupSecret = V3Crypto.random(32);
        g.ownerSecret = V3Crypto.random(32);
        g.ownerDeviceId = g.deviceId;
        g.epoch = 1;
        g.rosterRev = 1;
        g.relay = base;
        g.roster.add(new V3Crypto.RosterEntry(g.deviceId, cleanName(deviceName, "Android"), platform, "owner"));
        V3Crypto.DeviceKeys dk = g.deviceKeys();
        V3Net.Endpoint ep = relayEndpoint(g);
        String t = adminToken == null ? "" : adminToken.trim();
        if (!t.isEmpty()) {
            ep.adminKey = V3Crypto.b64uDecode(t, 32);
            if (ep.adminKey == null) { lastActionMessage = "中继管理口令格式不正确"; return CreateResult.ADMIN_REQUIRED; }
        }
        String body = "{\"owner_auth\":\"" + V3Crypto.b64u(g.ownerKeys().authRelay) + "\",\"device\":{\"device_id\":\"" + g.deviceId
                + "\",\"relay_auth_key\":\"" + V3Crypto.b64u(dk.relayAuth) + "\"},\"epoch\":1}";
        try {
            V3Net.Response r = ep.call("POST", "room/init", "", V3Crypto.utf8(body), false, ep.adminKey != null, 15000);
            if (r.status == 403 && "admin_required".equals(r.error())) { lastActionMessage = "需要中继管理口令"; return CreateResult.ADMIN_REQUIRED; }
            if (r.isQuota()) { lastActionMessage = V3Net.quotaMessage(r.quotaLimit(), 0); return CreateResult.QUOTA; }
            if (r.status != 201) { lastActionMessage = "创建同步组失败（HTTP " + r.status + "）"; return CreateResult.FAILED; }
        } catch (IOException e) {
            crossNetworkUnavailable = true;
            lastActionMessage = "无法连接中继（" + CROSS_NETWORK_UNAVAILABLE + "）";
            return CreateResult.UNREACHABLE;
        }
        replaceGroup(g);
        lastActionMessage = "已创建同步组（E2EE 中继）";
        return CreateResult.OK;
    }

    private void replaceGroup(Group g) {
        generation.incrementAndGet();
        closeStream();
        synchronized (writeLock) {
            replay = new V3Crypto.ReplayGuard();
            lastStreamId = null;
            resetCatchUpAndSkew();
            if (!setGroup(g)) log("new group credentials could not be persisted");
        }
        start();
    }

    /** Opens the 120 s invite window (relay slot). Returns false when not allowed (not owner, full, unreachable). */
    public boolean openPairingWindow() {
        Group g = group;
        if (g == null || !g.isOwner()) return false;
        Limits l = relayLimits;
        if (l != null && l.maxDevices > 0 && g.activeMembers().size() + 1 >= l.maxDevices) {
            pairingMessage = V3Net.quotaMessage("max_devices_per_room", l.maxDevices);
            changed();
            return false;
        }
        byte[] invite = V3Crypto.random(32), sid = V3Crypto.random(16);
        V3Pairing.Window w = new V3Pairing.Window(invite, System.currentTimeMillis());
        w.lanEnabled = false;                 // phones run no LAN hub: invite (QR / link) only
        long exp = w.expiresAtMs / 1000L;
        if (g.relay.isEmpty() || g.relayClosed) { pairingMessage = RelayConfig.MISSING_RELAY_NOTICE; changed(); return false; }
        V3Net.Endpoint ep = relayEndpoint(g);
        String body = "{\"sid\":\"" + V3Crypto.b64u(sid) + "\",\"slot_token_hash\":\"" + V3Crypto.slotTokenHash(w.slotToken)
                + "\",\"expires_in\":" + V3Crypto.PAIR_WINDOW_SECONDS + "}";
        try {
            V3Net.Response r = ep.call("POST", "pair/slots", V3Crypto.utf8(body), true);
            if (r.isQuota()) { pairingMessage = V3Net.quotaMessage(r.quotaLimit(), l == null ? 0 : l.maxDevices); changed(); return false; }
            if (r.status != 201) { pairingMessage = "打开添加窗口失败（HTTP " + r.status + "）"; changed(); return false; }
        } catch (IOException e) {
            pairingMessage = CROSS_NETWORK_UNAVAILABLE;
            changed();
            return false;
        }
        V3Crypto.PairUri u = new V3Crypto.PairUri();
        u.via = "relay";
        u.relay = g.relay;
        u.room = g.roomId;
        u.sid = sid;
        u.inviteToken = invite;
        u.exp = exp;
        u.name = cleanName(deviceName, "Android");
        synchronized (relayWaits) { relayWaits.clear(); }
        inviteSid = V3Crypto.b64u(sid);
        window = w;
        inviteUri = u.toString();
        pairingMessage = null;
        changed();
        return true;
    }

    public V3Pairing.Window pairingWindow() { return window; }

    public void closePairingWindow() {
        V3Pairing.Window w = window;
        if (w != null) w.close();
        finishPairingWindow();
    }

    private void finishPairingWindow() {
        Group g = group;
        inviteUri = "";
        pendingPairSession = null;
        pendingPairLabel = null;
        String sid = inviteSid;
        if (g != null && !g.relay.isEmpty()) {
            V3Net.Endpoint ep = relayEndpoint(g);
            exec.execute(() -> {
                flushRelayWaits(ep);
                if (!sid.isEmpty()) try { ep.call("DELETE", "pair/slots/" + sid, null, true); } catch (IOException ignored) {}
            });
        }
        changed();
    }

    /** Relay pairing: {@code event: pair {sid, step, req_id, body}} → {@code /respond}. */
    private void handleRelayPair(Map<String, Object> o, V3Net.Endpoint ep) {
        V3Pairing.Window w = window;
        Object sid = o.get("sid"), step = o.get("step"), reqId = o.get("req_id"), bodyObj = o.get("body");
        if (w == null || !(sid instanceof String) || !sid.equals(inviteSid) || !(step instanceof String) || !(reqId instanceof String)
                || bodyObj == null) return;
        byte[] body = V3Crypto.utf8(MiniJson.stringify(bodyObj));
        long now = System.currentTimeMillis();
        V3Pairing.Answer a;
        switch ((String) step) {
            case "commit": a = w.commit(body, "invite", w.slotToken, now); break;   // relay already verified the slot token
            case "reveal": a = w.reveal(body, "invite", now); changed(); break;
            case "wait": {
                Object session = MiniJson.asObject(bodyObj).get("session_id");
                if (!(session instanceof String)) return;
                a = w.waitAnswer((String) session, now);
                if (a == null) { synchronized (relayWaits) { relayWaits.put((String) session, (String) reqId); } return; }
                break;
            }
            default: return;
        }
        respond(ep, (String) sid, (String) reqId, a);
    }

    private void flushRelayWaits(V3Net.Endpoint ep) {
        V3Pairing.Window w = window;
        if (w == null) return;
        Map<String, String> copy;
        synchronized (relayWaits) { copy = new HashMap<>(relayWaits); }
        for (Map.Entry<String, String> e : copy.entrySet()) {
            V3Pairing.Answer a = w.waitAnswer(e.getKey(), System.currentTimeMillis());
            if (a != null) {
                synchronized (relayWaits) { relayWaits.remove(e.getKey()); }
                respond(ep, inviteSid, e.getValue(), a);
            }
        }
    }

    private void respond(V3Net.Endpoint ep, String sid, String reqId, V3Pairing.Answer a) {
        byte[] b = V3Crypto.concat(V3Crypto.utf8("{\"req_id\":" + V3Crypto.jsonString(reqId) + ",\"status\":" + a.status + ",\"body\":"),
                a.body, V3Crypto.utf8("}"));
        try {
            V3Net.Response r = ep.call("POST", "pair/" + sid + "/respond", b, true);
            if (r.status != 200) log("pair respond " + a.status + " -> " + r.status + " " + r.error());
        } catch (IOException e) {
            log("pair respond failed: " + e.getClass().getSimpleName());
        }
    }

    /** §7.3: a SAS match does NOT enroll — it parks the session until the owner taps allow / deny. */
    private volatile String pendingPairSession;
    private volatile String pendingPairLabel;

    /** Non-null while a SAS-matched joiner awaits the owner's allow / deny (§7.3). */
    public String pendingPairLabel() { return pendingPairLabel; }

    /** The owner types the joiner's 6 digits (§7.3). A match only asks for confirmation — see {@link #confirmPairSas}. */
    public boolean enterSas(String input) {
        V3Pairing.Window w = window;
        if (V3Crypto.normalizeSas(input) == null) { pairingMessage = "请输入 6 位数字校验码"; changed(); return false; }
        if (w == null) { pairingMessage = "配对窗口已关闭"; changed(); return false; }
        V3Pairing.Window.SasResult r = w.enterSas(input, System.currentTimeMillis());
        if (r.matched == null) {
            if (r.closed) {
                pairingMessage = r.remaining == 0 ? "校验码连续 3 次不一致，已关闭配对；如非本人操作请检查网络" : "配对窗口已关闭";
                finishPairingWindow();
            } else {
                pairingMessage = "校验码不一致，还可再试 " + r.remaining + " 次";
                changed();
            }
            return false;
        }
        pendingPairSession = r.matched;
        String plat = w.sessionPlatform(r.matched);
        pendingPairLabel = w.sessionName(r.matched) + (plat == null || plat.isEmpty() ? "" : " · " + plat);
        pairingMessage = null;
        changed();
        return false;    // nothing was added yet — SettingsActivity shows the §7.3 allow / deny dialog
    }

    /** §7.3 owner decision after a SAS match: allow enrolls + issues the grant; deny rejects the session. */
    public boolean confirmPairSas(boolean allow) {
        V3Pairing.Window w = window;
        String sid = pendingPairSession;
        pendingPairSession = null;
        pendingPairLabel = null;
        if (sid == null || w == null) { changed(); return false; }
        boolean ok = false;
        if (allow) {
            ok = enroll(w, sid);
        } else {
            w.deny(sid);
            pairingMessage = "已拒绝该设备加入";
        }
        finishPairingWindow();
        return ok;
    }

    private boolean enroll(V3Pairing.Window w, String sessionId) {
        synchronized (writeLock) {
            Group g0 = group;
            if (g0 == null || !g0.isOwner()) return false;
            Group g = g0.copy();
            String id = V3Crypto.randomHex32();
            byte[] secret = V3Crypto.random(32);
            String created = nowIso();
            String name = w.sessionName(sessionId), plat = w.sessionPlatform(sessionId);
            if (!g.relay.isEmpty() && !g.relayClosed) {
                V3Net.Endpoint ep = relayEndpoint(g);
                String body = "{\"device_id\":\"" + id + "\",\"relay_auth_key\":\""
                        + V3Crypto.b64u(V3Crypto.deviceKeys(g.roomId, id, secret).relayAuth) + "\",\"created_at\":\"" + created + "\"}";
                try {
                    V3Net.Response r = ep.call("POST", "devices/enroll", V3Crypto.utf8(body), true);
                    if (r.status != 201) {
                        w.deny(sessionId);
                        Limits l = relayLimits;
                        pairingMessage = r.isQuota() ? V3Net.quotaMessage("max_devices_per_room", l == null ? 0 : l.maxDevices)
                                : "添加设备失败（中继 HTTP " + r.status + "）";
                        return false;
                    }
                } catch (IOException e) {
                    w.deny(sessionId);
                    pairingMessage = "添加设备失败（" + CROSS_NETWORK_UNAVAILABLE + "）";
                    return false;
                }
            }
            Member m = new Member();
            m.deviceId = id; m.name = name; m.platform = plat; m.deviceSecret = secret; m.createdAt = created;
            g.members.add(m);
            g.roster.add(new V3Crypto.RosterEntry(id, name, plat, "member"));
            g.rosterRev += 1;
            List<V3Crypto.MailboxMsg> msgs = mailboxBatch(g, "roster", null, false, null);   // §6.3-4
            if (!setGroup(g)) {   // persist before the grant is issued (Audit #8)
                w.deny(sessionId);
                pairingMessage = "保存组凭据失败";
                return false;
            }
            if (!g.relay.isEmpty() && !g.relayClosed && !msgs.isEmpty()) {
                try {
                    V3Net.Response r = relayEndpoint(g).call("POST", "mailbox", V3Crypto.utf8("{\"messages\":[" + joinJson(msgs) + "]}"), true);
                    if (r.status != 200) log("roster mailbox -> " + r.status + " " + r.error());
                } catch (IOException e) { log("roster mailbox failed"); }
            }
            V3Crypto.Grant gr = new V3Crypto.Grant();
            gr.roomId = g.roomId; gr.relay = g.relay; gr.hub = ""; gr.deviceId = id; gr.deviceSecret = secret; gr.keyEpoch = g.epoch;
            gr.rosterRev = g.rosterRev; gr.groupSecret = g.groupSecret; gr.roster = g.roster; gr.ownerDeviceId = g.deviceId;
            gr.issuedAt = clock.now();
            if (!w.attachGrant(sessionId, gr)) return false;
            if (!g.relay.isEmpty()) flushRelayWaits(relayEndpoint(g));
            lastActionMessage = "已添加 " + name;
            pairingMessage = lastActionMessage;
            rebuildOnline();
            changed();
            return true;
        }
    }

    private static String joinJson(List<V3Crypto.MailboxMsg> msgs) {
        StringBuilder sb = new StringBuilder();
        for (int i = 0; i < msgs.size(); i++) { if (i > 0) sb.append(','); sb.append(msgs.get(i).json()); }
        return sb.toString();
    }

    /** Mailbox messages for every non-revoked member (+ optionally the owner itself). */
    private List<V3Crypto.MailboxMsg> mailboxBatch(Group g, String kind, byte[] groupSecret, boolean includeOwner, String excluding) {
        List<String[]> targets = new ArrayList<>();
        List<byte[]> secrets = new ArrayList<>();
        for (Member m : g.activeMembers()) {
            if (m.deviceId.equals(excluding)) continue;
            targets.add(new String[]{m.deviceId});
            secrets.add(m.deviceSecret);
        }
        if (includeOwner) { targets.add(new String[]{g.deviceId}); secrets.add(g.deviceSecret); }
        byte[] pt = V3Crypto.mailboxPlaintext(kind, g.epoch, g.rosterRev, groupSecret, g.roster, g.deviceId, clock.now());
        List<V3Crypto.MailboxMsg> out = new ArrayList<>();
        for (int i = 0; i < targets.size(); i++) {
            String id = targets.get(i)[0];
            V3Crypto.MailboxMsg m = new V3Crypto.MailboxMsg(kind, g.roomId, id, g.epoch, g.rosterRev);
            try {
                m.seal(V3Crypto.deviceKeys(g.roomId, id, secrets.get(i)).wrap, V3Crypto.random(12), pt);
                out.add(m);
            } catch (V3Crypto.V3Exception ignored) {}
        }
        return out;
    }

    /** Atomic single-owner kick: revoke + {@code next_epoch = epoch + 1} + rekey mailbox (§6.4). */
    public boolean kick(String deviceId) {
        Group g = group;
        if (g == null || !g.isOwner()) { lastActionMessage = "只有组主机可以断开设备"; return false; }
        if (deviceId.equals(g.ownerDeviceId)) { lastActionMessage = "不能断开组主机"; return false; }
        boolean member = false;
        for (Member m : g.activeMembers()) if (m.deviceId.equals(deviceId)) member = true;
        return member && rotate(deviceId, g);
    }

    private boolean rotate(String id, Group expected) {
        synchronized (writeLock) {
            Group g0 = group;
            if (g0 == null || !g0.isOwner() || g0.epoch >= 0xFFFFFFFFL
                    || g0.epoch != expected.epoch || !g0.roomId.equals(expected.roomId)
                    || !g0.deviceId.equals(expected.deviceId)) return false;
            if (g0.relay.isEmpty()) {
                lastActionMessage = RelayConfig.MISSING_RELAY_NOTICE;
                changed();
                return false;
            }
            if (g0.activeMembers().stream().noneMatch(m -> m.deviceId.equals(id))) return false;
            Group g = g0.copy();
            String name = g.nameOf(id) == null ? "设备" : g.nameOf(id);
            for (Member m : g.members) if (m.deviceId.equals(id)) m.revokedAt = nowIso();
            if (!g.revoked.contains(id)) g.revoked.add(id);
            g.roster.removeIf(r -> r.deviceId.equals(id));
            byte[] newSecret = V3Crypto.random(32);
            g.epoch += 1;
            g.rosterRev += 1;
            g.groupSecret = newSecret;
            List<V3Crypto.MailboxMsg> msgs = mailboxBatch(g, "rekey", newSecret, true, null);   // owner included: never empty
            if (!g.relay.isEmpty() && !g.relayClosed) {
                V3Net.Endpoint ep = relayEndpoint(g0);
                String batch = joinJson(msgs);
                try {
                    String rekey = "\"next_epoch\":" + g.epoch + ",\"mailbox\":[" + batch + "]}";
                    V3Net.Response r = ep.call("POST", "devices/kick",
                            V3Crypto.utf8("{\"device_id\":\"" + id + "\"," + rekey), true);
                    // If self-revocation won the race, only /epoch can rotate the remaining roster.
                    // The relay validates the next epoch and exact recipient coverage atomically.
                    if (r.status == 409 && "conflict".equals(r.error())) {
                        r = ep.call("POST", "epoch", V3Crypto.utf8("{" + rekey), true);
                    }
                    if (r.status != 200) {
                        lastActionMessage = "断开 " + name + " 失败（中继 HTTP " + r.status + " " + r.error() + "）";
                        changed();
                        return false;
                    }
                } catch (IOException e) {
                    lastActionMessage = "断开 " + name + " 失败（" + CROSS_NETWORK_UNAVAILABLE + "）";
                    changed();
                    return false;
                }
            }
            if (!setGroup(g)) {   // persist before reporting success (Audit #8)
                lastActionMessage = "保存组凭据失败，请重试";
                changed();
                return false;
            }
            synchronized (probeCache) { probeCache.clear(); }
            lastActionMessage = "已断开 " + name + "，组密钥已轮换（epoch " + g.epoch + "）";
        }
        Group current = group;
        if (current != null && !current.relay.isEmpty()) start();         // reconnect with the new epoch's lan_hint
        changed();
        return true;
    }

    // ================================================================== member: join / leave

    /**
     * Starts pairing in the background; the SAS appears in {@link #joinerSas}. The caller MUST have shown the §8.2
     * confirmation dialog first. {@code callback} gets the final message (may be null).
     */
    public void join(V3Pairing.Joiner j, Callback callback) {
        V3Pairing.Joiner old = joiner;
        if (old != null) old.cancelled = true;
        joiner = j;
        joining = true;
        joinerSas = null;
        joinStatus = "正在连接主机…";
        changed();
        exec.execute(() -> {
            Object st = j.start();
            if (st instanceof V3Pairing.Result) { finishJoin(j, (V3Pairing.Result) st, callback); return; }
            joinerSas = (String) st;
            joinStatus = "请在主机上输入校验码 " + V3Crypto.formatSas(joinerSas);
            changed();
            finishJoin(j, j.awaitGrant(), callback);
        });
    }

    public interface Callback { void done(boolean ok, String message); }

    private void finishJoin(V3Pairing.Joiner j, V3Pairing.Result r, Callback cb) {
        if (joiner != j) return;
        joiner = null;
        joining = false;
        String msg = V3Pairing.outcomeMessage(r);
        boolean ok = r.outcome == V3Pairing.Outcome.GRANTED;
        if (ok) adopt(r.grant);
        joinerSas = null;
        joinStatus = ok ? null : msg;
        lastActionMessage = msg;
        changed();
        if (cb != null) cb.done(ok, msg);
    }

    public void cancelJoin() {
        V3Pairing.Joiner j = joiner;
        if (j != null) j.cancelled = true;
        joiner = null;
        joining = false;
        joinerSas = null;
        joinStatus = null;
        changed();
    }

    /** Grant → local credentials (grant {@code relay} wins over Settings and the default constant, §11.1). */
    public void adopt(V3Crypto.Grant gr) {
        Group g = new Group();
        g.roomId = gr.roomId; g.deviceId = gr.deviceId; g.deviceSecret = gr.deviceSecret; g.groupSecret = gr.groupSecret;
        g.epoch = gr.keyEpoch; g.rosterRev = gr.rosterRev; g.roster = new ArrayList<>(gr.roster); g.ownerDeviceId = gr.ownerDeviceId;
        g.relay = gr.relay; g.hub = gr.hub;
        relayLimits = null;
        replaceGroup(g);
    }

    /** Member: self-revoke on the relay, then wipe. Owner: 「解散此组」 (local wipe only, §6.2). */
    public void leave() {
        Group g;
        synchronized (writeLock) {
            g = group;
            if (g == null || leavingGroup != null) {
                if (g == null) resetCatchUpAndSkew();
                return;
            }
            if (g.isOwner()) {
                wipe("已解散此组");
                return;
            }
            leavingGroup = g;
        }
        boolean notified = true;
        try {
            Map<String, Object> payload = new LinkedHashMap<>();
            payload.put("v", 3);
            payload.put("device_id", g.deviceId);
            payload.put("epoch", g.epoch);
            payload.put("proof", V3Crypto.leaveProof(g.deviceKeys().wrap, g.roomId, g.deviceId, g.epoch));
            SendResult leaveResult = sendControl(g, "leave", V3Crypto.utf8(MiniJson.stringify(payload)), g.ownerDeviceId);
            notified = leaveResult != null && leaveResult.sent();
            V3Net.Endpoint ep = controlEndpoint(g);
            if (ep != null) {
                try {
                    V3Net.Response response = ep.call("POST", "devices/leave", new byte[0], false);
                    notified = notified && response != null && response.status >= 200 && response.status < 300;
                } catch (IOException ignored) { notified = false; }
            }
        } finally {
            synchronized (writeLock) {
                leavingGroup = null;
                Group current = group;
                if (current != null && current.roomId.equals(g.roomId) && current.deviceId.equals(g.deviceId)) {
                    wipe("已退出同步组");
                    if (!notified) {
                        lastActionMessage = "未能通知 owner，请在 owner 设备上移除本设备";
                        changed();
                    }
                }
            }
        }
    }

    public List<String> diagnostics() {
        List<String> out = new ArrayList<>();
        Group g = group;
        out.add("protocol=3 group=" + (g == null ? "-" : g.roomId.substring(0, 8) + "… epoch=" + g.epoch + " rev=" + g.rosterRev
                + " owner=" + g.isOwner() + " roster=" + g.roster.size()));
        out.add("state=" + state + " connected=" + connected + " crossNetUnavailable=" + crossNetworkUnavailable + " route=" + lastRoute);
        Limits l = relayLimits;
        out.add("relay=" + (g == null || g.relay.isEmpty() ? "-" : g.relay) + " profile=" + (l == null ? "?" : l.profile)
                + " clockOffset=" + clock.offset() + "s");
        if (clockSkewNotice != null) out.add("skew: " + clockSkewNotice);
        return Collections.unmodifiableList(out);
    }
}
