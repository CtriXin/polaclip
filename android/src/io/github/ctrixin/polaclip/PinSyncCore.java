package io.github.ctrixin.polaclip;

import java.nio.charset.StandardCharsets;
import java.security.MessageDigest;
import java.util.*;

/**
 * Protocol v3 §18 PinSync v2 pure-Java primitives, kept byte-exact with the Go reference
 * ({@code relay/internal/pinsync}) that generates {@code spec/pin-sync-vectors.json}. Records are
 * {@code Map<String,Object>} so the wire shape stays exact; a "state" is {@code {g:[Group],i:[Item]}}.
 * Pure JVM — unit-tested by {@code tests/PinSyncVectorsTest.java} against the canonical vectors.
 */
public final class PinSyncCore {
    private PinSyncCore() {}

    // §18.11 constants
    public static final int VERSION = 2;
    public static final long BULK_GATE_WINDOW_MS = 600_000L;
    public static final int PIN_MAX_ITEMS = 400;
    public static final int PIN_MAX_GROUPS = 12;
    public static final int PIN_MAX_TOMBSTONES = 500;
    public static final int PIN_MAX_ITEM_TEXT_BYTES = 65536;
    public static final int PIN_MAX_TITLE_BYTES = 256;
    public static final int PIN_MAX_GROUP_NAME_BYTES = 64;
    public static final int PIN_MAX_SRC_BYTES = 128;
    public static final int MAX_BATCH_MESSAGES = 64;
    public static final int PIN_MAX_MSG_BYTES = 180000;
    public static final long PIN_FUTURE_SKEW_MS = 600000;
    public static final long PIN_MAX_REV = (1L << 53) - 1;
    public static final String PIN_SYSTEM_BY = "00000000000000000000000000000000";
    public static final String GROUP_COMMON = "common";
    public static final String GROUP_SECRET = "secret";
    public static final String SCOPE_COMMON = "c";
    public static final String SCOPE_SECRET = "k";
    public static final int PIN_GATE_MIN_DELETES = 5;
    public static final int PIN_GATE_PERCENT = 25;
    public static final int PIN_RATE_MAX_PER_MIN = 12;
    public static final int PIN_TTL_SECONDS = 60;
    /** §18.2 inner padding buckets. */
    public static final long[] PIN_TEXT_BUCKETS = {256, 1024, 4096, 16384, 65536, 262144};

    // §18.5 drop reasons
    public static final String DROP_INVALID = "invalid";
    public static final String DROP_SCOPE_DISABLED = "scope_disabled";
    public static final String DROP_FUTURE_REV = "future_rev";
    public static final String DROP_SECRET_CHANGED = "secret_changed";

    private static final java.util.regex.Pattern UUID_RE =
            java.util.regex.Pattern.compile("^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$");
    private static final java.util.regex.Pattern BY_RE = java.util.regex.Pattern.compile("^[0-9a-f]{32}$");
    private static final java.util.regex.Pattern COLOR_RE = java.util.regex.Pattern.compile("^#[0-9A-F]{6}$");

    // ------------------------------------------------------------------ small helpers

    public static String str(Map<String, Object> m, String k) {
        Object v = m.get(k);
        return v instanceof String ? (String) v : "";
    }

    public static long num(Map<String, Object> m, String k) {
        Object v = m.get(k);
        return v instanceof Number ? ((Number) v).longValue() : 0;
    }

    public static boolean bool(Map<String, Object> m, String k) { return Boolean.TRUE.equals(m.get(k)); }

    private static int utf8len(String s) { return s.getBytes(StandardCharsets.UTF_8).length; }

    @SuppressWarnings("unchecked")
    public static List<Map<String, Object>> list(Map<String, Object> s, String k) {
        Object v = s.get(k);
        if (v instanceof List) return (List<Map<String, Object>>) v;
        List<Map<String, Object>> out = new ArrayList<>();
        s.put(k, out);
        return out;
    }

    public static Map<String, Object> state() {
        Map<String, Object> s = new LinkedHashMap<>();
        s.put("g", new ArrayList<Map<String, Object>>());
        s.put("i", new ArrayList<Map<String, Object>>());
        return s;
    }

    private static String id(Map<String, Object> m) { return str(m, "id"); }

    /**
     * §18.3 record ids are lowercase UUIDs. Records already UUID-shaped pass through; legacy local ids
     * ({@code "p…"}, {@code "g…"}) map deterministically (uuid5-style SHA-256 namespace hash) so a pin keeps
     * one stable record id across restarts and peers.
     */
    public static String recordId(String localId, String kind) {
        if (localId != null && UUID_RE.matcher(localId).matches()) return localId;
        byte[] h;
        try {
            h = MessageDigest.getInstance("SHA-256")
                    .digest(("polaclip-" + kind + ":" + localId).getBytes(StandardCharsets.UTF_8));
        } catch (Exception e) {
            throw new AssertionError(e);
        }
        h[6] = (byte) ((h[6] & 0x0f) | 0x50);      // version 5
        h[8] = (byte) ((h[8] & 0x3f) | 0x80);      // variant 10
        StringBuilder sb = new StringBuilder(36);
        for (int i = 0; i < 16; i++) {
            if (i == 4 || i == 6 || i == 8 || i == 10) sb.append('-');
            sb.append(Character.forDigit((h[i] >> 4) & 0xf, 16)).append(Character.forDigit(h[i] & 0xf, 16));
        }
        return sb.toString();
    }

    /** Sorted-by-id copy (the reference keeps slices sorted by id for readable output). */
    public static Map<String, Object> sorted(Map<String, Object> s) {
        Map<String, Object> out = state();
        copyFloors(s, out);
        List<Map<String, Object>> g = new ArrayList<>(list(s, "g")), i = new ArrayList<>(list(s, "i"));
        Comparator<Map<String, Object>> byId = Comparator.comparing(PinSyncCore::id);
        g.sort(byId);
        i.sort(byId);
        ((List<Map<String, Object>>) out.get("g")).addAll(g);
        ((List<Map<String, Object>>) out.get("i")).addAll(i);
        return out;
    }

    // ------------------------------------------------------------------ §18.3 validity

    static boolean validId(String id) { return UUID_RE.matcher(id).matches(); }

    private static boolean headOk(Map<String, Object> m) {
        long rev = num(m, "rev");
        return validId(id(m)) && rev >= 1 && rev <= PIN_MAX_REV && BY_RE.matcher(str(m, "by")).matches();
    }

    public static boolean validGroup(Map<String, Object> g) {
        if (!headOk(g)) return false;
        if (bool(g, "del")) return str(g, "name").isEmpty() && str(g, "color").isEmpty() && num(g, "ord") == 0;
        long ord = num(g, "ord");
        int name = utf8len(str(g, "name"));
        return name >= 1 && name <= PIN_MAX_GROUP_NAME_BYTES && COLOR_RE.matcher(str(g, "color")).matches()
                && ord >= 0 && ord <= PIN_MAX_REV;
    }

    public static boolean validItem(Map<String, Object> it) {
        if (!headOk(it)) return false;
        if (bool(it, "del")) {
            return str(it, "gid").isEmpty() && str(it, "title").isEmpty() && str(it, "text").isEmpty()
                    && str(it, "src").isEmpty() && num(it, "cat") == 0 && num(it, "ord") == 0;
        }
        String gid = str(it, "gid");
        if (!GROUP_COMMON.equals(gid) && !GROUP_SECRET.equals(gid) && !UUID_RE.matcher(gid).matches()) return false;
        if (GROUP_SECRET.equals(gid) && !bool(it, "secret")) return false;
        long cat = num(it, "cat"), ord = num(it, "ord");
        int title = utf8len(str(it, "title")), text = utf8len(str(it, "text")), src = utf8len(str(it, "src"));
        return title <= PIN_MAX_TITLE_BYTES && text >= 1 && text <= PIN_MAX_ITEM_TEXT_BYTES && src <= PIN_MAX_SRC_BYTES
                && cat >= 0 && cat <= PIN_MAX_REV && ord >= 0 && ord <= PIN_MAX_REV;
    }

    public static boolean validFloor(long floor, long now) {
        return floor >= 0 && floor <= PIN_MAX_REV && floor <= now + PIN_FUTURE_SKEW_MS;
    }

    public static String floorKey(String scope) { return SCOPE_SECRET.equals(scope) ? "fk" : "fc"; }

    public static long floor(Map<String, Object> state, String scope) {
        return num(state, floorKey(scope));
    }

    public static void setFloor(Map<String, Object> state, String scope, long floor) {
        if (floor > 0) state.put(floorKey(scope), floor);
        else state.remove(floorKey(scope));
    }

    static void copyFloors(Map<String, Object> from, Map<String, Object> to) {
        setFloor(to, SCOPE_COMMON, floor(from, SCOPE_COMMON));
        setFloor(to, SCOPE_SECRET, floor(from, SCOPE_SECRET));
    }

    static String scope(Map<String, Object> record) {
        return bool(record, "secret") ? SCOPE_SECRET : SCOPE_COMMON;
    }

    private static String bit(boolean value) { return value ? "1" : "0"; }

    private static String ns(String value) { return utf8len(value) + ":" + value; }

    public static String contentHash(Map<String, Object> r, String type) {
        String payload = "g".equals(type)
                ? ns(str(r, "name")) + "\n" + ns(str(r, "color")) + "\n"
                : bit(bool(r, "secret")) + "\n" + ns(str(r, "gid")) + "\n" + ns(str(r, "title"))
                    + "\n" + ns(str(r, "text")) + "\n" + ns(str(r, "src")) + "\n" + num(r, "cat") + "\n";
        String preimage = type + "\n" + bit(bool(r, "del")) + "\n" + payload + num(r, "ord") + "\n";
        try {
            return Base64.getUrlEncoder().withoutPadding().encodeToString(
                    MessageDigest.getInstance("SHA-256").digest(preimage.getBytes(StandardCharsets.UTF_8)));
        } catch (java.security.NoSuchAlgorithmException e) {
            throw new AssertionError(e);
        }
    }

    public static boolean newer(long revA, String byA, long revB, String byB) {
        return newer(revA, byA, "", revB, byB, "");
    }

    public static boolean newer(long revA, String byA, String chA, long revB, String byB, String chB) {
        if (revA != revB) return revA > revB;
        int by = byA.compareTo(byB);
        return by == 0 ? chA.compareTo(chB) > 0 : by > 0;
    }

    static boolean newer(Map<String, Object> a, Map<String, Object> b, String type) {
        long ar = num(a, "rev"), br = num(b, "rev");
        String ab = str(a, "by"), bb = str(b, "by");
        return ar == br && ab.equals(bb)
                ? contentHash(a, type).compareTo(contentHash(b, type)) > 0
                : newer(ar, ab, br, bb);
    }

    /** §18.3: rev = max(now_ms, old.rev + 1). */
    public static long localRev(long nowMs, long oldRev) { return Math.max(nowMs, oldRev + 1); }

    // ------------------------------------------------------------------ §18.7 digest

    /** Sorted canonical lines of one scope, WITHOUT the trailing "\n" (§18.7). */
    public static List<String> digestLines(Map<String, Object> s, String scope) {
        List<String> out = new ArrayList<>();
        if (floor(s, scope) > 0) out.add("f\t" + floor(s, scope));
        if (SCOPE_COMMON.equals(scope)) {
            for (Map<String, Object> g : list(s, "g"))
                out.add("g\t" + id(g) + "\t" + num(g, "rev") + "\t" + str(g, "by") + "\t" + bit(bool(g, "del")) + "\t" + contentHash(g, "g"));
        }
        boolean wantSecret = SCOPE_SECRET.equals(scope);
        for (Map<String, Object> it : list(s, "i")) {
            if (bool(it, "secret") == wantSecret)
                out.add("i\t" + id(it) + "\t" + num(it, "rev") + "\t" + str(it, "by") + "\t" + bit(bool(it, "del")) + "\t" + contentHash(it, "i"));
        }
        Collections.sort(out);
        return out;
    }

    public static String canonical(Map<String, Object> s, String scope) {
        StringBuilder b = new StringBuilder();
        for (String l : digestLines(s, scope)) b.append(l).append('\n');
        return b.toString();
    }

    /** {@code {n, h}} of one scope; h = b64u(SHA-256(canonical)). */
    public static Map<String, Object> digest(Map<String, Object> s, String scope) {
        List<String> lines = digestLines(s, scope);
        byte[] h;
        try {
            MessageDigest md = MessageDigest.getInstance("SHA-256");
            for (String l : lines) md.update((l + "\n").getBytes(StandardCharsets.UTF_8));
            h = md.digest();
        } catch (Exception e) {
            throw new AssertionError(e);
        }
        Map<String, Object> o = new LinkedHashMap<>();
        o.put("n", (long) lines.size());
        o.put("h", java.util.Base64.getUrlEncoder().withoutPadding().encodeToString(h));
        return o;
    }

    // ------------------------------------------------------------------ §18.5 merge

    private static Map<String, Object> drop(String type, String id, String reason) {
        Map<String, Object> d = new LinkedHashMap<>();
        d.put("type", type);
        d.put("id", id);
        d.put("reason", reason);
        return d;
    }

    /** Validate records, apply floors and reconcile live records in two passes. */
    public static Map<String, Object> merge(Map<String, Object> local, Map<String, Object> in, long nowMs, boolean kEnabled) {
        return merge(local, in, nowMs, kEnabled, Collections.emptySet());
    }

    private static Map<String, Object> merge(Map<String, Object> local, Map<String, Object> in, long nowMs,
                                              boolean kEnabled, Set<String> protectedItems) {
        Map<String, Object> out = state();
        List<Map<String, Object>> drops = new ArrayList<>();
        List<Map<String, Object>> limitDrops = new ArrayList<>();
        for (String scope : Arrays.asList(SCOPE_COMMON, SCOPE_SECRET)) {
            long proposed = floor(in, scope);
            long previous = floor(local, scope);
            if (proposed != 0 && SCOPE_SECRET.equals(scope) && !kEnabled) {
                drops.add(drop("f", scope, DROP_SCOPE_DISABLED));
            } else if (proposed > nowMs + PIN_FUTURE_SKEW_MS) {
                drops.add(drop("f", scope, DROP_FUTURE_REV));
            } else if (!validFloor(proposed, nowMs)) {
                drops.add(drop("f", scope, DROP_INVALID));
            } else {
                previous = Math.max(previous, proposed);
            }
            setFloor(out, scope, previous);
        }
        mergeRecords(local, in, out, drops, limitDrops, "g", nowMs, kEnabled, PIN_MAX_GROUPS, Collections.emptySet());
        mergeRecords(local, in, out, drops, limitDrops, "i", nowMs, kEnabled, PIN_MAX_ITEMS, protectedItems);
        limitDrops.sort(Comparator.comparing((Map<String, Object> d) -> str(d, "type"))
                .thenComparing(d -> str(d, "id")));
        drops.addAll(limitDrops);
        Map<String, Object> result = new LinkedHashMap<>();
        result.put("state", sorted(out));
        result.put("drops", drops);
        return result;
    }

    private static void mergeRecords(Map<String, Object> local, Map<String, Object> in, Map<String, Object> out,
                                     List<Map<String, Object>> drops, List<Map<String, Object>> limitDrops,
                                     String type, long now, boolean kEnabled, int cap, Set<String> protectedIds) {
        boolean group = "g".equals(type);
        Map<String, Map<String, Object>> current = new HashMap<>();
        Map<String, Map<String, Object>> valid = new HashMap<>();
        for (Map<String, Object> r : list(local, type)) current.put(id(r), r);
        for (Map<String, Object> r : list(in, type)) {
            if (r == null) continue;
            String id = id(r), scope = group ? SCOPE_COMMON : scope(r);
            Map<String, Object> existing = current.get(id);
            String reason = null;
            if (!(group ? validGroup(r) : validItem(r))) reason = DROP_INVALID;
            else if (!kEnabled && SCOPE_SECRET.equals(scope)) reason = DROP_SCOPE_DISABLED;
            else if (num(r, "rev") > now + PIN_FUTURE_SKEW_MS) reason = DROP_FUTURE_REV;
            else if (!group && existing != null && !scope(existing).equals(scope)) reason = DROP_SECRET_CHANGED;
            else if (num(r, "rev") <= floor(out, scope)) reason = "stale_floor";
            if (reason != null) {
                drops.add(drop(type, id, reason));
                continue;
            }
            Map<String, Object> prior = valid.get(id);
            if (prior == null || newer(r, prior, type)) valid.put(id, r);
        }
        current.values().removeIf(r -> num(r, "rev") <= floor(out, group ? SCOPE_COMMON : scope(r)));
        // Pass 1. Apply winning tombstones and updates to IDs already present locally.
        for (Map.Entry<String, Map<String, Object>> e : valid.entrySet()) {
            Map<String, Object> r = e.getValue(), existing = current.get(e.getKey());
            if (bool(r, "del") || (existing != null && !bool(existing, "del"))) {
                if (existing == null || newer(r, existing, type)) current.put(e.getKey(), r);
            }
        }
        List<Map<String, Object>> candidates = new ArrayList<>();
        for (Map.Entry<String, Map<String, Object>> e : valid.entrySet()) {
            Map<String, Object> r = e.getValue(), existing = current.get(e.getKey());
            if (!bool(r, "del") && (existing == null || bool(existing, "del"))
                    && (existing == null || newer(r, existing, type))) candidates.add(r);
        }
        int liveCount = 0;
        for (Map<String, Object> r : current.values()) if (!bool(r, "del")) liveCount++;
        candidates.sort(Comparator
                .comparingLong((Map<String, Object> r) -> num(r, "rev")).reversed()
                .thenComparing((Map<String, Object> r) -> str(r, "by"), Comparator.reverseOrder())
                .thenComparing((Map<String, Object> r) -> contentHash(r, type), Comparator.reverseOrder())
                .thenComparing(PinSyncCore::id, Comparator.reverseOrder()));
        for (Map<String, Object> r : candidates) {
            if (liveCount < cap) {
                current.put(id(r), r);
                liveCount++;
            } else {
                limitDrops.add(drop(type, id(r), "limit_exceeded"));
            }
        }
        list(out, type).addAll(current.values());
    }

    // ------------------------------------------------------------------ §18.6 normalization

    /** Tombstone form of an item (§18.6): payload cleared, secret preserved. */
    public static Map<String, Object> tombstone(Map<String, Object> it, long rev, String by) {
        Map<String, Object> t = new LinkedHashMap<>();
        t.put("id", id(it));
        t.put("rev", rev);
        t.put("by", by);
        t.put("del", true);
        t.put("gid", "");
        t.put("title", "");
        t.put("text", "");
        t.put("secret", bool(it, "secret"));
        t.put("src", "");
        t.put("cat", 0L);
        t.put("ord", 0L);
        return t;
    }

    /**
     * §18.6 N1: among live items with identical (secret, gid, text) the smallest id survives; every other
     * becomes {rev = max(winner.rev, loser.rev) + 1, by = PIN_SYSTEM_BY}.
     * @return {@code {state, synthesized}} — synthesized tombstones sorted by id.
     */
    public static Map<String, Object> dedup(Map<String, Object> s0) {
        Map<String, Object> s = sorted(s0);
        Map<String, Integer> winner = new HashMap<>();
        List<Map<String, Object>> synth = new ArrayList<>();
        List<Map<String, Object>> items = list(s, "i");
        for (int idx = 0; idx < items.size(); idx++) {
            Map<String, Object> it = items.get(idx);
            if (bool(it, "del")) continue;
            String key = bool(it, "secret") + "" + str(it, "gid") + "" + str(it, "text");
            Integer w = winner.get(key);
            if (w == null) { winner.put(key, idx); continue; }
            long rev = Math.max(num(items.get(w), "rev"), num(it, "rev")) + 1;
            Map<String, Object> t = tombstone(it, rev, PIN_SYSTEM_BY);
            items.set(idx, t);
            synth.add(t);
        }
        Map<String, Object> res = new LinkedHashMap<>();
        res.put("state", s);
        res.put("synthesized", synth);
        return res;
    }

    /**
     * §18.6 N2: per scope keep only the {@code max} tombstones with the largest (rev, by, id);
     * the rest are removed outright.
     * @return {@code {state, removed}} — removed is the sorted list of "type\tid" keys.
     */
    public static Map<String, Object> trimTombstones(Map<String, Object> s0, int max) {
        Map<String, Object> out = state();
        List<String> removed = new ArrayList<>();
        for (String scope : Arrays.asList(SCOPE_COMMON, SCOPE_SECRET)) {
            List<Long> tombRevs = new ArrayList<>();
            for (String type : Arrays.asList("g", "i")) {
                for (Map<String, Object> r : list(s0, type)) {
                    if ((type.equals("g") ? SCOPE_COMMON : scope(r)).equals(scope) && bool(r, "del"))
                        tombRevs.add(num(r, "rev"));
                }
            }
            long floor = floor(s0, scope);
            if (tombRevs.size() > max) {
                tombRevs.sort(Collections.reverseOrder());
                floor = Math.max(floor, tombRevs.get(max));
            }
            setFloor(out, scope, floor);
            for (String type : Arrays.asList("g", "i")) {
                for (Map<String, Object> r : list(s0, type)) {
                    if (!(type.equals("g") ? SCOPE_COMMON : scope(r)).equals(scope)) continue;
                    if (floor > 0 && num(r, "rev") <= floor) {
                        if (bool(r, "del")) {
                            removed.add(type + "\t" + id(r));
                            continue;
                        }
                        if (floor < PIN_MAX_REV) {
                            r = new LinkedHashMap<>(r);
                            r.put("rev", floor + 1);
                            r.put("by", PIN_SYSTEM_BY);
                        }
                    }
                    list(out, type).add(r);
                }
            }
        }
        List<String> keys = new ArrayList<>(removed);
        Collections.sort(keys);
        Map<String, Object> res = new LinkedHashMap<>();
        res.put("state", sorted(out));
        res.put("removed", keys);
        return res;
    }

    /** N1 then N2 (§18.6). */
    @SuppressWarnings("unchecked")
    public static Map<String, Object> normalize(Map<String, Object> s) {
        s = (Map<String, Object>) dedup(s).get("state");
        s = (Map<String, Object>) trimTombstones(s, PIN_MAX_TOMBSTONES).get("state");
        return s;
    }

    /** §18.6 N3 (read-time view): orphan items show in "common"; records are never rewritten. */
    public static String effectiveGid(Map<String, Object> s, Map<String, Object> it) {
        String gid = str(it, "gid");
        if (GROUP_COMMON.equals(gid) || GROUP_SECRET.equals(gid)) return gid;
        for (Map<String, Object> g : list(s, "g")) if (id(g).equals(gid) && !bool(g, "del")) return gid;
        return GROUP_COMMON;
    }

    // ------------------------------------------------------------------ §18.4 cross-scope move

    /**
     * Changing {@code secret} re-IDs the item: returns {@code {tombstone, created}} — the old-id tombstone
     * staying in the old scope and the new record entering the new scope, both at
     * {@code rev = localRev(nowMs, old.rev)} written by {@code self}.
     */
    public static Map<String, Object> moveScope(Map<String, Object> old, String newId, String toGid,
                                                boolean toSecret, long nowMs, String self) {
        long rev = localRev(nowMs, num(old, "rev"));
        Map<String, Object> created = new LinkedHashMap<>(old);
        created.put("id", newId);
        created.put("rev", rev);
        created.put("by", self);
        created.put("gid", toGid);
        created.put("secret", toSecret);
        Map<String, Object> res = new LinkedHashMap<>();
        res.put("tombstone", tombstone(old, rev, self));
        res.put("created", created);
        return res;
    }

    // ------------------------------------------------------------------ §18.9 bulk-delete gate

    /** §18.9: D > max(5, 25% of L), in integers. */
    public static boolean gateTriggered(long live, long deletions) {
        return deletions > PIN_GATE_MIN_DELETES && deletions * 100 > live * PIN_GATE_PERCENT;
    }

    public static final class DeletionEvent {
        public final long atMs;
        public final String id;

        public DeletionEvent(long atMs, String id) {
            this.atMs = atMs;
            this.id = id;
        }
    }

    public static Map<String, Object> applyBatch(Map<String, Object> local, Map<String, Object> in,
                                                 long nowMs, boolean kEnabled) {
        return applyBatchWindowed(local, in, nowMs, kEnabled, new ArrayList<>());
    }

    /** Merges an inbound batch and updates the caller's rolling window of accepted deletions. */
    @SuppressWarnings("unchecked")
    public static Map<String, Object> applyBatchWindowed(Map<String, Object> local, Map<String, Object> in,
                                                        long nowMs, boolean kEnabled, List<DeletionEvent> window) {
        window.removeIf(ev -> ev.atMs < nowMs - BULK_GATE_WINDOW_MS || ev.atMs > nowMs + PIN_FUTURE_SKEW_MS);
        Map<String, Object> m = merge(local, in, nowMs, kEnabled);
        Map<String, Object> merged = (Map<String, Object>) m.get("state");
        Map<String, Map<String, Object>> after = new HashMap<>();
        for (Map<String, Object> it : list(merged, "i")) after.put(id(it), it);
        Set<String> live = new HashSet<>(), deleted = new TreeSet<>(), heldFloors = new HashSet<>();
        List<Map<String, Object>> killed = new ArrayList<>();
        for (Map<String, Object> it : list(local, "i")) {
            if (bool(it, "del")) continue;
            String id = id(it);
            live.add(id);
            Map<String, Object> a = after.get(id);
            if (a != null && !bool(a, "del")) continue;
            deleted.add(id);
            String scope = scope(it);
            long floor = floor(merged, scope);
            boolean covered = floor > floor(local, scope) && num(it, "rev") <= floor;
            if (a != null) killed.add(a);
            else if (covered) killed.add(tombstone(it, floor, PIN_SYSTEM_BY));
            if (covered) heldFloors.add(scope);
        }
        Set<String> recent = new HashSet<>();
        for (DeletionEvent event : window) if (!live.contains(event.id)) recent.add(event.id);
        long deletions = deleted.size();
        boolean triggered = deletions > 0 && gateTriggered(live.size() + recent.size(), deletions + recent.size());
        Map<String, Object> heldFloorState = state();
        List<Map<String, Object>> heldIncoming = new ArrayList<>();
        if (triggered) {
            Map<String, Object> kept = state();
            copyFloors(in, kept);
            for (String scope : heldFloors) {
                setFloor(heldFloorState, scope, floor(merged, scope));
                setFloor(kept, scope, floor(local, scope));
            }
            list(kept, "g").addAll(list(in, "g"));
            for (Map<String, Object> it : list(in, "i")) {
                if (!(bool(it, "del") && deleted.contains(id(it)))) list(kept, "i").add(it);
            }
            Map<String, Object> protectedState = (Map<String, Object>) merge(local, kept, nowMs, kEnabled, live).get("state");
            Set<String> protectedWinners = new HashSet<>();
            for (Map<String, Object> it : list(protectedState, "i")) protectedWinners.add(id(it));
            for (Map<String, Object> it : list(merged, "i")) {
                if (!bool(it, "del") && !protectedWinners.contains(id(it))) heldIncoming.add(it);
            }
            merged = protectedState;
            killed.sort(Comparator.comparing(PinSyncCore::id));
        } else {
            killed.clear();
            for (String id : deleted) window.add(new DeletionEvent(nowMs, id));
        }
        Map<String, Object> res = new LinkedHashMap<>();
        copyFloors(heldFloorState, res);
        res.put("state", normalize(merged));
        res.put("drops", m.get("drops"));
        res.put("live", (long) live.size());
        res.put("deletions", deletions);
        res.put("triggered", triggered);
        res.put("quarantined", killed);
        res.put("heldIncoming", heldIncoming);
        return res;
    }

    // ------------------------------------------------------------------ §18.8 messages

    /** {@code {"v":2,"t":"digest","sc":{"c":{n,h}[,"k":{n,h}]}}} — k only when the sender enabled it. */
    public static Map<String, Object> newDigestMsg(Map<String, Object> s, boolean kEnabled) {
        Map<String, Object> sc = new LinkedHashMap<>();
        sc.put("c", digest(s, SCOPE_COMMON));
        if (kEnabled) sc.put("k", digest(s, SCOPE_SECRET));
        Map<String, Object> msg = new LinkedHashMap<>();
        msg.put("v", (long) VERSION);
        msg.put("t", "digest");
        msg.put("sc", sc);
        return msg;
    }

    /** {@code {"v":2,"t":"index","s":scope,"g":[[id,rev,by,del,ch]…],"i":[…],"f":floor}} — sorted by id; s:"k" has g=[]. */
    public static Map<String, Object> newIndexMsg(Map<String, Object> s, String scope) {
        s = sorted(s);
        Map<String, Object> msg = new LinkedHashMap<>();
        msg.put("v", (long) VERSION);
        msg.put("t", "index");
        msg.put("s", scope);
        List<Object> g = new ArrayList<>(), i = new ArrayList<>();
        if (SCOPE_COMMON.equals(scope)) {
            for (Map<String, Object> r : list(s, "g"))
                g.add(Arrays.asList(id(r), num(r, "rev"), str(r, "by"), bool(r, "del") ? 1L : 0L, contentHash(r, "g")));
        }
        boolean wantSecret = SCOPE_SECRET.equals(scope);
        for (Map<String, Object> r : list(s, "i")) {
            if (bool(r, "secret") == wantSecret)
                i.add(Arrays.asList(id(r), num(r, "rev"), str(r, "by"), bool(r, "del") ? 1L : 0L, contentHash(r, "i")));
        }
        msg.put("g", g);
        msg.put("i", i);
        msg.put("f", floor(s, scope));
        return msg;
    }

    /** {@code {"v":2,"t":"delta","g":[…],"i":[…],"want":{"g":[…],"i":[…]},"more":bool}}. */
    public static Map<String, Object> newDeltaMsg(List<Map<String, Object>> g, List<Map<String, Object>> i,
                                                  List<String> wantG, List<String> wantI, boolean more) {
        return newDeltaMsg(g, i, wantG, wantI, more, 0, 0);
    }

    public static Map<String, Object> newDeltaMsg(List<Map<String, Object>> g, List<Map<String, Object>> i,
                                                  List<String> wantG, List<String> wantI, boolean more,
                                                  long fc, long fk) {
        Map<String, Object> want = new LinkedHashMap<>();
        want.put("g", new ArrayList<>(wantG));
        want.put("i", new ArrayList<>(wantI));
        Map<String, Object> msg = new LinkedHashMap<>();
        msg.put("v", (long) VERSION);
        msg.put("t", "delta");
        msg.put("g", new ArrayList<>(g));
        msg.put("i", new ArrayList<>(i));
        msg.put("want", want);
        msg.put("more", more);
        setFloor(msg, SCOPE_COMMON, fc);
        setFloor(msg, SCOPE_SECRET, fk);
        return msg;
    }

    /** §18.2 bucket for an unpadded inner of {@code n} bytes, or 0 above the largest bucket. */
    public static long bucket(long n) {
        for (long b : PIN_TEXT_BUCKETS) if (n <= b) return b;
        return 0;
    }

    /**
     * §18.8.5 greedy delta splitting, groups first then items: every returned message is a complete
     * {@code t:"delta"} body whose compact JSON ≤ {@link #PIN_MAX_MSG_BYTES}; {@code want} rides the first
     * message and every message but the last carries {@code "more":true}. A record that alone exceeds the
     * limit is skipped (UI may flag it 「过大，未同步」); it is listed in {@code skipped}.
     * @return {@code {messages:[byte[]], skipped:[record]}}
     */
    public static Map<String, Object> chunkDelta(List<Map<String, Object>> g, List<Map<String, Object>> i,
                                                 List<String> wantG, List<String> wantI) {
        return chunkDelta(g, i, wantG, wantI, 0, 0);
    }

    public static Map<String, Object> chunkDelta(List<Map<String, Object>> g, List<Map<String, Object>> i,
                                                 List<String> wantG, List<String> wantI, long fc, long fk) {
        List<Map<String, Object>> all = new ArrayList<>(g);
        all.addAll(i);
        int gCount = g.size();
        List<byte[]> messages = new ArrayList<>();
        List<Map<String, Object>> skipped = new ArrayList<>();
        List<Map<String, Object>> curG = new ArrayList<>(), curI = new ArrayList<>();
        boolean firstMsg = true;
        for (int idx = 0; idx < all.size(); idx++) {
            Map<String, Object> r = all.get(idx);
            List<Map<String, Object>> tryG = new ArrayList<>(curG), tryI = new ArrayList<>(curI);
            if (idx < gCount) tryG.add(r); else tryI.add(r);
            Map<String, Object> body = newDeltaMsg(tryG, tryI, firstMsg ? wantG : Collections.<String>emptyList(),
                    firstMsg ? wantI : Collections.<String>emptyList(), true, fc, fk);
            if (MiniJson.stringify(body).getBytes(StandardCharsets.UTF_8).length > PIN_MAX_MSG_BYTES) {
                if (curG.isEmpty() && curI.isEmpty()) { skipped.add(r); continue; }
                messages.add(encode(curG, curI, firstMsg ? wantG : Collections.<String>emptyList(),
                        firstMsg ? wantI : Collections.<String>emptyList(),
                        (messages.size() + 1) % MAX_BATCH_MESSAGES != 0, fc, fk));
                firstMsg = false;
                curG = new ArrayList<>(); curI = new ArrayList<>();
                if (idx < gCount) curG.add(r); else curI.add(r);
                if (encode(curG, curI, Collections.emptyList(), Collections.emptyList(), true, fc, fk).length
                        > PIN_MAX_MSG_BYTES) {
                    skipped.add(r);
                    curG.clear();
                    curI.clear();
                }
            } else {
                curG = tryG; curI = tryI;
            }
        }
        if (!curG.isEmpty() || !curI.isEmpty() || messages.isEmpty()
                || messages.size() % MAX_BATCH_MESSAGES != 0) {
            messages.add(encode(curG, curI, firstMsg ? wantG : Collections.<String>emptyList(),
                    firstMsg ? wantI : Collections.<String>emptyList(), false, fc, fk));
        }
        Map<String, Object> res = new LinkedHashMap<>();
        res.put("messages", messages);
        res.put("skipped", skipped);
        return res;
    }

    private static byte[] encode(List<Map<String, Object>> g, List<Map<String, Object>> i,
                                 List<String> wg, List<String> wi, boolean more, long fc, long fk) {
        return MiniJson.stringify(newDeltaMsg(g, i, wg, wi, more, fc, fk)).getBytes(StandardCharsets.UTF_8);
    }
}
