package io.github.ctrixin.polaclip;

import java.nio.charset.StandardCharsets;
import java.security.SecureRandom;
import java.util.ArrayDeque;
import java.util.ArrayList;
import java.util.Collections;
import java.util.Comparator;
import java.util.HashMap;
import java.util.HashSet;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.Set;
import java.util.function.BooleanSupplier;

/**
 * Protocol v3 §18.8 PinSync flow engine. Owns the authoritative record state ("shadow"), the per-peer
 * {@code peer_k} view, the §18.9 quarantine, the §18.10 rate budget and the digest → index → delta exchange.
 * All transport/persistence/UI work is injected so the whole engine is JVM-testable; it never touches the
 * clipboard, clip history or {@code lastSentSha} — messages travel only through {@link V3Sync#sendControl}.
 * Every public method is {@code synchronized}; callers may run on any thread.
 */
public final class PinSyncAgent {

    /** Sends one complete PinSync message body (already ≤ {@link PinSyncCore#PIN_MAX_MSG_BYTES}). */
    public interface Send { V3Sync.SendResult send(byte[] body, String target); }

    /** Sealed persistence of the agent state ({@code pinsync.pcv}). */
    public interface Persister { byte[] load(); void save(byte[] blob); }

    /** Delays a runnable (debounce / T1 jitter / 429 backoff). */
    public interface Scheduler { void after(long delayMs, Runnable r); }

    /** Effects on the app: project the merged state, surface the §18.9 gate, diagnostics. */
    public interface Sink {
        /** The merged shadow changed — project it onto the local pinboard. */
        void applyState(Map<String, Object> shadow);
        /** §18.9: a batch would tombstone {@code count} live items — needs the user's [删除]/[保留]. */
        void onQuarantine(int count, String deviceName);
        void log(String message);
    }

    private static final long RATE_WINDOW_MS = 60_000;
    private static final long DIGEST_PERIOD_MS = 30L * 60_000;
    private static final long INDEX_REPLY_MIN_MS = 30_000;
    private static final long BATCH_TIMEOUT_MS = 30_000;
    private static final long LOCAL_DEBOUNCE_MS = 1_000;
    private static final long LOCAL_MERGE_CAP_MS = 5_000;
    private static final long T5_DIGEST_MS = 5_000;
    private static final long BACKOFF_429_MS = 120_000;
    private static final int MAX_DEFERRED = 20;
    private static final long PEER_ONLINE_MS = 15L * 60_000;

    private final Send send;
    private final Persister persister;
    private final Scheduler scheduler;
    private final Sink sink;
    private final BooleanSupplier outboundEnabled, localKAllowed;
    private final SecureRandom rnd = new SecureRandom();

    private Map<String, Object> shadow = PinSyncCore.state();
    private boolean kEnabled;
    private volatile String selfBy = "";
    private long lastEpoch = -1;

    private final Map<String, Boolean> peerK = new HashMap<>();           // device_id -> opted into scope k
    private final Map<String, Long> peerSeen = new HashMap<>();
    private final Map<String, Long> indexReplyAt = new HashMap<>();       // "peer|scope" -> ts (§18.8.4-1 30 s)
    private final Map<String, Batch> batches = new HashMap<>();           // sender + instance -> delta batch
    private final List<Map<String, Object>> quarantine = new ArrayList<>();
    private final Map<String, Object> quarantineFloors = PinSyncCore.state();
    private String quarantinePeer = "";
    private final ArrayDeque<Long> sentAt = new ArrayDeque<>();
    private long relayMuteUntil;
    private final ArrayDeque<Map<String, Object>> deferred = new ArrayDeque<>();
    private final Map<String, Map<String, Object>> localDelta = new LinkedHashMap<>();
    private long localDeltaFirst;
    private boolean flushScheduled, digestScheduled, deferredScheduled;
    private final Set<String> lastLocalIds = new HashSet<>();
    private final Set<String> movedFrom = new HashSet<>();                // §18.4 old ids already re-id'd
    private boolean restored;

    private static final class Batch {
        final List<Map<String, Object>> g = new ArrayList<>(), i = new ArrayList<>();
        final List<String> wantG = new ArrayList<>(), wantI = new ArrayList<>();
        long lastAt;
        final boolean directed;
        final String sender, name;
        long fc, fk;
        int messages;

        Batch(String sender, String name, boolean directed) {
            this.sender = sender;
            this.name = name;
            this.directed = directed;
        }
    }

    public PinSyncAgent(Send send, Persister persister, Scheduler scheduler, Sink sink) {
        this(send, persister, scheduler, sink, () -> true);
    }

    public PinSyncAgent(Send send, Persister persister, Scheduler scheduler, Sink sink, BooleanSupplier outboundEnabled) {
        this(send, persister, scheduler, sink, outboundEnabled, () -> true);
    }

    public PinSyncAgent(Send send, Persister persister, Scheduler scheduler, Sink sink,
                        BooleanSupplier outboundEnabled, BooleanSupplier localKAllowed) {
        this.outboundEnabled = outboundEnabled;
        this.localKAllowed = localKAllowed;
        this.send = send;
        this.persister = persister;
        this.scheduler = scheduler;
        this.sink = sink;
    }

    // ------------------------------------------------------------------ identity / flags

    public synchronized void setSelf(String deviceId, String deviceName) {
        String next = deviceId == null ? "" : deviceId;
        if (!selfBy.isEmpty() && !selfBy.equals(next)) onLeft();
        selfBy = next;
    }

    boolean hasIdentity(String deviceId) { return selfBy.equals(deviceId); }

    public synchronized void onOutboundChanged(long now) {
        if (outboundEnabled.getAsBoolean()) sendDigest(now);
        else {
            deferred.clear();
            indexReplyAt.clear();
        }
    }

    public synchronized boolean isKEnabled() { return kEnabled; }

    /** Scope-k opt-in toggle (Settings「同步密钥分组」): flips the flag and re-announces (T3). */
    public synchronized void setK(boolean on, long now) {
        if (kEnabled == on) return;
        kEnabled = on;
        if (!on) { deferred.clear(); batches.clear(); }
        persist();
        sendDigest(now);
    }

    // ------------------------------------------------------------------ persistence

    /** Restores the room's synchronization metadata. */
    public synchronized void restore() { restore(null); }

    public synchronized void restore(Map<String, Object> vaultSnapshot) {
        if (restored) return;
        restored = true;
        byte[] blob = persister == null || selfBy.isEmpty() ? null : persister.load();
        if (blob != null) {
            Object o = MiniJson.tryParse(V3Crypto.str(blob));
            Map<String, Object> m = MiniJson.asObject(o);
            if (m != null && selfBy.equals(MiniJson.str(m, "self", selfBy))) {
                Object st = m.get("state");
                if (st instanceof Map) shadow = MiniJson.asObject(st);
                for (Object q : MiniJson.asArray(m.get("quarantine"))) {
                    Map<String, Object> qr = MiniJson.asObject(q);
                    if (qr != null) quarantine.add(qr);
                }
                PinSyncCore.copyFloors(m, quarantineFloors);
                kEnabled = MiniJson.bool(m, "k", false);
                trackLocalIds();
                if (vaultSnapshot == null) sink.applyState(shadow);
                else importLocal(vaultSnapshot, System.currentTimeMillis());
            }
        }
        scheduleDigest(0);      // T2 rearms itself
    }

    private void persist() {
        if (persister == null) return;
        Map<String, Object> m = new LinkedHashMap<>();
        m.put("v", 1L);
        m.put("self", selfBy);
        m.put("state", shadow);
        PinSyncCore.copyFloors(quarantineFloors, m);
        m.put("quarantine", new ArrayList<>(quarantine));
        m.put("k", kEnabled);
        persister.save(V3Crypto.utf8(MiniJson.stringify(m)));
    }

    // ------------------------------------------------------------------ §18.10 rate budget / 429

    private boolean budgetOk(long now) {
        while (!sentAt.isEmpty() && now - sentAt.peekFirst() > RATE_WINDOW_MS) sentAt.pollFirst();
        return sentAt.size() < PinSyncCore.PIN_RATE_MAX_PER_MIN;
    }

    /** One send counts once even though {@link V3Sync#sendControl} fans out over LAN + relay. */
    private void transmit(byte[] body, String target, boolean delta, long now) {
        if (selfBy.isEmpty() || !outboundEnabled.getAsBoolean() || now < relayMuteUntil) return;                                   // §18.10 429 backoff (relay path paused)
        if (!budgetOk(now)) {
            if (delta && deferred.size() < MAX_DEFERRED) {
                Map<String, Object> d = new LinkedHashMap<>();
                d.put("body", body);
                d.put("target", target == null ? "" : target);
                deferred.add(d);
                scheduleDeferredDrain();
            }
            return;                                                         // digest/index over budget: dropped
        }
        sentAt.add(now);
        V3Sync.SendResult r = send.send(body, target == null || target.isEmpty() ? null : target);
        if (r.outcome == V3Sync.Outcome.QUOTA) {                            // §18.10: mute relay sends ≥120 s, T4 after
            relayMuteUntil = now + BACKOFF_429_MS;
            scheduler.after(BACKOFF_429_MS, () -> sendDigest(System.currentTimeMillis()));
            sink.log("pinsync: relay 429, paused " + (BACKOFF_429_MS / 1000) + "s");
        } else if (r.outcome == V3Sync.Outcome.STALE) {                     // epoch moved: re-announce once
            sendDigest(now);
        }
    }

    private void scheduleDeferredDrain() {
        if (deferredScheduled) return;
        deferredScheduled = true;
        scheduler.after(15_000, () -> drainDeferred(System.currentTimeMillis()));
    }

    private synchronized void drainDeferred(long now) {
        deferredScheduled = false;
        if (selfBy.isEmpty() || !outboundEnabled.getAsBoolean()) {
            deferred.clear();
            return;
        }
        while (!deferred.isEmpty() && now >= relayMuteUntil && budgetOk(now)) {
            Map<String, Object> d = deferred.pollFirst();
            String target = (String) d.get("target");
            byte[] body = (byte[]) d.get("body");
            Map<String, Object> message = asRec(MiniJson.tryParse(V3Crypto.str(body)));
            if (!canSendK(target) && (PinSyncCore.floor(message, "k") > 0
                    || PinSyncCore.list(message, "i").stream().anyMatch(it -> PinSyncCore.bool(it, "secret")))) continue;
            transmit(body, target, true, now);
        }
        if (!deferred.isEmpty()) scheduleDeferredDrain();
    }

    // ------------------------------------------------------------------ digest (T1–T5)

    private synchronized void sendDigest(long now) {
        if (selfBy.isEmpty() || !outboundEnabled.getAsBoolean()) return;
        byte[] body = V3Crypto.utf8(MiniJson.stringify(PinSyncCore.newDigestMsg(shadow, kEnabled && localKAllowed.getAsBoolean())));
        transmit(body, null, false, now);
    }

    private void scheduleDigest(long delayMs) {
        if (digestScheduled) return;
        digestScheduled = true;
        scheduler.after(delayMs, () -> {
            digestScheduled = false;
            sendDigest(System.currentTimeMillis());
            scheduleDigest(DIGEST_PERIOD_MS + (long) (rnd.nextDouble() * 10 * 60_000) - 5 * 60_000);   // T2 ±5 min
        });
    }

    /** §18.8.4 T1: after SSE ready + mailbox — announce after 0–5 s. */
    public synchronized void connected() {
        scheduleDigest((long) (rnd.nextDouble() * 5_000));
    }

    /** §18.12: epoch change clears peer_k and the delta queue, then re-announces (T3). */
    public synchronized void onEpoch(long epoch, long now) {
        if (lastEpoch == epoch) return;
        lastEpoch = epoch;
        peerK.clear();
        peerSeen.clear();
        indexReplyAt.clear();
        batches.clear();
        deferred.clear();
        localDelta.clear();
        localDeltaFirst = 0;
        sendDigest(now);
    }

    // ------------------------------------------------------------------ local → records → delta

    private static boolean payloadEq(Map<String, Object> rec, Map<String, Object> pay, String... keys) {
        for (String k : keys) {
            Object a = rec.get(k), b = pay.get(k);
            if (a instanceof Number && b instanceof Number) {
                if (((Number) a).longValue() != ((Number) b).longValue()) return false;
            } else if (!java.util.Objects.equals(a, b)) return false;
        }
        return true;
    }

    /**
     * Diffs the local pinboard snapshot ({@code {g:[{id,name,color,ord}], i:[{id,gid,title,text,secret,src,
     * cat,ord}]}} — payload fields only) against the shadow, writes winning local versions in, queues the
     * changed records for the debounced delta push (§18.8.4) and reports whether the shadow changed.
     */
    public synchronized void importLocal(Map<String, Object> payload, long now) {
        if (payload == null || selfBy.isEmpty()) return;
        Map<String, Object> next = PinSyncCore.state();
        for (String scope : new String[]{"c", "k"}) {
            PinSyncCore.setFloor(next, scope, Math.max(PinSyncCore.floor(shadow, scope), PinSyncCore.floor(payload, scope)));
        }
        List<Map<String, Object>> changed = new ArrayList<>();
        Map<String, Map<String, Object>> gById = new HashMap<>(), iById = new HashMap<>();
        for (Map<String, Object> g : PinSyncCore.list(shadow, "g")) gById.put(PinSyncCore.str(g, "id"), g);
        for (Map<String, Object> it : PinSyncCore.list(shadow, "i")) iById.put(PinSyncCore.str(it, "id"), it);
        Set<String> liveLocal = new HashSet<>();

        for (Map<String, Object> p : PinSyncCore.list(payload, "g")) {
            String id = PinSyncCore.str(p, "id");
            liveLocal.add(id);
            Map<String, Object> r = gById.get(id);
            if (r == null || PinSyncCore.bool(r, "del")
                    || PinSyncCore.num(r, "rev") <= PinSyncCore.floor(next, "c")
                    || !payloadEq(r, p, "name", "color", "ord")) {
                Map<String, Object> rec = new LinkedHashMap<>(p);
                writeLocalVersion(rec, r, "g", now, PinSyncCore.floor(next, "c"));
                rec.put("del", false);
                gById.put(id, rec);
                changed.add(rec);
            }
        }
        for (Map<String, Object> p : PinSyncCore.list(payload, "i")) {
            String id = PinSyncCore.str(p, "id");
            liveLocal.add(id);
            Map<String, Object> r = iById.get(id);
            boolean secret = PinSyncCore.bool(p, "secret");
            if (r != null && !PinSyncCore.bool(r, "del") && PinSyncCore.bool(r, "secret") != secret) {
                // §18.4: changing `secret` re-ids the record — tombstone the old id, create under a new one.
                if (!movedFrom.contains(id)) {
                    String newId = java.util.UUID.randomUUID().toString();
                    Map<String, Object> mv = PinSyncCore.moveScope(r, newId, PinSyncCore.str(p, "gid"), secret, Math.max(now, Math.max(PinSyncCore.floor(next, "c"), PinSyncCore.floor(next, "k")) + 1), selfBy);
                    Map<String, Object> tb = asRec(mv.get("tombstone")), cr = asRec(mv.get("created"));
                    iById.put(id, tb);
                    iById.put(newId, cr);
                    changed.add(tb);
                    changed.add(cr);
                    movedFrom.add(id);
                }
                liveLocal.remove(id);              // old id is gone locally; the new id shows after projection
                continue;
            }
            if (r == null || PinSyncCore.bool(r, "del")
                    || PinSyncCore.num(r, "rev") <= PinSyncCore.floor(next, PinSyncCore.scope(p))
                    || !payloadEq(r, p, "gid", "title", "text", "secret", "src", "cat", "ord")) {
                Map<String, Object> rec = new LinkedHashMap<>(p);
                writeLocalVersion(rec, r, "i", now, PinSyncCore.floor(next, PinSyncCore.scope(p)));
                rec.put("del", false);
                iById.put(id, rec);
                changed.add(rec);
            }
        }
        // Deletions: ids the local snapshot previously owned and now dropped become tombstones (§18.6).
        for (String id : new ArrayList<>(lastLocalIds)) {
            if (liveLocal.contains(id)) continue;
            Map<String, Object> g = gById.get(id), it = iById.get(id);
            if (g != null && !PinSyncCore.bool(g, "del")) {
                Map<String, Object> t = new LinkedHashMap<>();
                t.put("id", id);
                t.put("rev", PinSyncCore.localRev(now, PinSyncCore.num(g, "rev")));
                t.put("by", selfBy);
                t.put("del", true);
                t.put("name", "");
                t.put("color", "");
                t.put("ord", 0L);
                gById.put(id, t);
                changed.add(t);
            } else if (it != null && !PinSyncCore.bool(it, "del")) {
                Map<String, Object> t = PinSyncCore.tombstone(it, PinSyncCore.localRev(now, PinSyncCore.num(it, "rev")), selfBy);
                iById.put(id, t);
                changed.add(t);
            }
        }
        movedFrom.retainAll(liveLocal);
        for (Map<String, Object> r : changed) {
            PinSyncCore.list(next, r.containsKey("name") ? "g" : "i").add(r);
        }
        Map<String, Object> accepted = asRec(PinSyncCore.merge(shadow, next, now, true).get("state"));
        Map<String, Object> merged = PinSyncCore.normalize(accepted);
        if (!merged.equals(shadow)) {
            List<Map<String, Object>> committed = new ArrayList<>();
            for (Map<String, Object> r : PinSyncCore.list(merged, "g"))
                if (!PinSyncCore.list(shadow, "g").contains(r)) committed.add(r);
            for (Map<String, Object> r : PinSyncCore.list(merged, "i"))
                if (!PinSyncCore.list(shadow, "i").contains(r)
                        && (!PinSyncCore.bool(r, "del") || PinSyncCore.list(accepted, "i").contains(r))) committed.add(r);
            boolean floorChanged = PinSyncCore.floor(merged, "c") != PinSyncCore.floor(shadow, "c")
                    || PinSyncCore.floor(merged, "k") != PinSyncCore.floor(shadow, "k");
            shadow = merged;
            projectState();
            persist();
            if (!committed.isEmpty()) queueDelta(committed, now);
            if (floorChanged) sendDigest(now);
        }
    }

    private void writeLocalVersion(Map<String, Object> record, Map<String, Object> previous,
                                   String type, long now, long floor) {
        long persistedRev = PinSyncCore.num(record, "rev");
        boolean valid = "g".equals(type) ? PinSyncCore.validGroup(record) : PinSyncCore.validItem(record);
        if (previous == null && valid && persistedRev > floor && persistedRev <= now + PinSyncCore.PIN_FUTURE_SKEW_MS) {
            return;
        }
        if (persistedRev < 0 || persistedRev > now + PinSyncCore.PIN_FUTURE_SKEW_MS) persistedRev = 0;
        long prior = previous == null ? 0 : PinSyncCore.num(previous, "rev");
        record.put("rev", PinSyncCore.localRev(now, Math.max(floor, Math.max(prior, persistedRev))));
        record.put("by", selfBy);
    }

    private void trackLocalIds() {
        lastLocalIds.clear();
        for (String type : new String[]{"g", "i"}) {
            for (Map<String, Object> r : PinSyncCore.list(shadow, type)) {
                if (!PinSyncCore.bool(r, "del")) lastLocalIds.add(PinSyncCore.str(r, "id"));
            }
        }
    }

    private void projectState() {
        trackLocalIds();
        sink.applyState(shadow);
    }

    /** 1 s debounce, ≤5 s merge window (§18.8.4): scope-c records broadcast, scope-k to each peer_k. */
    private void queueDelta(List<Map<String, Object>> records, long now) {
        for (Map<String, Object> r : records) localDelta.put(PinSyncCore.str(r, "id"), r);
        if (localDeltaFirst == 0) localDeltaFirst = now;
        if (!flushScheduled) {
            flushScheduled = true;
            long delay = Math.max(0, Math.min(LOCAL_DEBOUNCE_MS, localDeltaFirst + LOCAL_MERGE_CAP_MS - now));
            scheduler.after(delay, () -> flushLocalDelta(System.currentTimeMillis()));
        }
    }

    private synchronized void flushLocalDelta(long now) {
        flushScheduled = false;
        if (localDelta.isEmpty()) { localDeltaFirst = 0; return; }
        List<Map<String, Object>> g = new ArrayList<>(), cI = new ArrayList<>(), kI = new ArrayList<>();
        for (Map<String, Object> r : localDelta.values()) {
            String type = r.containsKey("name") ? "g" : "i";
            if (!PinSyncCore.list(shadow, type).contains(r)) continue; // superseded after enqueue
            if (r.containsKey("name") || r.containsKey("color")) g.add(r);
            else if (PinSyncCore.bool(r, "secret")) kI.add(r);
            else cI.add(r);
        }
        localDelta.clear();
        localDeltaFirst = 0;
        if (!g.isEmpty() || !cI.isEmpty())
            pushDelta(g, cI, Collections.emptyList(), Collections.emptyList(), null, now,
                    PinSyncCore.floor(shadow, "c"), 0);
        if (kEnabled && !kI.isEmpty()) {
            for (Map.Entry<String, Boolean> e : peerK.entrySet()) {
                if (!e.getValue()) continue;
                Long seen = peerSeen.get(e.getKey());
                if (seen != null && now - seen <= PEER_ONLINE_MS)
                    pushDelta(Collections.<Map<String, Object>>emptyList(), kI,
                            Collections.emptyList(), Collections.emptyList(), e.getKey(), now, 0, PinSyncCore.floor(shadow, "k"));
            }
        }
    }

    private void pushDelta(List<Map<String, Object>> g, List<Map<String, Object>> i,
                           List<String> wantG, List<String> wantI, String target, long now) {
        pushDelta(g, i, wantG, wantI, target, now, PinSyncCore.floor(shadow, "c"), PinSyncCore.floor(shadow, "k"));
    }

    private boolean canSendK(String target) {
        return kEnabled && localKAllowed.getAsBoolean() && target != null && !target.isEmpty() && Boolean.TRUE.equals(peerK.get(target));
    }

    private void pushDelta(List<Map<String, Object>> g, List<Map<String, Object>> i, List<String> wantG,
                           List<String> wantI, String target, long now, long fc, long fk) {
        if (!outboundEnabled.getAsBoolean()) return;
        if (!canSendK(target)) {
            i = new ArrayList<>(i);
            i.removeIf(it -> PinSyncCore.bool(it, "secret"));
            fk = 0;
        }
        if (g.isEmpty() && i.isEmpty() && wantG.isEmpty() && wantI.isEmpty() && fc == 0 && fk == 0) return;
        Map<String, Object> ch = PinSyncCore.chunkDelta(g, i, wantG, wantI, fc, fk);
        for (Object m : (List<?>) ch.get("messages")) transmit((byte[]) m, target, true, now);
        for (Object s : (List<?>) ch.get("skipped"))
            sink.log("pinsync: 过大，未同步 " + PinSyncCore.str(MiniJson.asObject(s), "id"));
    }

    // ------------------------------------------------------------------ inbound (§18.8.4 responses)

    /**
     * One decrypted PinSync body from {@code sender}. {@code directed} = envelope targeted this device.
     */
    public synchronized void onMessage(byte[] raw, String sender, String senderName, boolean directed, long now) {
        onMessage(raw, sender, senderName, "", directed, now);
    }

    public synchronized void onMessage(byte[] raw, String sender, String senderName, String instanceId,
                                       boolean directed, long now) {
        if (selfBy.isEmpty() || raw == null || raw.length > PinSyncCore.PIN_MAX_MSG_BYTES || sender == null || sender.isEmpty()) return;
        Map<String, Object> m = MiniJson.asObject(MiniJson.tryParse(V3Crypto.str(raw)));
        if (m == null || MiniJson.lng(m, "v", 0) != 1) return;
        peerSeen.put(sender, now);
        String t = MiniJson.str(m, "t", "");
        switch (t) {
            case "digest": onDigest(m, sender, now); break;
            case "index": onIndex(m, sender, now); break;
            case "delta": onDelta(m, sender, senderName, instanceId, directed, now); break;
            default: break;                                             // unknown type: drop, count only
        }
    }

    private void onDigest(Map<String, Object> m, String sender, long now) {
        Map<String, Object> sc = MiniJson.asObject(m.get("sc"));
        if (sc == null) return;
        peerK.put(sender, sc.containsKey("k"));
        if (!outboundEnabled.getAsBoolean()) return;
        for (final String scope : new String[]{PinSyncCore.SCOPE_COMMON, PinSyncCore.SCOPE_SECRET}) {
            Map<String, Object> remote = MiniJson.asObject(sc.get(scope));
            if (remote == null) continue;
            if (PinSyncCore.SCOPE_SECRET.equals(scope) && !(kEnabled && Boolean.TRUE.equals(peerK.get(sender)))) continue;
            Map<String, Object> mine = PinSyncCore.digest(shadow, scope);
            boolean same = PinSyncCore.num(mine, "n") == MiniJson.lng(remote, "n", -1)
                    && PinSyncCore.str(mine, "h").equals(MiniJson.str(remote, "h", ""));
            if (same) continue;
            String key = sender + "|" + scope;
            Long last = indexReplyAt.get(key);
            if (last != null && now - last < INDEX_REPLY_MIN_MS) continue;
            indexReplyAt.put(key, now);
            long delay = 500 + (long) (rnd.nextDouble() * 2_500);        // §18.8.4-1 jittered reply
            scheduler.after(delay, () -> sendIndex(sender, scope, System.currentTimeMillis()));
        }
    }

    private synchronized void sendIndex(String sender, String scope, long now) {
        if (PinSyncCore.SCOPE_SECRET.equals(scope) && !canSendK(sender)) return;
        byte[] body = V3Crypto.utf8(MiniJson.stringify(PinSyncCore.newIndexMsg(shadow, scope)));
        transmit(body, sender, false, now);
    }

    private void onIndex(Map<String, Object> m, String sender, long now) {
        String scope = MiniJson.str(m, "s", "");
        if (!PinSyncCore.SCOPE_COMMON.equals(scope) && !PinSyncCore.SCOPE_SECRET.equals(scope)) return;
        if (!outboundEnabled.getAsBoolean() || (PinSyncCore.SCOPE_SECRET.equals(scope) && !canSendK(sender))) return;
        long localFloor = PinSyncCore.floor(shadow, scope);
        long remoteFloor = MiniJson.lng(m, "f", 0);
        if (remoteFloor < 0 || remoteFloor > now + PinSyncCore.PIN_FUTURE_SKEW_MS) remoteFloor = 0;
        long floor = Math.max(localFloor, remoteFloor);
        Map<String, Map<String, Object>> local = new HashMap<>();
        Set<String> quarantinedKey = new HashSet<>();
        for (Map<String, Object> t : quarantine)
            quarantinedKey.add(PinSyncCore.str(t, "id") + "" + PinSyncCore.num(t, "rev") + PinSyncCore.str(t, "by") + PinSyncCore.contentHash(t, "i"));
        Map<String, Object> sorted = PinSyncCore.sorted(shadow);
        if (PinSyncCore.SCOPE_COMMON.equals(scope))
            for (Map<String, Object> g : PinSyncCore.list(sorted, "g")) local.put(PinSyncCore.str(g, "id"), g);
        boolean secretScope = PinSyncCore.SCOPE_SECRET.equals(scope);
        for (Map<String, Object> it : PinSyncCore.list(sorted, "i"))
            if (PinSyncCore.bool(it, "secret") == secretScope) local.put(PinSyncCore.str(it, "id"), it);
        Set<String> advertised = new HashSet<>();
        List<Map<String, Object>> pushG = new ArrayList<>(), pushI = new ArrayList<>();
        List<String> wantG = new ArrayList<>(), wantI = new ArrayList<>();
        if (!secretScope) {
            for (Object row : MiniJson.asArray(m.get("g")))
                indexRow(row, advertised, local, pushG, wantG, quarantinedKey, now, floor, "g");
        }
        for (Object row : MiniJson.asArray(m.get("i"))) indexRow(row, advertised, local, pushI, wantI, quarantinedKey, now, floor, "i");
        for (Map<String, Object> g : PinSyncCore.list(sorted, "g"))
            if (PinSyncCore.SCOPE_COMMON.equals(scope) && PinSyncCore.num(g, "rev") > floor && !advertised.contains(PinSyncCore.str(g, "id"))) pushG.add(g);
        for (Map<String, Object> it : PinSyncCore.list(sorted, "i"))
            if (PinSyncCore.bool(it, "secret") == secretScope && PinSyncCore.num(it, "rev") > floor && !advertised.contains(PinSyncCore.str(it, "id"))) pushI.add(it);
        if (pushG.isEmpty() && pushI.isEmpty() && wantG.isEmpty() && wantI.isEmpty() && localFloor <= remoteFloor) return;
        pushDelta(pushG, pushI, wantG, wantI, sender, now,
                secretScope ? 0 : localFloor, secretScope ? localFloor : 0);
    }

    private void indexRow(Object row0, Set<String> advertised, Map<String, Map<String, Object>> local,
                          List<Map<String, Object>> push, List<String> want, Set<String> quarantinedKey, long now,
                          long floor, String type) {
        List<Object> row = MiniJson.asArray(row0);
        if (row == null || (row.size() != 4 && row.size() != 5) || !(row.get(0) instanceof String) || !(row.get(1) instanceof Number)
                || !(row.get(2) instanceof String)) return;
        String id = (String) row.get(0), by = (String) row.get(2);
        long rev = ((Number) row.get(1)).longValue();
        String ch = row.size() == 5 && row.get(4) instanceof String ? (String) row.get(4) : "";
        advertised.add(id);
        Map<String, Object> l = local.get(id);
        long lr = l == null ? 0 : PinSyncCore.num(l, "rev");
        String lb = l == null ? "" : PinSyncCore.str(l, "by");
        String lh = l == null ? "" : PinSyncCore.contentHash(l, type);
        if (l != null && lr > floor && PinSyncCore.newer(lr, lb, lh, rev, by, ch)) push.add(l);
        else if (rev > floor && rev <= now + PinSyncCore.PIN_FUTURE_SKEW_MS
                && PinSyncCore.newer(rev, by, ch, lr, lb, lh)
                && !quarantinedKey.contains(id + rev + by + ch)) want.add(id);
    }

    private void onDelta(Map<String, Object> m, String sender, String senderName, String instanceId,
                         boolean directed, long now) {
        String key = sender + "|" + instanceId;
        Batch b = batches.get(key);
        if (b != null && now - b.lastAt >= BATCH_TIMEOUT_MS) {
            batches.remove(key);
            finishDelta(b, now);
            b = null;
        }
        if (b == null) {
            b = new Batch(sender, senderName, directed);
            batches.put(key, b);
            Batch started = b;
            scheduler.after(BATCH_TIMEOUT_MS, () -> expireBatch(key, started));
        }
        if (b.directed != directed) {
            batches.remove(key);
            return;
        }
        if (++b.messages > PinSyncCore.MAX_BATCH_MESSAGES) {
            if (!MiniJson.bool(m, "more", false)) batches.remove(key);
            b.lastAt = now;
            return;
        }
        b.lastAt = now;
        boolean peerKNow = directed && canSendK(sender);
        b.fc = Math.max(b.fc, PinSyncCore.floor(m, "c"));
        if (peerKNow) b.fk = Math.max(b.fk, PinSyncCore.floor(m, "k"));
        for (Object g : MiniJson.asArray(m.get("g"))) {
            Map<String, Object> rec = MiniJson.asObject(g);
            if (rec != null) b.g.add(rec);
        }
        for (Object it : MiniJson.asArray(m.get("i"))) {
            Map<String, Object> rec = MiniJson.asObject(it);
            // §18.2: a peer that never advertised scope k in its digest cannot inject secret records.
            if (rec != null && (peerKNow || !PinSyncCore.bool(rec, "secret"))) b.i.add(rec);
        }
        if (b.g.size() + b.i.size() > 4 * (PinSyncCore.PIN_MAX_ITEMS + PinSyncCore.PIN_MAX_GROUPS + PinSyncCore.PIN_MAX_TOMBSTONES)) {
            b.g.clear();
            b.i.clear();
            b.wantG.clear();
            b.wantI.clear();
            b.messages = PinSyncCore.MAX_BATCH_MESSAGES + 1;
            if (!MiniJson.bool(m, "more", false)) batches.remove(key);
            sink.log("pinsync: oversized delta batch from " + sender + " dropped");
            return;
        }
        Map<String, Object> want = MiniJson.asObject(m.get("want"));
        if (want != null) {
            for (Object x : MiniJson.asArray(want.get("g"))) if (x instanceof String) b.wantG.add((String) x);
            for (Object x : MiniJson.asArray(want.get("i"))) if (x instanceof String) b.wantI.add((String) x);
        }
        if (MiniJson.bool(m, "more", false)) return;
        batches.remove(key);
        finishDelta(b, now);
    }

    private synchronized void expireBatch(String key, Batch batch) {
        if (batches.get(key) != batch) return;
        long now = System.currentTimeMillis();
        long remaining = BATCH_TIMEOUT_MS - (now - batch.lastAt);
        if (remaining > 0) {
            scheduler.after(remaining, () -> expireBatch(key, batch));
            return;
        }
        batches.remove(key);
        finishDelta(batch, now);
    }

    private void finishDelta(Batch b, long now) {
        if (b.messages > PinSyncCore.MAX_BATCH_MESSAGES || selfBy.isEmpty()) return;
        String sender = b.sender;
        boolean peerKNow = b.directed && canSendK(sender);
        Map<String, Object> in = PinSyncCore.state();
        PinSyncCore.setFloor(in, "c", b.fc);
        PinSyncCore.setFloor(in, "k", peerKNow ? b.fk : 0);
        PinSyncCore.list(in, "g").addAll(b.g);
        PinSyncCore.list(in, "i").addAll(b.i);
        Map<String, Object> r = PinSyncCore.applyBatch(shadow, in, now, peerKNow);
        shadow = PinSyncCore.sorted((Map<String, Object>) r.get("state"));
        List<?> drops = (List<?>) r.get("drops");
        for (Object d : drops) {
            Map<String, Object> drop = MiniJson.asObject(d);
            sink.log("pinsync drop " + MiniJson.str(drop, "type", "") + " " + MiniJson.str(drop, "id", "")
                    + " (" + MiniJson.str(drop, "reason", "") + ")");
        }
        if (PinSyncCore.bool(r, "triggered")) {                         // §18.9: tombstones parked, not merged
            for (Map<String, Object> held : PinSyncCore.list(r, "quarantined")) {
                quarantine.removeIf(old -> PinSyncCore.str(old, "id").equals(PinSyncCore.str(held, "id"))
                        && PinSyncCore.newer(held, old, "i"));
                if (quarantine.stream().noneMatch(old -> PinSyncCore.str(old, "id").equals(PinSyncCore.str(held, "id"))))
                    quarantine.add(held);
            }
            for (String scope : new String[]{"c", "k"}) {
                long held = PinSyncCore.floor(r, scope);
                PinSyncCore.setFloor(quarantineFloors, scope, Math.max(held, PinSyncCore.floor(quarantineFloors, scope)));
            }
            quarantinePeer = b.name;
            projectState();
            persist();
            sink.onQuarantine((int) PinSyncCore.num(r, "deletions"), b.name);
        } else {
            projectState();
            persist();
            if (b.directed) {                                             // T5: a directed batch changed state
                scheduler.after(T5_DIGEST_MS, () -> sendDigest(System.currentTimeMillis()));
            }
        }
        // want fulfilment: reply records we hold (secret only to peer_k=true), want MUST be empty (4-hop bound)
        if (!b.wantG.isEmpty() || !b.wantI.isEmpty()) {
            Set<String> wg = new HashSet<>(b.wantG), wi = new HashSet<>(b.wantI);
            List<Map<String, Object>> rg = new ArrayList<>(), ri = new ArrayList<>();
            for (Map<String, Object> g : PinSyncCore.list(shadow, "g")) if (wg.contains(PinSyncCore.str(g, "id"))) rg.add(g);
            for (Map<String, Object> it : PinSyncCore.list(shadow, "i")) {
                if (!wi.contains(PinSyncCore.str(it, "id"))) continue;
                if (PinSyncCore.bool(it, "secret") && !canSendK(sender)) continue;
                ri.add(it);
            }
            if (!rg.isEmpty() || !ri.isEmpty())
                pushDelta(rg, ri, Collections.<String>emptyList(), Collections.<String>emptyList(), sender, now);
        }
    }

    // ------------------------------------------------------------------ §18.9 quarantine

    /** Current gate state for the banner: {@code null} or {count, peer}. */
    public synchronized Map<String, Object> quarantineInfo() {
        if (quarantine.isEmpty()) return null;
        Map<String, Object> m = new LinkedHashMap<>();
        m.put("count", (long) quarantine.size());
        m.put("peer", quarantinePeer);
        return m;
    }

    /** The user's [删除] / [保留] decision on the §18.9 gate. */
    public synchronized void resolveQuarantine(boolean delete, long now) {
        if (quarantine.isEmpty()) return;
        List<Map<String, Object>> held = new ArrayList<>(quarantine);
        quarantine.clear();
        if (delete) {
            Map<String, Object> in = PinSyncCore.state();
            PinSyncCore.copyFloors(quarantineFloors, in);
            PinSyncCore.list(in, "i").addAll(held);
            Map<String, Object> r = PinSyncCore.merge(shadow, in, now, kEnabled);
            shadow = PinSyncCore.normalize((Map<String, Object>) r.get("state"));
        } else {
            List<Map<String, Object>> revived = new ArrayList<>();
            Map<String, Map<String, Object>> live = new HashMap<>();
            for (Map<String, Object> it : PinSyncCore.list(shadow, "i")) live.put(PinSyncCore.str(it, "id"), it);
            for (Map<String, Object> t : held) {
                Map<String, Object> l = live.get(PinSyncCore.str(t, "id"));
                if (l == null || PinSyncCore.bool(l, "del")) continue;
                long heldFloor = PinSyncCore.floor(quarantineFloors, PinSyncCore.scope(l));
                if (PinSyncCore.num(l, "rev") > heldFloor && !PinSyncCore.newer(t, l, "i")) continue;
                Map<String, Object> rec = new LinkedHashMap<>(l);       // revive: same record, fresh rev, by=self
                rec.put("rev", PinSyncCore.localRev(now, Math.max(heldFloor, PinSyncCore.num(t, "rev"))));
                rec.put("by", selfBy);
                revived.add(rec);
            }
            if (!revived.isEmpty()) {
                Map<String, Object> in = PinSyncCore.state();
                PinSyncCore.list(in, "i").addAll(revived);
                Map<String, Object> r = PinSyncCore.merge(shadow, in, now, kEnabled);
                shadow = PinSyncCore.normalize((Map<String, Object>) r.get("state"));
                queueDelta(revived, now);                               // push the resurrection group-wide
            }
        }
        PinSyncCore.copyFloors(PinSyncCore.state(), quarantineFloors);
        shadow = PinSyncCore.sorted(shadow);
        projectState();
        persist();
    }

    // ------------------------------------------------------------------ §18.12 wipe paths

    /** Drops the room's transport state; the vault remains authoritative for pins kept locally. */
    public synchronized void onLeft() {
        selfBy = "";
        shadow = PinSyncCore.state();
        kEnabled = false;
        lastEpoch = -1;
        peerK.clear();
        peerSeen.clear();
        indexReplyAt.clear();
        batches.clear();
        deferred.clear();
        localDelta.clear();
        localDeltaFirst = 0;
        lastLocalIds.clear();
        movedFrom.clear();
        quarantine.clear();
        PinSyncCore.copyFloors(PinSyncCore.state(), quarantineFloors);
        quarantinePeer = "";
        persist();
    }

    /** Diagnostics (Settings sheet): counts per scope, gate state, peers. */
    public synchronized String diagnostics() {
        Map<String, Object> c = PinSyncCore.digest(shadow, "c"), k = PinSyncCore.digest(shadow, "k");
        return "pinsync c n=" + PinSyncCore.num(c, "n") + " k n=" + PinSyncCore.num(k, "n")
                + " kEnabled=" + kEnabled + " peers_k=" + peerK + " quarantine=" + quarantine.size();
    }

    @SuppressWarnings("unchecked")
    private static Map<String, Object> asRec(Object o) { return (Map<String, Object>) o; }
}
