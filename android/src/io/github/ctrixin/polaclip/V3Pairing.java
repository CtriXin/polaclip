package io.github.ctrixin.polaclip;

import java.io.IOException;
import java.security.KeyPair;
import java.util.ArrayList;
import java.util.HashMap;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;

/**
 * §7 pairing: the owner's 120 s window (separate 3-commit quotas for {@code lan} / {@code invite}, slot token,
 * 30 s reveal deadline, one SAS input with ≤ 3 attempts against a single-mode candidate set — N2 / N3) and the
 * joiner's commit → reveal → SAS → wait flow. Pure Java.
 */
public final class V3Pairing {
    private V3Pairing() {}

    static byte[] err(String code) { return V3Crypto.utf8("{\"error\":\"" + code + "\"}"); }

    public static final class Answer {
        public final int status;
        public final byte[] body;
        Answer(int status, byte[] body) { this.status = status; this.body = body; }
    }

    // ================================================================== host window

    public static final class Window {
        enum Decision { PENDING, APPROVED, DENIED }

        static final class Session {
            String id, mode, name, platform;
            byte[] commit, sid, nH, th, kSeal, proofH;
            KeyPair eH;
            long createdMs;
            boolean verified;
            String sas = "";
            Decision decision = Decision.PENDING;
        }

        public final byte[] inviteToken, slotToken;
        public final long expiresAtMs;
        private boolean open = true;
        private final Map<String, Integer> commits = new HashMap<>();
        private int sasFailures = 0;
        private final Map<String, Session> sessions = new LinkedHashMap<>();
        private final Map<String, byte[]> grants = new HashMap<>();
        public boolean lanEnabled = true;

        public Window(byte[] inviteToken, long nowMs) {
            this.inviteToken = inviteToken;
            slotToken = inviteToken == null ? null : V3Crypto.slotToken(inviteToken);
            expiresAtMs = nowMs + V3Crypto.PAIR_WINDOW_SECONDS * 1000L;
            commits.put("lan", 0);
            commits.put("invite", 0);
        }

        public synchronized boolean isOpen() { return open; }
        public synchronized int remainingSasAttempts() { return Math.max(0, V3Crypto.SAS_ATTEMPTS - sasFailures); }
        public synchronized int commitCount(String mode) { return commits.get(mode); }

        public synchronized void tick(long nowMs) { if (nowMs >= expiresAtMs) close(); }

        public synchronized void close() {
            open = false;
            for (Session s : sessions.values()) if (s.decision == Decision.PENDING) s.decision = Decision.DENIED;
        }

        /** §7.1 admission; 200 = accepted and quota charged. */
        public synchronized int admitCommit(String mode, byte[] token, long nowMs) {
            tick(nowMs);
            if (!open) return 404;
            if ("invite".equals(mode)) {
                if (slotToken == null || token == null || !V3Crypto.equal(slotToken, token)) return 404;
            } else if ("lan".equals(mode)) {
                if (!lanEnabled) return 404;
                if (token != null) return 400;
            } else return 400;
            int c = commits.get(mode);
            if (c >= V3Crypto.COMMIT_QUOTA_PER_MODE) return 429;
            commits.put(mode, c + 1);
            return 200;
        }

        public synchronized Answer commit(byte[] body, String routeMode, byte[] token, long nowMs) {
            Map<String, Object> o = V3Crypto.parseObject(body);
            if (o == null) return new Answer(400, err("bad_request"));
            for (String k : o.keySet()) {
                if (!k.equals("v") && !k.equals("commit") && !k.equals("name") && !k.equals("platform") && !k.equals("mode")) {
                    return new Answer(400, err("unknown_field"));
                }
            }
            Long v = V3Crypto.jlong(o.get("v"));
            Object c = o.get("commit"), n = o.get("name"), p = o.get("platform"), m = o.get("mode");
            byte[] commit = c instanceof String ? V3Crypto.b64uDecode((String) c, 32) : null;
            if (v == null || v != 3 || commit == null || !(n instanceof String) || ((String) n).isEmpty()
                    || V3Crypto.utf8((String) n).length > V3Crypto.MAX_PAIR_NAME || !(p instanceof String)
                    || !V3Crypto.PLATFORMS.contains(p) || !routeMode.equals(m)) {
                return open ? new Answer(400, err("bad_request")) : new Answer(404, err("not_found"));
            }
            int st = admitCommit(routeMode, token, nowMs);
            if (st == 429) return new Answer(429, err("pair_quota"));
            if (st == 404) return new Answer(404, err("not_found"));
            if (st != 200) return new Answer(st, err("bad_request"));
            Session s = new Session();
            s.sid = V3Crypto.random(16);
            s.id = V3Crypto.b64u(s.sid);
            s.mode = routeMode;
            s.commit = commit;
            s.name = (String) n;
            s.platform = (String) p;
            s.eH = V3Crypto.generateEcKeyPair();
            s.nH = V3Crypto.random(16);
            s.createdMs = nowMs;
            sessions.put(s.id, s);
            String resp = "{\"session_id\":\"" + s.id + "\",\"EH\":\"" + V3Crypto.b64u(V3Crypto.publicBytes(s.eH.getPublic()))
                    + "\",\"nH\":\"" + V3Crypto.b64u(s.nH) + "\",\"expires_in\":30}";
            return new Answer(200, V3Crypto.utf8(resp));
        }

        public synchronized Answer reveal(byte[] body, String routeMode, long nowMs) {
            tick(nowMs);
            if (!open) return new Answer(404, err("not_found"));
            Map<String, Object> o = V3Crypto.parseObject(body);
            if (o == null) return new Answer(400, err("bad_request"));
            for (String k : o.keySet()) {
                if (!k.equals("session_id") && !k.equals("EJ") && !k.equals("nJ") && !k.equals("proof_J")) return new Answer(400, err("unknown_field"));
            }
            Object sidO = o.get("session_id");
            Session s = sidO instanceof String ? sessions.get(sidO) : null;
            byte[] ej = o.get("EJ") instanceof String ? V3Crypto.b64uDecode((String) o.get("EJ"), 65) : null;
            byte[] nj = o.get("nJ") instanceof String ? V3Crypto.b64uDecode((String) o.get("nJ"), 16) : null;
            byte[] pj = o.get("proof_J") instanceof String ? V3Crypto.b64uDecode((String) o.get("proof_J"), 32) : null;
            if (s == null || !s.mode.equals(routeMode) || ej == null || nj == null || pj == null) return new Answer(400, err("bad_request"));
            if (s.verified || s.decision != Decision.PENDING || nowMs - s.createdMs > 30_000L) {
                s.decision = Decision.DENIED;
                return new Answer(410, err("expired"));
            }
            byte[][] z;
            try {
                if (!V3Crypto.equal(V3Crypto.pairCommit(ej, nj), s.commit)) throw new V3Crypto.V3Exception("commit");
                z = V3Crypto.ecdh(s.eH.getPrivate(), ej);     // validates EJ on the curve
            } catch (V3Crypto.V3Exception e) {
                s.decision = Decision.DENIED;
                return new Answer(401, err("auth"));
            }
            byte[] eh = V3Crypto.publicBytes(s.eH.getPublic());
            byte[] th = V3Crypto.transcript(s.sid, eh, s.nH, ej, nj, s.name, s.platform, s.mode);
            byte[] S = "invite".equals(s.mode) ? (inviteToken == null ? new byte[0] : inviteToken) : new byte[0];
            byte[][] k = V3Crypto.pairKeys(th, z[1], S);
            if (!V3Crypto.equal(V3Crypto.proofJ(k[1], th), pj)) {
                s.decision = Decision.DENIED;
                return new Answer(401, err("auth"));
            }
            s.verified = true;
            s.th = th;
            s.kSeal = k[0];
            s.sas = V3Crypto.sas(th, z[1]);
            s.proofH = V3Crypto.proofH(k[1], th);
            return new Answer(202, V3Crypto.utf8("{\"status\":\"awaiting_confirmation\",\"proof_H\":\"" + V3Crypto.b64u(s.proofH) + "\"}"));
        }

        public static final class SasResult {
            public final String matched;
            public final boolean closed;
            public final int remaining;
            SasResult(String m, boolean c, int r) { matched = m; closed = c; remaining = r; }
        }

        /** The owner types the 6 digits shown on the new device (§7.3, N3). */
        public synchronized SasResult enterSas(String input, long nowMs) {
            tick(nowMs);
            String sas = V3Crypto.normalizeSas(input);
            if (!open || sas == null) return new SasResult(null, !open, remainingSasAttempts());
            List<Session> live = new ArrayList<>(), invites = new ArrayList<>(), lans = new ArrayList<>();
            for (Session s : sessions.values()) if (s.verified && s.decision == Decision.PENDING) live.add(s);
            for (Session s : live) (s.mode.equals("invite") ? invites : lans).add(s);
            List<Session> candidates = invites.isEmpty() ? lans : invites;
            List<Session> matches = new ArrayList<>();
            for (Session s : candidates) if (V3Crypto.equal(V3Crypto.utf8(s.sas), V3Crypto.utf8(sas))) matches.add(s);
            if (matches.size() == 1) {
                Session m = matches.get(0);
                m.decision = Decision.APPROVED;
                open = false;
                for (Session s : sessions.values()) if (s != m && s.decision == Decision.PENDING) s.decision = Decision.DENIED;
                return new SasResult(m.id, true, remainingSasAttempts());
            }
            if (matches.size() >= 2) {
                close();
                return new SasResult(null, true, 0);
            }
            sasFailures++;
            if (sasFailures >= V3Crypto.SAS_ATTEMPTS) close();
            return new SasResult(null, !open, remainingSasAttempts());
        }

        public synchronized String sessionName(String id) {
            Session s = sessions.get(id);
            return s == null ? null : s.name;
        }

        public synchronized String sessionPlatform(String id) {
            Session s = sessions.get(id);
            return s == null ? null : s.platform;
        }

        public synchronized boolean attachGrant(String sessionId, V3Crypto.Grant grant) {
            Session s = sessions.get(sessionId);
            if (s == null || s.decision != Decision.APPROVED) return false;
            try {
                byte[] nonce = V3Crypto.random(12);
                byte[] sealed = V3Crypto.sealGrant(s.kSeal, s.th, nonce, grant.json());
                grants.put(sessionId, V3Crypto.utf8("{\"nonce\":\"" + V3Crypto.b64u(nonce) + "\",\"sealed\":\"" + V3Crypto.b64u(sealed) + "\"}"));
                return true;
            } catch (V3Crypto.V3Exception e) {
                return false;
            }
        }

        public synchronized void deny(String sessionId) {
            Session s = sessions.get(sessionId);
            if (s != null) s.decision = Decision.DENIED;
        }

        /** {@code GET …/wait?session_id=} answer now, or null while pending. */
        public synchronized Answer waitAnswer(String sessionId, long nowMs) {
            Session s = sessions.get(sessionId);
            if (s == null) return new Answer(404, err("not_found"));
            switch (s.decision) {
                case APPROVED: {
                    byte[] g = grants.get(sessionId);
                    return g == null ? null : new Answer(200, g);
                }
                case DENIED:
                    return new Answer(403, err("denied"));
                default:
                    if (nowMs >= expiresAtMs) return new Answer(410, err("expired"));
                    return open ? null : new Answer(403, err("denied"));
            }
        }

        /** Verified sessions awaiting the owner's SAS ("name (platform)"). */
        public synchronized List<String> pendingNames() {
            List<String> out = new ArrayList<>();
            for (Session s : sessions.values()) if (s.verified && s.decision == Decision.PENDING) out.add(s.name + " (" + s.platform + ")");
            return out;
        }

        /** Test hook mirroring {@code cases.pair_window} sessions. */
        public synchronized String testInsertSession(String mode, String sas, boolean verified) {
            Session s = new Session();
            s.sid = V3Crypto.random(16);
            s.id = V3Crypto.b64u(s.sid);
            s.mode = mode;
            s.sas = sas;
            s.verified = verified;
            s.name = "t";
            s.platform = "android";
            s.createdMs = System.currentTimeMillis();
            sessions.put(s.id, s);
            return s.id;
        }
    }

    // ================================================================== joiner

    public enum Outcome { GRANTED, DENIED, EXPIRED, QUOTA, NOT_FOUND, FAILED, CANCELLED }

    public static final class Result {
        public final Outcome outcome;
        public final V3Crypto.Grant grant;
        public final String detail;
        Result(Outcome o, V3Crypto.Grant g, String d) { outcome = o; grant = g; detail = d; }
    }

    /** Joiner side of §7.3 over a relay invite slot, LAN hub {@code lan} endpoints or LAN hub {@code invite} endpoints. */
    public static final class Joiner {
        public final String name, platform, mode;
        /** e.g. {@code https://relay.example.com/r/<room>/api/pair/<sid>} or {@code http://192.168.1.20:8766/api/pair}. */
        public final String pairBase;
        final byte[] secret, slotToken;
        final KeyPair eJ = V3Crypto.generateEcKeyPair();
        final byte[] nJ = V3Crypto.random(16);
        private byte[] th, kSeal;
        private String sessionId;
        public volatile boolean cancelled;

        public Joiner(String name, String platform, String mode, byte[] inviteToken, String pairBase) {
            String n = name == null ? "Android" : name.trim();
            while (V3Crypto.utf8(n).length > V3Crypto.MAX_PAIR_NAME) n = n.substring(0, n.length() - 1);
            this.name = n.isEmpty() ? "Android" : n;
            this.platform = platform;
            this.mode = mode;
            this.pairBase = pairBase;
            secret = "invite".equals(mode) && inviteToken != null ? inviteToken : new byte[0];
            slotToken = "invite".equals(mode) && inviteToken != null ? V3Crypto.slotToken(inviteToken) : null;
        }

        public static Joiner forUri(V3Crypto.PairUri u, String name, String platform) {
            String base = "relay".equals(u.via) ? u.relay + "/r/" + u.room + "/api/pair/" + V3Crypto.b64u(u.sid)
                    : u.hub + "/api/pair/" + V3Crypto.b64u(u.sid);
            return new Joiner(name, platform, "invite", u.inviteToken, base);
        }

        public static Joiner forLanHost(String hubBase, String name, String platform) {
            return new Joiner(name, platform, "lan", null, hubBase + "/api/pair");
        }

        private V3Net.Response request(String method, String suffix, byte[] body, int timeoutMs) throws IOException {
            Map<String, String> h = new HashMap<>();
            if (slotToken != null) h.put("X-Pola-Slot-Token", V3Crypto.b64u(slotToken));
            return V3Net.request(pairBase + suffix, method, h, body, 8000, timeoutMs);
        }

        /** commit → reveal; returns the 6-digit SAS to display, or a failure result (never null on failure). */
        public Object start() {
            try {
                byte[] ej = V3Crypto.publicBytes(eJ.getPublic());
                byte[] commit = V3Crypto.pairCommit(ej, nJ);
                String cbody = "{\"v\":3,\"commit\":\"" + V3Crypto.b64u(commit) + "\",\"name\":" + V3Crypto.jsonString(name)
                        + ",\"platform\":\"" + platform + "\",\"mode\":\"" + mode + "\"}";
                V3Net.Response r = request("POST", "/commit", V3Crypto.utf8(cbody), 30000);
                if (r.status == 429) return new Result(Outcome.QUOTA, null, r.error());
                if (r.status == 404) return new Result(Outcome.NOT_FOUND, null, null);
                Map<String, Object> o = r.json();
                if (r.status != 200 || o == null) return new Result(Outcome.FAILED, null, "commit HTTP " + r.status);
                String sidS = o.get("session_id") instanceof String ? (String) o.get("session_id") : null;
                byte[] sid = V3Crypto.b64uDecode(sidS, 16);
                byte[] eh = o.get("EH") instanceof String ? V3Crypto.b64uDecode((String) o.get("EH"), 65) : null;
                byte[] nh = o.get("nH") instanceof String ? V3Crypto.b64uDecode((String) o.get("nH"), 16) : null;
                if (sid == null || eh == null || nh == null) return new Result(Outcome.FAILED, null, "commit body");
                byte[][] z = V3Crypto.ecdh(eJ.getPrivate(), eh);      // explicit on-curve validation of EH
                byte[] t = V3Crypto.transcript(sid, eh, nh, ej, nJ, name, platform, mode);
                byte[][] k = V3Crypto.pairKeys(t, z[1], secret);
                byte[] pj = V3Crypto.proofJ(k[1], t);
                String rbody = "{\"session_id\":\"" + sidS + "\",\"EJ\":\"" + V3Crypto.b64u(ej) + "\",\"nJ\":\"" + V3Crypto.b64u(nJ)
                        + "\",\"proof_J\":\"" + V3Crypto.b64u(pj) + "\"}";
                V3Net.Response rr = request("POST", "/reveal", V3Crypto.utf8(rbody), 30000);
                if (rr.status == 404) return new Result(Outcome.NOT_FOUND, null, null);
                Map<String, Object> ro = rr.json();
                byte[] ph = ro != null && ro.get("proof_H") instanceof String ? V3Crypto.b64uDecode((String) ro.get("proof_H"), 32) : null;
                if (rr.status != 202 || ph == null || !V3Crypto.equal(ph, V3Crypto.proofH(k[1], t))) {
                    return new Result(Outcome.FAILED, null, "reveal HTTP " + rr.status);
                }
                th = t;
                kSeal = k[0];
                sessionId = sidS;
                return V3Crypto.sas(t, z[1]);
            } catch (V3Crypto.V3Exception e) {
                return new Result(Outcome.FAILED, null, "crypto " + e.getMessage());
            } catch (IOException e) {
                return new Result(Outcome.FAILED, null, e.getClass().getSimpleName());
            }
        }

        /** Long-polls {@code wait} until the owner decides (≤ window + 10 s). */
        public Result awaitGrant() {
            long deadline = System.currentTimeMillis() + (V3Crypto.PAIR_WINDOW_SECONDS + 10) * 1000L;
            while (System.currentTimeMillis() < deadline) {
                if (cancelled) return new Result(Outcome.CANCELLED, null, null);
                V3Net.Response r;
                try {
                    r = request("GET", "/wait?session_id=" + sessionId, null, 40000);
                } catch (IOException e) {
                    sleep(500);
                    continue;
                }
                switch (r.status) {
                    case 200: {
                        Map<String, Object> o = r.json();
                        byte[] n = o != null && o.get("nonce") instanceof String ? V3Crypto.b64uDecode((String) o.get("nonce"), 12) : null;
                        byte[] sealed = o != null && o.get("sealed") instanceof String ? V3Crypto.b64uDecode((String) o.get("sealed")) : null;
                        if (n == null || sealed == null) return new Result(Outcome.FAILED, null, "grant body");
                        try {
                            V3Crypto.Grant g = V3Crypto.Grant.parse(V3Crypto.openGrant(kSeal, th, n, sealed));
                            return g == null ? new Result(Outcome.FAILED, null, "grant rejected") : new Result(Outcome.GRANTED, g, null);
                        } catch (V3Crypto.V3Exception e) {
                            return new Result(Outcome.FAILED, null, "grant rejected");
                        }
                    }
                    case 403: return new Result(Outcome.DENIED, null, null);
                    case 410: return new Result(Outcome.EXPIRED, null, null);
                    case 404: return new Result(Outcome.NOT_FOUND, null, null);
                    case 504: case 503: case 202: continue;     // relay long-poll timeout / owner busy: re-poll
                    default: sleep(500);
                }
            }
            return new Result(Outcome.EXPIRED, null, null);
        }

        private static void sleep(long ms) { try { Thread.sleep(ms); } catch (InterruptedException ignored) {} }
    }

    public static final String LEGACY_LINK = "该配对码来自旧版本，请在电脑上升级 PolaClip 后重新生成";

    public static final String E2EE_DISCLAIMER = "端到端加密（Protocol v3）：中继只转发密文，看不到剪贴内容、设备名与局域网地址；"
            + "配对需在主机上输入本机显示的 6 位校验码。";

    /**
     * §8.2 confirmation text shown for EVERY source (deep link, QR, paste): via, the unverified host name, the full
     * hub / relay address, a plain-http warning, the remaining time and whether the current group gets replaced.
     */
    public static String confirmMessage(V3Crypto.PairUri u, boolean replacesGroup, long nowSec) {
        StringBuilder sb = new StringBuilder();
        boolean relay = "relay".equals(u.via);
        sb.append("方式：").append(relay ? "经中继扫码加入（E2EE）" : "局域网直连主机").append('\n');
        sb.append("主机名：").append(u.name.isEmpty() ? "（未提供）" : u.name).append("（由链接提供，未验证）\n");
        String addr = relay ? u.relay : u.hub;
        sb.append(relay ? "中继地址（完整）：\n" : "主机地址（完整）：\n").append(addr).append('\n');
        if (relay) sb.append("组：").append(u.room, 0, 8).append("…\n");
        if (addr.toLowerCase(java.util.Locale.ROOT).startsWith("http://")) {
            sb.append("\n⚠ 此地址使用明文 HTTP：内容仍是端到端加密，但请确认这是你自己的网络。\n");
        }
        long left = u.exp - nowSec;
        sb.append('\n').append(left > 0 ? "剩余有效时间：约 " + left + " 秒" : "⚠ 此邀请已过期").append('\n');
        if (replacesGroup) sb.append("\n⚠ 将替换当前配对（原组的密钥会被删除）。\n");
        sb.append('\n').append(E2EE_DISCLAIMER).append("\n\n确认后本机会显示 6 位校验码，请在主机上输入。若非你本人发起，请点取消。");
        return sb.toString();
    }

    /** Same wording for a LAN host found by Bonjour / NSD ({@code mode = "lan"}). */
    public static String confirmLanMessage(String hostName, String base, boolean replacesGroup) {
        StringBuilder sb = new StringBuilder();
        sb.append("方式：局域网直连主机\n主机名：").append(hostName).append("（由局域网广播提供，未验证）\n主机地址（完整）：\n")
                .append(base).append('\n');
        if (base.toLowerCase(java.util.Locale.ROOT).startsWith("http://")) {
            sb.append("\n⚠ 此地址使用明文 HTTP：内容仍是端到端加密，但请确认这是你自己的网络。\n");
        }
        if (replacesGroup) sb.append("\n⚠ 将替换当前配对（原组的密钥会被删除）。\n");
        sb.append('\n').append(E2EE_DISCLAIMER).append("\n\n确认后本机会显示 6 位校验码，请在主机上输入。");
        return sb.toString();
    }

    /** §7.1 / §11 joiner-side copy. */
    public static String outcomeMessage(Result r) {
        switch (r.outcome) {
            case GRANTED: return "已加入同步组";
            case DENIED: return "配对被拒绝，或校验码连续 3 次不一致";
            case EXPIRED: return "配对已过期，请在电脑上重新打开添加窗口";
            case QUOTA: return "尝试次数已用完，请在电脑上重新打开添加窗口";
            case NOT_FOUND: return "配对窗口未打开或已关闭";
            case CANCELLED: return "已取消配对";
            default: return "配对失败" + (r.detail == null ? "" : "（" + r.detail + "）");
        }
    }
}
