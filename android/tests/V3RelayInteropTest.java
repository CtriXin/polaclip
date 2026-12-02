import com.sun.net.httpserver.HttpServer;
import io.github.ctrixin.polaclip.MiniJson;
import io.github.ctrixin.polaclip.RelayConfig;
import io.github.ctrixin.polaclip.V3Crypto;
import io.github.ctrixin.polaclip.V3Net;
import io.github.ctrixin.polaclip.V3Pairing;
import io.github.ctrixin.polaclip.V3Sync;
import java.io.File;
import java.io.InputStream;
import java.io.OutputStream;
import java.net.Inet4Address;
import java.net.InetAddress;
import java.net.InetSocketAddress;
import java.net.NetworkInterface;
import java.net.ServerSocket;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.attribute.PosixFilePermissions;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.Collections;
import java.util.HashMap;
import java.util.List;
import java.util.Map;
import java.util.function.BooleanSupplier;

/**
 * Gate 2: real Java ↔ Go interoperability. Runs the real {@code relay/cmd/polaclip-relay} binary (built by
 * {@code tests/run-tests.sh}) on a free loopback port and drives two / three real {@link V3Sync} engines (the same code
 * the APK runs) through it: room/init (admin sig), ECDH commit/reveal invite pairing + 6-digit SAS, E2EE text / image /
 * OTP, encrypted lan_hint + 250 ms hello + LAN direct, atomic kick + epoch rotation, revoked 403, offline mailbox
 * catch-up, {@code public} profile pre-check and {@code 429 quota} without retry, v2 legacy rejection.
 *
 * <p>Usage: {@code java V3RelayInteropTest <relay-binary> <tmp-dir>}
 */
public class V3RelayInteropTest {
    static int pass = 0, fail = 0;
    static final List<Process> relays = new ArrayList<>();
    static final List<V3Sync> syncs = new ArrayList<>();
    static File tmp;
    static String bin;

    static void check(boolean ok, String name) {
        System.out.println((ok ? "PASS  " : "FAIL  ") + name);
        if (ok) pass++; else fail++;
    }

    static boolean until(String what, long timeoutMs, BooleanSupplier cond) throws InterruptedException {
        long end = System.currentTimeMillis() + timeoutMs;
        while (!cond.getAsBoolean()) {
            if (System.currentTimeMillis() > end) { check(false, "timed out: " + what); return false; }
            Thread.sleep(50);
        }
        return true;
    }

    static int freePort() throws Exception {
        try (ServerSocket s = new ServerSocket(0, 1, InetAddress.getByName("127.0.0.1"))) { return s.getLocalPort(); }
    }

    /** Starts the relay; returns {base, adminToken or null}. */
    static String[] startRelay(String profile) throws Exception {
        int port = freePort();
        List<String> args = new ArrayList<>(Arrays.asList(bin, "-listen", "127.0.0.1:" + port, "-profile", profile,
                "-state-file", new File(tmp, "state-" + port + ".json").getPath()));
        String admin = null;
        if (profile.equals("private")) {
            admin = V3Crypto.b64u(V3Crypto.random(32));
            File f = new File(tmp, "admin-" + port + ".token");
            Files.write(f.toPath(), admin.getBytes(StandardCharsets.UTF_8));
            Files.setPosixFilePermissions(f.toPath(), PosixFilePermissions.fromString("rw-------"));
            args.add("-admin-token-file");
            args.add(f.getPath());
        }
        File log = new File(tmp, "relay-" + port + ".log");
        Process process = new ProcessBuilder(args).redirectErrorStream(true).redirectOutput(log).start();
        relays.add(process);
        String base = "http://127.0.0.1:" + port;
        long end = System.currentTimeMillis() + 10000;
        Exception healthError = null;
        while (process.isAlive() && System.currentTimeMillis() < end) {
            try {
                Map<String, Object> o = V3Net.health(base, null, 1000);
                if (Long.valueOf(3).equals(V3Crypto.jlong(o.get("protocol")))) return new String[]{base, admin};
            } catch (Exception e) { healthError = e; }
            Thread.sleep(100);
        }
        throw new IllegalStateException("relay did not start: " + Files.readString(log.toPath()), healthError);
    }

    /** Recording host: captures delivered clips and persisted credentials. */
    static final class Rec implements V3Sync.Host {
        final List<String> texts = Collections.synchronizedList(new ArrayList<>());
        final List<byte[]> images = Collections.synchronizedList(new ArrayList<>());
        final List<String> otps = Collections.synchronizedList(new ArrayList<>());
        volatile String persisted = "";
        volatile int ephemeralDeliveries, controlDeliveries;
        volatile String wiped;
        final String name;
        Rec(String name) { this.name = name; }
        public boolean persist(V3Sync.Group g) { persisted = g == null ? null : g.toJson(); return true; }
        public void onText(String text, V3Sync.Sender s) { texts.add(text); }
        public void onImage(byte[] raw, String mime, V3Sync.Sender s) { images.add(raw); }
        public void onEphemeral(String text, boolean otp, int ttl, V3Sync.Sender s) {
            ephemeralDeliveries++;
            if (otp) otps.add(text);
        }
        public void onControl(String kind, byte[] raw, boolean directed, V3Sync.Sender s) { controlDeliveries++; }

        int deliveries() { return texts.size() + images.size() + ephemeralDeliveries + controlDeliveries; }
        public void onChanged() {}
        public void onWiped(String m) { wiped = m; }
        public void log(String m) { if (System.getenv("V3_DEBUG") != null) System.out.println("  [" + name + "] " + m); }
    }

    static V3Sync make(String name, Rec rec) {
        V3Sync s = new V3Sync(rec, "android", name, null);
        syncs.add(s);
        return s;
    }

    static V3Sync ownerGroup(String relay, String admin, Rec rec) throws Exception {
        V3Sync owner = make("Owner Pixel", rec);
        V3Sync.CreateResult r = owner.createGroup(relay, admin);
        check(r == V3Sync.CreateResult.OK && owner.isOwner(), "owner room/init → 201 (single owner registered)");
        until("owner connected", 15000, () -> owner.connected);
        Thread.sleep(300);
        return owner;
    }

    /** Owner opens the invite window, the joiner "scans" it, the owner types the SAS (one miss first). */
    static void pair(V3Sync owner, V3Sync joiner, String joinerName) throws Exception {
        check(owner.openPairingWindow(), "owner opens 120 s invite window (pair/slots 201)");
        String uri = owner.inviteUri;
        check(uri.startsWith("polaclip://v3/pair?via=relay"), "invite URI is polaclip://v3/pair?via=relay…");
        V3Crypto.PairUri u = V3Crypto.PairUri.parse(uri);
        check(u != null && !uri.contains("group_secret") && !uri.contains("token="), "invite URI parses strictly, carries no long-term secret");
        joiner.join(V3Pairing.Joiner.forUri(u, joinerName, "android"), null);
        if (!until("joiner SAS", 20000, () -> joiner.joinerSas != null)) return;
        String sas = joiner.joinerSas;
        check(sas.length() == 6 && sas.chars().allMatch(Character::isDigit), "joiner shows a 6-digit SAS (" + V3Crypto.formatSas(sas) + ")");
        StringBuilder wrong = new StringBuilder();
        for (char c : sas.toCharArray()) wrong.append((char) ('0' + (c - '0' + 1) % 10));
        boolean missed = owner.enterSas(wrong.toString());
        check(!missed && owner.pairingWindow().isOpen() && owner.pairingWindow().remainingSasAttempts() == 2,
                "SAS miss keeps the window open, 2 attempts left (N3)");
        owner.enterSas(V3Crypto.formatSas(sas));
        check(owner.pendingPairLabel() != null && !owner.pendingPairLabel().isEmpty(),
                "SAS match awaits owner allow/deny (§7.3): " + owner.pendingPairLabel());
        check(owner.confirmPairSas(true), "owner allows the matching SAS → enroll + encrypted grant");
        until("grant adopted", 15000, () -> joiner.group() != null);
        until("joiner connected", 15000, () -> joiner.connected);
    }

    static String lanIPv4() {
        try {
            for (NetworkInterface ni : Collections.list(NetworkInterface.getNetworkInterfaces())) {
                if (!ni.isUp() || ni.isLoopback()) continue;
                for (InetAddress a : Collections.list(ni.getInetAddresses())) {
                    if (a instanceof Inet4Address && V3Crypto.lanHostOk(a.getHostAddress())) return a.getHostAddress();
                }
            }
        } catch (Exception ignored) {}
        return null;
    }

    /** A desktop-style direct inbox (§9.5) for {@code s}, so the phone's LAN fast path has a real peer. */
    static HttpServer inbox(V3Sync s, String ip) throws Exception {
        HttpServer srv = HttpServer.create(new InetSocketAddress(ip, 0), 0);
        srv.createContext("/", ex -> {
            byte[] body;
            try (InputStream in = ex.getRequestBody()) { body = in.readAllBytes(); }
            Map<String, String> h = new HashMap<>();
            for (Map.Entry<String, List<String>> e : ex.getRequestHeaders().entrySet()) h.put(e.getKey(), e.getValue().get(0));
            V3Pairing.Answer a = s.handleDirect(ex.getRequestMethod(), ex.getRequestURI().getRawPath(), ex.getRequestURI().getRawQuery(), h, body);
            ex.getResponseHeaders().set("Content-Type", "application/json");
            ex.sendResponseHeaders(a.status, a.body.length);
            try (OutputStream os = ex.getResponseBody()) { os.write(a.body); }
        });
        srv.start();
        s.lanListenUrl = "http://" + ip + ":" + srv.getAddress().getPort();
        return srv;
    }

    // ================================================================== private profile

    static void privateRelay() throws Exception {
        String[] r = startRelay("private");
        String relay = r[0], admin = r[1];

        V3Sync noAdmin = make("NoAdmin", new Rec("noadmin"));
        check(noAdmin.createGroup(relay, null) == V3Sync.CreateResult.ADMIN_REQUIRED, "-rooms=token: room/init without admin sig → 403 admin_required");

        Rec ro = new Rec("owner"), rm = new Rec("member");
        V3Sync owner = ownerGroup(relay, admin, ro);
        V3Sync member = make("Test Pixel", rm);
        pair(owner, member, "Test Pixel");
        check(relay.equals(member.group().relay), "grant relay wins (§7.4 / §11.1)");
        check(owner.deviceId().equals(member.group().ownerDeviceId) && owner.group().roster.size() == 2, "member learns owner_device_id; owner roster = 2");
        check(rm.persisted != null && rm.persisted.contains("\"device_secret\"") && !rm.persisted.contains("owner_secret"),
                "member persists v3 credentials (sealed by SecretBox on Android), no owner_secret");

        // 2) E2EE text / binary image / ephemeral OTP over the relay
        member.lanDirectEnabled = false;
        owner.lanDirectEnabled = false;
        V3Sync.SendResult s1 = member.send("text", null, "hello polaclip".getBytes(StandardCharsets.UTF_8), null, 0, false);
        check(s1.sent() && V3Sync.ROUTE_RELAY.equals(s1.route), "member → relay text sent (" + s1 + ")");
        until("owner got text", 10000, () -> ro.texts.contains("hello polaclip"));
        byte[] png = V3Crypto.concat(new byte[]{(byte) 0x89, 'P', 'N', 'G', 13, 10, 26, 10}, V3Crypto.random(200_000));
        V3Sync.SendResult s2 = member.send("image", "image/png", png, owner.deviceId(), 0, false);
        check(s2.sent(), "member → owner targeted binary-framed image sent");
        until("owner got image", 10000, () -> !ro.images.isEmpty() && Arrays.equals(ro.images.get(0), png));
        V3Sync.SendResult s3 = owner.send("otp", null, "482916".getBytes(StandardCharsets.UTF_8), null, 60, false);
        check(s3.sent(), "owner → OTP (meta_kind=text, ephemeral, inner kind=otp) sent");
        until("member got OTP", 10000, () -> rm.otps.contains("482916"));
        check(rm.texts.isEmpty(), "OTP never lands in the text history");
        owner.send("text", null, "从主机发来".getBytes(StandardCharsets.UTF_8), null, 0, false);
        until("member got text", 10000, () -> rm.texts.contains("从主机发来"));
        owner.send("text", null, "从主机发来".getBytes(StandardCharsets.UTF_8), member.deviceId(), 0, false);
        Thread.sleep(500);
        check(rm.texts.size() == 1, "same content twice is ingested once (§4.4 receiver dedup)");

        // 2b) SSE catch-up clock-skew boundary & lifecycle reset parity
        check(V3Sync.parseStreamId("bootA:42") != null && V3Sync.parseStreamId("bootA:0") != null,
                "parseStreamId accepts non-negative seq");
        check(V3Sync.parseStreamId("bootA:-1") == null && V3Sync.parseStreamId(":5") == null
                && V3Sync.parseStreamId("nocolon") == null && V3Sync.parseStreamId(null) == null,
                "parseStreamId rejects malformed / negative ids");
        V3Crypto.Envelope pastCatchUp = owner.makeEnvelope("text", null, "catch-up 7m ago".getBytes(StandardCharsets.UTF_8), null, 0);
        pastCatchUp.ts = owner.clock.now() - 420;
        pastCatchUp.seal(owner.group().groupKeys().content, V3Crypto.random(12),
                V3Crypto.buildInner("text", null, "catch-up 7m ago".getBytes(StandardCharsets.UTF_8), 0));
        check(member.receive(pastCatchUp.toBytes(), V3Sync.ROUTE_RELAY, true) && member.clockSkewNotice == null,
                "past catch-up clip (>5 min, <=24h) delivered without clockSkewNotice");
        V3Crypto.Envelope tooOld = owner.makeEnvelope("text", null, "catch-up 25h ago".getBytes(StandardCharsets.UTF_8), null, 0);
        tooOld.ts = owner.clock.now() - 90_000;
        tooOld.seal(owner.group().groupKeys().content, V3Crypto.random(12),
                V3Crypto.buildInner("text", null, "catch-up 25h ago".getBytes(StandardCharsets.UTF_8), 0));
        check(!member.receive(tooOld.toBytes(), V3Sync.ROUTE_RELAY, true) && member.clockSkewNotice == null,
                "past catch-up clip (>24h) silently skipped without clockSkewNotice");
        V3Crypto.Envelope fut1 = owner.makeEnvelope("text", null, "future 1".getBytes(StandardCharsets.UTF_8), null, 0);
        fut1.ts = owner.clock.now() + 420;
        fut1.seal(owner.group().groupKeys().content, V3Crypto.random(12),
                V3Crypto.buildInner("text", null, "future 1".getBytes(StandardCharsets.UTF_8), 0));
        V3Crypto.Envelope fut2 = owner.makeEnvelope("text", null, "future 2".getBytes(StandardCharsets.UTF_8), null, 0);
        fut2.ts = owner.clock.now() + 421;
        fut2.seal(owner.group().groupKeys().content, V3Crypto.random(12),
                V3Crypto.buildInner("text", null, "future 2".getBytes(StandardCharsets.UTF_8), 0));
        check(!member.receive(fut1.toBytes(), V3Sync.ROUTE_RELAY, true)
                && !member.receive(fut2.toBytes(), V3Sync.ROUTE_RELAY, true)
                && member.clockSkewNotice != null,
                "future >5 min clips strictly rejected and surface clockSkewNotice");
        V3Crypto.Envelope fresh = owner.makeEnvelope("text", null, "fresh recovery".getBytes(StandardCharsets.UTF_8), null, 0);
        check(member.receive(fresh.toBytes(), V3Sync.ROUTE_RELAY, false) && member.clockSkewNotice == null,
                "fresh live clip clears sender clockSkewNotice");
        V3Crypto.Envelope staleOtp1 = owner.makeEnvelope("otp", null, "112233".getBytes(StandardCharsets.UTF_8), null, 60);
        staleOtp1.ts = owner.clock.now() - 420;
        staleOtp1.seal(owner.group().groupKeys().content, V3Crypto.random(12),
                V3Crypto.buildInner("otp", null, "112233".getBytes(StandardCharsets.UTF_8), 0));
        V3Crypto.Envelope staleOtp2 = owner.makeEnvelope("otp", null, "445566".getBytes(StandardCharsets.UTF_8), null, 60);
        staleOtp2.ts = owner.clock.now() - 421;
        staleOtp2.seal(owner.group().groupKeys().content, V3Crypto.random(12),
                V3Crypto.buildInner("otp", null, "445566".getBytes(StandardCharsets.UTF_8), 0));
        check(!member.receive(staleOtp1.toBytes(), V3Sync.ROUTE_RELAY, true)
                && !member.receive(staleOtp2.toBytes(), V3Sync.ROUTE_RELAY, true)
                && member.clockSkewNotice != null,
                "ephemeral OTP >5 min old strictly rejected even during catch-up");
        member.stop();
        check(member.clockSkewNotice == null, "stop() resets clockSkewNotice");
        member.start();
        until("member reconnected after stop/start", 10000, () -> member.connected);

        // 3) encrypted lan_hint + 250 ms hello + LAN direct (owner plays a desktop inbox)
        String ip = lanIPv4();
        HttpServer srv = null;
        if (ip != null) {
            srv = inbox(owner, ip);
            owner.start();                                   // reconnect: report X-Pola-Lan-Hint
            boolean seen = until("member decrypts owner lan_hint", 10000, () -> member.onlineDevices().stream()
                    .anyMatch(d -> d.id.equals(owner.deviceId()) && owner.lanListenUrl.equals(d.lanUrl)));
            check(seen, "member decrypts the owner's lan_hint to its LAN URL (relay sees only ciphertext)");
            V3Sync.Group og = owner.group();
            check(V3Sync.hello(owner.lanListenUrl, og.groupKeys().groupMac, og.roomId, og.deviceId), "250 ms /api/lan/hello proof verifies");
            check(!V3Sync.hello(owner.lanListenUrl, V3Crypto.random(32), og.roomId, og.deviceId), "wrong group key → not our device");
            member.lanDirectEnabled = true;
            V3Sync.SendResult s5 = member.send("text", null, "⚡ lan".getBytes(StandardCharsets.UTF_8), owner.deviceId(), 0, false);
            check(s5.sent() && V3Sync.ROUTE_LAN_DIRECT.equals(s5.route) && V3Sync.LABEL_LAN_DIRECT.equals(V3Sync.routeLabel(member.lastRoute)),
                    "targeted send goes ⚡ 局域网直连 (" + s5 + ")");
            until("owner got LAN text", 5000, () -> ro.texts.contains("⚡ lan"));
            V3Sync.SendResult s6 = member.send("text", null, "lan + relay".getBytes(StandardCharsets.UTF_8), null, 0, false);
            Thread.sleep(800);
            check(s6.sent() && ro.texts.stream().filter("lan + relay"::equals).count() == 1,
                    "broadcast goes LAN + relay, double arrival ingested once (replay window)");
            member.lanDirectEnabled = false;
        } else {
            System.out.println("SKIP  no private IPv4 on this host — LAN-direct leg skipped");
        }

        // 4) third device, then atomic kick + epoch rotation while it is offline
        Rec rs = new Rec("survivor");
        V3Sync survivor = make("Office PC", rs);
        pair(owner, survivor, "Office PC");
        until("member sees 3-device roster via mailbox", 10000, () -> member.group() != null && member.group().roster.size() == 3);
        long survivorEpoch = survivor.group().epoch;
        survivor.stop();                                   // offline during the kick
        V3Sync.Group kickedCreds = member.group().copy();
        V3Sync.Group ownerBeforeKick = owner.group().copy();

        check(owner.kick(member.deviceId()), "owner kick → 200 (revoke + next_epoch + rekey mailbox, atomic)");
        check(owner.group().epoch == survivorEpoch + 1, "owner epoch rotated to " + (survivorEpoch + 1));
        until("kicked member wiped", 10000, () -> member.group() == null);
        check(V3Sync.KICKED_NOTICE.equals(rm.wiped) && rm.persisted == null, "kicked member wiped local v3 keys (SSE revoked)");

        V3Net.Endpoint kep = new V3Net.Endpoint(relay, "/r/" + kickedCreds.roomId, kickedCreds.deviceId, kickedCreds.deviceKeys().relayAuth, new V3Crypto.Clock());
        V3Net.Response kr = kep.get("devices");
        check(kr.status == 403 && "revoked".equals(kr.error()), "revoked credentials → 403 revoked");
        V3Sync.Group og = owner.group();
        testApplyMailboxCrashRecoveryKeepsKickedDeviceAbsent(ownerBeforeKick, og, kickedCreds.deviceId);
        V3Net.Endpoint oep = new V3Net.Endpoint(relay, "/r/" + og.roomId, og.deviceId, og.deviceKeys().relayAuth, owner.clock);
        oep.ownerKey = og.ownerKeys().authRelay;
        V3Net.Response ko = oep.call("POST", "devices/kick", ("{\"device_id\":\"" + og.deviceId + "\",\"next_epoch\":9,\"mailbox\":[]}").getBytes(StandardCharsets.UTF_8), true);
        check(ko.status == 409 && "owner_cannot_be_kicked".equals(ko.error()), "kick owner → 409 owner_cannot_be_kicked");
        check(oep.call("POST", "devices/role", "{}".getBytes(StandardCharsets.UTF_8), true).status == 404, "withdrawn rc2 route devices/role → 404");
        V3Crypto.Envelope stale = new V3Crypto.Envelope();
        stale.roomId = og.roomId; stale.keyEpoch = kickedCreds.epoch; stale.senderDeviceId = og.deviceId;
        stale.instanceId = V3Crypto.b64u(V3Crypto.random(8)); stale.seq = 1; stale.ts = owner.clock.now();
        stale.seal(kickedCreds.groupKeys().content, V3Crypto.random(12), V3Crypto.buildInner("text", null, new byte[]{'x'}, 0));
        V3Net.Response st = oep.call("POST", "clip", stale.toBytes(), false);
        check(st.status == 409 && "stale_epoch".equals(st.error()), "old-epoch envelope → 409 stale_epoch");
        Map<String, String> bearer = new HashMap<>();
        bearer.put("Authorization", "Bearer x");
        check(V3Net.request(relay + "/r/" + og.roomId + "/api/devices", "GET", bearer, null, 3000, 3000).status == 401,
                "v2 Bearer token → 401 (no static-token path)");

        // survivor comes back: ready.epoch > local → mailbox rekey before clips
        survivor.start();
        until("survivor rekeyed", 15000, () -> survivor.group() != null && survivor.group().epoch == survivorEpoch + 1);
        check(Arrays.equals(survivor.group().groupSecret, owner.group().groupSecret), "offline survivor got group_secret_{e+1} via mailbox");
        check(!survivor.group().inRoster(kickedCreds.deviceId), "survivor roster no longer contains the kicked device");
        until("survivor connected", 15000, () -> survivor.connected);
        Thread.sleep(300);
        owner.send("text", null, "after rotation".getBytes(StandardCharsets.UTF_8), null, 0, false);
        until("survivor got post-rotation text", 10000, () -> rs.texts.contains("after rotation"));
        // a forged old-epoch envelope (kicked device still holds content_key_e) is dropped by the survivor
        V3Crypto.Envelope forged = new V3Crypto.Envelope();
        forged.roomId = og.roomId; forged.keyEpoch = kickedCreds.epoch; forged.senderDeviceId = og.deviceId;
        forged.instanceId = V3Crypto.b64u(V3Crypto.random(8)); forged.seq = 1; forged.ts = survivor.clock.now();
        forged.seal(kickedCreds.groupKeys().content, V3Crypto.random(12), V3Crypto.buildInner("text", null, "forged".getBytes(StandardCharsets.UTF_8), 0));
        check(!survivor.receive(forged.toBytes(), V3Sync.ROUTE_RELAY) && !rs.texts.contains("forged"), "forged old-epoch envelope dropped (S3)");
        if (srv != null) srv.stop(0);
        testAuthenticatedLeaveEnvelopeRotatesEpochAndDevicesLeftMarksUI(owner, survivor, ro);
        testLeavingMemberSendsControlBeforeRelayRevocation(owner, ro);
        System.out.println("INFO  private profile: pairing, text/image/otp, LAN, kick+rekey, offline catch-up OK");
    }

    static void testAuthenticatedLeaveEnvelopeRotatesEpochAndDevicesLeftMarksUI(V3Sync owner, V3Sync member,
                                                                               Rec host) throws Exception {
        V3Sync.Group g = member.group();
        long epoch = owner.group().epoch;
        int delivered = host.deliveries();
        String proof = V3Crypto.leaveProof(g.deviceKeys().wrap, g.roomId, g.deviceId, g.epoch);
        V3Crypto.Envelope leave = leaveEnvelope(member, owner.deviceId(), proof);
        V3Crypto.Envelope forged = leaveEnvelope(member, owner.deviceId(), V3Crypto.b64u(new byte[32]));
        check(!owner.receive(forged.toBytes(), V3Sync.ROUTE_RELAY) && owner.group().epoch == epoch,
                "leave with valid GCM and forged device proof is rejected");

        V3Net.Endpoint endpoint = new V3Net.Endpoint(g.relay, "/r/" + g.roomId, g.deviceId, g.deviceKeys().relayAuth, member.clock);
        check(endpoint.call("POST", "devices/leave", new byte[0], false).status == 200, "member self-revocation accepted");
        until("relay devices.left UI marker", 10000, () -> owner.relayReportedLeft().contains(g.deviceId));
        check(owner.group().epoch == epoch && owner.group().inRoster(g.deviceId),
                "relay devices.left alone marks the member and preserves the roster and epoch");

        boolean accepted = owner.receive(leave.toBytes(), V3Sync.ROUTE_RELAY);
        check(accepted && owner.group().epoch == epoch + 1 && !owner.group().inRoster(g.deviceId)
                        && !owner.relayReportedLeft().contains(g.deviceId) && host.deliveries() == delivered
                        && !owner.receive(leave.toBytes(), V3Sync.ROUTE_RELAY),
                "testAuthenticatedLeaveEnvelopeRotatesEpochAndDevicesLeftMarksUI");
    }

    static void testLeavingMemberSendsControlBeforeRelayRevocation(V3Sync owner, Rec host) throws Exception {
        Rec memberHost = new Rec("leaving member");
        V3Sync member = make("Leaving Pixel", memberHost);
        owner.lanListenUrl = "";
        until("owner connected after leave epoch", 15000, () -> owner.connected);
        pair(owner, member, "Leaving Pixel");
        long epoch = owner.group().epoch;
        String id = member.deviceId();
        int delivered = host.deliveries();
        member.lanDirectEnabled = false;
        member.leave();
        until("owner processes authenticated leave over relay SSE", 10000, () -> owner.group().epoch == epoch + 1);
        check(!owner.group().inRoster(id) && !member.hasGroup() && memberHost.persisted == null
                        && "已退出同步组".equals(memberHost.wiped) && host.deliveries() == delivered,
                "testLeavingMemberSendsControlBeforeRelayRevocation");
    }

    private static V3Crypto.Envelope leaveEnvelope(V3Sync member, String owner, String proof) throws Exception {
        V3Sync.Group g = member.group();
        Map<String, Object> json = Map.of("v", 3, "device_id", g.deviceId, "epoch", g.epoch, "proof", proof);
        return member.makeEnvelope("leave", null, V3Crypto.utf8(MiniJson.stringify(json)), owner, 60);
    }

    // ================================================================== public profile

    static void testApplyMailboxCrashRecoveryKeepsKickedDeviceAbsent(V3Sync.Group before, V3Sync.Group after,
                                                                    String kickedId) {
        Rec recovery = new Rec("owner restart");
        V3Sync restarted = new V3Sync(recovery, "android", "Owner", before);
        restarted.fetchMailbox(null);
        V3Sync.Group recovered = restarted.group();
        V3Sync.Group persisted = V3Sync.Group.fromJson(recovery.persisted);
        check(before.inRoster(kickedId) && recovered.epoch == after.epoch && !recovered.inRoster(kickedId)
                        && recovered.activeMembers().stream().noneMatch(m -> m.deviceId.equals(kickedId))
                        && recovered.revoked.contains(kickedId) && persisted != null && !persisted.inRoster(kickedId),
                "testApplyMailboxCrashRecoveryKeepsKickedDeviceAbsent");
    }

    static void publicRelay() throws Exception {
        String[] r = startRelay("public");
        String relay = r[0];
        Rec ro = new Rec("pub-owner"), rm = new Rec("pub-member");
        V3Sync owner = ownerGroup(relay, null, ro);
        check(owner.relayLimits != null && "public".equals(owner.relayLimits.profile) && owner.relayLimits.maxImage == 5_242_880
                && owner.relayLimits.maxText == 262_144 && owner.relayLimits.maxDevices == 6, "/api/health profile=public + limits cached");
        V3Sync member = make("Phone", rm);
        pair(owner, member, "Phone");
        member.lanDirectEnabled = false;
        owner.lanDirectEnabled = false;

        byte[] big = V3Crypto.random(6 * 1024 * 1024);
        member.lastActionMessage = null;
        V3Sync.SendResult pre = member.send("image", "image/png", big, null, 0, false);
        check(pre.outcome == V3Sync.Outcome.TOO_LARGE && member.lastActionMessage != null
                && member.lastActionMessage.contains("请在同一 Wi-Fi 下发送或自建中继"), "6 MB image pre-checked locally, actionable copy (" + member.lastActionMessage + ")");
        member.clearRelayLimitsForTest();
        member.lastActionMessage = null;
        V3Sync.SendResult q = member.send("image", "image/png", V3Crypto.concat(big, new byte[]{1}), null, 0, false);
        check(q.outcome == V3Sync.Outcome.QUOTA && "max_image_bytes".equals(q.limit), "expired limits cache → relay 429 quota max_image_bytes (" + q + ")");
        check(V3Net.quotaMessage("max_image_bytes", 0).equals(member.lastActionMessage), "429 copy = 「" + member.lastActionMessage + "」");
        Thread.sleep(500);
        check(ro.images.isEmpty(), "quota-refused image never delivered, never auto-retried");
        until("limits refreshed after 429", 5000, () -> member.relayLimits != null && "public".equals(member.relayLimits.profile));
        // in-body 429 (decoded ciphertext just over max_image_bytes + 4116, Content-Length under the early cut-off)
        member.clearRelayLimitsForTest();
        V3Sync.SendResult q2 = member.send("image", "image/png", V3Crypto.random(5_247_500), null, 0, false);
        check(q2.outcome == V3Sync.Outcome.QUOTA && "max_image_bytes".equals(q2.limit), "decoded-length check → 429 max_image_bytes (" + q2 + ")");
        V3Sync.SendResult ok = member.send("image", "image/png", V3Crypto.random(1000), null, 0, false);
        check(ok.sent(), "a small image still goes through");
        until("owner got small image", 10000, () -> ro.images.size() == 1);
        System.out.println("INFO  public profile: pre-check + 429 quota OK");
    }

    // ================================================================== offline / misc

    static void misc() throws Exception {
        check("https://polaclip.evilsngx.ccwu.cc".equals(RelayConfig.defaultRelayUrl()) && "需要填写中继地址".equals(RelayConfig.MISSING_RELAY_NOTICE),
                "§16.1 default relay constant is the built-in public relay");
        check(RelayConfig.effectiveRelay("https://grant.example.com", "https://user.example.com").equals("https://grant.example.com")
                && RelayConfig.effectiveRelay(null, "https://user.example.com/").equals("https://user.example.com")
                && RelayConfig.effectiveRelay("", "").equals("https://polaclip.evilsngx.ccwu.cc")
                && RelayConfig.effectiveRelay("", "", "").isEmpty(), "relay precedence grant > settings > constant");
        V3Sync lonely = make("Lonely", new Rec("lonely"));
        check(lonely.createGroup("", null) == V3Sync.CreateResult.NEEDS_RELAY && "需要填写中继地址".equals(lonely.lastActionMessage),
                "creating a relay group with no relay → 「需要填写中继地址」");
        int dead = freePort();
        check(lonely.createGroup("http://127.0.0.1:" + dead, null) == V3Sync.CreateResult.UNREACHABLE
                && lonely.lastActionMessage.contains(V3Sync.CROSS_NETWORK_UNAVAILABLE), "unreachable relay → 「跨网络暂不可用」");
        check(V3Crypto.PairUri.parse("polaclip://e2ee?relay=https://x&room=00&auth=a&key=k") == null
                && V3Crypto.PairUri.isLegacy("polaclip://e2ee?relay=https://x&room=00&auth=a&key=k"), "v2.1 polaclip://e2ee invite refused as legacy");
    }

    public static void main(String[] a) throws Exception {
        bin = a[0];
        tmp = new File(a.length > 1 ? a[1] : System.getProperty("java.io.tmpdir"), "polaclip-v3-interop-" + System.nanoTime());
        tmp.mkdirs();
        try {
            privateRelay();
            publicRelay();
            misc();
        } catch (Throwable t) {
            t.printStackTrace();
            check(false, "unexpected " + t);
        } finally {
            for (V3Sync s : syncs) s.stop();
            for (Process p : relays) { p.destroy(); p.waitFor(); }
        }
        System.out.println(fail == 0 ? "ALL PASS (" + pass + ")" : fail + " FAILED of " + (pass + fail));
        System.out.println("GATE2 java<->go relay interop " + (fail == 0 ? "PASS" : "FAIL") + " (" + pass + "/" + (pass + fail) + ")");
        System.exit(fail == 0 ? 0 : 1);
    }
}
