package io.github.ctrixin.polaclip;

import java.io.File;
import java.io.FileOutputStream;
import java.io.IOException;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.StandardCopyOption;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.Collections;
import java.util.Comparator;
import java.util.HashMap;
import java.util.HashSet;
import java.util.Iterator;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.Set;

/**
 * The Polaroid workbench's data: recent history (max {@value #MAX_HISTORY}) plus custom pinboard groups and the
 * items pinned into them. Pure Java (no Android classes) so the persistence rules are JVM-testable.
 *
 * <p>Two on-disk files so the frequent clipboard-history churn NEVER rewrites the secrets vault:
 * <ul>
 *   <li>{@code history.pcv} — recent clips + tombstones + the cleared-through watermark;</li>
 *   <li>{@code pinboard2.pcv} — the pinboard vault (groups + pins, AES-256-GCM sealed), v2 schema with the
 *       optional fields {@code rev / by / del / gid / secret / ord}.</li>
 * </ul>
 * A legacy combined {@code polaclip_board.json} is migrated into the two files on first load while the legacy
 * file itself is left untouched. Every overwrite first rotates {@code .bak1 → .bak2 → .bak3} rolling backups.
 *
 * <p>Privacy rules enforced HERE, not in the UI:
 * <ul>
 *   <li>one-time codes ({@code kind=otp}) are never stored — neither in memory nor on disk;</li>
 *   <li>secret-looking clips (passwords / API keys) stay in the in-memory list but are NOT written to the
 *       history file; only an explicit pin into a group persists them;</li>
 *   <li>a pin into 密钥 never accepts a 备注名 that equals / contains the secret value ({@link #remarkSafe});</li>
 *   <li>image bytes are never stored here, only metadata;</li>
 *   <li>deleting / clearing leaves tombstones (content key + hub-id watermark) so the next
 *       {@code GET /api/history} pull or SSE replay can never resurrect what the user removed;</li>
 *   <li>with a {@link SecretBox} both files are AES-GCM sealed (Android Keystore key); a legacy plaintext file
 *       is read once and re-written sealed;</li>
 *   <li>on ANY load / decrypt / parse error the store enters a read-only {@link #isLocked locked} state and
 *       refuses all saves, so the original bytes can never be silently overwritten; recovery paths are
 *       {@link #retry}, {@link #restoreFromBackup}, {@link #importVault} and {@link #resetLocked} (renames the
 *       unreadable file aside).</li>
 * </ul>
 */
public final class PinboardStore {
    public static final int MAX_HISTORY = 120;
    public static final int MAX_GROUPS = PinSyncCore.PIN_MAX_GROUPS;
    public static final int MAX_PINS = PinSyncCore.PIN_MAX_ITEMS;
    public static final int MAX_TOMBSTONES = 1000;
    private static final long TOMBSTONE_TTL_MS = 30L * 24 * 3600 * 1000;
    /** Built-in group ids (v2): 常用 and 密钥. The legacy ids {@code fav} / {@code sec} migrate on load. */
    public static final String GROUP_FAV = "common";
    public static final String GROUP_SECRET = "secret";
    private static final String LEGACY_GROUP_FAV = "fav";
    private static final String LEGACY_GROUP_SECRET = "sec";

    /** Retention policies for {@link #applyRetention} (Settings → 高级与存储 → 保留策略). */
    public static final int RETENTION_KEEP = 0;
    public static final int RETENTION_CLEAR_ON_LAUNCH = 1;
    public static final int RETENTION_CLEAR_ON_UPGRADE = 2;

    /** Tag colors offered when creating a group: vermilion, amber, blue, teal, purple, green. */
    public static final int[] PALETTE = {0xFFD8412F, 0xFFE8A33D, 0xFF2F6FEB, 0xFF22B8B0, 0xFF8B5CF6, 0xFF2EA043};

    public static final class Group {
        public final String id;
        public String name;
        public int color;
        public final boolean builtin;
        private long wireRev;
        private String wireBy = "";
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
        /** v2: revision, bumped on every title / group change. */
        public long rev = 1;
        /** v2: originating device name. */
        public String by = "";
        /** v2: manual order hint; -1 = not set (keeps file order). */
        public long ord = -1;
        private String wireGid;
        private Boolean wireSecret;
        Pin(String id, String groupId, String title, long pinnedAt, ClipItem item) {
            this.id = id;
            this.groupId = groupId;
            this.title = title == null ? "" : title;
            this.pinnedAt = pinnedAt;
            this.item = item;
        }
        /** A pin is confidential when it sits in 密钥 or its content was detected as a secret. */
        public boolean isSecretPin() { return wireSecret != null ? wireSecret : GROUP_SECRET.equals(groupId) || (item != null && item.isSecret()); }
    }

    private final File file;         // combined mode (legacy single file); null in split mode
    private final File historyFile;  // split mode: recent history + tombstones
    private final File vaultFile;    // split mode: pinboard vault (groups + pins)
    private final File legacyFile;   // split mode: legacy combined file to migrate from (never overwritten)
    private final SecretBox box;
    private final List<ClipItem> history = new ArrayList<>();
    /** content key -> deletion time. */
    private final Map<String, Long> tombstones = new LinkedHashMap<>();
    /** Hub clip ids at or below this were cleared ("清空最近历史"); 0 = none. Reset when the hub instance changes. */
    private long clearedThroughId = 0;
    private final List<Group> groups = new ArrayList<>();
    private final List<Pin> pins = new ArrayList<>();
    private long seq = 0;
    private long ordSeq = 0;
    private long floorC, floorK;
    private Runnable clearImageCache = () -> {};
    private Runnable wipeImageCache = () -> {};
    private boolean historyDirty = false;
    private boolean vaultDirty = false;
    private boolean locked = false;
    private String lockReason = null;
    /** App version recorded in the history file (drives {@link #RETENTION_CLEAR_ON_UPGRADE}). */
    private String appVersion = "";

    /** In-memory store (tests, previews). */
    public PinboardStore() { this((File) null, null); }

    /** File-backed store: loads {@code file} if it exists (a corrupt file LOCKS the store, never fatal). */
    public PinboardStore(File file) { this(file, null); }

    /** File-backed store sealed with {@code box} (null = plaintext, tests only). Combined single-file mode. */
    public PinboardStore(File file, SecretBox box) {
        this.file = file;
        this.historyFile = null;
        this.vaultFile = null;
        this.legacyFile = null;
        this.box = box;
        addBuiltIns();
        if (file != null && file.isFile()) {
            try {
                boolean migrateSeal = loadCombined(file);
                if (migrateSeal) markAll();
            } catch (Exception e) {
                lock("本机数据文件无法读取或解密");
            }
        }
    }

    /**
     * Split mode: {@code historyFile} ({@code history.pcv}) + {@code vaultFile} ({@code pinboard2.pcv}).
     * When the vault file does not exist yet but {@code legacyFile} (the old combined {@code polaclip_board.json})
     * does, it is loaded and migrated into the two new files; the legacy file is never modified.
     */
    public PinboardStore(File historyFile, File vaultFile, File legacyFile, SecretBox box) {
        this.file = null;
        this.historyFile = historyFile;
        this.vaultFile = vaultFile;
        this.legacyFile = legacyFile;
        this.box = box;
        addBuiltIns();
        boolean vaultLoaded = false, historyLoaded = false;
        if (vaultFile != null && vaultFile.isFile()) {
            try { vaultLoaded = loadVaultFile(vaultFile); }
            catch (Exception e) { lock("常驻分组库无法读取或解密"); }
        }
        if (!vaultLoaded && legacyFile != null && legacyFile.isFile()) {
            try {
                loadCombined(legacyFile);              // loads both sections from the old file
                vaultLoaded = historyLoaded = true;
                markAll();                             // migrate into the split files on next save
            } catch (Exception e) { lock("旧版本机数据无法读取或解密"); }
        }
        if (historyFile != null && historyFile.isFile()) {
            try { historyLoaded = loadHistoryFile(historyFile); }
            catch (Exception e) { lock("最近历史文件无法读取或解密"); }
        } else if (!historyLoaded && legacyFile != null && legacyFile.isFile()) {
            try { loadHistoryOnly(legacyFile); } catch (Exception ignored) {}
        }
    }

    private void addBuiltIns() {
        groups.add(new Group(GROUP_FAV, "常用", PALETTE[1], true));
        groups.add(new Group(GROUP_SECRET, "密钥", PALETTE[0], true));
    }

    private void markHistory() { historyDirty = true; }
    private void markVault() { vaultDirty = true; }
    private void markAll() { historyDirty = true; vaultDirty = true; }

    // ------------------------------------------------------------------ lock state

    private void lock(String reason) {
        locked = true;
        lockReason = lockReason == null ? reason : lockReason + "；" + reason;
    }

    /** Read-only mode after a load/decrypt/parse error: {@link #save} refuses until recovery. */
    public synchronized boolean isLocked() { return locked; }

    /** Human-readable reason for the lock ("" when not locked). */
    public synchronized String getLockReason() { return lockReason == null ? "" : lockReason; }

    private List<File> targetFiles() {
        List<File> out = new ArrayList<>();
        if (file != null) out.add(file);
        if (historyFile != null) out.add(historyFile);
        if (vaultFile != null) out.add(vaultFile);
        return out;
    }

    /** Side-effect-free readability probe: bytes readable + decryptable + parseable. */
    private boolean peekLoadable(File f) {
        try {
            byte[] raw = Files.readAllBytes(f.toPath());
            if (SecretBox.isSealed(raw)) {
                if (box == null) return false;
                raw = box.open(raw);
            }
            MiniJson.parse(new String(raw, StandardCharsets.UTF_8));
            return true;
        } catch (Exception e) {
            return false;
        }
    }

    /** Unlocks when every existing target file is readable again. */
    private void updateLockState() {
        if (!locked) return;
        for (File f : targetFiles()) {
            if (f != null && f.isFile() && !peekLoadable(f)) return;
        }
        locked = false;
        lockReason = null;
    }

    /** Re-attempts loading from disk. @return true when the store is usable (unlocked) afterwards. */
    public synchronized boolean retry() {
        if (!locked) return true;
        locked = false;
        lockReason = null;
        if (file != null) {
            if (file.isFile()) {
                try { if (loadCombined(file)) markAll(); } catch (Exception e) { lock("本机数据文件无法读取或解密"); }
            }
            return !locked;
        }
        if (vaultFile != null && vaultFile.isFile()) {
            try { loadVaultFile(vaultFile); } catch (Exception e) { lock("常驻分组库无法读取或解密"); }
        }
        if (historyFile != null && historyFile.isFile()) {
            try { loadHistoryFile(historyFile); } catch (Exception e) { lock("最近历史文件无法读取或解密"); }
        }
        return !locked;
    }

    /**
     * Recovery: for every target file that is unreadable right now, copy the newest loadable
     * {@code .bak1..3} back over it, then reload. @return true when the store is unlocked afterwards.
     */
    public synchronized boolean restoreFromBackup() {
        boolean restored = false;
        for (File f : targetFiles()) {
            if (f == null || !f.isFile() || peekLoadable(f)) continue;
            for (int i = 1; i <= 3; i++) {
                File b = new File(f.getPath() + ".bak" + i);
                if (!b.isFile() || !peekLoadable(b)) continue;
                try {
                    Files.copy(b.toPath(), f.toPath(), StandardCopyOption.REPLACE_EXISTING);
                    restored = true;
                } catch (Exception ignored) {}
                break;
            }
        }
        if (!restored) return false;
        return retry();
    }

    synchronized void setImageCacheClearer(Runnable clear, Runnable wipe) {
        clearImageCache = clear;
        wipeImageCache = wipe;
    }

    synchronized void clearSecretPins() {
        if (pins.removeIf(Pin::isSecretPin) || floorK > 0) {
            floorK = 0;
            markVault();
        }
        if (save() && vaultTarget() != null) deleteBackups(vaultTarget());
    }

    /** Last-resort recovery: renames every unreadable file aside ({@code .corrupt.<ts>}) and unlocks. */
    public synchronized boolean resetLocked() {
        if (!locked) return false;
        long ts = System.currentTimeMillis();
        for (File f : targetFiles()) {
            if (f == null || !f.isFile() || peekLoadable(f)) continue;
            File aside = new File(f.getPath() + ".corrupt." + ts);
            try { Files.move(f.toPath(), aside.toPath(), StandardCopyOption.REPLACE_EXISTING); } catch (Exception ignored) {}
        }
        locked = false;
        lockReason = null;
        markAll();
        return true;
    }

    /**
     * 安全擦除本机常驻库: drops every pin and custom group, overwrites the vault file and purges its
     * {@code .bak1..3} so the erased secrets cannot be recovered from a backup either. Recent history stays.
     */
    public synchronized boolean eraseVault() {
        wipeImageCache.run();
        pins.clear();
        for (int i = groups.size() - 1; i >= 0; i--) if (!groups.get(i).builtin) groups.remove(i);
        File vf = vaultTarget();
        if (vf != null) {
            if (vf.isFile() && !peekLoadable(vf)) vf.delete();
            deleteBackups(vf);
        }
        updateLockState();
        markVault();
        boolean ok = save();
        if (vf != null) deleteBackups(vf);   // the pre-erase file was rotated to .bak1 by save()
        return ok;
    }

    private File vaultTarget() { return file != null ? file : vaultFile; }

    private static void deleteBackups(File f) {
        for (int i = 1; i <= 3; i++) {
            File b = new File(f.getPath() + ".bak" + i);
            if (b.isFile()) b.delete();
        }
    }

    private static void rotateBackups(File f) {
        try {
            File b3 = new File(f.getPath() + ".bak3");
            File b2 = new File(f.getPath() + ".bak2");
            File b1 = new File(f.getPath() + ".bak1");
            if (b3.isFile()) b3.delete();
            if (b2.isFile()) Files.move(b2.toPath(), b3.toPath(), StandardCopyOption.REPLACE_EXISTING);
            if (b1.isFile()) Files.move(b1.toPath(), b2.toPath(), StandardCopyOption.REPLACE_EXISTING);
            Files.copy(f.toPath(), b1.toPath(), StandardCopyOption.REPLACE_EXISTING);
        } catch (Exception ignored) {}
    }

    // ------------------------------------------------------------------ history

    /**
     * Adds a freshly captured / received clip. A clip already present (same content key) moves to the front with a
     * refreshed time and keeps any hub id it already had. @return true when the clip is new to the list.
     */
    public synchronized boolean addHistory(ClipItem item) {
        if (item == null || item.isOtp()) return false;
        // A fresh local capture (or a live remote copy) is a new event: it may come back after a delete.
        if (tombstones.remove(item.key()) != null) markHistory();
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
        markHistory();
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
                    markHistory();
                }
            } else {
                history.add(r);
                added++;
                markHistory();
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
        markAll();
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
        markHistory();
        return true;
    }

    public synchronized void clearHistory() {
        clearImageCache.run();
        if (history.isEmpty()) return;
        long now = System.currentTimeMillis();
        for (ClipItem it : history) {
            tombstone(it, now);
            if (it.clipId > clearedThroughId) clearedThroughId = it.clipId;
        }
        history.clear();
        markHistory();
    }

    public synchronized List<ClipItem> history() { return new ArrayList<>(history); }

    synchronized List<ClipItem> pinnedImages() {
        List<ClipItem> images = new ArrayList<>();
        for (Pin pin : pins) if (pin.item.isImage()) images.add(pin.item);
        return images;
    }

    /** Cache maintenance uses the history's existing replay protection and leaves the vault untouched. */
    synchronized int expireUnpinnedHistory(long cutoffMs, long nowMs) {
        if (locked) return 0;
        Set<String> pinned = new HashSet<>();
        for (Pin pin : pins) pinned.add(pin.item.key());
        int removed = 0;
        for (Iterator<ClipItem> it = history.iterator(); it.hasNext();) {
            ClipItem item = it.next();
            if (item.timeMs >= cutoffMs || pinned.contains(item.key())) continue;
            it.remove();
            tombstone(item, nowMs);
            removed++;
        }
        if (removed > 0) markHistory();
        return removed;
    }

    // ------------------------------------------------------------------ retention policy

    /**
     * Applied once at start-up (Settings → 保留策略):
     * <ul>
     *   <li>{@link #RETENTION_CLEAR_ON_LAUNCH} — the recent-clipboard history never survives an app launch.
     *       Pins （常驻收藏） and tombstones (hash-only, needed so deletes are not resurrected) stay.</li>
     *   <li>{@link #RETENTION_CLEAR_ON_UPGRADE} （高敏模式） — after an app-version change the WHOLE local
     *       store is wiped: history, pins and custom groups. Tombstones and the cleared watermark stay
     *       (they carry no content). First run only records the version, never wipes.</li>
     * </ul>
     * @return true when anything was wiped.
     */
    public synchronized boolean applyRetention(int policy, String version) {
        boolean wiped = false;
        if (policy == RETENTION_CLEAR_ON_LAUNCH) {
            clearImageCache.run();
            if (!history.isEmpty()) { history.clear(); markHistory(); wiped = true; }
        } else if (policy == RETENTION_CLEAR_ON_UPGRADE) {
            if (!appVersion.isEmpty() && version != null && !version.isEmpty() && !appVersion.equals(version)) {
                wipeLocal();
                wiped = true;
            }
        }
        if (version != null && !version.isEmpty() && !version.equals(appVersion)) {
            appVersion = version;
            markHistory();
        }
        return wiped;
    }

    /** Full local wipe (retention upgrade mode): history + pins + custom groups; tombstones are kept. */
    public synchronized void wipeLocal() {
        wipeImageCache.run();
        history.clear();
        pins.clear();
        for (int i = groups.size() - 1; i >= 0; i--) if (!groups.get(i).builtin) groups.remove(i);
        markAll();
    }

    /** The app version recorded by the last save ("" = none yet). */
    public synchronized String storedAppVersion() { return appVersion; }

    // ------------------------------------------------------------------ groups & pins

    public synchronized List<Group> groups() { return new ArrayList<>(groups); }

    public synchronized Group group(String id) {
        for (Group g : groups) if (g.id.equals(id)) return g;
        return null;
    }

    private long customGroupCount() { return groups.stream().filter(g -> !g.builtin).count(); }

    /** New custom group; null when the name is blank / duplicate or the limit is reached. */
    public synchronized Group addGroup(String name, int color) {
        String n = name == null ? "" : name.trim();
        if (n.isEmpty() || n.length() > 12 || customGroupCount() >= MAX_GROUPS) return null;
        for (Group g : groups) if (g.name.equalsIgnoreCase(n)) return null;
        Group g = new Group(java.util.UUID.randomUUID().toString(), n, color, false);
        groups.add(g);
        markVault();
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
            for (Pin p : pins) if (p.groupId.equals(id)) p.rev++;
        }
        g.color = color;
        markVault();
        return true;
    }

    /**
     * Removes a custom group; its pins are relocated to 常用 (macOS / Windows parity) rather than deleted.
     * Built-in groups cannot be removed.
     */
    public synchronized boolean removeGroup(String id) {
        Group g = group(id);
        if (g == null || g.builtin) return false;
        groups.remove(g);
        for (Pin p : pins) {
            if (p.groupId.equals(id)) {
                p.groupId = GROUP_FAV;
                p.wireGid = null;
                p.rev++;
            }
        }
        markVault();
        return true;
    }

    /**
     * 备注名 guard: a title that equals or contains the secret value would leak it into the UI in
     * plaintext — rejected for anything pinned into 密钥 or detected as a secret.
     */
    public static boolean remarkSafe(String title, ClipItem item) {
        if (item == null) return true;
        String s = item.text == null ? "" : item.text.trim();
        String t = title == null ? "" : title.trim();
        if (s.isEmpty() || t.isEmpty()) return true;
        return !t.toLowerCase(Locale.ROOT).contains(s.toLowerCase(Locale.ROOT));
    }

    /** A safe suggested 备注名 for a secret (never derived from the secret value itself). */
    public static String suggestRemark(ClipItem item) {
        String d = item == null || item.device == null ? "" : item.device.trim();
        return d.isEmpty() ? "我的密钥" : d + " 的密钥";
    }

    /**
     * Pins a clip into a group (the same clip pinned twice into one group only updates its title, rev +1).
     * @return the pin, or null for one-time codes / unknown groups / an unsafe 备注名 / a full board.
     */
    public synchronized Pin pin(ClipItem item, String groupId, String title) {
        if (item == null || item.isOtp() || group(groupId) == null) return null;
        String t = title == null ? "" : title.trim();
        if (t.length() > 40) t = t.substring(0, 40);
        if ((item.isSecret() || GROUP_SECRET.equals(groupId)) && !remarkSafe(t, item)) return null;
        for (Pin p : pins) {
            if (p.groupId.equals(groupId) && p.item.key().equals(item.key())) {
                p.title = t;
                p.rev++;
                markVault();
                return p;
            }
        }
        if (pins.size() >= MAX_PINS) return null;
        Pin p = new Pin(java.util.UUID.randomUUID().toString(), groupId, t,
                System.currentTimeMillis(), item);
        p.by = item.device;
        p.ord = ordSeq++;
        pins.add(0, p);
        markVault();
        return p;
    }

    public synchronized boolean unpin(String pinId) {
        for (int i = 0; i < pins.size(); i++) {
            if (pins.get(i).id.equals(pinId)) {
                pins.remove(i);
                markVault();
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

    // ------------------------------------------------------------------ PinSync (§18) bridge

    /**
     * The local pinboard as §18 payload records ({@code {g:[{id,name,color,ord}], i:[{id,gid,title,text,
     * secret,src,cat,ord}]}} — no versioning; {@link PinSyncAgent#importLocal} assigns rev/by). Built-in
     * groups stay implicit; legacy non-UUID ids map via {@link PinSyncCore#recordId}.
     */
    public synchronized Map<String, Object> pinSyncRecords() {
        Map<String, Object> out = PinSyncCore.state();
        writeFloors(out);
        Map<String, String> gidMap = new HashMap<>();
        int gOrd = 0;
        for (Group g : groups) {
            if (g.builtin) continue;
            String rid = PinSyncCore.recordId(g.id, "g");
            gidMap.put(g.id, rid);
            Map<String, Object> r = new LinkedHashMap<>();
            r.put("id", rid);
            r.put("name", g.name);
            r.put("color", String.format(Locale.ROOT, "#%06X", g.color & 0xFFFFFF));
            r.put("ord", (long) gOrd++);
            if (g.wireRev > 0) { r.put("rev", g.wireRev); r.put("by", g.wireBy); }
            PinSyncCore.list(out, "g").add(r);
        }
        for (Pin p : pins) {
            if (p.item.isOtp()) continue;
            String gid = GROUP_FAV.equals(p.groupId) ? PinSyncCore.GROUP_COMMON
                    : GROUP_SECRET.equals(p.groupId) ? PinSyncCore.GROUP_SECRET : gidMap.get(p.groupId);
            if (gid == null) gid = PinSyncCore.GROUP_COMMON;
            Map<String, Object> r = new LinkedHashMap<>();
            r.put("id", PinSyncCore.recordId(p.id, "i"));
            r.put("gid", p.wireGid == null ? gid : p.wireGid);
            r.put("title", p.title);
            r.put("text", p.item.text);
            r.put("secret", p.isSecretPin());
            r.put("src", p.item.device == null ? "" : p.item.device);
            r.put("cat", p.pinnedAt);
            r.put("ord", Math.max(0, p.ord));
            if (p.wireGid != null) { r.put("rev", p.rev); r.put("by", p.by); }
            PinSyncCore.list(out, "i").add(r);
        }
        return out;
    }

    /**
     * Projects the merged PinSync shadow onto the pinboard: live group records rebuild the custom groups
     * (built-ins stay), live item records rebuild the pins; orphan gids show in 常用 (§18.6 N3) and
     * {@code secret:true} pins land in 密钥. Tombstoned records simply disappear.
     */
    public synchronized void applyPinSyncState(Map<String, Object> shadow) {
        floorC = PinSyncCore.floor(shadow, "c");
        floorK = PinSyncCore.floor(shadow, "k");
        List<Map<String, Object>> liveG = new ArrayList<>();
        for (Map<String, Object> g : PinSyncCore.list(shadow, "g"))
            if (!PinSyncCore.bool(g, "del")) liveG.add(g);
        Collections.sort(liveG, new Comparator<Map<String, Object>>() {
            @Override public int compare(Map<String, Object> a, Map<String, Object> b) {
                int c = Long.compare(PinSyncCore.num(a, "ord"), PinSyncCore.num(b, "ord"));
                return c != 0 ? c : PinSyncCore.str(a, "id").compareTo(PinSyncCore.str(b, "id"));
            }
        });
        groups.clear();
        addBuiltIns();
        for (Map<String, Object> g : liveG) {
            int color = PALETTE[2];
            String hex = PinSyncCore.str(g, "color");
            if (hex.matches("#[0-9A-Fa-f]{6}")) {
                try { color = 0xFF000000 | Integer.parseInt(hex.substring(1), 16); } catch (NumberFormatException ignored) {}
            }
            String name = PinSyncCore.str(g, "name");
            if (name.isEmpty() || customGroupCount() >= MAX_GROUPS) continue;
            Group projected = new Group(PinSyncCore.str(g, "id"), name, color, false);
            projected.wireRev = PinSyncCore.num(g, "rev");
            projected.wireBy = PinSyncCore.str(g, "by");
            groups.add(projected);
        }
        List<Map<String, Object>> liveI = new ArrayList<>();
        for (Map<String, Object> it : PinSyncCore.list(shadow, "i"))
            if (!PinSyncCore.bool(it, "del")) liveI.add(it);
        Collections.sort(liveI, new Comparator<Map<String, Object>>() {
            @Override public int compare(Map<String, Object> a, Map<String, Object> b) {
                int c = Long.compare(PinSyncCore.num(a, "ord"), PinSyncCore.num(b, "ord"));
                return c != 0 ? c : PinSyncCore.str(a, "id").compareTo(PinSyncCore.str(b, "id"));
            }
        });
        pins.clear();
        for (Map<String, Object> r : liveI) {
            if (pins.size() >= MAX_PINS) break;
            boolean secret = PinSyncCore.bool(r, "secret");
            String gid;
            if (secret) {
                gid = GROUP_SECRET;
            } else {
                String eg = PinSyncCore.effectiveGid(shadow, r);
                gid = PinSyncCore.GROUP_COMMON.equals(eg) ? GROUP_FAV
                        : PinSyncCore.GROUP_SECRET.equals(eg) ? GROUP_SECRET
                        : (group(eg) != null ? eg : GROUP_FAV);
            }
            String text = PinSyncCore.str(r, "text");
            ClipItem item = new ClipItem("text", text, PinSyncCore.str(r, "src"), "", "",
                    sha256Hex("text\0" + text), PinSyncCore.num(r, "cat"), 0,
                    text.getBytes(StandardCharsets.UTF_8).length);
            Pin p = new Pin(PinSyncCore.str(r, "id"), gid, PinSyncCore.str(r, "title"),
                    PinSyncCore.num(r, "cat"), item);
            p.rev = Math.max(1, PinSyncCore.num(r, "rev"));
            p.by = PinSyncCore.str(r, "by");
            p.ord = PinSyncCore.num(r, "ord");
            p.wireGid = PinSyncCore.str(r, "gid");
            p.wireSecret = secret;
            ordSeq = Math.max(ordSeq, p.ord + 1);
            pins.add(p);
        }
        markVault();
    }

    private static String sha256Hex(String s) {
        try {
            java.security.MessageDigest md = java.security.MessageDigest.getInstance("SHA-256");
            byte[] sum = md.digest(s.getBytes(StandardCharsets.UTF_8));
            StringBuilder sb = new StringBuilder(sum.length * 2);
            for (byte b : sum) sb.append(String.format("%02x", b));
            return sb.toString();
        } catch (Exception e) {
            throw new AssertionError(e);
        }
    }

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

    public synchronized boolean isDirty() { return historyDirty || vaultDirty; }

    /**
     * Writes the store atomically (temp file + rename, {@code .bak1..3} rotation of the previous file).
     * In split mode only the dirty half is touched, so routine history writes NEVER rewrite the secrets vault.
     * A locked store refuses every save: the original bytes are never overwritten by a failed load.
     */
    public synchronized boolean save() {
        if (file == null && historyFile == null && vaultFile == null) return false;
        if (locked) return false;
        if (file != null) {
            boolean ok = writeAtomic(file, toJson().getBytes(StandardCharsets.UTF_8));
            if (ok) { historyDirty = false; vaultDirty = false; }
            return ok;
        }
        boolean ok = historyFile == null || saveHistoryOnly();
        if (vaultDirty && vaultFile != null) {
            if (writeAtomic(vaultFile, toVaultJson().getBytes(StandardCharsets.UTF_8))) vaultDirty = false;
            else ok = false;
        }
        return ok;
    }

    synchronized boolean saveHistoryOnly() {
        if (locked) return false;
        if (!historyDirty) return true;
        if (historyFile == null || !writeAtomic(historyFile, toHistoryJson().getBytes(StandardCharsets.UTF_8))) return false;
        historyDirty = false;
        return true;
    }

    private boolean writeAtomic(File f, byte[] plain) {
        try {
            File dir = f.getParentFile();
            if (dir != null && !dir.isDirectory() && !dir.mkdirs() && !dir.isDirectory()) return false;
            File tmp = new File(f.getPath() + ".tmp");
            byte[] bytes = box == null ? plain : box.seal(plain);
            try (FileOutputStream out = new FileOutputStream(tmp)) {
                out.write(bytes);
                out.getFD().sync();
            }
            if (f.isFile()) rotateBackups(f);
            Files.move(tmp.toPath(), f.toPath(), StandardCopyOption.REPLACE_EXISTING);
            return true;
        } catch (Exception e) {
            return false;
        }
    }

    // ------------------------------------------------------------------ serialization

    /** The combined JSON (v2): history WITHOUT secrets / one-time codes + the whole vault. */
    public synchronized String toJson() {
        Map<String, Object> root = new LinkedHashMap<>();
        root.put("v", 2L);
        writeHistoryMap(root);
        writeVaultMap(root);
        return MiniJson.stringify(root);
    }

    /** The history file's JSON: recent clips, tombstones, watermark, seq, app version. */
    public synchronized String toHistoryJson() {
        Map<String, Object> root = new LinkedHashMap<>();
        root.put("v", 1L);
        writeHistoryMap(root);
        return MiniJson.stringify(root);
    }

    /** The pinboard vault's JSON (v2): groups + pins with {@code gid / rev / by / ord / secret}. */
    public synchronized String toVaultJson() {
        Map<String, Object> root = new LinkedHashMap<>();
        root.put("v", 2L);
        writeVaultMap(root);
        return MiniJson.stringify(root);
    }

    private void writeHistoryMap(Map<String, Object> root) {
        List<Object> h = new ArrayList<>();
        for (ClipItem it : history) {
            if (it.isOtp() || it.isSecret()) continue;
            h.add(it.toMap());
        }
        root.put("history", h);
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
        root.put("app_version", appVersion);
    }

    private void writeFloors(Map<String, Object> root) {
        PinSyncCore.setFloor(root, "c", floorC);
        PinSyncCore.setFloor(root, "k", floorK);
    }

    private void writeVaultMap(Map<String, Object> root) {
        writeFloors(root);
        List<Object> g = new ArrayList<>();
        for (Group x : groups) {
            Map<String, Object> m = new LinkedHashMap<>();
            m.put("id", x.id);
            m.put("name", x.name);
            m.put("color", (long) x.color);
            if (x.wireRev > 0) {
                m.put("rev", x.wireRev);
                m.put("by", x.wireBy);
            }
            g.add(m);
        }
        root.put("groups", g);
        List<Object> p = new ArrayList<>();
        long ord = 0;
        for (Pin x : pins) {
            if (x.item.isOtp()) continue;
            Map<String, Object> m = new LinkedHashMap<>();
            m.put("id", x.id);
            m.put("gid", x.groupId);
            m.put("title", x.title);
            m.put("at", x.pinnedAt);
            m.put("rev", x.rev);
            m.put("by", x.by);
            m.put("ord", x.ord < 0 ? ord : x.ord);
            ord++;
            if (x.wireGid != null) m.put("wire_gid", x.wireGid);
            m.put("secret", x.isSecretPin());
            m.put("item", x.item.toMap());
            p.add(m);
        }
        root.put("pins", p);
        root.put("seq", seq);
    }

    private byte[] readPossiblySealed(File f) throws Exception {
        byte[] raw = Files.readAllBytes(f.toPath());
        if (SecretBox.isSealed(raw)) {
            if (box == null) throw new IOException("sealed but no key");
            raw = box.open(raw);
            return raw;
        }
        return raw;   // plaintext
    }

    /** Combined (legacy single file). @return true when a plaintext file should be re-written sealed. */
    private boolean loadCombined(File f) throws Exception {
        byte[] raw = Files.readAllBytes(f.toPath());
        boolean plaintext = true;
        if (SecretBox.isSealed(raw)) {
            if (box == null) throw new IOException("sealed but no key");
            raw = box.open(raw);
            plaintext = false;
        }
        Map<String, Object> root = MiniJson.asObject(MiniJson.parse(new String(raw, StandardCharsets.UTF_8)));
        fromHistoryMap(root);
        fromVaultMap(root);
        return plaintext && box != null;
    }

    /** Vault-only load (split mode). @return true on success; a plaintext vault is flagged for re-seal. */
    private boolean loadVaultFile(File f) throws Exception {
        byte[] raw = Files.readAllBytes(f.toPath());
        boolean plaintext = true;
        if (SecretBox.isSealed(raw)) {
            if (box == null) throw new IOException("sealed but no key");
            raw = box.open(raw);
            plaintext = false;
        }
        Map<String, Object> root = MiniJson.asObject(MiniJson.parse(new String(raw, StandardCharsets.UTF_8)));
        fromVaultMap(root);
        if (plaintext && box != null) markVault();
        return true;
    }

    private boolean loadHistoryFile(File f) throws Exception {
        byte[] raw = Files.readAllBytes(f.toPath());
        boolean plaintext = true;
        if (SecretBox.isSealed(raw)) {
            if (box == null) throw new IOException("sealed but no key");
            raw = box.open(raw);
            plaintext = false;
        }
        Map<String, Object> root = MiniJson.asObject(MiniJson.parse(new String(raw, StandardCharsets.UTF_8)));
        fromHistoryMap(root);
        if (plaintext && box != null) markHistory();
        return true;
    }

    private void loadHistoryOnly(File f) throws Exception {
        byte[] raw = readPossiblySealed(f);
        Map<String, Object> root = MiniJson.asObject(MiniJson.parse(new String(raw, StandardCharsets.UTF_8)));
        fromHistoryMap(root);
    }

    /** True when the on-disk vault file is AES-GCM sealed (tests / diagnostics). */
    public boolean isFileSealed() {
        File f = vaultTarget();
        try { return f != null && f.isFile() && SecretBox.isSealed(Files.readAllBytes(f.toPath())); }
        catch (IOException e) { return false; }
    }

    private static String normalizeGroupId(String id) {
        if (LEGACY_GROUP_FAV.equals(id)) return GROUP_FAV;
        if (LEGACY_GROUP_SECRET.equals(id)) return GROUP_SECRET;
        return id;
    }

    private void fromHistoryMap(Map<String, Object> root) {
        seq = Math.max(seq, MiniJson.lng(root, "seq", 0));
        for (Object o : MiniJson.asArray(root.get("history"))) {
            ClipItem it = ClipItem.fromMap(MiniJson.asObject(o));
            if (it != null && history.size() < MAX_HISTORY && indexOfKey(it.key()) < 0) history.add(it);
        }
        for (Object o : MiniJson.asArray(root.get("tombstones"))) {
            Map<String, Object> m = MiniJson.asObject(o);
            String k = MiniJson.str(m, "k", "");
            if (!k.isEmpty() && tombstones.size() < MAX_TOMBSTONES) tombstones.put(k, MiniJson.lng(m, "at", 0));
        }
        clearedThroughId = Math.max(clearedThroughId, MiniJson.lng(root, "cleared_through_id", 0));
        String v = MiniJson.str(root, "app_version", "");
        if (!v.isEmpty()) appVersion = v;
    }

    private void fromVaultMap(Map<String, Object> root) {
        floorC = PinSyncCore.floor(root, "c");
        floorK = PinSyncCore.floor(root, "k");
        seq = Math.max(seq, MiniJson.lng(root, "seq", 0));
        for (Object o : MiniJson.asArray(root.get("groups"))) {
            Map<String, Object> m = MiniJson.asObject(o);
            if (m == null) continue;
            String rawId = MiniJson.str(m, "id", "");
            String id = normalizeGroupId(rawId);
            String name = MiniJson.str(m, "name", "");
            int color = (int) MiniJson.lng(m, "color", PALETTE[2]);
            if (id.isEmpty()) continue;
            Group existing = group(id);
            if (existing != null) {
                existing.color = color;               // built-ins keep their name, may be recoloured
            } else if (!name.isEmpty() && customGroupCount() < MAX_GROUPS) {
                Group loaded = new Group(id, name, color, false);
                loaded.wireRev = MiniJson.lng(m, "rev", 0);
                loaded.wireBy = MiniJson.str(m, "by", "");
                groups.add(loaded);
            }
        }
        List<Pin> loaded = new ArrayList<>();
        boolean anyOrd = false;
        for (Object o : MiniJson.asArray(root.get("pins"))) {
            Map<String, Object> m = MiniJson.asObject(o);
            if (m == null || MiniJson.bool(m, "del", false)) continue;                 // v2 soft-deleted pin tombstone
            ClipItem it = ClipItem.fromMap(MiniJson.asObject(m.get("item")));
            String rawGid = MiniJson.str(m, "gid", MiniJson.str(m, "group", ""));
            String gid = normalizeGroupId(rawGid.isEmpty() ? "x" : rawGid);
            if (it == null || pins.size() + loaded.size() >= MAX_PINS) continue;
            if (group(gid) == null) gid = GROUP_FAV;                      // orphan pin → 常用 (macOS/Windows parity)
            String pid = MiniJson.str(m, "id", "");
            if (pid.isEmpty()) pid = "p" + (++seq);
            boolean dup = false;
            for (Pin x : pins) if (x.id.equals(pid)) { dup = true; break; }
            for (Pin x : loaded) if (x.id.equals(pid)) { dup = true; break; }
            if (dup) continue;
            Pin p = new Pin(pid, gid, MiniJson.str(m, "title", ""), MiniJson.lng(m, "at", 0), it);
            p.rev = Math.max(1, MiniJson.lng(m, "rev", 1));
            p.by = MiniJson.str(m, "by", it.device);
            p.ord = MiniJson.lng(m, "ord", -1);
            ordSeq = Math.max(ordSeq, p.ord + 1);
            if (m.get("wire_gid") instanceof String) {
                p.wireGid = MiniJson.str(m, "wire_gid", "");
                p.wireSecret = MiniJson.bool(m, "secret", false);
            }
            if (p.ord >= 0) anyOrd = true;
            loaded.add(p);
        }
        if (anyOrd) {
            Collections.sort(loaded, new Comparator<Pin>() {
                @Override public int compare(Pin a, Pin b) {
                    return Long.compare(a.ord < 0 ? Long.MAX_VALUE : a.ord, b.ord < 0 ? Long.MAX_VALUE : b.ord);
                }
            });
        }
        pins.addAll(loaded);
    }

    // ------------------------------------------------------------------ .pcvault export / import

    /** Password-protected {@code .pcvault} export of the whole vault (PBKDF2 600k + AES-256-GCM). */
    public byte[] exportVault(char[] password) throws Exception {
        return VaultExport.seal(vaultExportJson(), password);
    }

    private synchronized String vaultExportJson() {
        Map<String, Object> root = vaultRecords();
        root.put("v", 1L);
        root.put("exported_at", System.currentTimeMillis());
        List<String> scopes = new ArrayList<>();
        scopes.add("c");
        if (floorK > 0 || pins.stream().anyMatch(p -> p.isSecretPin() && !p.item.isOtp())) scopes.add("k");
        root.put("sc", scopes);
        return MiniJson.stringify(root);
    }

    private Map<String, Object> vaultRecords() {
        Map<String, Object> root = pinSyncRecords();
        Map<String, Pin> pinsById = new HashMap<>();
        for (Pin pin : pins) pinsById.put(PinSyncCore.recordId(pin.id, "i"), pin);
        for (String type : Arrays.asList("g", "i")) {
            for (Map<String, Object> record : PinSyncCore.list(root, type)) {
                Pin pin = "i".equals(type) ? pinsById.get(PinSyncCore.str(record, "id")) : null;
                long floor = PinSyncCore.floor(root, PinSyncCore.scope(record));
                long rev = pin == null ? PinSyncCore.num(record, "rev") : pin.rev;
                String by = pin == null ? PinSyncCore.str(record, "by") : pin.by;
                record.put("rev", Math.max(floor + 1, rev));
                record.put("by", by.matches("[0-9a-f]{32}") ? by : PinSyncCore.PIN_SYSTEM_BY);
                record.put("del", false);
            }
        }
        return root;
    }

    /** Replaces the vault with the backup. The KDF runs outside the store monitor. */
    public boolean importVault(byte[] blob, char[] password) {
        try {
            Map<String, Object> root = MiniJson.asObject(MiniJson.parse(VaultExport.open(blob, password)));
            return root != null && installVault(root);
        } catch (Exception e) {
            return false;
        }
    }

    private synchronized boolean installVault(Map<String, Object> root) {
        Map<String, Object> state = null;
        if (root.containsKey("i") || root.containsKey("g")) {
            Map<String, Object> incoming = PinSyncCore.state();
            PinSyncCore.copyFloors(root, incoming);
            List<Object> scopes = MiniJson.asArray(root.get("sc"));
            boolean coversK = !root.containsKey("sc") || scopes.contains("k");
            if (!coversK) PinSyncCore.setFloor(incoming, "k", 0);
            for (String type : Arrays.asList("g", "i")) {
                for (Object value : MiniJson.asArray(root.get(type))) {
                    Map<String, Object> record = MiniJson.asObject(value);
                    if (record != null && !PinSyncCore.bool(record, "del")
                            && (coversK || !PinSyncCore.bool(record, "secret"))) PinSyncCore.list(incoming, type).add(record);
                }
            }
            Map<String, Object> kept = PinSyncCore.state();
            if (!coversK) {
                PinSyncCore.setFloor(kept, "k", floorK);
                for (Map<String, Object> record : PinSyncCore.list(vaultRecords(), "i")) {
                    if (PinSyncCore.bool(record, "secret")) PinSyncCore.list(kept, "i").add(record);
                }
            }
            state = MiniJson.asObject(PinSyncCore.merge(kept, incoming, System.currentTimeMillis(), true).get("state"));
            state = PinSyncCore.normalize(state);
        } else if (!root.containsKey("pins") && !root.containsKey("groups")) {
            return false;
        }
        // Keep an unreadable original aside so this explicit recovery can save.
        File vf = vaultTarget();
        if (locked && vf != null && vf.isFile() && !peekLoadable(vf)) {
            File aside = new File(vf.getPath() + ".corrupt." + System.currentTimeMillis());
            try {
                Files.move(vf.toPath(), aside.toPath(), StandardCopyOption.REPLACE_EXISTING);
            } catch (IOException e) {
                return false;
            }
            updateLockState();
        }
        if (state != null) {
            applyPinSyncState(state);
        } else {
            pins.clear();
            groups.clear();
            addBuiltIns();
            fromVaultMap(root);
        }
        markVault();
        return true;
    }

    // ------------------------------------------------------------------ diagnostics

    /** Vault state for the Settings diagnostic sheet (no secret content, only metadata). */
    public synchronized String vaultDiagnostics() {
        StringBuilder sb = new StringBuilder();
        sb.append("locked=").append(locked);
        if (lockReason != null) sb.append(" (").append(lockReason).append(")");
        sb.append("\npins=").append(pins.size()).append(" groups=").append(groups.size())
                .append(" history=").append(history.size()).append(" tombstones=").append(tombstones.size());
        sb.append("\napp_version=").append(appVersion.isEmpty() ? "-" : appVersion);
        for (File f : targetFiles()) {
            if (f == null) continue;
            sb.append("\n").append(f.getName()).append(": ")
                    .append(f.isFile() ? f.length() + "B" : "不存在")
                    .append(peekableQuiet(f));
            StringBuilder baks = new StringBuilder();
            for (int i = 1; i <= 3; i++) {
                File b = new File(f.getPath() + ".bak" + i);
                if (b.isFile()) baks.append(" .bak").append(i).append('(').append(b.length()).append('B').append(')');
            }
            if (baks.length() > 0) sb.append("  备份:").append(baks);
        }
        return sb.toString();
    }

    private boolean peekableQuiet(File f) {
        try { return f.isFile() && SecretBox.isSealed(Files.readAllBytes(f.toPath())); }
        catch (Exception e) { return false; }
    }
}
