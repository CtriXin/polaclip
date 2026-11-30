package io.github.ctrixin.polaclip;

import java.io.File;
import java.io.FileOutputStream;
import java.io.IOException;
import java.nio.file.Files;
import java.util.Arrays;
import java.util.Collections;
import java.util.Comparator;
import java.util.Set;

/**
 * Bounded, least-recently-used folder for remote images fetched on demand (pure Java, JVM-testable).
 * Files live in the app's private cache dir and are served to other apps only through {@link FileProvider}.
 */
public final class ImageCache {
    private final File dir;
    private final int maxFiles;
    private final long maxBytes;

    public ImageCache(File dir, int maxFiles, long maxBytes) {
        this.dir = dir;
        this.maxFiles = Math.max(1, maxFiles);
        this.maxBytes = Math.max(1, maxBytes);
    }

    public File dir() { return dir; }

    /** Letters, digits, dot, dash and underscore only: no separators, no traversal, never hidden. */
    public static String safeName(String name) {
        StringBuilder sb = new StringBuilder();
        String n = name == null ? "" : name;
        for (int i = 0; i < n.length() && sb.length() < 80; i++) {
            char c = n.charAt(i);
            boolean ok = (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') || c == '.' || c == '-' || c == '_';
            sb.append(ok ? c : '_');
        }
        while (sb.length() > 0 && sb.charAt(0) == '.') sb.deleteCharAt(0);
        return sb.length() == 0 ? "clip" : sb.toString();
    }

    public synchronized File get(String name) {
        File f = new File(dir, safeName(name));
        if (f.isFile() && f.length() > 0) {
            //noinspection ResultOfMethodCallIgnored
            f.setLastModified(System.currentTimeMillis());
            return f;
        }
        return null;
    }

    /** Like {@link #get} but without refreshing the LRU timestamp (cheap existence check for thumbnails). */
    public synchronized File peek(String name) {
        File f = new File(dir, safeName(name));
        return (f.isFile() && f.length() > 0) ? f : null;
    }

    public synchronized File put(String name, byte[] data) throws IOException {
        return put(name, data, Collections.emptySet());
    }

    /** A null protection set means pin ownership is unknown, so existing files cannot be evicted. */
    synchronized File put(String name, byte[] data, Set<String> pinnedPaths) throws IOException {
        boolean managed = CacheHealthManager.IMAGE_DIR.equals(dir.getName());
        if (managed && !CacheHealthManager.isManagedDir(dir)) throw new IOException("unsafe image cache directory");
        if (!dir.isDirectory() && !dir.mkdirs() && !dir.isDirectory()) throw new IOException("cannot create " + dir);
        File f = new File(dir, safeName(name));
        File tmp = new File(dir, f.getName() + ".part");
        if (Files.isSymbolicLink(tmp.toPath())) throw new IOException("unsafe image staging file");
        try (FileOutputStream os = new FileOutputStream(tmp)) { os.write(data); }
        if (!tmp.renameTo(f)) {
            //noinspection ResultOfMethodCallIgnored
            f.delete();
            if (!tmp.renameTo(f)) throw new IOException("cannot move into place");
        }
        //noinspection ResultOfMethodCallIgnored
        f.setLastModified(System.currentTimeMillis());
        if (pinnedPaths != null) evict(f, pinnedPaths, managed);
        return f;
    }

    /** Wipes every file (startup sweep). */
    public synchronized void clear() {
        File[] all = dir.listFiles();
        if (all == null) return;
        for (File f : all) //noinspection ResultOfMethodCallIgnored
            f.delete();
    }

    public synchronized int count() {
        File[] all = dir.listFiles();
        return all == null ? 0 : all.length;
    }

    private void evict(File keep, Set<String> pinnedPaths, boolean managed) {
        File[] all = dir.listFiles();
        if (all == null) return;
        all = Arrays.stream(all).filter(f -> !pinnedPaths.contains(f.getAbsolutePath())
                && (!managed || CacheHealthManager.isManagedFile(f))).toArray(File[]::new);
        Arrays.sort(all, Comparator.comparingLong(File::lastModified));
        long total = 0;
        for (File f : all) total += f.length();
        int count = all.length;
        for (File f : all) {
            if (count <= maxFiles && total <= maxBytes) break;
            if (f.equals(keep)) continue;
            long len = f.length();
            if (f.delete()) { total -= len; count--; }
        }
    }

    /**
     * Resolves {@code relative} inside {@code root}; null if it would escape the root (symlinks, "..", absolute paths).
     */
    public static File resolveInside(File root, String relative) {
        try {
            if (relative == null || relative.isEmpty()) return null;
            File base = root.getCanonicalFile();
            File f = new File(base, relative).getCanonicalFile();
            String basePath = base.getPath() + File.separator;
            return f.getPath().startsWith(basePath) ? f : null;
        } catch (IOException e) {
            return null;
        }
    }
}
