package io.github.ctrixin.polaclip;

import java.io.File;
import java.io.IOException;
import java.nio.file.Files;
import java.nio.file.LinkOption;
import java.util.ArrayList;
import java.util.Collections;
import java.util.Comparator;
import java.util.LinkedHashSet;
import java.util.List;
import java.util.Locale;
import java.util.Set;

/** Retention and accounting for the two flat, app-owned temporary staging directories. */
public final class CacheHealthManager {
    static final String IMAGE_DIR = "img_cache";
    static final String APK_DIR = "apk_updates";
    static final int DEFAULT_RETENTION_DAYS = 7;
    static final long DAY_MS = 86_400_000L;
    static final long MAX_BYTES = 30L * 1024L * 1024L;
    private static final long ORPHAN_GRACE_MS = 60_000L;

    private CacheHealthManager() {}

    public static int normalizeRetentionDays(int days) {
        switch (days) {
            case 1: case 3: case 7: case 14: case 30: return days;
            default: return DEFAULT_RETENTION_DAYS;
        }
    }

    static long retentionCutoff(int days, long nowMs) {
        return nowMs - normalizeRetentionDays(days) * DAY_MS;
    }

    public static void runAutomaticCleanup(List<File> managedDirs, File imageCacheDir, Set<String> activeImagePaths,
                                           int retentionDays, long maxBytes, long nowMs) {
        runAutomaticCleanup(managedDirs, imageCacheDir, activeImagePaths, retentionDays, maxBytes, nowMs,
                Collections.emptySet());
    }

    static void runAutomaticCleanup(List<File> managedDirs, File imageCacheDir, Set<String> activeImagePaths,
                                    int retentionDays, long maxBytes, long nowMs, Set<String> pinnedImagePaths) {
        List<File> files = managedFiles(managedDirs, pinnedImagePaths);
        long cutoff = retentionCutoff(retentionDays, nowMs);
        files.removeIf(file -> file.lastModified() < cutoff && file.delete());
        if (imageCacheDir != null) {
            File imageDir = imageCacheDir.getAbsoluteFile();
            files.removeIf(file -> file.getParentFile().equals(imageDir)
                    && file.lastModified() <= nowMs - ORPHAN_GRACE_MS
                    && !activeImagePaths.contains(file.getAbsolutePath()) && file.delete());
        }

        long bytes = bytesOf(files);
        long cap = Math.max(0, Math.min(maxBytes, MAX_BYTES));
        if (bytes <= cap) return;
        files.sort(Comparator.comparingLong(File::lastModified).thenComparing(File::getPath));
        for (File file : files) {
            if (bytes <= cap) break;
            long size = file.length();
            if (file.delete()) bytes -= size;
        }
    }

    public static void clearAllTemporaryCaches(List<File> managedDirs) {
        clearAllTemporaryCaches(managedDirs, Collections.emptySet());
    }

    static boolean clearAllTemporaryCaches(List<File> managedDirs, Set<String> pinnedImagePaths) {
        boolean cleared = true;
        for (File file : managedFiles(managedDirs, pinnedImagePaths)) {
            if (!file.delete() && file.exists()) cleared = false;
        }
        return cleared;
    }

    public static long totalCacheBytes(List<File> managedDirs) {
        return totalCacheBytes(managedDirs, Collections.emptySet());
    }

    static long totalCacheBytes(List<File> managedDirs, Set<String> pinnedImagePaths) {
        return bytesOf(managedFiles(managedDirs, pinnedImagePaths));
    }

    public static String formatMb(long bytes) {
        return String.format(Locale.ROOT, "%.1f MB", bytes / (1024.0 * 1024.0));
    }

    private static long bytesOf(List<File> files) {
        long bytes = 0;
        for (File file : files) bytes += file.length();
        return bytes;
    }

    private static List<File> managedFiles(List<File> dirs, Set<String> pinnedImagePaths) {
        Set<File> files = new LinkedHashSet<>();
        for (File input : dirs) {
            File dir = input.getAbsoluteFile();
            if (!isManagedDir(dir)) continue;
            File[] children = dir.listFiles();
            if (children == null) continue;
            for (File child : children) {
                if (isManagedFile(child) && !pinnedImagePaths.contains(child.getAbsolutePath())) files.add(child);
            }
        }
        return new ArrayList<>(files);
    }

    static boolean isManagedFile(File file) {
        String name = file.getName();
        if (isProtectedName(name) || !Files.isRegularFile(file.toPath(), LinkOption.NOFOLLOW_LINKS)) return false;
        if (IMAGE_DIR.equals(file.getParentFile().getName())) {
            if (name.endsWith(".part")) name = name.substring(0, name.length() - ".part".length());
            return name.endsWith(".png") || name.endsWith(".jpg");
        }
        return APK_DIR.equals(file.getParentFile().getName()) && name.endsWith(".apk");
    }

    static boolean isManagedDir(File dir) {
        dir = dir.getAbsoluteFile();
        if (!IMAGE_DIR.equals(dir.getName()) && !APK_DIR.equals(dir.getName())) return false;
        try {
            File canonical = dir.getCanonicalFile();
            if (!canonical.equals(new File(dir.getParentFile().getCanonicalFile(), dir.getName()))) return false;
            // Reject aliases and accidental roots within protected storage, including through a parent symlink.
            return !Files.isSymbolicLink(dir.toPath()) && !isProtectedPath(dir) && !isProtectedPath(canonical);
        } catch (IOException e) {
            return false;
        }
    }

    private static boolean isProtectedPath(File path) {
        for (File f = path; f != null; f = f.getParentFile()) {
            if (isProtectedName(f.getName())) return true;
        }
        return false;
    }

    private static boolean isProtectedName(String name) {
        String lower = name.toLowerCase(Locale.ROOT);
        return lower.equals("ocr_models") || lower.startsWith("pinboard");
    }
}
