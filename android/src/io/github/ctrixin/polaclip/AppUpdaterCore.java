package io.github.ctrixin.polaclip;

import java.io.IOException;
import java.io.InputStream;
import java.security.MessageDigest;
import java.util.Map;

/** Pure Java manifest, version and digest helpers shared by the Android updater and JVM tests. */
public final class AppUpdaterCore {
    private AppUpdaterCore() {}

    public static final class Artifact {
        public final String latestVersion, url, sha256, notes, commit;
        public final long latestBuild, sizeBytes;
        public final int minSdk;

        Artifact(Map<String, Object> m) {
            latestVersion = MiniJson.str(m, "latestVersion", "");
            latestBuild = MiniJson.lng(m, "latestBuild", -1);
            url = MiniJson.str(m, "url", "");
            sha256 = MiniJson.str(m, "sha256", "").toLowerCase(java.util.Locale.ROOT);
            sizeBytes = MiniJson.lng(m, "sizeBytes", -1);
            minSdk = (int) MiniJson.lng(m, "minSdk", 0);
            notes = MiniJson.str(m, "notes", "");
            commit = MiniJson.str(m, "commit", "");
        }
    }

    public static Artifact parseAndroid(String json) {
        Map<String, Object> root = V3Crypto.parseObject(json);
        if (root == null || !(root.get("android") instanceof Map)) return null;
        return new Artifact(MiniJson.asObject(root.get("android")));
    }

    public static boolean isNewer(String remoteVersion, long remoteBuild, String currentVersion, long currentBuild) {
        int cmp = compareVersion(remoteVersion, currentVersion);
        return cmp > 0 || (cmp == 0 && remoteBuild > currentBuild);
    }

    public static int compareVersion(String a, String b) {
        String[] x = normalizeVersion(a).split("\\.");
        String[] y = normalizeVersion(b).split("\\.");
        for (int i = 0; i < Math.max(x.length, y.length); i++) {
            int xv = i < x.length ? number(x[i]) : 0, yv = i < y.length ? number(y[i]) : 0;
            if (xv != yv) return xv < yv ? -1 : 1;
        }
        return 0;
    }

    public static String sha256Hex(byte[] data) { return V3Crypto.hex(V3Crypto.sha256(data)); }

    public static String sha256Hex(InputStream input) throws IOException {
        try {
            MessageDigest digest = MessageDigest.getInstance("SHA-256");
            byte[] buf = new byte[64 * 1024];
            int n;
            while ((n = input.read(buf)) >= 0) if (n > 0) digest.update(buf, 0, n);
            return V3Crypto.hex(digest.digest());
        } catch (java.security.GeneralSecurityException e) {
            throw new IOException("SHA-256 unavailable", e);
        }
    }

    public static boolean validSha256(String raw) { return raw != null && raw.matches("[0-9a-fA-F]{64}"); }

    private static String normalizeVersion(String raw) {
        String v = raw == null ? "0" : raw.trim().replaceFirst("^[vV]", "");
        int dash = v.indexOf('-'); if (dash >= 0) v = v.substring(0, dash);
        return v.matches("[0-9]+(\\.[0-9]+)*") ? v : "0";
    }

    private static int number(String s) {
        try { return Integer.parseInt(s); } catch (NumberFormatException e) { return 0; }
    }
}
