import io.github.ctrixin.polaclip.ClipPrivacy;
import io.github.ctrixin.polaclip.ImageCache;
import io.github.ctrixin.polaclip.PairingParser;
import java.io.File;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.util.Base64;

/** Plain-JVM checks for the pure Protocol v2 safety helpers. Run: tests/run-tests.sh */
public class HardeningTest {
    static int fail = 0;
    static void check(boolean ok, String name) {
        System.out.println((ok ? "PASS  " : "FAIL  ") + name);
        if (!ok) fail++;
    }
    static String b64(String json) { return Base64.getEncoder().encodeToString(json.getBytes(StandardCharsets.UTF_8)); }
    static boolean eq(String[] got, String hub, String tok) { return got != null && got[0].equals(hub) && got[1].equals(tok); }

    public static void main(String[] a) throws Exception {
        // ---- pairing formats
        String json = "{\"hub\":\"http://100.64.1.2:8765\",\"token\":\"abc123\"}";
        check(eq(PairingParser.parse("polaclip://" + b64(json)), "http://100.64.1.2:8765", "abc123"), "polaclip:// base64 json");
        check(eq(PairingParser.parse("clipsync://" + b64(json)), "http://100.64.1.2:8765", "abc123"), "clipsync:// base64 json");
        check(eq(PairingParser.parse("  POLACLIP://" + b64("{\"hub\":\"https:\\/\\/hub.example.com\\/\",\"token\":\"t\"}")), "https://hub.example.com", "t"), "escaped slash + trailing slash + case-insensitive scheme");
        check(eq(PairingParser.parse("http://192.168.1.5:8765/#pair=tok%2B1"), "http://192.168.1.5:8765", "tok+1"), "http(s)://host/#pair=token fragment");
        check(eq(PairingParser.parse("https://hub.example.com/sync/?pair=legacy"), "https://hub.example.com/sync", "legacy"), "legacy ?pair= query");
        check(PairingParser.parse("http://x.example/#pair=") == null, "empty fragment token rejected");
        check(PairingParser.parse("polaclip://" + b64("{\"hub\":\"javascript:alert(1)\",\"token\":\"t\"}")) == null, "non-http hub rejected");
        check(PairingParser.parse("polaclip://" + b64("{\"hub\":\"http://u:p@evil.example\",\"token\":\"t\"}")) == null, "userinfo in hub rejected");
        check(PairingParser.parse("polaclip://" + b64("{\"hub\":\"http://a.example\"}")) == null, "missing token rejected");
        check(PairingParser.parse("polaclip://!!!not-base64") == null, "garbage payload rejected");
        check(PairingParser.parse("ftp://a.example/#pair=x") == null && PairingParser.parse(null) == null && PairingParser.parse("") == null, "other schemes / null / empty rejected");
        String[] multi = PairingParser.parse("polaclip://" + b64("{\"hub\":\"http://a.example:1, https://b.example/\",\"token\":\"t\"}"));
        check(multi != null && multi[0].equals("http://a.example:1,https://b.example"), "comma-separated hubs are normalized");
        check(PairingParser.cleanToken("has space") == null && PairingParser.cleanToken("ok-token_1") != null, "token with whitespace rejected");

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

        System.out.println(fail == 0 ? "ALL PASS" : fail + " FAILED");
        System.exit(fail == 0 ? 0 : 1);
    }
}
