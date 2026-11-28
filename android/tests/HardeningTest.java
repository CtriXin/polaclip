import io.github.ctrixin.polaclip.ClipPrivacy;
import io.github.ctrixin.polaclip.ImageCache;
import io.github.ctrixin.polaclip.V3Crypto;
import java.io.File;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.util.Base64;

/** Plain-JVM checks for the pure safety helpers (v3 link rejection, clipboard privacy, image cache). Run: tests/run-tests.sh */
public class HardeningTest {
    static int fail = 0;
    static void check(boolean ok, String name) {
        System.out.println((ok ? "PASS  " : "FAIL  ") + name);
        if (!ok) fail++;
    }
    static String b64(String json) { return Base64.getEncoder().encodeToString(json.getBytes(StandardCharsets.UTF_8)); }

    public static void main(String[] a) throws Exception {
        // ---- v3 pairing links: every v1 / v2 / v2.1 shape is refused as legacy (§8.1, §15.3)
        String json = "{\"hub\":\"http://100.64.1.2:8765\",\"token\":\"abc123\"}";
        String[] legacy = {"polaclip://" + b64(json), "clipsync://" + b64(json), "  POLACLIP://pair?hub=http%3A%2F%2Fa&token=t",
                "polaclip://e2ee?relay=https%3A%2F%2Frelay.example.com&room=r&auth=a&key=k"};
        for (String l : legacy) check(V3Crypto.PairUri.parse(l) == null && V3Crypto.PairUri.isLegacy(l), "legacy link refused: " + l.trim().substring(0, 16) + "…");
        check(V3Crypto.PairUri.parse("http://192.168.1.5:8765/#pair=tok") == null && V3Crypto.PairUri.parse(null) == null
                && V3Crypto.PairUri.parse("") == null && V3Crypto.PairUri.parse("polaclip://open") == null, "#pair= / null / empty / polaclip://open rejected");
        String ok = "polaclip://v3/pair?via=lan&hub=http%3A%2F%2F192.168.1.20%3A8765&sid=" + V3Crypto.b64u(new byte[16])
                + "&it=" + V3Crypto.b64u(new byte[32]) + "&exp=1764057720&n=Mac";
        check(V3Crypto.PairUri.parse(ok) != null && !V3Crypto.PairUri.isLegacy(ok), "v3 lan invite accepted");
        check(V3Crypto.PairUri.parse(ok.replace("192.168.1.20", "8.8.8.8")) == null, "via=lan hub must be a private / .local address");
        check(V3Crypto.PairUri.parse(ok.replace("http%3A%2F%2F", "http%3A%2F%2Fu%3Ap%40")) == null, "userinfo in hub rejected");
        check(V3Crypto.PairUri.parse(ok.replace("&n=Mac", "&n=Mac&n=Evil")) == null, "duplicate parameter rejected");

        // ---- clipboard privacy flags
        check(ClipPrivacy.shouldSkip(Boolean.TRUE, null), "IS_SENSITIVE=true is skipped (password managers)");
        check(ClipPrivacy.shouldSkip(null, Boolean.TRUE), "IS_REMOTE_DEVICE=true is skipped");
        check(ClipPrivacy.shouldSkip("true", null) && ClipPrivacy.shouldSkip(1, null), "string / numeric truthy flags are skipped too");
        check(!ClipPrivacy.shouldSkip(null, null) && !ClipPrivacy.shouldSkip(Boolean.FALSE, Boolean.FALSE) && !ClipPrivacy.shouldSkip(0, "false"), "unflagged clips pass");
        check("android.content.extra.IS_SENSITIVE".equals(ClipPrivacy.EXTRA_IS_SENSITIVE)
                && "android.content.extra.IS_REMOTE_DEVICE".equals(ClipPrivacy.EXTRA_IS_REMOTE_DEVICE), "extra keys match the platform constants");

        // ---- bounded image cache
        File dir = Files.createTempDirectory("polaclip-cache").toFile();
        File root = new File(dir, "sync_images");
        ImageCache c = new ImageCache(root, 3, 1000);
        byte[] b = new byte[100];
        for (int i = 1; i <= 3; i++) { c.put("clip-" + i + ".png", b); Thread.sleep(15); }
        check(c.count() == 3, "cache holds up to maxFiles");
        c.get("clip-1.png");                 // touch -> most recently used
        Thread.sleep(15);
        c.put("clip-4.png", b);
        check(c.count() == 3 && c.get("clip-1.png") != null && c.get("clip-2.png") == null, "LRU evicts the least recently used file");
        ImageCache small = new ImageCache(new File(dir, "small"), 100, 250);
        small.put("a", new byte[120]); Thread.sleep(15); small.put("b", new byte[120]); Thread.sleep(15); small.put("c", new byte[120]);
        check(small.count() == 2, "byte budget is enforced");
        small.clear();
        check(small.count() == 0, "clear() wipes the cache");
        check(!ImageCache.safeName("../../etc/passwd").contains("/") && ImageCache.safeName(".hidden").charAt(0) != '.', "file names cannot traverse or hide");
        File abs = ImageCache.resolveInside(root, "/etc/passwd");
        check(ImageCache.resolveInside(root, "../secret") == null && ImageCache.resolveInside(root, "a/../../x") == null
                && (abs == null || abs.getPath().startsWith(root.getCanonicalPath() + File.separator)), "resolveInside rejects traversal (absolute paths stay inside the root)");
        check(ImageCache.resolveInside(root, "clip-1.png") != null, "resolveInside accepts a file in the root");

        // ---- FileProvider paths must include files-path img_cache (matches SyncEngine imageCache dir)
        File filePathsXml = new File("res/xml/file_paths.xml");
        if (!filePathsXml.isFile()) filePathsXml = new File("android/res/xml/file_paths.xml");
        String filePathsContent = new String(Files.readAllBytes(filePathsXml.toPath()), StandardCharsets.UTF_8);
        check(filePathsContent.contains("<files-path") && filePathsContent.contains("img_cache/"),
                "file_paths.xml declares files-path img_cache/ for FileProvider");

        System.out.println(fail == 0 ? "ALL PASS" : fail + " FAILED");
        System.exit(fail == 0 ? 0 : 1);
    }
}
