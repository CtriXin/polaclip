package io.github.ctrixin.polaclip;

import java.security.SecureRandom;
import java.util.ArrayDeque;
import java.util.ArrayList;
import java.util.Collections;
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
        /** Incoming live records rejected by the local cap. */
        default void onLimitExceeded(int count) {}
        void log(String message);
    }

    private static final long RATE_WINDOW_MS = 60_000;
    private static final long DIGEST_PERIOD_MS = 30L * 60_000;
    private static final long INDEX_REPLY_MIN_MS = 30_000;
    private static final long BATCH_TIMEOUT_MS = 30_000;
    private static final long WANT_TTL_MS = 30_000;
    private static final long WANT_MISMATCH_MS = 600_000;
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
    private final BooleanSupplier outboundEnabled, localKAllowed, vaultUnlocked;
    private final SecureRandom rnd = new SecureRandom();

    private Map<String, Object> shadow = PinSyncCore.state();
    private boolean kEnabled;
    private volatile String selfBy = "";
    private long lastEpoch = -1;

    private Set<String> roster = Collections.emptySet(), online = Collections.emptySet();
    private boolean transportConnected;
    private final Map<String, Long> peerK = new HashMap<>();             // device_id -> opt-in epoch
    private final Map<String, Wanted> inflight = new HashMap<>();        // type|id -> active request
    private final Map<String, Wanted> wantedByPeer = new HashMap<>();    // peer|type|id -> advertised version
    private final Map<String, Long> mismatches = new HashMap<>();
    private final List<PinSyncCore.DeletionEvent> deletionWindow = new ArrayList<>();
    private final Map<String, Map<String, Object>> heldIncoming = new LinkedHashMap<>();
    private final Map<String, Long> peerSeen = new HashMap<>();
    private final Set<String> incompatiblePinSyncPeers = new HashSet<>();
    private final Map<String, String> peerScopeDigest = new HashMap<>();
    private final Map<String, String> limitRejects = new HashMap<>();
    private final Map<String, Long> indexReplyAt = new HashMap<>();       // "peer|scope" -> ts (§18.8.4-1 30 s)
    private final Map<String, Batch> batches = new HashMap<>();           // sender + instance -> delta batch
    private final List<Map<String, Object>> quarantine = new ArrayList<>();
    private final Map<String, Object> quarantineFloors = PinSyncCore.state();
    private String quarantinePeer = "";
    private int quarantineDeletions;
    private final ArrayDeque<Long> sentAt = new ArrayDeque<>();
    private long relayMuteUntil;
    private final ArrayDeque<Map<String, Object>> deferred = new ArrayDeque<>();
    private final Map<String, Map<String, Object>> localDelta = new LinkedHashMap<>();
    private long localDeltaFirst;
    private boolean flushScheduled, digestScheduled, deferredScheduled;
    private final Set<String> lastLocalIds = new HashSet<>();
    private final Set<String> movedFrom = new HashSet<>();                // §18.4 old ids already re-id'd
    private volatile boolean restored;

    private static final class Wanted {
        final String peer, by, ch;
        final long rev, expiresAt;

        Wanted(String peer, long rev, String by, String ch, long expiresAt) {
            this.peer = peer;
            this.rev = rev;
            this.by = by;
            this.ch = ch;
            this.expiresAt = expiresAt;
        }
    }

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
        this(send, persister, scheduler, sink, outboundEnabled, localKAllowed, () -> true);
    }

    public PinSyncAgent(Send send, Persister persister, Scheduler scheduler, Sink sink,
                        BooleanSupplier outboundEnabled, BooleanSupplier localKAllowed, BooleanSupplier vaultUnlocked) {
        this.outboundEnabled = outboundEnabled;
        this.vaultUnlocked = vaultUnlocked;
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

    boolean isRestored() { return restored; }

    boolean hasIdentity(String deviceId) { return selfBy.equals(deviceId); }

    public synchronized boolean incompatiblePeer(String deviceId) {
        return incompatiblePinSyncPeers.contains(deviceId);
    }

    synchronized boolean matchesEpoch(long epoch) { return lastEpoch == epoch; }

    public synchronized void onOutboundChanged(long now) {
        if (outboundEnabled.getAsBoolean()) sendDigest(now);
        else {
            deferred.clear();
            inflight.clear();
            indexReplyAt.clear();
        }
    }

    public synchronized boolean isKEnabled() { return kEnabled; }

    /** Scope-k opt-in toggle (Settings「同步密钥分组」): flips the flag and re-announces (T3). */
    public synchronized void setK(boolean on, long now) {
        if (!vaultUnlocked.getAsBoolean() || selfBy.isEmpty() || kEnabled == on) return;
        kEnabled = on;
        if (!on) {
            deferred.clear();
            inflight.clear();
            wantedByPeer.clear();
            batches.clear();
        }
        persist();
        sendDigest(now);
    }

    // ------------------------------------------------------------------ persistence

    /** Restores the room's synchronization metadata. */
    public synchronized void restore() { restore(null); }

    public synchronized void restore(Map<String, Object> vaultSnapshot) {
        if (restored || !vaultUnlocked.getAsBoolean() || selfBy.isEmpty()) return;
        byte[] blob;
        try {
            blob = persister == null ? null : persister.load();
        } catch (RuntimeException e) {
            // A transient IO/crypto failure must leave the agent un-restored. In particular,
            // do not schedule persistence that could replace a good shadow with an empty one.
            sink.log("pinsync restore failed");
            return;
        }
        restored = true;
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
                for (Map<String, Object> item : PinSyncCore.list(m, "heldIncoming")) {
                    heldIncoming.put(PinSyncCore.str(item, "id"), item);
                }
                for (Object event : MiniJson.asArray(m.get("deletionWindow"))) {
                    Map<String, Object> ev = MiniJson.asObject(event);
                    if (ev != null) deletionWindow.add(new PinSyncCore.DeletionEvent(
                            PinSyncCore.num(ev, "at"), PinSyncCore.str(ev, "id")));
                }
                PinSyncCore.copyFloors(m, quarantineFloors);
                kEnabled = MiniJson.bool(m, "k", false);
                trackLocalIds();
                if (vaultSnapshot == null) sink.applyState(shadow);
                else importLocal(vaultSnapshot, System.currentTimeMillis());
                if (!quarantine.isEmpty() || !heldIncoming.isEmpty()) {
                    quarantinePeer = MiniJson.str(m, "quarantinePeer", "");
                    quarantineDeletions = (int) MiniJson.lng(m, "quarantineDeletions", quarantine.size());
                    sink.onQuarantine(quarantineDeletions, quarantinePeer);
                }
            }
        }
        scheduleDigest(0);      // T2 rearms itself
    }

    private void persist() {
        if (persister == null || !vaultUnlocked.getAsBoolean()) return;
        Map<String, Object> m = new LinkedHashMap<>();
        m.put("v", 1L);
        m.put("self", selfBy);
        m.put("state", shadow);
        PinSyncCore.copyFloors(quarantineFloors, m);
        m.put("quarantine", new ArrayList<>(quarantine));
        m.put("heldIncoming", new ArrayList<>(heldIncoming.values()));
        m.put("quarantinePeer", quarantinePeer);
        m.put("quarantineDeletions", quarantineDeletions);
        List<Map<String, Object>> events = new ArrayList<>();
        for (PinSyncCore.DeletionEvent ev : deletionWindow) {
            Map<String, Object> event = new LinkedHashMap<>();
            event.put("at", ev.atMs);
            event.put("id", ev.id);
            events.add(event);
        }
        m.put("deletionWindow", events);
        m.put("k", kEnabled);
        persister.save(V3Crypto.utf8(MiniJson.stringify(m)));
    }

    // ------------------------------------------------------------------ §18.10 rate budget / 429

    private boolean budgetOk(long now) {
        while (!sentAt.isEmpty() && now - sentAt.peekFirst() > RATE_WINDOW_MS) sentAt.pollFirst();
        return sentAt.size() < PinSyncCore.PIN_RATE_MAX_PER_MIN;
    }

    /** One send counts once even though {@link V3Sync#sendControl} fans out over LAN + relay. */
    private boolean transmit(byte[] body, String target, boolean delta, long now) {
        if (selfBy.isEmpty() || (target != null && !target.isEmpty() && !roster.contains(target))
                || !outboundEnabled.getAsBoolean() || now < relayMuteUntil) return false;                                   // §18.10 429 backoff (relay path paused)
        if (!budgetOk(now)) {
            if (delta && deferred.size() < MAX_DEFERRED) {
                Map<String, Object> d = new LinkedHashMap<>();
                d.put("body", body);
                d.put("target", target == null ? "" : target);
                deferred.add(d);
                scheduleDeferredDrain();
                return true;
            }
            return false;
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
        return r.sent();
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
            Map<String, Object> message = V3Crypto.parseObject(body);
            if (!canSendK(target) && (PinSyncCore.floor(message, "k") > 0
                    || PinSyncCore.list(message, "i").stream().anyMatch(it -> PinSyncCore.bool(it, "secret")))) continue;
            Map<String, Object> wants = MiniJson.asObject(message.get("want"));
            for (String type : new String[]{"g", "i"}) {
                List<Object> ids = MiniJson.asArray(wants.get(type));
                ids.removeIf(id -> {
                    Wanted w = inflight.get(type + "|" + id);
                    return w == null || !w.peer.equals(target) || w.expiresAt <= now;
                });
            }
            if (PinSyncCore.list(message, "g").isEmpty() && PinSyncCore.list(message, "i").isEmpty()
                    && MiniJson.asArray(wants.get("g")).isEmpty() && MiniJson.asArray(wants.get("i")).isEmpty()
                    && PinSyncCore.floor(message, "c") == 0 && PinSyncCore.floor(message, "k") == 0
                    && !PinSyncCore.bool(message, "more")) continue;
            boolean sent = transmit(V3Crypto.utf8(MiniJson.stringify(message)), target, true, now);
            for (String type : new String[]{"g", "i"}) {
                for (Object id : MiniJson.asArray(wants.get(type))) {
                    String key = type + "|" + id;
                    Wanted w = inflight.get(key);
                    if (w == null || !w.peer.equals(target)) continue;
                    if (sent) rememberWant(key, new Wanted(w.peer, w.rev, w.by, w.ch, now + WANT_TTL_MS));
                    else releaseWant(key);
                }
            }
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

    /** Roster/epoch come from V3Sync; relay presence is used only to release inflight requests. */
    public synchronized void updatePeers(long epoch, Set<String> active, Set<String> present,
                                         boolean connected, long now) {
        roster = new HashSet<>(active);
        Set<String> disconnected = new HashSet<>(online);
        disconnected.removeAll(present);
        online = new HashSet<>(present);
        if (transportConnected && !connected) inflight.clear();
        transportConnected = connected;
        peerK.keySet().retainAll(roster);
        peerSeen.keySet().retainAll(roster);
        inflight.values().removeIf(w -> !roster.contains(w.peer) || disconnected.contains(w.peer));
        wantedByPeer.values().removeIf(w -> !roster.contains(w.peer));
        batches.values().removeIf(b -> !roster.contains(b.sender));
        if (lastEpoch == epoch) return;
        lastEpoch = epoch;
        peerK.clear();
        peerSeen.clear();
        indexReplyAt.clear();
        inflight.clear();
        wantedByPeer.clear();
        mismatches.clear();
        batches.clear();
        deferred.clear();
        localDelta.clear();
        localDeltaFirst = 0;
        if (restored) sendDigest(now);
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
            for (String peer : peerK.keySet()) {
                if (!canSendK(peer)) continue;
                Long seen = peerSeen.get(peer);
                if (seen != null && now - seen <= PEER_ONLINE_MS)
                    pushDelta(Collections.<Map<String, Object>>emptyList(), kI,
                            Collections.emptyList(), Collections.emptyList(), peer, now, 0, PinSyncCore.floor(shadow, "k"));
            }
        }
    }

    private void pushDelta(List<Map<String, Object>> g, List<Map<String, Object>> i,
                           List<String> wantG, List<String> wantI, String target, long now) {
        pushDelta(g, i, wantG, wantI, target, now, PinSyncCore.floor(shadow, "c"), PinSyncCore.floor(shadow, "k"));
    }

    private boolean canSendK(String target) {
        return kEnabled && localKAllowed.getAsBoolean() && target != null && roster.contains(target)
                && Long.valueOf(lastEpoch).equals(peerK.get(target));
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
        List<?> messages = (List<?>) ch.get("messages");
        for (int n = 0; n < messages.size(); n++) {
            boolean queued = transmit((byte[]) messages.get(n), target, true, now);
            if (n == 0 && !queued) {
                for (String id : wantG) releaseWant("g|" + id);
                for (String id : wantI) releaseWant("i|" + id);
            }
        }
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
        if (selfBy.isEmpty() || !vaultUnlocked.getAsBoolean() || raw == null
                || raw.length > PinSyncCore.PIN_MAX_MSG_BYTES || !roster.contains(sender)) return;
        Map<String, Object> m = V3Crypto.parseObject(raw);
        if (m == null) return;
        Long version = V3Crypto.jlong(m.get("v"));
        if (!Long.valueOf(PinSyncCore.VERSION).equals(version)) {
            incompatiblePinSyncPeers.add(sender);
            sink.log("pinsync: 对方版本过旧，常驻条目未同步");
            return;
        }
        incompatiblePinSyncPeers.remove(sender);
        String t = MiniJson.str(m, "t", "");
        if (!"digest".equals(t) && !"index".equals(t) && !"delta".equals(t)) return;
        peerSeen.put(sender, now);
        switch (t) {
            case "digest": onDigest(m, sender, now); break;
            case "index": if (directed) onIndex(m, sender, now); break;
            case "delta": onDelta(m, sender, senderName, instanceId, directed, now); break;
            default: break;                                             // unknown type: drop, count only
        }
    }

    private void onDigest(Map<String, Object> m, String sender, long now) {
        Map<String, Object> sc = MiniJson.asObject(m.get("sc"));
        if (!validScopeDigest(MiniJson.asObject(sc.get("c")))) return;
        boolean hasK = sc.containsKey("k");
        if (hasK && !validScopeDigest(MiniJson.asObject(sc.get("k")))) return;
        if (hasK) peerK.put(sender, lastEpoch);
        else peerK.remove(sender);
        for (String scope : new String[]{PinSyncCore.SCOPE_COMMON, PinSyncCore.SCOPE_SECRET}) {
            Map<String, Object> dg = MiniJson.asObject(sc.get(scope));
            if (dg == null) continue;
            String key = sender + "|" + scope;
            String token = MiniJson.lng(dg, "n", -1) + ":" + MiniJson.str(dg, "h", "");
            if (!token.equals(peerScopeDigest.put(key, token))) {
                limitRejects.keySet().removeIf(k -> k.startsWith(sender + "|"));
            }
        }
        if (!outboundEnabled.getAsBoolean()) return;
        for (final String scope : new String[]{PinSyncCore.SCOPE_COMMON, PinSyncCore.SCOPE_SECRET}) {
            Map<String, Object> remote = MiniJson.asObject(sc.get(scope));
            if (!validScopeDigest(remote)) continue;
            if (PinSyncCore.SCOPE_SECRET.equals(scope) && !canSendK(sender)) continue;
            Map<String, Object> mine = PinSyncCore.digest(shadow, scope);
            boolean same = PinSyncCore.num(mine, "n") == MiniJson.lng(remote, "n", -1)
                    && PinSyncCore.str(mine, "h").equals(MiniJson.str(remote, "h", ""));
            if (same) continue;
            String key = sender + "|" + scope;
            Long last = indexReplyAt.get(key);
            if (last != null && now - last < INDEX_REPLY_MIN_MS) continue;
            indexReplyAt.put(key, now);
            long delay = 500 + (long) (rnd.nextDouble() * 2_500);        // §18.8.4-1 jittered reply
            long epoch = lastEpoch;
            scheduler.after(delay, () -> sendIndex(sender, scope, epoch, System.currentTimeMillis()));
        }
    }

    private static boolean validScopeDigest(Map<String, Object> digest) {
        if (digest == null) return false;
        Long count = V3Crypto.jlong(digest.get("n"));
        return count != null && count >= 0 && V3Crypto.b64uDecode(PinSyncCore.str(digest, "h"), 32) != null;
    }

    private synchronized void sendIndex(String sender, String scope, long epoch, long now) {
        if (lastEpoch != epoch) return;
        if (PinSyncCore.SCOPE_SECRET.equals(scope) && !canSendK(sender)) return;
        byte[] body = V3Crypto.utf8(MiniJson.stringify(PinSyncCore.newIndexMsg(shadow, scope)));
        transmit(body, sender, false, now);
    }

    private void onIndex(Map<String, Object> m, String sender, long now) {
        String scope = MiniJson.str(m, "s", "");
        if (!PinSyncCore.SCOPE_COMMON.equals(scope) && !PinSyncCore.SCOPE_SECRET.equals(scope)) return;
        boolean secretScope = PinSyncCore.SCOPE_SECRET.equals(scope);
        if (secretScope) {
            if (!kEnabled || !localKAllowed.getAsBoolean() || !(m.get("g") instanceof List)
                    || !MiniJson.asArray(m.get("g")).isEmpty() || !(m.get("i") instanceof List)) return;
            for (Object row : MiniJson.asArray(m.get("i"))) if (!validIndexRow(MiniJson.asArray(row))) return;
            peerK.put(sender, lastEpoch);
        }
        if (!outboundEnabled.getAsBoolean()) return;
        inflight.values().removeIf(w -> w.expiresAt <= now);
        wantedByPeer.values().removeIf(w -> wantedVersionExpired(w, now));
        mismatches.values().removeIf(expires -> expires <= now);
        long localFloor = PinSyncCore.floor(shadow, scope);
        Long advertisedFloor = V3Crypto.jlong(m.get("f"));
        long remoteFloor = advertisedFloor != null && PinSyncCore.validFloor(advertisedFloor, now) ? advertisedFloor : 0;
        long floor = Math.max(localFloor, remoteFloor);
        Map<String, Map<String, Object>> localGroups = new HashMap<>(), localItems = new HashMap<>();
        Set<String> quarantinedKey = new HashSet<>();
        for (Map<String, Object> t : quarantine)
            quarantinedKey.add(PinSyncCore.str(t, "id") + "" + PinSyncCore.num(t, "rev") + PinSyncCore.str(t, "by") + PinSyncCore.contentHash(t, "i"));
        for (Map<String, Object> t : heldIncoming.values())
            quarantinedKey.add(PinSyncCore.str(t, "id") + PinSyncCore.num(t, "rev") + PinSyncCore.str(t, "by") + PinSyncCore.contentHash(t, "i"));
        Map<String, Object> sorted = PinSyncCore.sorted(shadow);
        if (PinSyncCore.SCOPE_COMMON.equals(scope))
            for (Map<String, Object> g : PinSyncCore.list(sorted, "g")) localGroups.put(PinSyncCore.str(g, "id"), g);
        for (Map<String, Object> it : PinSyncCore.list(sorted, "i"))
            if (PinSyncCore.bool(it, "secret") == secretScope) localItems.put(PinSyncCore.str(it, "id"), it);
        Set<String> advertisedGroups = new HashSet<>(), advertisedItems = new HashSet<>();
        List<Map<String, Object>> pushG = new ArrayList<>(), pushI = new ArrayList<>();
        List<String> wantG = new ArrayList<>(), wantI = new ArrayList<>();
        if (!secretScope) {
            for (Object row : MiniJson.asArray(m.get("g")))
                indexRow(row, advertisedGroups, localGroups, pushG, wantG, quarantinedKey, now, floor, "g", sender);
        }
        for (Object row : MiniJson.asArray(m.get("i"))) indexRow(row, advertisedItems, localItems, pushI, wantI, quarantinedKey, now, floor, "i", sender);
        for (Map<String, Object> g : PinSyncCore.list(sorted, "g"))
            if (PinSyncCore.SCOPE_COMMON.equals(scope) && PinSyncCore.num(g, "rev") > floor && !advertisedGroups.contains(PinSyncCore.str(g, "id"))) pushG.add(g);
        for (Map<String, Object> it : PinSyncCore.list(sorted, "i"))
            if (PinSyncCore.bool(it, "secret") == secretScope && PinSyncCore.num(it, "rev") > floor && !advertisedItems.contains(PinSyncCore.str(it, "id"))) pushI.add(it);
        if (pushG.isEmpty() && pushI.isEmpty() && wantG.isEmpty() && wantI.isEmpty() && localFloor <= remoteFloor) return;
        pushDelta(pushG, pushI, wantG, wantI, sender, now,
                secretScope ? 0 : localFloor, secretScope ? localFloor : 0);
    }

    private static boolean validIndexRow(List<Object> row) {
        if (row.size() != 5 || !(row.get(0) instanceof String) || !(row.get(2) instanceof String)
                || !(row.get(4) instanceof String)) return false;
        Long rev = V3Crypto.jlong(row.get(1)), del = V3Crypto.jlong(row.get(3));
        return rev != null && rev >= 1 && rev <= PinSyncCore.PIN_MAX_REV && del != null && (del == 0 || del == 1)
                && PinSyncCore.validId((String) row.get(0)) && V3Crypto.isHex32((String) row.get(2))
                && V3Crypto.b64uDecode((String) row.get(4), 32) != null;
    }

    private void indexRow(Object row0, Set<String> advertised, Map<String, Map<String, Object>> local,
                          List<Map<String, Object>> push, List<String> want, Set<String> quarantinedKey, long now,
                          long floor, String type, String sender) {
        List<Object> row = MiniJson.asArray(row0);
        if (!validIndexRow(row)) return;
        String id = (String) row.get(0), by = (String) row.get(2), ch = (String) row.get(4);
        long rev = (long) V3Crypto.jlong(row.get(1));
        if (!advertised.add(id)) return;
        Map<String, Object> l = local.get(id);
        long lr = l == null ? 0 : PinSyncCore.num(l, "rev");
        String lb = l == null ? "" : PinSyncCore.str(l, "by");
        String lh = l == null ? "" : PinSyncCore.contentHash(l, type);
        String key = type + "|" + id;
        if (l != null && lr > floor && PinSyncCore.newer(lr, lb, lh, rev, by, ch)) push.add(l);
        else if (rev > floor && rev <= now + PinSyncCore.PIN_FUTURE_SKEW_MS
                && PinSyncCore.newer(rev, by, ch, lr, lb, lh)
                && !quarantinedKey.contains(id + rev + by + ch) && !limitRejects.containsKey(sender + "|" + type + "|" + id + "|" + rev + "|" + by + "|" + ch)
                && !inflight.containsKey(key)
                && !mismatches.containsKey(sender + "|" + key + "|" + ch)) {
            want.add(id);
            rememberWant(key, new Wanted(sender, rev, by, ch, now + WANT_TTL_MS));
        }
    }

    private void rememberWant(String key, Wanted w) {
        inflight.put(key, w);
        wantedByPeer.put(w.peer + "|" + key, w);
    }

    private void releaseWant(String key) {
        Wanted released = inflight.remove(key);
        if (released != null) wantedByPeer.remove(released.peer + "|" + key);
    }

    private static boolean wantedVersionExpired(Wanted w, long now) {
        return w.expiresAt - WANT_TTL_MS + WANT_MISMATCH_MS <= now;
    }

    private void wantedArrived(Map<String, Object> record, String type, String sender, long now) {
        String key = type + "|" + PinSyncCore.str(record, "id");
        Wanted selected = inflight.get(key);
        boolean valid = "g".equals(type) ? PinSyncCore.validGroup(record) : PinSyncCore.validItem(record);
        if (valid || (selected != null && sender.equals(selected.peer))) inflight.remove(key);
        Wanted w = wantedByPeer.remove(sender + "|" + key);
        if (w == null || wantedVersionExpired(w, now)) return;
        if (!valid || !w.ch.equals(PinSyncCore.contentHash(record, type))) {
            mismatches.put(sender + "|" + key + "|" + w.ch, now + WANT_MISMATCH_MS);
        }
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
        Long fc = V3Crypto.jlong(m.get("fc")), fk = V3Crypto.jlong(m.get("fk"));
        if (fc != null && PinSyncCore.validFloor(fc, now)) b.fc = Math.max(b.fc, fc);
        if (peerKNow && fk != null && PinSyncCore.validFloor(fk, now)) b.fk = Math.max(b.fk, fk);
        for (Object g : MiniJson.asArray(m.get("g"))) {
            Map<String, Object> rec = MiniJson.asObject(g);
            if (rec != null) {
                wantedArrived(rec, "g", sender, now);
                b.g.add(rec);
            }
        }
        for (Object it : MiniJson.asArray(m.get("i"))) {
            Map<String, Object> rec = MiniJson.asObject(it);
            // §18.2: a peer that never advertised scope k in its digest cannot inject secret records.
            if (rec != null && (peerKNow || !PinSyncCore.bool(rec, "secret"))) {
                wantedArrived(rec, "i", sender, now);
                b.i.add(rec);
            }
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
        for (Object x : MiniJson.asArray(want.get("g"))) if (x instanceof String) b.wantG.add((String) x);
        for (Object x : MiniJson.asArray(want.get("i"))) if (x instanceof String) b.wantI.add((String) x);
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
        if (b.fc > PinSyncCore.floor(quarantineFloors, "c")) PinSyncCore.setFloor(in, "c", b.fc);
        if (peerKNow && b.fk > PinSyncCore.floor(quarantineFloors, "k")) PinSyncCore.setFloor(in, "k", b.fk);
        PinSyncCore.list(in, "g").addAll(b.g);
        Map<String, Map<String, Object>> heldDeletes = new HashMap<>();
        for (Map<String, Object> it : quarantine) heldDeletes.put(PinSyncCore.str(it, "id"), it);
        for (Map<String, Object> it : b.i) {
            String id = PinSyncCore.str(it, "id");
            Map<String, Object> pending = PinSyncCore.bool(it, "del") ? heldDeletes.get(id) : heldIncoming.get(id);
            if (pending == null || PinSyncCore.newer(it, pending, "i")) PinSyncCore.list(in, "i").add(it);
        }
        Map<String, Object> r = PinSyncCore.applyBatchWindowed(shadow, in, now, peerKNow, deletionWindow);
        shadow = PinSyncCore.sorted((Map<String, Object>) r.get("state"));
        List<?> drops = (List<?>) r.get("drops");
        int limitDrops = 0;
        for (Object d : drops) {
            Map<String, Object> drop = MiniJson.asObject(d);
            if ("limit_exceeded".equals(MiniJson.str(drop, "reason", ""))) limitDrops++;
            if ("limit_exceeded".equals(MiniJson.str(drop, "reason", ""))) {
                String type = MiniJson.str(drop, "type", ""), id = MiniJson.str(drop, "id", "");
                Map<String, Object> rejected = "g".equals(type) ? findRecord(in, "g", id) : findRecord(in, "i", id);
                if (rejected != null) {
                    String scope = "g".equals(type) ? PinSyncCore.SCOPE_COMMON : PinSyncCore.scope(rejected);
                    String digest = peerScopeDigest.get(sender + "|" + scope);
                    if (digest != null) limitRejects.put(sender + "|" + type + "|" + id + "|"
                            + PinSyncCore.num(rejected, "rev") + "|" + PinSyncCore.str(rejected, "by") + "|"
                            + PinSyncCore.contentHash(rejected, type), digest);
                }
            }
            sink.log("pinsync drop " + MiniJson.str(drop, "type", "") + " " + MiniJson.str(drop, "id", "")
                    + " (" + MiniJson.str(drop, "reason", "") + ")");
        }
        if (limitDrops > 0) sink.onLimitExceeded(limitDrops);
        if (PinSyncCore.bool(r, "triggered")) {
            boolean changed = false;
            for (Map<String, Object> next : PinSyncCore.list(r, "quarantined")) {
                String id = PinSyncCore.str(next, "id");
                Map<String, Object> old = quarantine.stream()
                        .filter(it -> id.equals(PinSyncCore.str(it, "id"))).findFirst().orElse(null);
                if (old != null && !PinSyncCore.newer(next, old, "i")) continue;
                if (old != null) quarantine.remove(old);
                quarantine.add(next);
                changed = true;
            }
            for (Map<String, Object> next : PinSyncCore.list(r, "heldIncoming")) {
                String id = PinSyncCore.str(next, "id");
                Map<String, Object> old = heldIncoming.get(id);
                if (old != null && !PinSyncCore.newer(next, old, "i")) continue;
                heldIncoming.put(id, next);
                changed = true;
            }
            for (String scope : new String[]{"c", "k"}) {
                long held = PinSyncCore.floor(r, scope);
                if (held > PinSyncCore.floor(quarantineFloors, scope)) {
                    PinSyncCore.setFloor(quarantineFloors, scope, held);
                    changed = true;
                }
            }
            if (changed) {
                quarantinePeer = b.name;
                quarantineDeletions = (int) PinSyncCore.num(r, "deletions");
            }
            projectState();
            persist();
            if (changed) sink.onQuarantine(quarantineDeletions, b.name);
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
        if (quarantine.isEmpty() && heldIncoming.isEmpty()) return null;
        Map<String, Object> m = new LinkedHashMap<>();
        m.put("count", (long) quarantineDeletions);
        m.put("peer", quarantinePeer);
        return m;
    }

    /** The user's [删除] / [保留] decision on the §18.9 gate. */
    public synchronized void resolveQuarantine(boolean delete, long now) {
        if (quarantine.isEmpty() && heldIncoming.isEmpty()) return;
        List<Map<String, Object>> held = new ArrayList<>(quarantine);
        List<Map<String, Object>> overflow = new ArrayList<>(heldIncoming.values());
        quarantine.clear();
        heldIncoming.clear();
        quarantineDeletions = 0;
        quarantinePeer = "";
        if (delete) {
            Map<String, Object> in = PinSyncCore.state();
            PinSyncCore.copyFloors(quarantineFloors, in);
            PinSyncCore.list(in, "i").addAll(held);
            PinSyncCore.list(in, "i").addAll(overflow);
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
        restored = false;
        roster = Collections.emptySet();
        online = Collections.emptySet();
        transportConnected = false;
        inflight.clear();
        wantedByPeer.clear();
        mismatches.clear();
        deletionWindow.clear();
        heldIncoming.clear();
        peerK.clear();
        peerSeen.clear();
        indexReplyAt.clear();
        batches.clear();
        deferred.clear();
        localDelta.clear();
        localDeltaFirst = 0;
        lastLocalIds.clear();
        movedFrom.clear();
        incompatiblePinSyncPeers.clear();
        peerScopeDigest.clear();
        limitRejects.clear();
        quarantine.clear();
        PinSyncCore.copyFloors(PinSyncCore.state(), quarantineFloors);
        quarantinePeer = "";
        quarantineDeletions = 0;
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

    private static Map<String, Object> findRecord(Map<String, Object> state, String type, String id) {
        for (Map<String, Object> r : PinSyncCore.list(state, type))
            if (id.equals(PinSyncCore.str(r, "id"))) return r;
        return null;
    }
}
