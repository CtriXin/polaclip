import io.github.ctrixin.polaclip.ClipFormat;
import io.github.ctrixin.polaclip.ClipItem;
import io.github.ctrixin.polaclip.MiniJson;
import io.github.ctrixin.polaclip.PinboardStore;
import java.io.File;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.List;
import java.util.TimeZone;

public class PinboardStoreTest {
    static int pass = 0, fail = 0;
    static void check(boolean ok, String name) {
        if (ok) pass++; else fail++;
        System.out.println((ok ? "PASS  " : "FAIL  ") + name);
    }

    static ClipItem text(String t, String dev, long time) {
        return new ClipItem("text", t, dev, dev + "-id", "mac", "h-" + t, time, 0, 0);
    }

    public static void main(String[] a) throws Exception {
        File dir = Files.createTempDirectory("pbtest").toFile();
        File f = new File(dir, "board.json");

        // ---- history basics
        PinboardStore s = new PinboardStore(f);
        check(s.history().isEmpty() && s.groups().size() == 2, "fresh store: empty history, built-in 常用 + 密钥");
        check(s.group(PinboardStore.GROUP_FAV).name.equals("常用") && s.group(PinboardStore.GROUP_SECRET).name.equals("密钥"), "built-in group names");
        check(s.addHistory(text("hello", "Mac", 1000)), "addHistory new -> true");
        check(!s.addHistory(text("hello", "Mac", 2000)) && s.history().size() == 1 && s.history().get(0).timeMs == 2000, "duplicate moves to front with refreshed time");
        s.addHistory(text("second", "Win", 3000));
        check(s.history().get(0).text.equals("second") && s.history().get(1).text.equals("hello"), "newest first");

        // ---- OTP is never stored
        ClipItem otp = new ClipItem("otp", "483920", "Phone", "p", "android", "ho", 5000, 0, 0);
        check(!s.addHistory(otp) && s.history().size() == 2, "OTP rejected from history");
        check(s.pin(otp, PinboardStore.GROUP_FAV, "") == null, "OTP cannot be pinned");
        check(s.mergeRemote(Arrays.asList(otp)) == 0 && s.history().size() == 2, "OTP skipped when merging remote history");
        check(!s.toJson().contains("483920"), "OTP value never appears in the serialized store");

        // ---- cap at 120
        PinboardStore big = new PinboardStore();
        for (int i = 0; i < 200; i++) big.addHistory(text("item" + i, "Mac", 10_000 + i));
        check(big.history().size() == 120 && big.history().get(0).text.equals("item199") && big.history().get(119).text.equals("item80"), "history capped at 120 (oldest dropped)");

        // ---- secrets stay out of the history file but pins persist
        ClipItem secret = text("password: hunter2!xyz", "Mac", 4000);
        s.addHistory(secret);
        check(s.history().size() == 3 && secret.isSecret(), "secret is kept in memory");
        check(!s.toJson().contains("hunter2"), "secret history item is NOT written to disk");
        PinboardStore.Pin sp = s.pin(secret, PinboardStore.GROUP_SECRET, "  wifi  ");
        check(sp != null && sp.title.equals("wifi"), "pin into 密钥 trims the title");
        check(s.toJson().contains("hunter2"), "an explicitly pinned secret does persist");
        check(s.pin(secret, PinboardStore.GROUP_SECRET, "wifi2") == sp && s.pinsIn(PinboardStore.GROUP_SECRET).size() == 1 && sp.title.equals("wifi2"), "pinning twice updates the title, no duplicate");
        check(s.pin(secret, "nope", "x") == null, "unknown group rejected");

        // ---- groups
        PinboardStore.Group g = s.addGroup("工作", PinboardStore.PALETTE[2]);
        check(g != null && !g.builtin && s.groups().size() == 3, "custom group created");
        check(s.addGroup("工作", 0) == null && s.addGroup("  ", 0) == null && s.addGroup("常用", 0) == null, "duplicate / blank / clashing names rejected");
        check(s.addGroup("123456789012345", 0) == null, "over-long name rejected");
        s.pin(text("work note", "Mac", 100), g.id, "t1");
        check(s.pinsIn(g.id).size() == 1 && s.groupsOf(text("work note", "Mac", 1)).contains(g.id), "pin / groupsOf");
        check(!s.removeGroup("common") && !s.removeGroup("secret"), "built-in groups cannot be removed");
        for (int i = 0; i < 20; i++) s.addGroup("g" + i, 0);
        check(s.groups().stream().filter(group -> !group.builtin).count() == PinboardStore.MAX_GROUPS,
                "custom group count is capped");

        // ---- persistence round trip
        check(s.save() && f.isFile() && !s.isDirty(), "save() writes the file atomically");
        check(!new File(f.getPath() + ".tmp").exists(), "no temp file left behind");
        PinboardStore r = new PinboardStore(f);
        List<String> texts = new ArrayList<>();
        for (ClipItem it : r.history()) texts.add(it.text);
        check(texts.equals(Arrays.asList("second", "hello")), "history survives a restart (secret + OTP excluded): " + texts);
        check(r.group(g.id) != null && r.group(g.id).name.equals("工作") && r.group(g.id).color == PinboardStore.PALETTE[2], "custom group + tag color survive");
        check(r.pinsIn(g.id).size() == 1 && r.pinsIn(g.id).get(0).title.equals("t1") && r.pinsIn(PinboardStore.GROUP_SECRET).size() == 1, "pins survive");
        check(r.group("common").name.equals("常用") && r.groups().get(0).id.equals("common") && r.groups().get(1).id.equals("secret"), "built-ins come first");

        // ---- corrupt file does not crash
        Files.write(f.toPath(), "{not json".getBytes(StandardCharsets.UTF_8));
        PinboardStore c = new PinboardStore(f);
        check(c.history().isEmpty() && c.groups().size() == 2, "corrupt file -> empty working board");
        Files.write(f.toPath(), "{\"history\":[{\"kind\":\"video\",\"text\":\"x\"},{\"kind\":\"text\",\"text\":\"\"},{\"kind\":\"otp\",\"text\":\"123456\"},{\"kind\":\"text\",\"text\":\"ok\"}]}".getBytes(StandardCharsets.UTF_8));
        PinboardStore c2 = new PinboardStore(f);
        check(c2.history().size() == 1 && c2.history().get(0).text.equals("ok"), "bad / otp records in the file are dropped on load");

        // ---- removing a group relocates its pins to 常用 (macOS/Windows parity); unpin; remove history
        r.removeGroup(r.groups().get(5).id);
        PinboardStore.Group g2 = r.addGroup("临时", 0);
        PinboardStore.Pin p2 = r.pin(text("tmp", "Mac", 1), g2.id, "");
        int commonBefore = r.pinsIn("common").size();
        check(r.removeGroup(g2.id) && r.pinsIn(g2.id).isEmpty() && r.group(g2.id) == null, "removing a group removes the group");
        check(r.pinsIn("common").size() == commonBefore + 1 && r.pinsIn("common").contains(p2), "removed group's pins relocate to 常用");
        PinboardStore.Pin p3 = r.pin(text("keep", "Mac", 1), "common", "");
        check(r.unpin(p3.id) && !r.unpin(p3.id), "unpin");
        check(r.removeHistory(text("hello", "Mac", 1)) && !r.removeHistory(text("hello", "Mac", 1)), "removeHistory");

        // ---- merge remote history
        PinboardStore m = new PinboardStore();
        m.addHistory(new ClipItem("image", "[图片]", "Phone", "pid", "android", "himg", 5000, 0, 2048));
        List<ClipItem> remote = new ArrayList<>();
        remote.add(new ClipItem("text", "from mac", "Mac", "mid", "macos", "hm", 4000, 11, 0));
        remote.add(new ClipItem("image", "[图片 2KB，点按取图]", "Phone", "pid", "android", "himg", 5000, 12, 2048));
        remote.add(new ClipItem("text", "older", "Win", "wid", "windows", "hw", 1000, 9, 0));
        int added = m.mergeRemote(remote);
        check(added == 2 && m.history().size() == 3, "merge adds only unknown clips");
        check(m.history().get(0).isImage() && m.history().get(0).clipId == 12, "known image learns its hub id (can be fetched again)");
        check(m.history().get(1).text.equals("from mac") && m.history().get(2).text.equals("older"), "merged clips ordered by their real timestamps");
        check(m.mergeRemote(remote) == 0 && m.history().size() == 3, "merging twice is idempotent");

        // ---- search
        ClipItem link = new ClipItem("text", "https://github.com/CtriXin/polaclip", "Xin MacBook", "m1", "macos", "hl", 1, 0, 0);
        ClipItem note = new ClipItem("text", "会议纪要 下午三点", "Z Fold", "f1", "android", "hn", 1, 0, 0);
        ClipItem sec = text("password: hunter2!xyz", "Mac", 1);
        check(PinboardStore.matches(note, null, "纪要", ""), "search: text");
        check(PinboardStore.matches(link, null, "github", ""), "search: url");
        check(PinboardStore.matches(link, null, "macbook", ""), "search: device name (case-insensitive)");
        check(PinboardStore.matches(note, "周报", "周报", ""), "search: pin title");
        check(PinboardStore.matches(note, null, "会议 三点", ""), "search: all tokens must match, any order");
        check(!PinboardStore.matches(note, null, "会议 周五", ""), "search: missing token fails");
        check(!PinboardStore.matches(sec, null, "hunter2", ""), "search never matches a secret's own characters");
        check(PinboardStore.matches(note, null, "", "") && PinboardStore.matches(note, null, null, null), "empty query matches all");
        check(PinboardStore.matches(note, null, "", "f1") && !PinboardStore.matches(note, null, "", "m1"), "device filter");
        check(PinboardStore.filter(Arrays.asList(link, note), "fold", "").size() == 1, "filter list");

        // ---- formatting
        TimeZone tz = TimeZone.getTimeZone("Asia/Shanghai");
        long now = java.time.ZonedDateTime.of(2026, 11, 25, 15, 0, 0, 0, java.time.ZoneId.of("Asia/Shanghai")).toInstant().toEpochMilli();
        check(ClipFormat.relativeTime(now, now - 10_000, tz).equals("刚刚"), "time: 刚刚");
        check(ClipFormat.relativeTime(now, now - 5 * 60_000, tz).equals("5 分钟前"), "time: minutes");
        check(ClipFormat.relativeTime(now, now - 2 * 3_600_000L, tz).equals("13:00"), "time: same day -> HH:mm");
        check(ClipFormat.relativeTime(now, now - 20 * 3_600_000L, tz).equals("昨天 19:00"), "time: 昨天");
        check(ClipFormat.relativeTime(now, now - 5 * 86_400_000L, tz).equals("11月20日 15:00"), "time: same year");
        check(ClipFormat.relativeTime(now, now - 400L * 86_400_000L, tz).startsWith("2025年"), "time: other year");
        check(ClipFormat.parseIso8601("2026-11-25T07:00:00Z", 0) == now, "iso8601 Z");
        check(ClipFormat.parseIso8601("2026-11-25T15:00:00.250+08:00", 0) == now + 250, "iso8601 fractional + offset");
        check(ClipFormat.parseIso8601("garbage", 77) == 77, "iso8601 fallback");
        check(ClipFormat.isLink("https://a.co/x") && !ClipFormat.isLink("see https://a.co") && !ClipFormat.isLink("https://"), "isLink");
        check(ClipFormat.sizeLabel(note).equals("9 字"), "sizeLabel text: " + ClipFormat.sizeLabel(note));

        // ---- MiniJson round trip with awkward text
        String tricky = "line1\nline2\t\"quoted\" \\ back \u0001 中文 😀";
        Object back = MiniJson.parse(MiniJson.stringify(MiniJson.parse("{\"a\":" + MiniJson.stringify(tricky) + ",\"n\":[1,2.5,true,null]}")));
        check(MiniJson.str(MiniJson.asObject(back), "a", "").equals(tricky), "MiniJson escapes round-trip");
        check(MiniJson.tryParse("{\"a\":") == null && MiniJson.tryParse("[1,]") == null, "MiniJson rejects malformed input");

        System.out.println(pass + " passed, " + fail + " failed");
        System.out.println(fail == 0 ? "ALL PASS" : fail + " FAILED");
        System.exit(fail == 0 ? 0 : 1);
    }
}
