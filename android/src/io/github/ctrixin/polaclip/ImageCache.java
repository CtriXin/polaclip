package io.github.ctrixin.polaclip;

import java.io.File;
import java.io.FileOutputStream;
import java.io.IOException;
import java.util.Arrays;
import java.util.Comparator;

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
        if (!dir.isDirectory() && !dir.mkdirs() && !dir.isDirectory()) throw new IOException("cannot create " + dir);
        File f = new File(dir, safeName(name));
        File tmp = new File(dir, f.getName() + ".part");
        try (FileOutputStream os = new FileOutputStream(tmp)) { os.write(data); }
        if (!tmp.renameTo(f)) {
            //noinspection ResultOfMethodCallIgnored
            f.delete();
            if (!tmp.renameTo(f)) throw new IOException("cannot move into place");
        }
        //noinspection ResultOfMethodCallIgnored
        f.setLastModified(System.currentTimeMillis());
        evict(f);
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

    private void evict(File keep) {
        File[] all = dir.listFiles();
        if (all == null) return;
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
