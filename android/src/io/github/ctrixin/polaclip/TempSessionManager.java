package io.github.ctrixin.polaclip;

import android.content.Context;
import android.os.Handler;
import android.os.Looper;
import java.io.InputStream;
import java.net.HttpURLConnection;
import java.nio.charset.StandardCharsets;
import java.security.KeyPair;
import java.security.PrivateKey;
import java.util.ArrayList;
import java.util.Collections;
import java.util.HashMap;
import java.util.HashSet;
import java.util.List;
import java.util.Map;
import java.util.Set;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;

/** In-memory temporary room manager. It never reads or writes permanent sync credentials. */
public final class TempSessionManager {
    public static final class Member {
        public final String id, name, platform, pub;
        public final boolean host, online;

        Member(String id, String name, String platform, String pub, boolean host, boolean online) {
            this.id = id; this.name = name; this.platform = platform; this.pub = pub; this.host = host; this.online = online;
        }
    }

    public interface Listener { void onTempSessionChanged(); }

    private static final TempSessionManager INSTANCE = new TempSessionManager();
    public static TempSessionManager get() { return INSTANCE; }

    private final Handler main = new Handler(Looper.getMainLooper());
    private final ExecutorService io = Executors.newCachedThreadPool();
    private final List<Listener> listeners = new ArrayList<>();
    private final Set<String> seenClipIds = new HashSet<>();
    private volatile Context app;
    private volatile boolean active;
    private volatile boolean host;
    private volatile boolean connecting;
    private volatile boolean autoBidirectional;
    private volatile String relay = "";
    private volatile String sessionId = "";
    private volatile String code = "";
    private volatile String inviteLink = "";
    private volatile String memberId = "";
    private volatile String token = "";
    private volatile String hostId = "";
    private volatile String hostPub = "";
    private volatile long expiresAt;
    private volatile String statusMessage = "";
    private volatile String lastError = "";
    private volatile PrivateKey privateKey;
    private volatile byte[] roomKey;
    private volatile List<Member> members = Collections.emptyList();
    private volatile HttpURLConnection eventsConnection;

    private TempSessionManager() {}

    public void init(Context context) { app = context == null ? null : context.getApplicationContext(); }
    public boolean isActive() { return active; }
    public boolean isHost() { return host; }
    public boolean isConnecting() { return connecting; }
    public boolean isAutoBidirectional() { return autoBidirectional; }
    public void setAutoBidirectional(boolean value) { autoBidirectional = value; notifyChanged(); }
    public String getCode() { return code; }
    public String getInviteLink() { return inviteLink; }
    public String getSessionId() { return sessionId; }
    public long getExpiresAt() { return expiresAt; }
    public String getStatusMessage() { return statusMessage; }
    public String getLastError() { return lastError; }
    public List<Member> getMembers() { return members; }

    public void addListener(Listener listener) { synchronized (listeners) { if (!listeners.contains(listener)) listeners.add(listener); } }
    public void removeListener(Listener listener) { synchronized (listeners) { listeners.remove(listener); } }

    public void createSession(Context context, int ttlSeconds) {
        init(context);
        final int ttl = ttlSeconds == 7200 ? 7200 : 1800;
        if (active || connecting || app == null) return;
        connecting = true; lastError = "";
        relay = preferredRelay();
        KeyPair keys = V3Crypto.generateEcKeyPair();
        privateKey = keys.getPrivate();
        roomKey = V3Crypto.random(32);
        Map<String, Object> body = new HashMap<>();
        body.put("ttl_seconds", (long) ttl);
        body.put("host_name", SyncPrefs.getDeviceName(app));
        body.put("host_platform", "android");
        body.put("host_pub", V3Crypto.b64u(V3Crypto.publicBytes(keys.getPublic())));
        io.execute(() -> {
            try {
                Response r = request("POST", "/api/temp/create", body, false);
                if (r.status != 200 || r.json == null) throw new Exception("http");
                apply(r.json, true, roomKey);
                statusMessage = "临时房间已创建";
                startEvents();
            } catch (Exception e) {
                fail("创建临时房间失败");
            }
        });
    }

    public void joinByCode(Context context, String rawCode) {
        init(context);
        String normalized = TempCrypto.normalizeCode(rawCode);
        if (normalized.length() != 6) { fail("请输入 6 位临时互联代码"); return; }
        if (active || connecting || app == null) return;
        connecting = true; lastError = ""; relay = preferredRelay();
        KeyPair keys = V3Crypto.generateEcKeyPair();
        privateKey = keys.getPrivate();
        Map<String, Object> body = new HashMap<>();
        body.put("name", SyncPrefs.getDeviceName(app)); body.put("platform", "android");
        body.put("pub", V3Crypto.b64u(V3Crypto.publicBytes(keys.getPublic())));
        io.execute(() -> {
            try {
                Response r = request("POST", "/api/temp/code/" + normalized + "/join", body, false);
                if (r.status != 200 || r.json == null) throw new Exception("http");
                apply(r.json, false, null);
                statusMessage = "已加入，等待房主发送密钥";
                startEvents();
            } catch (Exception e) { fail("加入临时房间失败"); }
        });
    }

    public void joinByLink(Context context, String rawLink) {
        init(context);
        TempCrypto.Invite invite = TempCrypto.parseInviteLink(rawLink);
        if (invite == null) { fail("临时互联链接无效"); return; }
        if (active || connecting || app == null) return;
        connecting = true; lastError = ""; relay = invite.relay; roomKey = invite.roomKey;
        Map<String, Object> body = new HashMap<>();
        body.put("name", SyncPrefs.getDeviceName(app)); body.put("platform", "android");
        io.execute(() -> {
            try {
                Response r = request("POST", "/api/temp/" + invite.sessionId + "/join", body, false);
                if (r.status != 200 || r.json == null) throw new Exception("http");
                apply(r.json, false, invite.roomKey);
                startEvents();
            } catch (Exception e) { fail("加入临时链接失败"); }
        });
    }

    public void sendText(Context context, String text, boolean manual) {
        init(context);
        if (!active || text == null || text.trim().isEmpty() || (!manual && !autoBidirectional)) return;
        if (!manual && SyncEngine.isSecretBlocked(app, text)) { statusMessage = "检测到敏感内容，自动互传已拦截"; notifyChanged(); return; }
        Map<String, Object> inner = new HashMap<>();
        inner.put("kind", "text"); inner.put("text", text); inner.put("mime", ""); inner.put("data_b64", "");
        inner.put("sha256", V3Crypto.hex(V3Crypto.sha256(text.getBytes(StandardCharsets.UTF_8))));
        sendClip("text", inner);
    }

    public void sendImage(Context context, byte[] bytes, String mime, boolean manual) {
        init(context);
        if (!active || bytes == null || bytes.length == 0 || (!manual && !autoBidirectional)) return;
        Map<String, Object> inner = new HashMap<>();
        inner.put("kind", "image"); inner.put("text", ""); inner.put("mime", SyncEngine.normalizeMime(mime));
        inner.put("data_b64", V3Crypto.b64u(bytes));
        inner.put("sha256", V3Crypto.hex(V3Crypto.sha256(bytes)));
        sendClip("image", inner);
    }

    public void leaveOrClose() {
        if (!active || sessionId.isEmpty()) { clearState(); return; }
        String sid = sessionId;
        io.execute(() -> {
            try { request("POST", "/api/temp/" + sid + (host ? "/close" : "/leave"), new HashMap<>(), true); }
            catch (Exception ignored) {}
            clearState();
        });
    }

    /** Requests a host-only expiry extension when the relay exposes the additive endpoint. */
    public void extendSession(Context context, int ttlSeconds) {
        init(context);
        if (!active || !host) return;
        io.execute(() -> {
            try {
                Map<String, Object> body = new HashMap<>(); body.put("ttl_seconds", (long) (ttlSeconds == 7200 ? 7200 : 1800));
                Response r = request("POST", "/api/temp/" + sessionId + "/extend", body, true);
                if (r.status != 200 || r.json == null) throw new java.io.IOException("HTTP " + r.status);
                long expiry = MiniJson.lng(r.json, "expires_at", 0);
                if (expiry > 0) expiresAt = expiry * 1000L;
                statusMessage = "临时房间已续期";
            } catch (Exception e) { statusMessage = "当前中继暂不支持续期"; }
            notifyChanged();
        });
    }

    private void sendClip(String kind, Map<String, Object> inner) {
        byte[] key = roomKey;
        if (key == null) { statusMessage = "等待临时房间密钥就绪"; notifyChanged(); return; }
        io.execute(() -> {
            try {
                TempCrypto.Sealed sealed = TempCrypto.sealClip(V3Crypto.utf8(MiniJson.stringify(inner)), key, sessionId, memberId, kind);
                Map<String, Object> body = new HashMap<>();
                body.put("v", 1L); body.put("meta_kind", kind); body.put("nonce", sealed.nonce); body.put("ciphertext", sealed.sealed);
                request("POST", "/api/temp/" + sessionId + "/clip", body, true);
            } catch (Exception e) { statusMessage = "临时内容发送失败"; notifyChanged(); }
        });
    }

    private void startEvents() {
        io.execute(() -> {
            long backoff = 1500;
            while (active) {
                try {
                    HttpURLConnection c = open("GET", "/api/temp/" + sessionId + "/events", null, true);
                    eventsConnection = c;
                    int status = c.getResponseCode();
                    if (status == 404 || status == 401 || status == 403) { statusMessage = "临时房间已结束或失效"; clearState(); return; }
                    if (status != 200) throw new java.io.IOException("SSE " + status);
                    backoff = 1500;
                    try (InputStream in = c.getInputStream()) {
                        V3Net.readEvents(in, (event, data) -> { handleEvent(event, data); return active; });
                    }
                } catch (Exception e) {
                    if (!active) return;
                    statusMessage = "临时互联重连中…"; notifyChanged();
                    try { Thread.sleep(backoff); } catch (InterruptedException interrupted) { Thread.currentThread().interrupt(); return; }
                    backoff = Math.min(backoff * 2, 15000);
                } finally { eventsConnection = null; }
            }
        });
    }

    private void handleEvent(String event, String data) {
        Map<String, Object> o = V3Crypto.parseObject(data);
        if (o == null) return;
        switch (event) {
            case "ready":
                updateMembers(o.get("members"));
                Object grant = o.get("pending_key_grant");
                if (grant instanceof Map) openGrant(V3Crypto.parseObject(MiniJson.stringify(grant)));
                if (host && o.get("pending_joiners") instanceof List) {
                    for (Object item : MiniJson.asArray(o.get("pending_joiners"))) if (item instanceof Map) grantKey(MiniJson.asObject(item));
                }
                break;
            case "members": updateMembers(o.get("members")); break;
            case "member_joined": if (host) grantKey(o); break;
            case "key_grant": openGrant(o); break;
            case "clip": openClip(o); break;
            case "closed": clearState(); break;
            default: break;
        }
    }

    private void grantKey(Map<String, Object> o) {
        String id = MiniJson.str(o, "member_id", ""), pub = MiniJson.str(o, "pub", "");
        if (id.isEmpty() || pub.isEmpty() || privateKey == null || roomKey == null) return;
        try {
            byte[] peer = V3Crypto.b64uDecode(pub, 65);
            byte[] shared = V3Crypto.ecdh(privateKey, peer)[1];
            TempCrypto.Sealed sealed = TempCrypto.sealRoomKey(roomKey, shared, sessionId, id);
            Map<String, Object> body = new HashMap<>(); body.put("target_member_id", id);
            body.put("nonce", sealed.nonce); body.put("sealed_key", sealed.sealed);
            request("POST", "/api/temp/" + sessionId + "/key-grant", body, true);
        } catch (Exception ignored) {}
    }

    private void openGrant(Map<String, Object> o) {
        String target = MiniJson.str(o, "target_member_id", "");
        if (!memberId.equals(target) || privateKey == null) return;
        String pub = hostPub;
        for (Member m : members) if (m.host && !m.pub.isEmpty()) pub = m.pub;
        try {
            byte[] shared = V3Crypto.ecdh(privateKey, V3Crypto.b64uDecode(pub, 65))[1];
            roomKey = TempCrypto.openRoomKey(MiniJson.str(o, "nonce", ""), MiniJson.str(o, "sealed_key", ""), shared, sessionId, memberId);
            inviteLink = TempCrypto.buildInviteLink(relay, sessionId, roomKey);
            statusMessage = "临时房间密钥已就绪"; notifyChanged();
        } catch (Exception ignored) {}
    }

    private void openClip(Map<String, Object> o) {
        String id = MiniJson.str(o, "id", ""), sender = MiniJson.str(o, "sender_id", ""), kind = MiniJson.str(o, "meta_kind", "");
        byte[] key = roomKey;
        if (id.isEmpty() || sender.equals(memberId) || key == null || !seenClipIds.add(id)) return;
        try {
            byte[] inner = TempCrypto.openClip(MiniJson.str(o, "nonce", ""), MiniJson.str(o, "ciphertext", ""), key, sessionId, sender, kind);
            Map<String, Object> p = V3Crypto.parseObject(inner);
            String hash = MiniJson.str(p, "sha256", "");
            String name = MiniJson.str(o, "sender_name", "临时设备"), platform = MiniJson.str(o, "sender_platform", "");
            if ("text".equals(kind)) {
                String text = MiniJson.str(p, "text", "");
                if (hash.equals(V3Crypto.hex(V3Crypto.sha256(V3Crypto.utf8(text))))) SyncEngine.get().receiveTempText(app, text, name, platform);
            } else if ("image".equals(kind)) {
                byte[] image = V3Crypto.b64uDecode(MiniJson.str(p, "data_b64", ""));
                if (image != null && hash.equals(V3Crypto.hex(V3Crypto.sha256(image)))) {
                    SyncEngine.get().receiveTempImage(app, image, name, platform, MiniJson.str(p, "mime", "image/png"));
                }
            }
        } catch (Exception ignored) {}
    }

    private void apply(Map<String, Object> o, boolean asHost, byte[] key) {
        sessionId = MiniJson.str(o, "session_id", ""); code = TempCrypto.normalizeCode(MiniJson.str(o, "code", ""));
        memberId = MiniJson.str(o, "member_id", ""); token = MiniJson.str(o, "token", "");
        hostId = MiniJson.str(o, "host_id", ""); hostPub = MiniJson.str(o, "host_pub", "");
        expiresAt = MiniJson.lng(o, "expires_at", 0) * 1000L; host = asHost; roomKey = key;
        active = !sessionId.isEmpty() && !memberId.isEmpty() && !token.isEmpty(); connecting = false;
        inviteLink = key == null ? "" : TempCrypto.buildInviteLink(relay, sessionId, key);
        updateMembers(o.get("members")); notifyChanged();
    }

    private void updateMembers(Object raw) {
        List<Member> next = new ArrayList<>();
        if (raw instanceof List) for (Object item : MiniJson.asArray(raw)) if (item instanceof Map) {
            Map<String, Object> m = MiniJson.asObject(item);
            next.add(new Member(MiniJson.str(m, "member_id", ""), MiniJson.str(m, "name", ""), MiniJson.str(m, "platform", ""),
                    MiniJson.str(m, "pub", ""), MiniJson.bool(m, "is_host", false), MiniJson.bool(m, "online", false)));
        }
        members = next; notifyChanged();
    }

    private Response request(String method, String path, Map<String, Object> body, boolean auth) throws Exception {
        byte[] bytes = V3Crypto.utf8(MiniJson.stringify(body));
        HttpURLConnection c = open(method, path, bytes, auth);
        int status = c.getResponseCode();
        InputStream in = status >= 400 ? c.getErrorStream() : c.getInputStream();
        byte[] raw = V3Net.readAll(in, 18 * 1024 * 1024);
        c.disconnect();
        return new Response(status, V3Crypto.parseObject(raw));
    }

    private HttpURLConnection open(String method, String path, byte[] body, boolean auth) throws Exception {
        Map<String, String> headers = new HashMap<>();
        if (auth) {
            headers.put("X-Pola-Temp-Member", memberId);
            headers.put("X-Pola-Temp-Token", token);
        }
        return V3Net.connect(relay + path, method, headers, body, 8000, 45000);
    }

    private String preferredRelay() {
        Context c = app;
        return c == null ? RelayConfig.DEFAULT_RELAY_URL : RelayConfig.effectiveRelay(null, SyncPrefs.getRelayUrl(c));
    }

    private void fail(String message) { main.post(() -> { connecting = false; lastError = message; notifyChanged(); }); }

    private void clearState() {
        HttpURLConnection c = eventsConnection; if (c != null) c.disconnect();
        active = false; connecting = false; host = false; autoBidirectional = false;
        if (roomKey != null) java.util.Arrays.fill(roomKey, (byte) 0);
        roomKey = null; privateKey = null; relay = ""; sessionId = ""; code = ""; inviteLink = "";
        memberId = ""; token = ""; hostId = ""; hostPub = ""; expiresAt = 0; members = Collections.emptyList(); seenClipIds.clear();
        notifyChanged();
    }

    private void notifyChanged() {
        if (Looper.myLooper() != Looper.getMainLooper()) { main.post(this::notifyChanged); return; }
        synchronized (listeners) { for (Listener l : new ArrayList<>(listeners)) l.onTempSessionChanged(); }
    }

    private static final class Response {
        final int status; final Map<String, Object> json;
        Response(int status, Map<String, Object> json) { this.status = status; this.json = json; }
    }
}
