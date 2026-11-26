import io.github.ctrixin.polaclip.RelayConfig;
import io.github.ctrixin.polaclip.ShareIntake;
import io.github.ctrixin.polaclip.V3Crypto;
import io.github.ctrixin.polaclip.V3Net;
import io.github.ctrixin.polaclip.V3Sync;
import java.io.ByteArrayInputStream;
import java.io.IOException;
import java.nio.charset.StandardCharsets;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.Collections;
import java.util.List;

/** Fable audits #4 (share intake), #6 (relay URL policy), #7 (clock / SSE / freshness order), #8
 *  (persist-before-success, kick w/o relay, owner mailbox recovery). */
public class AuditHardeningTest {
    static int fail = 0, n = 0;
    static void check(boolean ok, String name) {
        n++;
        System.out.println((ok ? "PASS  " : "FAIL  ") + name);
        if (!ok) fail++;
    }

    static final String OWNER = "0000000000000000000000000000000a";
    static final String MEMBER = "0000000000000000000000000000000b";
    static final String ROOM = "00112233445566778899aabbccddeeff";
    static final String SEC = V3Crypto.b64u(V3Crypto.random(32));
    static final String SEC2 = V3Crypto.b64u(V3Crypto.random(32));

    static final class Host implements V3Sync.Host {
        final List<String> logs = Collections.synchronizedList(new ArrayList<>());
        final List<String> texts = Collections.synchronizedList(new ArrayList<>());
        volatile String persisted = "";
        volatile boolean persistFails = false;
        volatile String wiped;
        public boolean persist(V3Sync.Group g) {
            if (persistFails) return false;
            persisted = g == null ? null : g.toJson();
            return true;
        }
        public void onText(String text, V3Sync.Sender s) { texts.add(text); }
        public void onImage(byte[] raw, String mime, V3Sync.Sender s) {}
        public void onEphemeral(String text, boolean otp, int ttl, V3Sync.Sender s) {}
        public void onChanged() {}
        public void onWiped(String m) { wiped = m; }
        public void log(String m) { logs.add(m); }
        boolean logged(String sub) { for (String l : logs) if (l.contains(sub)) return true; return false; }
    }

    /** An owner group at {@code epoch} with {@code relay}, {@code MEMBER} enrolled and in the roster. */
    static V3Sync.Group mkOwnerGroup(String relay, long epoch) {
        String roster = "[" + new V3Crypto.RosterEntry(OWNER, "Owner", "android", "owner").json() + ","
                + new V3Crypto.RosterEntry(MEMBER, "Member", "macos", "member").json() + "]";
        String json = "{\"v\":3,\"room_id\":\"" + ROOM + "\",\"device_id\":\"" + OWNER + "\","
                + "\"device_secret\":\"" + SEC + "\",\"group_secret\":\"" + SEC2 + "\","
                + "\"key_epoch\":" + epoch + ",\"roster_rev\":1,\"roster\":" + roster + ","
                + "\"owner_device_id\":\"" + OWNER + "\",\"relay\":\"" + relay + "\",\"hub\":\"\","
                + "\"relay_closed\":false,\"owner_secret\":\"" + SEC + "\","
                + "\"members\":[{\"device_id\":\"" + MEMBER + "\",\"name\":\"Member\",\"platform\":\"macos\","
                + "\"device_secret\":\"" + SEC2 + "\",\"created_at\":\"2025-01-01T00:00:00Z\",\"revoked_at\":null}],"
                + "\"revoked\":[]}";
        return V3Sync.Group.fromJson(json);
    }

    public static void main(String[] a) throws Exception {
        // ================= Audit #4 — share intake policy
        check(ShareIntake.acceptsUriScheme("content"), "share: content:// accepted");
        check(!ShareIntake.acceptsUriScheme("file") && !ShareIntake.acceptsUriScheme("http")
                && !ShareIntake.acceptsUriScheme("https") && !ShareIntake.acceptsUriScheme(null),
                "share: file:// and http(s):// EXTRA_STREAM rejected");
        check(ShareIntake.acceptsRawSize(1) && ShareIntake.acceptsRawSize(V3Crypto.MAX_RAW_BYTES)
                && !ShareIntake.acceptsRawSize(0) && !ShareIntake.acceptsRawSize(V3Crypto.MAX_RAW_BYTES + 1),
                "share: payload capped at MAX_RAW_BYTES");

        // ================= Audit #6 — relay URL policy (https-only; http only loopback / RFC1918)
        check("https://relay.example.com/x".equals(V3Crypto.normalizeBase("https://relay.example.com/x")),
                "relay: https public host allowed");
        check(V3Crypto.normalizeBase("http://relay.example.com") == null, "relay: plain http public host rejected");
        check(V3Crypto.normalizeBase("http://127.0.0.1:8080") != null
                && V3Crypto.normalizeBase("http://localhost") != null
                && V3Crypto.normalizeBase("http://[::1]") != null
                && V3Crypto.normalizeBase("http://127.0.0.2") != null,
                "relay: http loopback allowed (127.0.0.0/8, localhost, ::1)");
        check(V3Crypto.normalizeBase("http://10.0.0.5") != null
                && V3Crypto.normalizeBase("http://192.168.1.20:8765") != null
                && V3Crypto.normalizeBase("http://172.16.0.9") != null
                && V3Crypto.normalizeBase("http://172.31.255.1") != null,
                "relay: http RFC1918 LAN allowed");
        check(V3Crypto.normalizeBase("http://172.15.0.1") == null
                && V3Crypto.normalizeBase("http://172.32.0.1") == null
                && V3Crypto.normalizeBase("http://11.0.0.1") == null
                && V3Crypto.normalizeBase("http://192.169.0.1") == null,
                "relay: http outside RFC1918 rejected");
        check(V3Crypto.normalizeBase("http://192.168.evil.com") == null
                && V3Crypto.normalizeBase("http://10.evil.com") == null,
                "relay: hostname spoofing an RFC1918 prefix rejected");
        check(V3Crypto.normalizeBase("ftp://x.com") == null
                && V3Crypto.normalizeBase("https://user:pw@x.com") == null
                && V3Crypto.normalizeBase("https://x.com/?q=1") == null,
                "relay: non-http(s) scheme / userinfo / query rejected");

        // ================= Audit #7 — server_ts clamp, SSE + body caps, freshness after GCM
        V3Crypto.Clock c = new V3Crypto.Clock();
        long wall = System.currentTimeMillis() / 1000L;
        c.update(wall + 30, System.currentTimeMillis(), System.currentTimeMillis());
        check(Math.abs(c.offset() - 30) <= 1, "clock: normal server_ts offset applied");
        c.update(wall + 10L * V3Crypto.Clock.MAX_OFFSET_SECONDS, System.currentTimeMillis(), System.currentTimeMillis());
        check(c.offset() == V3Crypto.Clock.MAX_OFFSET_SECONDS, "clock: huge positive server_ts clamped");
        c.update(wall - 10L * V3Crypto.Clock.MAX_OFFSET_SECONDS, System.currentTimeMillis(), System.currentTimeMillis());
        check(c.offset() == -V3Crypto.Clock.MAX_OFFSET_SECONDS, "clock: huge negative server_ts clamped");

        byte[] big = new byte[V3Net.MAX_RESPONSE + 10];
        Arrays.fill(big, (byte) 'x');
        boolean capped = false;
        try { V3Net.readAll(new ByteArrayInputStream(big), V3Net.MAX_RESPONSE); } catch (IOException e) { capped = true; }
        check(capped, "response body over MAX_RESPONSE aborts");
        byte[] small = "ok".getBytes(StandardCharsets.UTF_8);
        check(new String(V3Net.readAll(new ByteArrayInputStream(small), V3Net.MAX_RESPONSE), StandardCharsets.UTF_8).equals("ok"),
                "response body within cap reads fine");

        StringBuilder sse = new StringBuilder("event: test\ndata: ");
        for (int i = 0; i < V3Net.MAX_SSE_LINE; i++) sse.append('y');
        sse.append("\n\n");
        boolean sseCapped = false;
        try { V3Net.readEvents(new ByteArrayInputStream(sse.toString().getBytes(StandardCharsets.UTF_8)), (t, d) -> true); }
        catch (IOException e) { sseCapped = true; }
        check(sseCapped, "SSE line over cap aborts the stream");
        List<String> evs = new ArrayList<>();
        V3Net.readEvents(new ByteArrayInputStream("event: ping\ndata: hello\n\n".getBytes(StandardCharsets.UTF_8)),
                (t, d) -> { evs.add(t + ":" + d); return true; });
        check(evs.equals(Collections.singletonList("ping:hello")), "SSE normal event parsed");

        // Freshness AFTER GCM: a bad-tag envelope with a stale ts must be a silent drop, not a skew notice.
        Host h = new Host();
        V3Sync s = new V3Sync(h, "android", "dev", mkOwnerGroup("", 1));
        long staleTs = System.currentTimeMillis() / 1000L - 100000;
        V3Crypto.Envelope badTag = new V3Crypto.Envelope();
        badTag.roomId = ROOM; badTag.keyEpoch = 1; badTag.senderDeviceId = MEMBER;
        badTag.instanceId = V3Crypto.b64u(V3Crypto.random(8)); badTag.seq = 7; badTag.ts = staleTs;
        badTag.seal(V3Crypto.random(32), V3Crypto.random(12), V3Crypto.buildInner("text", null, new byte[]{'x'}, 0));
        check(!s.receive(badTag.toBytes(), V3Sync.ROUTE_RELAY) && !h.logged("freshness"),
                "freshness: forged tag + stale ts is a silent drop (checked after GCM)");
        V3Crypto.Envelope oldTs = new V3Crypto.Envelope();
        oldTs.roomId = ROOM; oldTs.keyEpoch = 1; oldTs.senderDeviceId = MEMBER;
        oldTs.instanceId = V3Crypto.b64u(V3Crypto.random(8)); oldTs.seq = 8; oldTs.ts = staleTs;
        oldTs.seal(mkOwnerGroup("", 1).groupKeys().content, V3Crypto.random(12),
                V3Crypto.buildInner("text", null, new byte[]{'x'}, 0));
        check(!s.receive(oldTs.toBytes(), V3Sync.ROUTE_RELAY) && h.logged("freshness"),
                "freshness: authenticated but stale ts logs the skew notice");

        // ================= Audit #8 — kick w/o relay, owner mailbox recovery, persist-before-success
        check(!s.kick(MEMBER) && RelayConfig.MISSING_RELAY_NOTICE.equals(s.lastActionMessage),
                "kick: no relay configured -> fails with 需要填写中继地址");

        Host h2 = new Host();
        V3Sync s2 = new V3Sync(h2, "android", "dev", mkOwnerGroup("", 1));
        byte[] newSecret = V3Crypto.random(32);
        byte[] pt = V3Crypto.mailboxPlaintext("rekey", 2, 3, newSecret,
                s2.group().roster, OWNER, System.currentTimeMillis() / 1000L);
        V3Crypto.MailboxMsg mm = new V3Crypto.MailboxMsg("rekey", ROOM, OWNER, 2, 3);
        mm.seal(s2.group().deviceKeys().wrap, V3Crypto.random(12), pt);
        s2.applyMailbox(Collections.singletonList(mm));
        check(s2.group().epoch == 2 && Arrays.equals(s2.group().groupSecret, newSecret),
                "mailbox: owner recovers a newer epoch + group_secret from its own mailbox");
        check(h2.persisted.contains("\"key_epoch\":2"), "mailbox: recovered epoch persisted before notice");

        Host h3 = new Host();
        h3.persistFails = true;
        V3Sync s3 = new V3Sync(h3, "android", "dev", mkOwnerGroup("", 1));
        V3Crypto.MailboxMsg mm3 = new V3Crypto.MailboxMsg("rekey", ROOM, OWNER, 2, 3);
        mm3.seal(s3.group().deviceKeys().wrap, V3Crypto.random(12),
                V3Crypto.mailboxPlaintext("rekey", 2, 3, newSecret, s3.group().roster, OWNER,
                        System.currentTimeMillis() / 1000L));
        s3.applyMailbox(Collections.singletonList(mm3));
        check(h3.logged("could not be persisted"), "mailbox: a failed sealed write is logged, not silently swallowed");

        System.out.println((fail == 0 ? "ALL PASS" : fail + " FAILED") + " (" + n + ")");
        if (fail > 0) System.exit(1);
    }
}
