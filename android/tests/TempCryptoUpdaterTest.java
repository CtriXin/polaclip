import io.github.ctrixin.polaclip.AppUpdaterCore;
import io.github.ctrixin.polaclip.TempCrypto;
import io.github.ctrixin.polaclip.V3Crypto;
import java.io.ByteArrayInputStream;
import java.nio.charset.StandardCharsets;
import java.util.Arrays;
import java.nio.file.Files;
import java.nio.file.Paths;

public final class TempCryptoUpdaterTest {
    private static void check(boolean ok, String message) { if (!ok) throw new AssertionError(message); }

    public static void main(String[] args) throws Exception {
        byte[] room = V3Crypto.random(32), shared = V3Crypto.random(32);
        TempCrypto.Sealed grant = TempCrypto.sealRoomKey(room, shared, "0123456789abcdef0123456789abcdef", "member-1");
        check(Arrays.equals(room, TempCrypto.openRoomKey(grant.nonce, grant.sealed, shared, "0123456789abcdef0123456789abcdef", "member-1")), "room key round trip");
        boolean rejected = false;
        try { TempCrypto.openRoomKey(grant.nonce, grant.sealed, shared, "0123456789abcdef0123456789abcdef", "member-2"); } catch (Exception expected) { rejected = true; }
        check(rejected, "room AAD must bind target");
        byte[] plain = V3Crypto.utf8("{\"kind\":\"text\",\"text\":\"hello\"}");
        TempCrypto.Sealed clip = TempCrypto.sealClip(plain, room, "0123456789abcdef0123456789abcdef", "member-1", "text");
        check(Arrays.equals(plain, TempCrypto.openClip(clip.nonce, clip.sealed, room, "0123456789abcdef0123456789abcdef", "member-1", "text")), "clip round trip");
        String link = TempCrypto.buildInviteLink("https://relay.example.com/", "0123456789abcdef0123456789abcdef", room);
        TempCrypto.Invite invite = TempCrypto.parseInviteLink(link);
        check(invite != null && Arrays.equals(room, invite.roomKey), "invite round trip");
        check(TempCrypto.parseInviteLink("polaclip://temp?r=https%3A%2F%2Frelay.example.com&s=bad&k=x") == null, "invalid invite rejected");
        check("ABC123".equals(TempCrypto.normalizeCode(" ab-c_123 ")) && "ABC-123".equals(TempCrypto.formatCode("abc123")), "room code formatting");

        String manifest = "{\"schema\":1,\"macos\":{\"latestBuild\":30},\"android\":{\"latestVersion\":\"1.0.0\",\"latestBuild\":9,\"url\":\"https://example.com/a.apk\",\"sha256\":\"0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef\",\"sizeBytes\":123,\"minSdk\":26,\"notes\":\"临时互联\"},\"releases\":[]}";
        AppUpdaterCore.Artifact a = AppUpdaterCore.parseAndroid(manifest);
        check(a != null && a.latestBuild == 9 && a.minSdk == 26 && "临时互联".equals(a.notes), "android manifest extraction");
        check(AppUpdaterCore.isNewer("1.0.0", 9, "1.0.0", 8), "build comparison");
        check(!AppUpdaterCore.isNewer("0.9.9", 99, "1.0.0", 8), "version comparison");
        byte[] sample = "sha sample".getBytes(StandardCharsets.UTF_8);
        String digest = AppUpdaterCore.sha256Hex(sample);
        check(digest.equals(AppUpdaterCore.sha256Hex(new ByteArrayInputStream(sample))), "sha helper");
        check(AppUpdaterCore.validSha256(digest) && !AppUpdaterCore.validSha256("bad"), "sha validation");
        String paths = new String(Files.readAllBytes(Paths.get("res/xml/file_paths.xml")), StandardCharsets.UTF_8);
        check(paths.contains("name=\"img_cache\" path=\"img_cache/\""), "img cache FileProvider path");
        check(paths.contains("name=\"apk_updates\" path=\"apk_updates/\""), "apk update FileProvider path");
        System.out.println("TempCryptoUpdaterTest PASS");
    }
}
