package io.github.ctrixin.polaclip;

import java.io.File;
import java.io.FileOutputStream;
import java.io.IOException;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.StandardCopyOption;
import java.util.ArrayList;
import java.util.Collections;
import java.util.Comparator;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Locale;
import java.util.Map;

/**
 * The Polaroid workbench's data: recent history (max {@value #MAX_HISTORY}) plus custom pinboard groups and the
 * items pinned into them. Pure Java (no Android classes) so the persistence rules are JVM-testable.
 *
 * <p>Privacy rules enforced HERE, not in the UI:
 * <ul>
 *   <li>one-time codes ({@code kind=otp}) are never stored — neither in memory nor on disk;</li>
 *   <li>secret-looking clips (passwords / API keys) stay in the in-memory list but are NOT written to the
 *       history file; only an explicit pin into a group persists them;</li>
 *   <li>image bytes are never stored here, only metadata;</li>
 *   <li>deleting / clearing leaves tombstones (content key + hub-id watermark) so the next
 *       {@code GET /api/history} pull or SSE replay can never resurrect what the user removed;</li>
 *   <li>with a {@link SecretBox} the whole file is AES-GCM sealed (Android Keystore key); a legacy plaintext file
 *       is read once and re-written sealed.</li>
 * </ul>
 */
public final class PinboardStore {
    public static final int MAX_HISTORY = 120;
    public static final int MAX_GROUPS = 12;
    public static final int MAX_PINS = 400;
    public static final int MAX_TOMBSTONES = 1000;
    private static final long TOMBSTONE_TTL_MS = 30L * 24 * 3600 * 1000;
    public static final String GROUP_FAV = "fav";
    public static final String GROUP_SECRET = "sec";

    /** Tag colors offered when creating a group: vermilion, amber, blue, teal, purple, green. */
    public static final int[] PALETTE = {0xFFD8412F, 0xFFE8A33D, 0xFF2F6FEB, 0xFF22B8B0, 0xFF8B5CF6, 0xFF2EA043};

    public static final class Group {
        public final String id;
        public String name;
        public int color;
        public final boolean builtin;
        Group(String id, String name, int color, boolean builtin) {
            this.id = id;
            this.name = name;
            this.color = color;
            this.builtin = builtin;
        }
    }

    public static final class Pin {
        public final String id;
        public String groupId;
        public String title;
        public final long pinnedAt;
        public final ClipItem item;
        Pin(String id, String groupId, String title, long pinnedAt, ClipItem item) {
            this.id = id;
            this.groupId = groupId;
            this.title = title == null ? "" : title;
            this.pinnedAt = pinnedAt;
            this.item = item;
        }
    }

    private final File file;
    private final SecretBox box;
    private final List<ClipItem> history = new ArrayList<>();
    /** content key -> deletion time. */
    private final Map<String, Long> tombstones = new LinkedHashMap<>();
    /** Hub clip ids at or below this were cleared ("清空最近历史"); 0 = none. Reset when the hub instance changes. */
    private long clearedThroughId = 0;
    private final List<Group> groups = new ArrayList<>();
    private final List<Pin> pins = new ArrayList<>();
    private long seq = 0;
    private boolean dirty = false;

    /** In-memory store (tests, previews). */
    public PinboardStore() { this(null); }

    /** File-backed store: loads {@code file} if it exists (a corrupt file is ignored, never fatal). */
    public PinboardStore(File file) { this(file, null); }

    /** File-backed store sealed with {@code box} (null = plaintext, tests only). */
    public PinboardStore(File file, SecretBox box) {
        this.file = file;
        this.box = box;
        groups.add(new Group(GROUP_FAV, "常用", PALETTE[1], true));
        groups.add(new Group(GROUP_SECRET, "密钥", PALETTE[0], true));
        if (file != null && file.isFile()) load();
    }

    // ------------------------------------------------------------------ history

    /**
     * Adds a freshly captured / received clip. A clip already present (same content key) moves to the front with a
     * refreshed time and keeps any hub id it already had. @return true when the clip is new to the list.
     */
    public synchronized boolean addHistory(ClipItem item) {
        if (item == null || item.isOtp()) return false;
        // A fresh local capture (or a live remote copy) is a new event: it may come back after a delete.
        if (tombstones.remove(item.key()) != null) dirty = true;
        boolean isNew = true;
        ClipItem merged = item;
        for (int i = 0; i < history.size(); i++) {
            ClipItem old = history.get(i);
            if (old.key().equals(item.key())) {
                isNew = false;
                if (item.clipId == 0 && old.clipId > 0) merged = item.withClipId(old.clipId);
                history.remove(i);
                break;
            }
        }
        history.add(0, merged);
        trim();
        dirty = true;
        return isNew;
    }

    /**
     * Merges clips pulled from {@code GET /api/history}: unknown ones are added (keeping their real timestamps),
     * known ones only learn their hub id (so a picture this phone sent can be fetched again). One-time codes are
     * skipped. @return how many new clips were added.
     */
    public synchronized int mergeRemote(List<ClipItem> remote) {
        if (remote == null) return 0;
        int added = 0;
        for (ClipItem r : remote) {
            if (r == null || r.isOtp()) continue;
            if (isTombstoned(r)) continue;
            int idx = indexOfKey(r.key());
            if (idx >= 0) {
                ClipItem old = history.get(idx);
                if (old.clipId == 0 && r.clipId > 0) {
                    history.set(idx, old.withClipId(r.clipId));
                    dirty = true;
                }
            } else {
                history.add(r);
                added++;
                dirty = true;
            }
        }
        if (added > 0) {
            Collections.sort(history, new Comparator<ClipItem>() {
                @Override public int compare(ClipItem a, ClipItem b) { return Long.compare(b.timeMs, a.timeMs); }
            });
            trim();
        }
        return added;
    }

    /**
     * A live SSE clip from another device. Unlike {@link #mergeRemote} it may revive a deleted clip, but only when
     * the hub stamped it AFTER the deletion (a real new copy, not a reconnect replay of the old one).
     * @return true when added / moved to the front.
     */
    public synchronized boolean addRemoteLive(ClipItem item, long hubTimeMs) {
        if (item == null || item.isOtp()) return false;
        Long deletedAt = tombstones.get(item.key());
        if (deletedAt != null && hubTimeMs <= deletedAt) return false;
        if (deletedAt == null && item.clipId > 0 && item.clipId <= clearedThroughId) return false;
        addHistory(item);
        return true;
    }

    private boolean isTombstoned(ClipItem r) {
        if (tombstones.containsKey(r.key())) return true;
        return r.clipId > 0 && r.clipId <= clearedThroughId;
    }

    private void tombstone(ClipItem it, long now) {
        tombstones.remove(it.key());
        tombstones.put(it.key(), now);
        while (tombstones.size() > MAX_TOMBSTONES) {
            String oldest = tombstones.keySet().iterator().next();
            tombstones.remove(oldest);
        }
    }

    /** The hub restarted (new {@code instance_id}): its clip ids start again, so ids learned before mean nothing. */
    public synchronized void forgetHubIds() {
        clearedThroughId = 0;
        for (int i = 0; i < history.size(); i++) {
            ClipItem it = history.get(i);
            if (it.clipId != 0) history.set(i, it.withClipId(0));
        }
        for (int i = 0; i < pins.size(); i++) {
            Pin p = pins.get(i);
            if (p.item.clipId != 0) pins.set(i, new Pin(p.id, p.groupId, p.title, p.pinnedAt, p.item.withClipId(0)));
        }
        dirty = true;
    }

    public synchronized int tombstoneCount() { return tombstones.size(); }

    private int indexOfKey(String key) {
        for (int i = 0; i < history.size(); i++) if (history.get(i).key().equals(key)) return i;
        return -1;
    }

    private void trim() {
        while (history.size() > MAX_HISTORY) history.remove(history.size() - 1);
    }

    public synchronized boolean removeHistory(ClipItem item) {
        if (item == null) return false;
        int idx = indexOfKey(item.key());
        if (idx < 0) return false;
        history.remove(idx);
        tombstone(item, System.currentTimeMillis());
        dirty = true;
        return true;
    }

    public synchronized void clearHistory() {
        if (history.isEmpty()) return;
        long now = System.currentTimeMillis();
        for (ClipItem it : history) {
            tombstone(it, now);
            if (it.clipId > clearedThroughId) clearedThroughId = it.clipId;
        }
        history.clear();
        dirty = true;
    }

    public synchronized List<ClipItem> history() { return new ArrayList<>(history); }

    // ------------------------------------------------------------------ groups & pins

    public synchronized List<Group> groups() { return new ArrayList<>(groups); }

    public synchronized Group group(String id) {
        for (Group g : groups) if (g.id.equals(id)) return g;
        return null;
    }

    /** New custom group; null when the name is blank / duplicate or the limit is reached. */
    public synchronized Group addGroup(String name, int color) {
        String n = name == null ? "" : name.trim();
        if (n.isEmpty() || n.length() > 12 || groups.size() >= MAX_GROUPS) return null;
        for (Group g : groups) if (g.name.equalsIgnoreCase(n)) return null;
        Group g = new Group("g" + (++seq) + Long.toString(System.currentTimeMillis() % 100000, 36), n, color, false);
        groups.add(g);
        dirty = true;
        return g;
    }

    public synchronized boolean updateGroup(String id, String name, int color) {
        Group g = group(id);
        if (g == null) return false;
        String n = name == null ? "" : name.trim();
        if (!g.builtin) {
            if (n.isEmpty() || n.length() > 12) return false;
            for (Group o : groups) if (o != g && o.name.equalsIgnoreCase(n)) return false;
            g.name = n;
        }
        g.color = color;
        dirty = true;
        return true;
    }

    /** Removes a custom group together with its pins. Built-in groups cannot be removed. */
    public synchronized boolean removeGroup(String id) {
        Group g = group(id);
        if (g == null || g.builtin) return false;
        groups.remove(g);
        for (int i = pins.size() - 1; i >= 0; i--) if (pins.get(i).groupId.equals(id)) pins.remove(i);
        dirty = true;
        return true;
    }

    /**
     * Pins a clip into a group (the same clip pinned twice into one group only updates its title).
     * @return the pin, or null for one-time codes / unknown groups / a full board.
     */
    public synchronized Pin pin(ClipItem item, String groupId, String title) {
        if (item == null || item.isOtp() || group(groupId) == null) return null;
        String t = title == null ? "" : title.trim();
        if (t.length() > 40) t = t.substring(0, 40);
        for (Pin p : pins) {
            if (p.groupId.equals(groupId) && p.item.key().equals(item.key())) {
                p.title = t;
                dirty = true;
                return p;
            }
        }
        if (pins.size() >= MAX_PINS) return null;
        Pin p = new Pin("p" + (++seq) + Long.toString(System.currentTimeMillis() % 100000, 36), groupId, t,
                System.currentTimeMillis(), item);
        pins.add(0, p);
        dirty = true;
        return p;
    }

    public synchronized boolean unpin(String pinId) {
        for (int i = 0; i < pins.size(); i++) {
            if (pins.get(i).id.equals(pinId)) {
                pins.remove(i);
                dirty = true;
                return true;
            }
        }
        return false;
    }

    public synchronized List<Pin> pinsIn(String groupId) {
        List<Pin> out = new ArrayList<>();
        for (Pin p : pins) if (p.groupId.equals(groupId)) out.add(p);
        return out;
    }

    /** Ids of the groups this clip is pinned in. */
    public synchronized List<String> groupsOf(ClipItem item) {
        List<String> out = new ArrayList<>();
        if (item == null) return out;
        for (Pin p : pins) if (p.item.key().equals(item.key())) out.add(p.groupId);
        return out;
    }

    public synchronized Pin findPin(ClipItem item, String groupId) {
        for (Pin p : pins) if (p.groupId.equals(groupId) && p.item.key().equals(item.key())) return p;
        return null;
    }

    public synchronized int pinCount() { return pins.size(); }

    // ------------------------------------------------------------------ search

    /**
     * Live-search match: every whitespace-separated token of {@code query} must occur (case-insensitive) in the
     * text, the link host, the pin title or the sender's device / platform name. {@code deviceKey} (may be empty)
     * additionally restricts to one source device.
     */
    public static boolean matches(ClipItem it, String title, String query, String deviceKey) {
        if (it == null) return false;
        if (deviceKey != null && !deviceKey.isEmpty() && !deviceKey.equals(it.deviceKey())) return false;
        if (query == null) return true;
        String q = query.trim().toLowerCase(Locale.ROOT);
        if (q.isEmpty()) return true;
        StringBuilder hay = new StringBuilder();
        if (!it.isSecret()) hay.append(it.text).append('\n');
        else hay.append("confidential 密钥 ");   // never match on the secret's own characters
        hay.append(it.device).append('\n').append(it.platform).append('\n');
        if (title != null) hay.append(title).append('\n');
        if (it.isLink()) hay.append(ClipFormat.host(it.text)).append('\n');
        if (it.isImage()) hay.append("图片 image 截图\n");
        String h = hay.toString().toLowerCase(Locale.ROOT);
        for (String tok : q.split("\\s+")) if (!tok.isEmpty() && !h.contains(tok)) return false;
        return true;
    }

    public static List<ClipItem> filter(List<ClipItem> in, String query, String deviceKey) {
        List<ClipItem> out = new ArrayList<>();
        for (ClipItem it : in) if (matches(it, null, query, deviceKey)) out.add(it);
        return out;
    }

    public synchronized List<Pin> filterPins(String groupId, String query, String deviceKey) {
        List<Pin> out = new ArrayList<>();
        for (Pin p : pins) {
            if (groupId != null && !p.groupId.equals(groupId)) continue;
            if (matches(p.item, p.title, query, deviceKey)) out.add(p);
        }
        return out;
    }

    // ------------------------------------------------------------------ persistence

    public synchronized boolean isDirty() { return dirty; }

    /** Writes the store atomically (temp file + rename). No-op for an in-memory store. */
    public synchronized boolean save() {
        if (file == null) return false;
        try {
            File dir = file.getParentFile();
            if (dir != null && !dir.isDirectory() && !dir.mkdirs() && !dir.isDirectory()) return false;
            File tmp = new File(file.getPath() + ".tmp");
            byte[] plain = toJson().getBytes(StandardCharsets.UTF_8);
            byte[] bytes = box == null ? plain : box.seal(plain);
            try (FileOutputStream out = new FileOutputStream(tmp)) {
                out.write(bytes);
                out.getFD().sync();
            }
            Files.move(tmp.toPath(), file.toPath(), StandardCopyOption.REPLACE_EXISTING);
            dirty = false;
            return true;
        } catch (Exception e) {
            return false;
        }
    }

    /** The JSON that {@link #save} writes: history WITHOUT secrets / one-time codes. */
    public synchronized String toJson() {
        Map<String, Object> root = new LinkedHashMap<>();
        root.put("v", 1L);
        List<Object> h = new ArrayList<>();
        for (ClipItem it : history) {
            if (it.isOtp() || it.isSecret()) continue;
            h.add(it.toMap());
        }
        root.put("history", h);
        List<Object> g = new ArrayList<>();
        for (Group x : groups) {
            Map<String, Object> m = new LinkedHashMap<>();
            m.put("id", x.id);
            m.put("name", x.name);
            m.put("color", (long) x.color);
            g.add(m);
        }
        root.put("groups", g);
        List<Object> p = new ArrayList<>();
        for (Pin x : pins) {
            if (x.item.isOtp()) continue;
            Map<String, Object> m = new LinkedHashMap<>();
            m.put("id", x.id);
            m.put("group", x.groupId);
            m.put("title", x.title);
            m.put("at", x.pinnedAt);
            m.put("item", x.item.toMap());
            p.add(m);
        }
        root.put("pins", p);
        long now = System.currentTimeMillis();
        List<Object> t = new ArrayList<>();
        for (Map.Entry<String, Long> e : tombstones.entrySet()) {
            if (now - e.getValue() > TOMBSTONE_TTL_MS) continue;
            Map<String, Object> m = new LinkedHashMap<>();
            m.put("k", e.getKey());
            m.put("at", e.getValue());
            t.add(m);
        }
        root.put("tombstones", t);
        root.put("cleared_through_id", clearedThroughId);
        root.put("seq", seq);
        return MiniJson.stringify(root);
    }

    private void load() {
        boolean migrate = false;
        try {
            byte[] raw = Files.readAllBytes(file.toPath());
            if (SecretBox.isSealed(raw)) {
                if (box == null) return;                  // sealed but no key: never parse ciphertext as JSON
                raw = box.open(raw);
            } else if (box != null) {
                migrate = true;                           // legacy plaintext board: re-write it sealed
            }
            fromJson(new String(raw, StandardCharsets.UTF_8));
        } catch (Exception ignored) {
            // corrupt / unreadable / undecryptable file: start with an empty (but working) board
        }
        dirty = migrate;
    }

    /** True when the on-disk file is AES-GCM sealed (tests / diagnostics). */
    public boolean isFileSealed() {
        try { return file != null && file.isFile() && SecretBox.isSealed(Files.readAllBytes(file.toPath())); }
        catch (IOException e) { return false; }
    }

    synchronized void fromJson(String json) {
        Map<String, Object> root = MiniJson.asObject(MiniJson.tryParse(json));
        seq = Math.max(seq, MiniJson.lng(root, "seq", 0));
        for (Object o : MiniJson.asArray(root.get("groups"))) {
            Map<String, Object> m = MiniJson.asObject(o);
            String id = MiniJson.str(m, "id", "");
            String name = MiniJson.str(m, "name", "");
            int color = (int) MiniJson.lng(m, "color", PALETTE[2]);
            if (id.isEmpty()) continue;
            Group existing = group(id);
            if (existing != null) {
                existing.color = color;               // built-ins keep their name, may be recoloured
            } else if (!name.isEmpty() && groups.size() < MAX_GROUPS) {
                groups.add(new Group(id, name, color, false));
            }
        }
        for (Object o : MiniJson.asArray(root.get("history"))) {
            ClipItem it = ClipItem.fromMap(MiniJson.asObject(o));
            if (it != null && history.size() < MAX_HISTORY) history.add(it);
        }
        for (Object o : MiniJson.asArray(root.get("pins"))) {
            Map<String, Object> m = MiniJson.asObject(o);
            ClipItem it = ClipItem.fromMap(MiniJson.asObject(m.get("item")));
            String gid = MiniJson.str(m, "group", "");
            if (it == null || group(gid) == null || pins.size() >= MAX_PINS) continue;
            pins.add(new Pin(MiniJson.str(m, "id", "p" + (++seq)), gid, MiniJson.str(m, "title", ""),
                    MiniJson.lng(m, "at", 0), it));
        }
        for (Object o : MiniJson.asArray(root.get("tombstones"))) {
            Map<String, Object> m = MiniJson.asObject(o);
            String k = MiniJson.str(m, "k", "");
            if (!k.isEmpty() && tombstones.size() < MAX_TOMBSTONES) tombstones.put(k, MiniJson.lng(m, "at", 0));
        }
        clearedThroughId = Math.max(clearedThroughId, MiniJson.lng(root, "cleared_through_id", 0));
    }
}
