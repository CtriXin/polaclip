import io.github.ctrixin.polaclip.MiniJson;
import io.github.ctrixin.polaclip.PairingParser;
import io.github.ctrixin.polaclip.RelayCrypto;
import io.github.ctrixin.polaclip.SecretDetector;
import java.nio.charset.StandardCharsets;
import java.util.Arrays;
import java.util.Base64;
import java.util.Collections;
import java.util.List;
import java.util.Map;

/**
 * Pure-JVM tests for E2EE relay pairing, RFC 5116 AES-256-GCM envelope compatibility with macOS/Windows,
 * LAN fast-path routing, confirmation copy, and tightened SecretDetector false-positive checks.
 */
public class RelayCryptoTest {
    static int fail = 0, n = 0;

    static void check(boolean ok, String name) {
        n++;
        System.out.println((ok ? "PASS  " : "FAIL  ") + name);
        if (!ok) fail++;
    }

    public static void main(String[] args) throws Exception {
        // ---- 1. Room generation & polaclip://e2ee?... round-trip
        RelayCrypto.RoomConfig room = RelayCrypto.generateRoom();
        check(room.isValid(), "generated room is valid");
        check(room.relay.equals(RelayCrypto.DEFAULT_PUBLIC_RELAY), "default relay is Sydney polaclip.evilsngx.ccwu.cc");
        check(room.roomId.length() == 32 && RelayCrypto.isValidRoomId(room.roomId), "room_id is 32 lowercase hex");
        check(room.roomAuth.length() == 43 && room.e2eeKey.length() == 43, "auth and key are 32B base64url (43 chars)");
        check(room.roomBaseUrl().equals(RelayCrypto.DEFAULT_PUBLIC_RELAY + "/r/" + room.roomId), "roomBaseUrl format");

        String uri = room.pairingUri();
        check(uri.startsWith("polaclip://e2ee?relay=https%3A%2F%2Fpolaclip.evilsngx.ccwu.cc&room="), "pairingUri format matches macOS");
        check(PairingParser.isE2eeInvite(uri), "PairingParser.isE2eeInvite recognizes generated URI");
        check(PairingParser.parse(uri) == null, "PairingParser.parse returns null for E2EE URI (never half-configures classic hub)");

        RelayCrypto.RoomConfig parsed = PairingParser.parseE2ee("  \"" + uri + "\"  ");
        check(room.equals(parsed), "parseE2ee round-trips quoted URI cleanly");

        // Malformed E2EE invites rejected
        check(PairingParser.parseE2ee("polaclip://e2ee?relay=https://r.example&room=short&auth=" + room.roomAuth + "&key=" + room.e2eeKey) == null,
                "short room_id rejected");
        check(PairingParser.parseE2ee("polaclip://e2ee?relay=javascript:alert(1)&room=" + room.roomId + "&auth=" + room.roomAuth + "&key=" + room.e2eeKey) == null,
                "non-http relay rejected");
        check(PairingParser.parseE2ee("polaclip://e2ee?relay=https://r.example&room=" + room.roomId + "&auth=AAAA&key=" + room.e2eeKey) == null,
                "short auth rejected");
        check(PairingParser.parseE2ee("polaclip://e2ee?relay=https://r.example&room=" + room.roomId + "&auth=" + room.roomAuth + "&key=BBBB") == null,
                "short e2ee key rejected");

        // Confirmation dialog text
        String msg = PairingParser.confirmE2eeMessage(room, "http://192.168.1.20:8765", true);
        check(msg.contains(RelayCrypto.DEFAULT_PUBLIC_RELAY) && msg.contains(room.roomPrefix())
                && msg.contains("不存储、不解密、不拦截") && msg.contains("将替换现有配对"),
                "E2EE confirmation shows relay, room prefix, disclaimer, replacement notice");

        // ---- 2. AES-256-GCM seal / open round-trip + tamper + wrong key
        byte[] sample = "你好 PolaClip · Sydney E2EE 🚀".getBytes(StandardCharsets.UTF_8);
        RelayCrypto.Sealed s1 = RelayCrypto.seal(sample, room.e2eeKey);
        RelayCrypto.Sealed s2 = RelayCrypto.seal(sample, room.e2eeKey);
        check(!s1.nonce.equals(s2.nonce) && !s1.ciphertext.equals(s2.ciphertext), "fresh random 12B nonce per seal");
        check(Base64.getDecoder().decode(s1.nonce).length == 12, "nonce is 12 bytes");
        check(Arrays.equals(RelayCrypto.open(s1.nonce, s1.ciphertext, room.e2eeKey), sample), "AES-256-GCM open round-trips UTF-8");

        // Tamper ciphertext byte
        byte[] ctBytes = Base64.getDecoder().decode(s1.ciphertext);
        ctBytes[ctBytes.length - 1] ^= 0x01;
        String badCt = Base64.getEncoder().encodeToString(ctBytes);
        boolean ctTamperFailed = false;
        try { RelayCrypto.open(s1.nonce, badCt, room.e2eeKey); } catch (Exception e) { ctTamperFailed = true; }
        check(ctTamperFailed, "tampered ciphertext tag fails authentication");

        // Tamper nonce byte
        byte[] nBytes = Base64.getDecoder().decode(s1.nonce);
        nBytes[0] ^= 0x04;
        String badNonce = Base64.getEncoder().encodeToString(nBytes);
        boolean nonceTamperFailed = false;
        try { RelayCrypto.open(badNonce, s1.ciphertext, room.e2eeKey); } catch (Exception e) { nonceTamperFailed = true; }
        check(nonceTamperFailed, "tampered nonce fails authentication");

        // Wrong key
        RelayCrypto.RoomConfig otherRoom = RelayCrypto.generateRoom();
        boolean wrongKeyFailed = false;
        try { RelayCrypto.open(s1.nonce, s1.ciphertext, otherRoom.e2eeKey); } catch (Exception e) { wrongKeyFailed = true; }
        check(wrongKeyFailed, "wrong E2EE key fails authentication");

        // ---- 3. Full envelope wire format (text, image, otp)
        RelayCrypto.EnvelopeResult textEnv = RelayCrypto.makeEnvelope(
                RelayCrypto.InnerPayload.text("hello from Fold 8"),
                room.roomId, room.e2eeKey, "sm-f971b", "dev-1", "mac-id", "MacBook");
        Map<String, Object> envMap = MiniJson.asObject(MiniJson.tryParse(new String(textEnv.jsonBytes, StandardCharsets.UTF_8)));
        check("e2ee".equals(MiniJson.str(envMap, "kind", ""))
                && "aes-256-gcm".equals(MiniJson.str(envMap, "alg", ""))
                && "text".equals(MiniJson.str(envMap, "meta_kind", ""))
                && "android".equals(MiniJson.str(envMap, "platform", ""))
                && "mac-id".equals(MiniJson.str(envMap, "target_device_id", ""))
                && !envMap.containsKey("text"),
                "text envelope wire fields match protocol v2.1 and leak no plaintext");
        RelayCrypto.InnerPayload decText = RelayCrypto.decryptInner(
                MiniJson.str(envMap, "nonce", ""), MiniJson.str(envMap, "ciphertext", ""), room.e2eeKey);
        check("text".equals(decText.kind) && "hello from Fold 8".equals(decText.text), "decrypted text inner matches");

        byte[] fakePng = new byte[]{(byte) 0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 1, 2, 3, 4};
        RelayCrypto.EnvelopeResult imgEnv = RelayCrypto.makeEnvelope(
                RelayCrypto.InnerPayload.image(fakePng, "image/png"),
                room.roomId, room.e2eeKey, "sm-f971b", "dev-1", null, null);
        Map<String, Object> imgMap = MiniJson.asObject(MiniJson.tryParse(new String(imgEnv.jsonBytes, StandardCharsets.UTF_8)));
        RelayCrypto.InnerPayload decImg = RelayCrypto.decryptInner(
                MiniJson.str(imgMap, "nonce", ""), MiniJson.str(imgMap, "ciphertext", ""), room.e2eeKey);
        check("image".equals(decImg.kind) && "image/png".equals(decImg.mime) && Arrays.equals(fakePng, decImg.contentBytes()),
                "image envelope round-trips binary bytes");

        RelayCrypto.EnvelopeResult otpEnv = RelayCrypto.makeEnvelope(
                RelayCrypto.InnerPayload.otp("482910", 60),
                room.roomId, room.e2eeKey, "sm-f971b", "dev-1", null, null);
        Map<String, Object> otpMap = MiniJson.asObject(MiniJson.tryParse(new String(otpEnv.jsonBytes, StandardCharsets.UTF_8)));
        String naiveOtpHash = RelayCrypto.contentHash(room.roomId, "482910".getBytes(StandardCharsets.UTF_8));
        check(MiniJson.bool(otpMap, "ephemeral", false)
                && "otp".equals(MiniJson.str(otpMap, "meta_kind", ""))
                && !naiveOtpHash.equals(MiniJson.str(otpMap, "hash", "")),
                "OTP envelope is ephemeral and binds hash to random nonce+ciphertext");

        // ---- 4. LAN fast-path routing
        check(RelayCrypto.isDirectLanOrTailscale("http://192.168.1.20:8765"), "RFC1918 192.168 allowed for LAN fast path");
        check(RelayCrypto.isDirectLanOrTailscale("http://100.79.136.65:8765"), "Tailscale 100.64/10 allowed");
        check(RelayCrypto.isDirectLanOrTailscale("http://10.0.0.5:8765"), "RFC1918 10/8 allowed");
        check(!RelayCrypto.isDirectLanOrTailscale("https://polaclip.evilsngx.ccwu.cc"), "public relay rejected as LAN url");
        check(!RelayCrypto.isDirectLanOrTailscale("http://8.8.8.8:8765"), "public IP rejected as LAN url");

        List<RelayCrypto.PeerLan> allLanPeers = Arrays.asList(
                new RelayCrypto.PeerLan("m1", "Mac", "http://192.168.1.10:8765/"),
                new RelayCrypto.PeerLan("w1", "Win", "http://100.79.136.65:8765"));
        List<String> bcast = RelayCrypto.planLanUrls(null, null, allLanPeers, "");
        check(bcast.size() == 2 && bcast.get(0).equals("http://192.168.1.10:8765"), "broadcast uses LAN when all peers advertise usable lan_url");

        List<RelayCrypto.PeerLan> mixedPeers = Arrays.asList(
                new RelayCrypto.PeerLan("m1", "Mac", "http://192.168.1.10:8765"),
                new RelayCrypto.PeerLan("m2", "RemoteMac", ""));
        check(RelayCrypto.planLanUrls(null, null, mixedPeers, "").isEmpty(), "broadcast falls back to relay if any peer lacks lan_url");
        List<String> targeted = RelayCrypto.planLanUrls("m1", "Mac", mixedPeers, "");
        check(targeted.size() == 1 && targeted.get(0).equals("http://192.168.1.10:8765"), "targeted send still uses LAN for that peer");

        // ---- 5. SecretDetector: no false positive on fold8-keystore-check, still blocks real secrets
        check(!SecretDetector.looksSecret("fold8-keystore-check"), "fold8-keystore-check is NOT falsely flagged as a secret");
        check(!SecretDetector.looksSecret("polaclip-android-v2-release"), "kebab-case identifier is NOT a secret");
        check(!SecretDetector.looksSecret("f47ac10b-58cc-4372-a567-0e02b2c3d479"), "UUID is NOT a secret");
        check(SecretDetector.looksSecret("sk-abcdEFGH1234567890abcd"), "OpenAI sk- key still caught");
        check(SecretDetector.looksSecret("ghp_aBcDeFgHiJkLmNoPqRsTuVwXyZ0123456789"), "GitHub ghp_ token still caught");
        check(SecretDetector.looksSecret("password=mySuperSecret123"), "keyed password still caught");
        check(SecretDetector.looksSecret("-----BEGIN RSA PRIVATE KEY-----\nMIIEowIBAAKCAQEA"), "PEM private key still caught");
        check(SecretDetector.looksSecret("K9mP2xQ7vL4nR8wB3tY6zJ1c"), "high-entropy 24-char mixed token still caught");

        System.out.println(fail == 0 ? "ALL PASS (" + n + ")" : fail + " FAILED of " + n);
        System.exit(fail == 0 ? 0 : 1);
    }
}
