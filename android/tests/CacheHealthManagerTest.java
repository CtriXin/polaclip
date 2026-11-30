package io.github.ctrixin.polaclip;

import java.io.File;
import java.io.RandomAccessFile;
import java.nio.file.Files;
import java.nio.file.Path;
import java.nio.file.attribute.FileTime;
import java.util.Arrays;
import java.util.Comparator;
import java.util.List;
import java.util.Set;
import java.util.stream.Collectors;
import java.util.stream.Stream;

public final class CacheHealthManagerTest {
    private static final long NOW = 1_800_000_000_000L;
    private static final long DAY = CacheHealthManager.DAY_MS;
    private static final long MB = 1024L * 1024L;

    public static void main(String[] args) throws Exception {
        for (int days : new int[]{1, 3, 7, 14, 30}) {
            check(CacheHealthManager.normalizeRetentionDays(days) == days, "supported retention: " + days);
        }
        for (int days : new int[]{Integer.MIN_VALUE, -1, 0, 2, 31, Integer.MAX_VALUE}) {
            check(CacheHealthManager.normalizeRetentionDays(days) == 7, "invalid retention defaults to 7");
        }
        check(CacheHealthManager.formatMb(3 * MB / 2).equals("1.5 MB"), "one decimal for cache size");

        Path root = Files.createTempDirectory("polaclip-cache-health");
        try {
            testExpiryAndOrphans(root.resolve("expiry"));
            testLru(root.resolve("lru"));
            testWhitelist(root.resolve("whitelist"));
            testRecentHistory(root.resolve("history"));
        } finally {
            List<Path> paths;
            try (Stream<Path> tree = Files.walk(root)) {
                paths = tree.sorted(Comparator.reverseOrder()).collect(Collectors.toList());
            }
            for (Path path : paths) Files.deleteIfExists(path);
        }
        System.out.println("ALL PASS");
    }

    private static void testExpiryAndOrphans(Path root) throws Exception {
        File images = root.resolve("img_cache").toFile();
        File updates = root.resolve("apk_updates").toFile();
        File expiredImage = file(images, "expired.png", 10, NOW - 7 * DAY - 1000);
        File expiredApk = file(updates, "expired.apk", 20, NOW - 8 * DAY);
        File boundary = file(updates, "boundary.apk", 30, NOW - 7 * DAY);
        File orphan = file(images, "orphan.jpg", 40, NOW - 60_000);
        File fresh = file(images, "fresh.png.part", 50, NOW - 59_000);
        File active = file(images, "active.png", 60, NOW - DAY);

        List<File> dirs = List.of(images, updates);
        CacheHealthManager.runAutomaticCleanup(dirs, images, Set.of(active.getPath(), expiredImage.getPath()),
                7, 30 * MB, NOW);
        check(!expiredImage.exists() && !expiredApk.exists(), "expired image and APK are removed by age");
        check(!orphan.exists() && fresh.isFile() && active.isFile(), "orphan grace and active image references");
        check(boundary.isFile(), "the retention boundary survives");
        check(CacheHealthManager.totalCacheBytes(dirs) == 140, "live size after cleanup");
    }

    private static void testLru(Path root) throws Exception {
        File images = root.resolve("img_cache").toFile();
        File updates = root.resolve("apk_updates").toFile();
        File oldest = file(updates, "oldest.apk", 12 * MB, NOW - 50_000);
        File older = file(images, "older.png", 5 * MB, NOW - 40_000);
        File newer = file(images, "newer.png", 10 * MB, NOW - 30_000);
        File newest = file(updates, "newest.apk", 15 * MB, NOW - 20_000);
        List<File> dirs = List.of(images, updates, images);
        check(CacheHealthManager.totalCacheBytes(dirs) == 42 * MB, "each file counted only once");

        CacheHealthManager.runAutomaticCleanup(dirs, images, Set.of(older.getPath(), newer.getPath()),
                30, 40 * MB, NOW);
        check(!oldest.exists() && older.isFile() && newer.isFile() && newest.isFile(), "LRU evicts oldest across both roots");
        check(CacheHealthManager.totalCacheBytes(dirs) == 30 * MB, "mobile cap is hard-limited to 30 MB");
        CacheHealthManager.runAutomaticCleanup(dirs, images, Set.of(older.getPath(), newer.getPath()),
                30, 25 * MB, NOW);
        check(!older.exists() && newer.isFile() && newest.isFile(), "multiple sweeps respect a smaller cap");
    }

    private static void testWhitelist(Path root) throws Exception {
        File images = root.resolve("img_cache").toFile();
        File updates = root.resolve("apk_updates").toFile();
        File ocr = root.resolve("ocr_models/ppocrv4").toFile();
        File vault = root.resolve("pinboard").toFile();
        File ocrDescendant = new File(ocr, "img_cache");
        File model = file(ocr, "ch_PP-OCRv4_det_infer.onnx", 15, NOW - 40 * DAY);
        File modelAsset = file(ocrDescendant, "rules.png", 16, NOW - 40 * DAY);
        File vaultFile = file(vault, "pinboard2.pcv", 17, NOW - 40 * DAY);
        File pinSidecar = file(images, "pinboard2.pcv.bak1", 18, NOW - 40 * DAY);
        File pinnedImage = file(images, "pinned.png", 19, NOW - 40 * DAY);
        File nestedVault = file(new File(images, "pinboard"), "saved.png", 20, NOW - 40 * DAY);
        Path alias = Files.createDirectories(root.resolve("alias")).resolve("img_cache");
        Files.createSymbolicLink(alias, ocrDescendant.toPath());
        Path link = Files.createSymbolicLink(images.toPath().resolve("alias.png"), model.toPath());
        List<File> protectedFiles = List.of(model, modelAsset, vaultFile, pinSidecar, pinnedImage, nestedVault);
        byte[][] before = new byte[protectedFiles.size()][];
        for (int i = 0; i < before.length; i++) before[i] = Files.readAllBytes(protectedFiles.get(i).toPath());

        List<File> dirs = List.of(root.toFile(), images, updates, ocr, ocrDescendant, vault, alias.toFile());
        Set<String> pinned = Set.of(pinnedImage.getAbsolutePath());
        File stale = file(images, "stale.png", 21, NOW - 40 * DAY);
        File recentApk = file(updates, "staged.apk", 22, NOW);
        CacheHealthManager.runAutomaticCleanup(dirs, images, Set.of(), 7, 30 * MB, NOW, pinned);
        check(!stale.exists() && recentApk.isFile(), "automatic cleanup touches only temporary candidates");
        checkProtected(protectedFiles, before, alias, link);

        ImageCache cache = new ImageCache(images, 1, 100);
        File previous = cache.put("previous.png", new byte[]{1}, pinned);
        File latest = cache.put("latest.png", new byte[]{2}, pinned);
        check(!previous.exists() && latest.isFile(), "write-time LRU preserves pinned image while evicting temporary ones");
        check(CacheHealthManager.clearAllTemporaryCaches(dirs, pinned), "manual clear succeeds");
        check(!recentApk.exists() && !latest.exists(), "manual clear removes recent staged APK and temporary image");
        check(CacheHealthManager.totalCacheBytes(dirs, pinned) == 0, "protected data does not count as temporary");
        checkProtected(protectedFiles, before, alias, link);
    }

    private static void checkProtected(List<File> files, byte[][] before, Path alias, Path link) throws Exception {
        for (int i = 0; i < before.length; i++) {
            check(Arrays.equals(before[i], Files.readAllBytes(files.get(i).toPath())), "protected file: " + files.get(i));
        }
        check(Files.isSymbolicLink(alias) && Files.isSymbolicLink(link), "cleanup skips symlinks");
    }

    private static void testRecentHistory(Path root) throws Exception {
        File history = root.resolve("history.pcv").toFile();
        File vault = root.resolve("pinboard2.pcv").toFile();
        PinboardStore store = new PinboardStore(history, vault, null, null);
        ClipItem old = text("old item", NOW - 8 * DAY);
        ClipItem recent = text("recent item", NOW - DAY);
        ClipItem favourite = text("saved item", NOW - 40 * DAY);
        ClipItem secret = text("confidential item", NOW - 40 * DAY);
        ClipItem custom = text("project item", NOW - 40 * DAY);
        for (ClipItem item : List.of(old, recent, favourite, secret, custom)) store.addHistory(item);
        check(store.pin(favourite, PinboardStore.GROUP_FAV, "") != null, "pin in common group");
        check(store.pin(secret, PinboardStore.GROUP_SECRET, "Archive") != null, "pin in secret group");
        PinboardStore.Group group = store.addGroup("Projects", 0);
        check(store.pin(custom, group.id, "") != null && store.save(), "pin in custom group and persist");
        byte[] vaultBefore = Files.readAllBytes(vault.toPath());
        check(store.updateGroup(group.id, "Renamed", 0), "simulate an unrelated pending pin edit");

        check(store.expireUnpinnedHistory(NOW - 7 * DAY, NOW) == 1, "only old unpinned history expires");
        check(store.history().size() == 4 && store.saveHistoryOnly(), "RAM and disk reflect expiry");
        PinboardStore reloaded = new PinboardStore(history, vault, null, null);
        check(reloaded.history().size() == 4 && reloaded.mergeRemote(List.of(old)) == 0, "expired history stays gone on reload and replay");
        check(store.expireUnpinnedHistory(Long.MAX_VALUE, NOW) == 1 && store.saveHistoryOnly(), "manual sweep clears recent unpinned history");
        reloaded = new PinboardStore(history, vault, null, null);
        check(reloaded.history().size() == 3 && reloaded.pinCount() == 3, "all three groups retain their pinned items");
        check(Arrays.equals(vaultBefore, Files.readAllBytes(vault.toPath())) && store.isDirty(), "cleanup never writes the vault, even if dirty");
    }

    private static ClipItem text(String text, long time) {
        return new ClipItem("text", text, "", "", "android", "", time, 0, 0);
    }

    private static File file(File dir, String name, long size, long time) throws Exception {
        Files.createDirectories(dir.toPath());
        File file = new File(dir, name);
        try (RandomAccessFile out = new RandomAccessFile(file, "rw")) { out.setLength(size); }
        Files.setLastModifiedTime(file.toPath(), FileTime.fromMillis(time));
        return file;
    }

    private static void check(boolean value, String message) {
        if (!value) throw new AssertionError(message);
    }
}
