import io.github.ctrixin.polaclip.ClipItem;
import io.github.ctrixin.polaclip.PinboardStore;
import io.github.ctrixin.polaclip.SecretBox;
import io.github.ctrixin.polaclip.V3Sync;
import io.github.ctrixin.polaclip.VaultExport;
import java.io.File;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.util.Arrays;
import javax.crypto.KeyGenerator;
import javax.crypto.SecretKey;

/**
 * Pinboard vault v2: split history.pcv / pinboard2.pcv files, locked-vault protection, legacy fav/sec ->
 * common/secret migration, .bak rolling backups, removeGroup relocation, .pcvault round-trip, secret remark
 * guard, retention policies and the split 发送/接收 route label.
 */
public class VaultV2Test {
    static int pass = 0, fail = 0;
    static void check(boolean ok, String name) {
        if (ok) pass++; else fail++;
        System.out.println((ok ? "PASS  " : "FAIL  ") + name);
    }

    static ClipItem text(String t, String dev, long time) {
        return new ClipItem("text", t, dev, dev + "-id", "mac", "h-" + t, time, 0, 0);
    }

    static SecretKey key() throws Exception {
        KeyGenerator kg = KeyGenerator.getInstance("AES");
        kg.init(256);
        return kg.generateKey();
    }

    static File[] dir3(File d) {
        return new File[]{new File(d, "history.pcv"), new File(d, "pinboard2.pcv"), new File(d, "polaclip_board.json")};
    }

    public static void main(String[] a) throws Exception {
        // ============ split files: history churn never rewrites the secrets vault
        File d1 = Files.createTempDirectory("v2split").toFile();
        File[] f1 = dir3(d1);
        PinboardStore s = new PinboardStore(f1[0], f1[1], f1[2], null);
        s.pin(text("wifi-note", "Mac", 100), PinboardStore.GROUP_FAV, "wifi");
        s.addHistory(text("h1", "Mac", 1));
        check(s.save() && f1[1].isFile() && f1[0].isFile() && !f1[2].exists(), "split mode writes pinboard2.pcv + history.pcv");
        byte[] vaultBytes = Files.readAllBytes(f1[1].toPath());
        s.addHistory(text("h2", "Mac", 2));
        check(s.save(), "history-only save succeeds");
        check(Arrays.equals(vaultBytes, Files.readAllBytes(f1[1].toPath())), "history writes NEVER rewrite the secrets vault");

        // ============ legacy combined file -> migrated into split files, legacy untouched; fav/sec -> common/secret
        File d2 = Files.createTempDirectory("v2mig").toFile();
        File[] f2 = dir3(d2);
        String legacy = "{\"v\":1,\"history\":[{\"kind\":\"text\",\"text\":\"old\",\"device\":\"Mac\",\"platform\":\"macos\",\"hash\":\"h-old\",\"time\":1}],"
                + "\"groups\":[{\"id\":\"fav\",\"name\":\"常用\",\"color\":1},{\"id\":\"sec\",\"name\":\"密钥\",\"color\":2},"
                + "{\"id\":\"work\",\"name\":\"工作\",\"color\":3}],"
                + "\"pins\":[{\"id\":\"p1\",\"group\":\"sec\",\"title\":\"wifi\",\"at\":1,"
                + "\"item\":{\"kind\":\"text\",\"text\":\"password: hunter2!xyz\",\"device\":\"Mac\",\"platform\":\"macos\",\"hash\":\"h-sec\",\"time\":1}},"
                + "{\"id\":\"p2\",\"group\":\"fav\",\"title\":\"note\",\"at\":2,"
                + "\"item\":{\"kind\":\"text\",\"text\":\"shopping list\",\"device\":\"Mac\",\"platform\":\"macos\",\"hash\":\"h-fav\",\"time\":2}}],\"seq\":9}";
        Files.write(f2[2].toPath(), legacy.getBytes(StandardCharsets.UTF_8));
        byte[] legacyBefore = Files.readAllBytes(f2[2].toPath());
        PinboardStore mig = new PinboardStore(f2[0], f2[1], f2[2], null);
        check(mig.group("common") != null && mig.group("secret") != null
                && mig.group("fav") == null && mig.group("sec") == null, "legacy fav/sec ids migrate to common/secret");
        check(mig.pinsIn("secret").size() == 1 && mig.pinsIn("secret").get(0).title.equals("wifi"), "legacy 密钥 pin lands in secret");
        check(mig.pinsIn("common").size() == 1 && mig.pinsIn("common").get(0).title.equals("note"), "legacy fav pin lands in common");
        check(mig.group("work") != null && mig.group("work").name.equals("工作"), "custom group survives migration");
        check(mig.history().size() == 1 && mig.history().get(0).text.equals("old"), "legacy history loads");
        check(Arrays.equals(legacyBefore, Files.readAllBytes(f2[2].toPath())), "legacy combined file left untouched");
        check(mig.save() && f2[1].isFile() && f2[0].isFile(), "migration persists the two split files");
        // orphan pin (unknown group) relocates to common on load
        File d2b = Files.createTempDirectory("v2orphan").toFile();
        File[] f2b = dir3(d2b);
        Files.write(f2b[1].toPath(), ("{\"v\":2,\"pins\":[{\"id\":\"p9\",\"gid\":\"nope\",\"title\":\"x\",\"at\":1,"
                + "\"item\":{\"kind\":\"text\",\"text\":\"o\",\"device\":\"M\",\"platform\":\"m\",\"hash\":\"ho\",\"time\":1}}]}")
                .getBytes(StandardCharsets.UTF_8));
        PinboardStore orph = new PinboardStore(f2b[0], f2b[1], f2b[2], null);
        check(orph.pinsIn("common").size() == 1, "pin in a removed group falls back to 常用 on load");

        // ============ locked vault: NEVER overwritten on save, recovery paths
        File d3 = Files.createTempDirectory("v2lock").toFile();
        File[] f3 = dir3(d3);
        SecretKey k1 = key(), k2 = key();
        PinboardStore w = new PinboardStore(f3[0], f3[1], f3[2], SecretBox.ofKey(k1));
        w.pin(text("topsecret-value", "Mac", 1), PinboardStore.GROUP_SECRET, "safe title");
        check(w.save() && f3[1].isFile(), "sealed vault written");
        byte[] sealedVault = Files.readAllBytes(f3[1].toPath());
        check(SecretBox.isSealed(sealedVault), "vault on disk is AES-GCM sealed");
        PinboardStore locked = new PinboardStore(f3[0], f3[1], f3[2], SecretBox.ofKey(k2));
        check(locked.isLocked() && !locked.getLockReason().isEmpty(), "wrong key -> read-only lock with a reason");
        locked.addHistory(text("new clip while locked", "Mac", 9));
        check(!locked.save(), "locked store refuses save()");
        check(Arrays.equals(sealedVault, Files.readAllBytes(f3[1].toPath())), "locked vault bytes NEVER overwritten");
        check(!f3[0].isFile(), "no history file written while locked either");
        check(locked.resetLocked() && !locked.isLocked(), "resetLocked renames unreadable file aside and unlocks");
        check(!f3[1].isFile() && d3.list((dd, n) -> n.startsWith("pinboard2.pcv.corrupt.")).length == 1,
                "unreadable file renamed to .corrupt.*, not deleted");
        check(locked.save() && f3[1].isFile(), "post-reset save writes a fresh vault");
        // sealed file + no key at all -> locked, never parsed as JSON
        File d3b = Files.createTempDirectory("v2nokey").toFile();
        File[] f3b = dir3(d3b);
        Files.write(f3b[1].toPath(), sealedVault);
        PinboardStore noKey = new PinboardStore(f3b[0], f3b[1], f3b[2], null);
        check(noKey.isLocked(), "sealed vault without a key locks instead of parsing as JSON");

        // ============ .bak rolling backups + restoreFromBackup
        File d4 = Files.createTempDirectory("v2bak").toFile();
        File[] f4 = dir3(d4);
        PinboardStore b = new PinboardStore(f4[0], f4[1], f4[2], null);
        b.pin(text("a", "Mac", 1), "common", "");
        check(b.save(), "first vault save");
        b.pin(text("b", "Mac", 2), "common", "");
        check(b.save(), "second vault save");
        check(new File(f4[1].getPath() + ".bak1").isFile(), ".bak1 rolling backup created before overwrite");
        Files.write(f4[1].toPath(), "{corrupt".getBytes(StandardCharsets.UTF_8));
        PinboardStore bl = new PinboardStore(f4[0], f4[1], f4[2], null);
        check(bl.isLocked(), "corrupt vault file locks the store");
        check(bl.restoreFromBackup() && !bl.isLocked(), "restoreFromBackup recovers from .bak1");
        check(bl.pinCount() == 1, "restored vault holds the pre-corruption pins");
        // retry() after an external fix also unlocks
        Files.write(f4[1].toPath(), "{corrupt".getBytes(StandardCharsets.UTF_8));
        PinboardStore bl2 = new PinboardStore(f4[0], f4[1], f4[2], null);
        check(bl2.isLocked() && !bl2.retry(), "retry() keeps the lock while the file is still bad");
        Files.copy(new File(f4[1].getPath() + ".bak1").toPath(), f4[1].toPath(),
                java.nio.file.StandardCopyOption.REPLACE_EXISTING);
        check(bl2.retry() && !bl2.isLocked(), "retry() unlocks once the file is readable again");

        // ============ removeGroup relocates pins to common
        PinboardStore g = new PinboardStore();
        PinboardStore.Group wg = g.addGroup("工作", 0);
        PinboardStore.Pin wp = g.pin(text("note", "Mac", 1), wg.id, "n");
        check(g.removeGroup(wg.id) && g.pinsIn(wg.id).isEmpty() && g.group(wg.id) == null, "removeGroup drops the group");
        check(g.pinsIn("common").contains(wp) && wp.groupId.equals("common"), "removed group's pins relocate to 常用");
        check(wp.rev == 2, "relocation bumps the pin rev");

        // ============ secret remark guard (备注名 can never contain the secret value)
        ClipItem secretIt = text("password: hunter2!xyz", "Mac", 1);
        check(!PinboardStore.remarkSafe("password: hunter2!xyz", secretIt), "remark equal to the secret rejected");
        check(!PinboardStore.remarkSafe("prod password: hunter2!xyz db", secretIt), "remark containing the secret rejected");
        check(PinboardStore.remarkSafe("公司 Wi-Fi", secretIt), "unrelated remark accepted");
        check(!PinboardStore.suggestRemark(secretIt).contains("hunter2"), "suggested remark never derives from the secret");
        check(g.pin(secretIt, "secret", "password: hunter2!xyz") == null, "pin() refuses an unsafe 备注名");
        check(g.pin(secretIt, "secret", "公司 Wi-Fi") != null, "pin() accepts a safe 备注名");
        PinboardStore.Pin normalToSecret = g.pin(text("ordinary text", "Mac", 5), "secret", "ordinary text");
        check(normalToSecret == null, "非密钥内容入密钥分组：备注名同样不得包含原文");

        // ============ .pcvault round-trip
        byte[] blob = g.exportVault("hunter2pw".toCharArray());
        check(VaultExport.isVault(blob), ".pcvault magic header");
        String json = VaultExport.open(blob, "hunter2pw".toCharArray());
        check(json.contains("\"gid\"") && json.contains("\"rev\"") && json.contains("\"ord\"")
                && json.contains("\"secret\"") && json.contains("\"by\""), ".pcvault carries v2 vault fields");
        boolean wrongPw = false;
        try { VaultExport.open(blob, "wrong-pw".toCharArray()); } catch (Exception e) { wrongPw = true; }
        check(wrongPw, "wrong password fails the GCM tag");
        PinboardStore imp = new PinboardStore();
        check(imp.importVault(blob, "hunter2pw".toCharArray()) && imp.pinCount() == g.pinCount(), "import replaces the vault");
        check(!imp.importVault(blob, "badpw".toCharArray()) && imp.pinCount() == g.pinCount(), "bad password leaves the vault intact");
        // soft-deleted pin tombstone (del:true) is not imported
        byte[] dv = VaultExport.seal("{\"v\":2,\"pins\":[{\"id\":\"p9\",\"gid\":\"common\",\"del\":true,"
                + "\"item\":{\"kind\":\"text\",\"text\":\"gone\",\"device\":\"M\",\"platform\":\"m\",\"hash\":\"hg\",\"time\":1}}]}",
                "legacy-test-pw".toCharArray());
        PinboardStore di = new PinboardStore();
        check(di.importVault(dv, "legacy-test-pw".toCharArray()) && di.pinCount() == 0, "del:true pin tombstone skipped on import");

        // ============ eraseVault purges vault + backups
        File d7 = Files.createTempDirectory("v2wipe").toFile();
        File[] f7 = dir3(d7);
        PinboardStore e = new PinboardStore(f7[0], f7[1], f7[2], null);
        check(e.pin(text("hunter2-secret-value", "Mac", 1), "secret", "公司 Wi-Fi") != null, "vault pin before erase");
        e.save();
        e.addHistory(text("keep me", "Mac", 2));
        e.save();
        check(e.eraseVault() && e.pinCount() == 0 && e.groups().size() == 2, "eraseVault clears pins + custom groups");
        check(e.history().size() == 1, "eraseVault keeps recent history");
        check(!new File(f7[1].getPath() + ".bak1").exists(), "eraseVault purges .bak copies of the secrets");

        // ============ retention policies
        PinboardStore r1 = new PinboardStore();
        r1.addHistory(text("h", "Mac", 1));
        r1.pin(text("p", "Mac", 1), "common", "");
        check(r1.applyRetention(PinboardStore.RETENTION_CLEAR_ON_LAUNCH, "1.0")
                && r1.history().isEmpty() && r1.pinCount() == 1, "clear-on-launch wipes history, keeps pins");
        check(r1.storedAppVersion().equals("1.0"), "app version recorded");
        PinboardStore r2 = new PinboardStore();
        check(!r2.applyRetention(PinboardStore.RETENTION_CLEAR_ON_UPGRADE, "1.0"), "first run records version, never wipes");
        check(!r2.applyRetention(PinboardStore.RETENTION_CLEAR_ON_UPGRADE, "1.0"), "same version does not wipe");
        // persisted version drives the upgrade wipe
        File d5 = Files.createTempDirectory("v2ret").toFile();
        File[] f5 = dir3(d5);
        PinboardStore p5 = new PinboardStore(f5[0], f5[1], f5[2], null);
        p5.addHistory(text("h", "Mac", 1));
        p5.pin(text("p", "Mac", 1), "common", "");
        p5.applyRetention(PinboardStore.RETENTION_KEEP, "1.0");
        p5.save();
        PinboardStore p5r = new PinboardStore(f5[0], f5[1], f5[2], null);
        check(p5r.storedAppVersion().equals("1.0"), "version persists in the history file");
        check(p5r.applyRetention(PinboardStore.RETENTION_CLEAR_ON_UPGRADE, "2.0"), "version change triggers the 高敏 wipe");
        check(p5r.history().isEmpty() && p5r.pinCount() == 0 && p5r.groups().size() == 2,
                "upgrade wipe clears history + pins + custom groups");

        // ============ split 发送/接收 route label
        String[] l0 = V3Sync.routeLines(0, true);
        check(l0[0].equals("发送：☁️ E2EE 加密中继"), "route: 0 LAN peers -> relay send line");
        check(l0[1].equals("接收：☁️ 加密中继（手机不开放监听端口，全程端到端加密）"), "route: receive line is always the E2EE relay");
        String[] l2 = V3Sync.routeLines(2, true);
        check(l2[0].equals("发送：⚡ 局域网直连（2 台可达）· 其余经 ☁️ 加密中继"), "route: N LAN peers send line");
        check(V3Sync.routeLines(0, false)[0].equals("发送：等待中继连接…"), "route: offline send line");
        check(V3Sync.routeLines(1, true)[0].equals("发送：⚡ 局域网直连（1 台可达）· 其余经 ☁️ 加密中继"), "route: 1 LAN peer");

        System.out.println(pass + " passed, " + fail + " failed");
        System.out.println(fail == 0 ? "ALL PASS" : fail + " FAILED");
        System.exit(fail == 0 ? 0 : 1);
    }
}
