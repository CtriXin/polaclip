package io.github.ctrixin.polaclip;

import java.nio.charset.StandardCharsets;
import java.security.MessageDigest;
import java.util.*;

/**
 * Protocol v3 §18 PinSync v1 pure-Java primitives, kept byte-exact with the Go reference
 * ({@code relay/internal/pinsync}) that generates {@code spec/pin-sync-vectors.json}. Records are
 * {@code Map<String,Object>} so the wire shape stays exact; a "state" is {@code {g:[Group],i:[Item]}}.
 * Pure JVM — unit-tested by {@code tests/PinSyncVectorsTest.java} against the canonical vectors.
 */
public final class PinSyncCore {
    private PinSyncCore() {}

    // §18.11 constants
    public static final int PIN_MAX_ITEMS = 400;
    public static final int PIN_MAX_GROUPS = 12;
    public static final int PIN_MAX_TOMBSTONES = 500;
    public static final int PIN_MAX_ITEM_TEXT_BYTES = 65536;
    public static final int PIN_MAX_TITLE_BYTES = 256;
    public static final int PIN_MAX_GROUP_NAME_BYTES = 64;
    public static final int PIN_MAX_SRC_BYTES = 128;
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
        List<Map<String, Object>> g = new ArrayList<>(list(s, "g")), i = new ArrayList<>(list(s, "i"));
        Comparator<Map<String, Object>> byId = Comparator.comparing(PinSyncCore::id);
        g.sort(byId);
        i.sort(byId);
        ((List<Map<String, Object>>) out.get("g")).addAll(g);
        ((List<Map<String, Object>>) out.get("i")).addAll(i);
        return out;
    }

    // ------------------------------------------------------------------ §18.3 validity

    private static boolean headOk(Map<String, Object> m) {
        long rev = num(m, "rev");
        return UUID_RE.matcher(id(m)).matches() && rev >= 1 && rev <= PIN_MAX_REV && BY_RE.matcher(str(m, "by")).matches();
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

    /** §18.5 version comparison: (rev, by) lexicographic — higher rev, then bytewise-larger by. */
    public static boolean newer(long revA, String byA, long revB, String byB) {
        return revA != revB ? revA > revB : byA.compareTo(byB) > 0;
    }

    private static boolean newer(Map<String, Object> a, Map<String, Object> b) {
        return newer(num(a, "rev"), str(a, "by"), num(b, "rev"), str(b, "by"));
    }

    /** §18.3: rev = max(now_ms, old.rev + 1). */
    public static long localRev(long nowMs, long oldRev) { return Math.max(nowMs, oldRev + 1); }

    // ------------------------------------------------------------------ §18.7 digest

    /** Sorted canonical lines of one scope, WITHOUT the trailing "\n" (§18.7). */
    public static List<String> digestLines(Map<String, Object> s, String scope) {
        List<String> out = new ArrayList<>();
        if (SCOPE_COMMON.equals(scope)) {
            for (Map<String, Object> g : list(s, "g"))
                out.add("g\t" + id(g) + "\t" + num(g, "rev") + "\t" + str(g, "by") + "\t" + (bool(g, "del") ? "1" : "0"));
        }
        boolean wantSecret = SCOPE_SECRET.equals(scope);
        for (Map<String, Object> it : list(s, "i")) {
            if (bool(it, "secret") == wantSecret)
                out.add("i\t" + id(it) + "\t" + num(it, "rev") + "\t" + str(it, "by") + "\t" + (bool(it, "del") ? "1" : "0"));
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

    /**
     * §18.5 LWW merge: validate → scope → future-clock guard → secret immutability → LWW.
     * No normalization and no bulk-delete gating (that is {@link #applyBatch}).
     * @return {@code {state, drops}} — state sorted by id; drops in (groups, then items) incoming order.
     */
    public static Map<String, Object> merge(Map<String, Object> local, Map<String, Object> in, long nowMs, boolean kEnabled) {
        Map<String, Map<String, Object>> gm = new HashMap<>(), im = new HashMap<>();
        for (Map<String, Object> g : list(local, "g")) gm.put(id(g), g);
        for (Map<String, Object> it : list(local, "i")) im.put(id(it), it);
        List<Map<String, Object>> drops = new ArrayList<>();
        for (Map<String, Object> g : list(in, "g")) {
            if (!validGroup(g)) { drops.add(drop("g", id(g), DROP_INVALID)); continue; }
            if (num(g, "rev") > nowMs + PIN_FUTURE_SKEW_MS) { drops.add(drop("g", id(g), DROP_FUTURE_REV)); continue; }
            Map<String, Object> l = gm.get(id(g));
            if (l == null || newer(g, l)) gm.put(id(g), g);
        }
        for (Map<String, Object> it : list(in, "i")) {
            if (!validItem(it)) { drops.add(drop("i", id(it), DROP_INVALID)); continue; }
            if (bool(it, "secret") && !kEnabled) { drops.add(drop("i", id(it), DROP_SCOPE_DISABLED)); continue; }
            if (num(it, "rev") > nowMs + PIN_FUTURE_SKEW_MS) { drops.add(drop("i", id(it), DROP_FUTURE_REV)); continue; }
            Map<String, Object> l = im.get(id(it));
            if (l != null && bool(l, "secret") != bool(it, "secret")) {
                drops.add(drop("i", id(it), DROP_SECRET_CHANGED));
                continue;
            }
            if (l == null || newer(it, l)) im.put(id(it), it);
        }
        Map<String, Object> out = state();
        ((List<Map<String, Object>>) out.get("g")).addAll(gm.values());
        ((List<Map<String, Object>>) out.get("i")).addAll(im.values());
        Map<String, Object> res = new LinkedHashMap<>();
        res.put("state", sorted(out));
        res.put("drops", drops);
        return res;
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
        Map<String, Object> s = sorted(s0);
        Set<String> removed = new HashSet<>();
        for (String scope : new String[]{SCOPE_COMMON, SCOPE_SECRET}) {
            List<Map<String, Object>> ts = new ArrayList<>();
            List<String> types = new ArrayList<>();
            if (SCOPE_COMMON.equals(scope)) {
                for (Map<String, Object> g : list(s, "g")) if (bool(g, "del")) { ts.add(g); types.add("g"); }
            }
            for (Map<String, Object> it : list(s, "i")) {
                if (bool(it, "del") && bool(it, "secret") == SCOPE_SECRET.equals(scope)) { ts.add(it); types.add("i"); }
            }
            if (ts.size() <= max) continue;
            List<Integer> order = new ArrayList<>();
            for (int i = 0; i < ts.size(); i++) order.add(i);
            order.sort((a, b) -> {          // newest first: (rev, by, id, type) descending
                Map<String, Object> x = ts.get(a), y = ts.get(b);
                int c = Long.compare(num(y, "rev"), num(x, "rev"));
                if (c != 0) return c;
                c = str(y, "by").compareTo(str(x, "by"));
                if (c != 0) return c;
                c = id(y).compareTo(id(x));
                if (c != 0) return c;
                return types.get(b).compareTo(types.get(a));
            });
            for (int i = max; i < order.size(); i++) {
                int idx = order.get(i);
                removed.add(types.get(idx) + "\t" + id(ts.get(idx)));
            }
        }
        Map<String, Object> out = state();
        for (Map<String, Object> g : list(s, "g")) if (!removed.contains("g\t" + id(g))) list(out, "g").add(g);
        for (Map<String, Object> it : list(s, "i")) if (!removed.contains("i\t" + id(it))) list(out, "i").add(it);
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

    /**
     * §18.8.4 batch: merge with the §18.9 gate, then normalize.
     * @return {@code {state, drops, live, deletions, triggered, quarantined}}
     */
    @SuppressWarnings("unchecked")
    public static Map<String, Object> applyBatch(Map<String, Object> local, Map<String, Object> in,
                                                 long nowMs, boolean kEnabled) {
        Map<String, Object> m = merge(local, in, nowMs, kEnabled);
        Map<String, Object> merged = (Map<String, Object>) m.get("state");
        Map<String, Map<String, Object>> after = new HashMap<>();
        for (Map<String, Object> it : list(merged, "i")) after.put(id(it), it);
        long live = 0;
        List<Map<String, Object>> killed = new ArrayList<>();
        for (Map<String, Object> it : list(local, "i")) {
            if (bool(it, "del")) continue;
            live++;
            Map<String, Object> a = after.get(id(it));
            if (a != null && bool(a, "del")) killed.add(a);
        }
        long deletions = killed.size();
        boolean triggered = gateTriggered(live, deletions);
        if (triggered) {
            Set<String> hold = new HashSet<>();
            for (Map<String, Object> t : killed) hold.add(id(t));
            Map<String, Object> kept = state();
            list(kept, "g").addAll(list(in, "g"));
            for (Map<String, Object> it : list(in, "i")) if (!(bool(it, "del") && hold.contains(id(it)))) list(kept, "i").add(it);
            merged = (Map<String, Object>) merge(local, kept, nowMs, kEnabled).get("state");
            killed.sort(Comparator.comparing(PinSyncCore::id));
        } else {
            killed = new ArrayList<>();
        }
        Map<String, Object> res = new LinkedHashMap<>();
        res.put("state", normalize(merged));
        res.put("drops", m.get("drops"));
        res.put("live", live);
        res.put("deletions", deletions);
        res.put("triggered", triggered);
        res.put("quarantined", killed);
        return res;
    }

    // ------------------------------------------------------------------ §18.8 messages

    /** {@code {"v":1,"t":"digest","sc":{"c":{n,h}[,"k":{n,h}]}}} — k only when the sender enabled it. */
    public static Map<String, Object> newDigestMsg(Map<String, Object> s, boolean kEnabled) {
        Map<String, Object> sc = new LinkedHashMap<>();
        sc.put("c", digest(s, SCOPE_COMMON));
        if (kEnabled) sc.put("k", digest(s, SCOPE_SECRET));
        Map<String, Object> msg = new LinkedHashMap<>();
        msg.put("v", 1L);
        msg.put("t", "digest");
        msg.put("sc", sc);
        return msg;
    }

    /** {@code {"v":1,"t":"index","s":scope,"g":[[id,rev,by,del]…],"i":[…]}} — sorted by id; s:"k" has g=[]. */
    public static Map<String, Object> newIndexMsg(Map<String, Object> s, String scope) {
        s = sorted(s);
        Map<String, Object> msg = new LinkedHashMap<>();
        msg.put("v", 1L);
        msg.put("t", "index");
        msg.put("s", scope);
        List<Object> g = new ArrayList<>(), i = new ArrayList<>();
        if (SCOPE_COMMON.equals(scope)) {
            for (Map<String, Object> r : list(s, "g"))
                g.add(Arrays.asList(id(r), num(r, "rev"), str(r, "by"), bool(r, "del") ? 1L : 0L));
        }
        boolean wantSecret = SCOPE_SECRET.equals(scope);
        for (Map<String, Object> r : list(s, "i")) {
            if (bool(r, "secret") == wantSecret)
                i.add(Arrays.asList(id(r), num(r, "rev"), str(r, "by"), bool(r, "del") ? 1L : 0L));
        }
        msg.put("g", g);
        msg.put("i", i);
        return msg;
    }

    /** {@code {"v":1,"t":"delta","g":[…],"i":[…],"want":{"g":[…],"i":[…]},"more":bool}}. */
    public static Map<String, Object> newDeltaMsg(List<Map<String, Object>> g, List<Map<String, Object>> i,
                                                  List<String> wantG, List<String> wantI, boolean more) {
        Map<String, Object> want = new LinkedHashMap<>();
        want.put("g", new ArrayList<>(wantG));
        want.put("i", new ArrayList<>(wantI));
        Map<String, Object> msg = new LinkedHashMap<>();
        msg.put("v", 1L);
        msg.put("t", "delta");
        msg.put("g", new ArrayList<>(g));
        msg.put("i", new ArrayList<>(i));
        msg.put("want", want);
        msg.put("more", more);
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
                    firstMsg ? wantI : Collections.<String>emptyList(), true);
            if (MiniJson.stringify(body).getBytes(StandardCharsets.UTF_8).length > PIN_MAX_MSG_BYTES) {
                if (curG.isEmpty() && curI.isEmpty()) { skipped.add(r); continue; }
                messages.add(encode(curG, curI, firstMsg ? wantG : Collections.<String>emptyList(),
                        firstMsg ? wantI : Collections.<String>emptyList(), true));
                firstMsg = false;
                curG = new ArrayList<>(); curI = new ArrayList<>();
                if (idx < gCount) curG.add(r); else curI.add(r);
            } else {
                curG = tryG; curI = tryI;
            }
        }
        if (!curG.isEmpty() || !curI.isEmpty() || messages.isEmpty())
            messages.add(encode(curG, curI, firstMsg ? wantG : Collections.<String>emptyList(),
                    firstMsg ? wantI : Collections.<String>emptyList(), false));
        Map<String, Object> res = new LinkedHashMap<>();
        res.put("messages", messages);
        res.put("skipped", skipped);
        return res;
    }

    private static byte[] encode(List<Map<String, Object>> g, List<Map<String, Object>> i,
                                 List<String> wg, List<String> wi, boolean more) {
        return MiniJson.stringify(newDeltaMsg(g, i, wg, wi, more)).getBytes(StandardCharsets.UTF_8);
    }
}
