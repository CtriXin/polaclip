import io.github.ctrixin.polaclip.ClipItem;
import io.github.ctrixin.polaclip.EchoGuard;
import io.github.ctrixin.polaclip.V3Crypto;
import io.github.ctrixin.polaclip.V3Pairing;
import io.github.ctrixin.polaclip.PinboardStore;
import io.github.ctrixin.polaclip.SecretBox;
import io.github.ctrixin.polaclip.SecretDetector;
import java.io.File;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.util.Arrays;
import java.util.Collections;
import javax.crypto.KeyGenerator;
import javax.crypto.SecretKey;

/** Group A / C hardening: confirmation text, echo-only dedup, tombstones, fixed masking, sealed storage. */
public class SecurityHardeningTest {
    static int fail = 0, n = 0;
    static void check(boolean ok, String name) {
        n++;
        System.out.println((ok ? "PASS  " : "FAIL  ") + name);
        if (!ok) fail++;
    }
    static ClipItem text(String t, String hash, long id) {
        return new ClipItem("text", t, "mac", "m1", "macos", hash, 1000, id, 0);
    }

    public static void main(String[] a) throws Exception {
        // ---- A1 / §8.2 confirmation wording
        V3Crypto.PairUri u = new V3Crypto.PairUri();
        u.via = "relay"; u.relay = "https://relay.example.com/polaclip"; u.room = "00112233445566778899aabbccddeeff";
        u.sid = new byte[16]; u.inviteToken = new byte[32]; u.exp = 1000 + 90; u.name = "Owner Mac";
        String m = V3Pairing.confirmMessage(u, true, 1000);
        check(m.contains("https://relay.example.com/polaclip") && m.contains("Owner Mac") && m.contains("由链接提供，未验证"),
                "confirm shows the full relay address and the unverified host name");
        check(m.contains("将替换当前配对") && m.contains("90 秒") && m.contains("6 位校验码"), "confirm: replaces group, remaining time, SAS step");
        check(!m.contains("明文 HTTP"), "https relay: no plaintext warning");
        V3Crypto.PairUri lan = new V3Crypto.PairUri();
        lan.via = "lan"; lan.hub = "http://192.168.1.20:8765"; lan.sid = new byte[16]; lan.inviteToken = new byte[32]; lan.exp = 900; lan.name = "";
        String m2 = V3Pairing.confirmMessage(lan, false, 1000);
        check(m2.contains("明文 HTTP") && m2.contains("已过期") && !m2.contains("将替换当前配对"), "http hub warns, expired invite flagged, first pairing no replace warning");
        check(V3Pairing.confirmLanMessage("Mac", "http://192.168.1.20:8765", false).contains("http://192.168.1.20:8765"), "LAN host confirm shows the full address");

        // ---- A6 fixed masking
        String s1 = "sk-abcdEFGH1234567890abcd", s2 = "password: hunter2!x";
        check(SecretDetector.displayText(s1).equals(SecretDetector.FULL_MASK)
                && SecretDetector.displayText(s2).equals(SecretDetector.FULL_MASK), "secrets display as the fixed mask");
        check(SecretDetector.FULL_MASK.equals("CONFIDENTIAL · ••••••••"), "mask text is CONFIDENTIAL · ••••••••");
        boolean leaks = false;
        for (char c : s1.toCharArray()) if (Character.isLetterOrDigit(c) && SecretDetector.DOTS.indexOf(c) >= 0) leaks = true;
        check(!leaks && SecretDetector.DOTS.length() == 8, "dot run is constant (no prefix / suffix / length)");
        check(SecretDetector.displayText("hello").equals("hello"), "non-secret text unchanged");

        // ---- A10 echo-only dedup
        EchoGuard g = new EchoGuard();
        long t = 1_000_000;
        check(g.shouldPush("A", t, false), "push A");
        check(g.shouldPush("B", t + 1000, false), "push B");
        check(g.shouldPush("A", t + 2000, false), "A -> B -> A within 15 s: A is sent again");
        check(!g.shouldPush("A", t + 3000, false), "watcher re-reading unchanged A is suppressed");
        check(g.shouldPush("A", t + 3000 + EchoGuard.REPEAT_MS + 1, false), "same content after the repeat window is sent");
        g.wroteClipboard("R");
        check(!g.shouldPush("R", t + 60_000, false), "our own clipboard write is an echo (no time limit)");
        check(g.shouldPush("X", t + 61_000, false) && g.shouldPush("R", t + 62_000, false), "after the clipboard moved on, R is real");
        check(g.shouldPush("R", t + 62_500, true), "force (explicit send) bypasses the repeat guard");
        check(g.acceptInbound("H1", t) && g.acceptInbound("H2", t + 1) && g.acceptInbound("H1", t + 2), "inbound H1 -> H2 -> H1 accepted");
        check(!g.acceptInbound("H1", t + 3), "inbound immediate replay dropped");
        g.skip("PAIR", t);
        check(!g.shouldPush("PAIR", t + 1000, true) && g.isSkipped("PAIR", t + EchoGuard.SKIP_MS - 1), "pairing-code copy is never pushed (even forced)");
        check(!g.isSkipped("PAIR", t + EchoGuard.SKIP_MS + 1), "skip list expires");

        // ---- A9 tombstones
        PinboardStore st = new PinboardStore();
        st.mergeRemote(Arrays.asList(text("one", "h1", 1), text("two", "h2", 2), text("three", "h3", 3)));
        check(st.history().size() == 3, "pulled 3 clips");
        st.removeHistory(st.history().get(0));
        int before = st.history().size();
        st.mergeRemote(Arrays.asList(text("one", "h1", 1), text("two", "h2", 2), text("three", "h3", 3)));
        check(st.history().size() == before, "deleted clip does not resurrect on the next /api/history pull");
        st.clearHistory();
        st.mergeRemote(Arrays.asList(text("one", "h1", 1), text("two", "h2", 2), text("three", "h3", 3)));
        check(st.history().isEmpty(), "cleared history does not resurrect");
        st.mergeRemote(Collections.singletonList(text("brand new", "", 3)));
        check(st.history().isEmpty(), "id at/below the clear watermark (no hash) stays cleared");
        st.mergeRemote(Collections.singletonList(text("four", "h4", 4)));
        check(st.history().size() == 1, "a newer clip still arrives");
        long deletedAt = System.currentTimeMillis();
        check(!st.addRemoteLive(text("two", "h2", 2), deletedAt - 5000), "SSE replay of a deleted clip is refused");
        check(st.addRemoteLive(text("two", "h2", 9), deletedAt + 60_000), "a genuinely new copy (later hub time) comes back");
        st.forgetHubIds();
        boolean zero = true;
        for (ClipItem it : st.history()) if (it.clipId != 0) zero = false;
        check(zero, "hub instance change forgets every remembered clip id");

        // ---- C1 sealed storage (AES/GCM/NoPadding)
        KeyGenerator kg = KeyGenerator.getInstance("AES");
        kg.init(256);
        SecretKey key = kg.generateKey();
        SecretBox box = SecretBox.ofKey(key);
        byte[] plain = "{\"pins\":[\"hunter2\"]}".getBytes(StandardCharsets.UTF_8);
        byte[] sealed = box.seal(plain), sealed2 = box.seal(plain);
        check(SecretBox.isSealed(sealed) && !Arrays.equals(sealed, sealed2), "seal: magic header + fresh IV per write");
        check(Arrays.equals(box.open(sealed), plain), "open round-trips");
        sealed[sealed.length - 1] ^= 1;
        boolean tamper = false;
        try { box.open(sealed); } catch (Exception e) { tamper = true; }
        check(tamper, "a flipped byte fails authentication");
        boolean wrongKey = false;
        try { SecretBox.ofKey(kg.generateKey()).open(sealed2); } catch (Exception e) { wrongKey = true; }
        check(wrongKey, "a different key cannot open it");
        check(box.openFromBase64(box.sealToBase64("tok-123")).equals("tok-123"), "token base64 round trip");

        File dir = Files.createTempDirectory("polaclip-sealed").toFile();
        File f = new File(dir, "polaclip_board.json");
        PinboardStore legacy = new PinboardStore(f);           // old app version: plaintext
        ClipItem pw = text("wifi-password: hunter2!x", "hp", 7);
        legacy.pin(pw, PinboardStore.GROUP_SECRET, "office");
        legacy.save();
        check(new String(Files.readAllBytes(f.toPath()), StandardCharsets.UTF_8).contains("hunter2"), "legacy file is plaintext (precondition)");
        PinboardStore migrated = new PinboardStore(f, box);
        check(migrated.pinsIn(PinboardStore.GROUP_SECRET).size() == 1 && migrated.isDirty(), "legacy plaintext board loads and is marked for re-seal");
        migrated.save();
        byte[] onDisk = Files.readAllBytes(f.toPath());
        check(SecretBox.isSealed(onDisk) && !new String(onDisk, StandardCharsets.ISO_8859_1).contains("hunter2"), "board on disk is sealed, no plaintext secret");
        PinboardStore reopened = new PinboardStore(f, box);
        check(reopened.pinsIn(PinboardStore.GROUP_SECRET).size() == 1 && reopened.isFileSealed(), "sealed board reopens with the key");
        PinboardStore noKey = new PinboardStore(f);
        check(noKey.pinsIn(PinboardStore.GROUP_SECRET).isEmpty(), "sealed board is unreadable without the key");
        PinboardStore wrong = new PinboardStore(f, SecretBox.ofKey(kg.generateKey()));
        check(wrong.pinsIn(PinboardStore.GROUP_SECRET).isEmpty(), "wrong key: empty board, never garbage");
        reopened.removeHistory(reopened.history().isEmpty() ? pw : reopened.history().get(0));
        reopened.mergeRemote(Collections.singletonList(text("gone", "hg", 50)));
        reopened.removeHistory(text("gone", "hg", 50));
        reopened.save();
        PinboardStore again = new PinboardStore(f, box);
        again.mergeRemote(Collections.singletonList(text("gone", "hg", 50)));
        check(again.history().isEmpty() && again.tombstoneCount() >= 1, "tombstones survive a restart (sealed file)");

        System.out.println(fail == 0 ? "ALL PASS (" + n + ")" : fail + " FAILED of " + n);
        System.exit(fail == 0 ? 0 : 1);
    }
}
