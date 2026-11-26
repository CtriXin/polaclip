package io.github.ctrixin.polaclip;

import com.sun.net.httpserver.HttpServer;
import java.io.ByteArrayInputStream;
import java.io.IOException;
import java.io.InputStream;
import java.net.InetSocketAddress;
import java.nio.file.Files;
import java.nio.file.Path;
import java.security.GeneralSecurityException;
import java.util.ArrayList;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.Set;
import java.util.concurrent.atomic.AtomicBoolean;
import java.util.concurrent.atomic.AtomicInteger;
import javax.crypto.spec.SecretKeySpec;

public final class AndroidRound3RegressionTest {
    private static final String SELF = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa";
    private static final String PEER = "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb";
    private static final String OTHER = "cccccccccccccccccccccccccccccccc";
    private static final long NOW = 1_800_000_000_000L;

    private static void require(boolean condition, String what) {
        if (!condition) throw new AssertionError(what);
    }

    private static String id(int n) { return String.format("00000000-0000-4000-8000-%012d", n); }

    private static Map<String, Object> item(int id, long rev, boolean secret) {
        Map<String, Object> record = new LinkedHashMap<>(Map.of("id", id(id), "rev", rev, "by", PEER, "del", false,
                "gid", secret ? "secret" : "common", "text", "item " + id,
                "secret", secret, "title", "", "src", "", "cat", 1L));
        record.put("ord", (long) id);
        return record;
    }

    private static Map<String, Object> state(Map<String, Object> item) {
        Map<String, Object> s = PinSyncCore.state();
        PinSyncCore.list(s, "i").add(item);
        return s;
    }

    private static Map<String, Object> delta(List<Map<String, Object>> items, long fc, long fk) {
        return PinSyncCore.newDeltaMsg(List.of(), items, List.of(), List.of(), false, fc, fk);
    }

    private static Map<String, Object> want(int n) {
        return PinSyncCore.newDeltaMsg(List.of(), List.of(), List.of(), List.of(id(n)), false);
    }

    private static final class Fixture implements PinSyncAgent.Sink, PinSyncAgent.Persister {
        final List<Map<String, Object>> sends = new ArrayList<>();
        final List<String> targets = new ArrayList<>();
        final PinSyncAgent agent;
        Map<String, Object> projected;
        int loads, prompts, deletionCount;
        byte[] saved;

        Fixture() { this(() -> true); }

        Fixture(java.util.function.BooleanSupplier unlocked) {
            agent = new PinSyncAgent((raw, target) -> {
                sends.add(V3Crypto.parseObject(raw));
                targets.add(target);
                return new V3Sync.SendResult(V3Sync.Outcome.SENT, V3Sync.ROUTE_RELAY, null);
            }, this, (delay, job) -> {}, this, () -> true, () -> true, unlocked);
            agent.setSelf(SELF, "Local");
            peers(1, Set.of(PEER, OTHER), Set.of(PEER, OTHER), NOW);
        }

        void peers(long epoch, Set<String> roster, Set<String> online, long now) {
            agent.updatePeers(epoch, roster, online, true, now);
        }

        void receive(Map<String, Object> msg, String peer, long now) {
            agent.onMessage(V3Crypto.utf8(MiniJson.stringify(msg)), peer, peer, true, now);
        }

        long wants(String peer, int n) {
            long total = 0;
            for (int i = 0; i < sends.size(); i++) {
                if (peer.equals(targets.get(i)) && MiniJson.asArray(MiniJson.asObject(sends.get(i).get("want")).get("i")).contains(id(n))) total++;
            }
            return total;
        }

        long secretSends() {
            return sends.stream().filter(m -> PinSyncCore.floor(m, "k") > 0
                    || PinSyncCore.list(m, "i").stream().anyMatch(it -> PinSyncCore.bool(it, "secret"))).count();
        }

        @Override public byte[] load() { loads++; return saved; }
        @Override public void save(byte[] bytes) { saved = bytes; }
        @Override public void applyState(Map<String, Object> s) { projected = s; }
        @Override public void onQuarantine(int count, String peer) { prompts++; deletionCount = count; }
        @Override public void log(String message) {}
    }

    static void testPinSyncV2SkipsIncompatiblePeerVersion() {
        Fixture f = new Fixture();
        f.agent.setK(true, NOW);
        Map<String, Object> local = state(item(1, NOW, true));
        PinSyncCore.setFloor(local, "k", NOW - 1);
        f.agent.importLocal(local, NOW);
        Map<String, Object> digest = PinSyncCore.newDigestMsg(PinSyncCore.state(), true);
        Map<String, Object> index = PinSyncCore.newIndexMsg(state(item(2, NOW, true)), "k");
        Map<String, Object> delta = delta(List.of(item(3, NOW, false)), 0, 0);
        for (Map<String, Object> m : List.of(digest, index, delta)) {
            require(PinSyncCore.num(m, "v") == 2, "wire encoder version");
            m.put("v", 1);
            f.receive(m, PEER, NOW);
            m.put("v", 3);
            f.receive(m, PEER, NOW);
        }
        f.receive(want(1), PEER, NOW);
        require(f.secretSends() == 0 && f.wants(PEER, 2) == 0, "incompatible digest/index cannot opt peer in or start want");
        require(PinSyncCore.list(f.projected, "i").size() == 1, "incompatible delta cannot merge");
        index.put("v", 2);
        f.receive(index, PEER, NOW);
        require(f.secretSends() == 1 && f.wants(PEER, 2) == 1, "valid v2 secret index opts an active peer in");
    }

    static void testPinSyncCapDisplacementsTriggerAndHeldIncomingCanBeApproved() {
        Fixture f = new Fixture();
        Map<String, Object> local = PinSyncCore.state();
        List<Map<String, Object>> incoming = new ArrayList<>();
        for (int n = 1; n <= 400; n++) PinSyncCore.list(local, "i").add(item(n, NOW, false));
        for (int n = 401; n <= 501; n++) incoming.add(item(n, NOW + 1, false));
        f.agent.importLocal(local, NOW);
        Map<String, Object> body = delta(incoming, 0, 0);
        f.receive(body, PEER, NOW + 1);
        require(f.prompts == 1 && f.deletionCount == 101 && PinSyncCore.list(f.projected, "i").get(0).get("id").equals(id(1)),
                "101 cap displacements count toward D and local items keep their slots");
        f.receive(body, PEER, NOW + 2);
        require(f.prompts == 1, "unchanged quarantine doesn't prompt again");
        f.receive(delta(List.of(incoming.get(0)), 0, 0), PEER, NOW + 2);
        require(PinSyncCore.list(f.projected, "i").get(0).get("id").equals(id(1)),
                "a repeated held record cannot bypass the gate in a smaller batch");
        f.agent.resolveQuarantine(true, NOW + 3);
        List<Map<String, Object>> after = PinSyncCore.list(f.projected, "i");
        long newcomers = after.stream().filter(it -> PinSyncCore.num(it, "rev") == NOW + 1).count();
        require(after.size() == 400 && newcomers == 101 && after.get(399).get("id").equals(id(501)),
                "approval admits all 101 higher-ranked incoming records");
    }

    static void testPinSyncFutureFloorsIgnoredInMergeAndIndex() {
        long future = NOW + PinSyncCore.PIN_FUTURE_SKEW_MS + 1;
        Fixture f = new Fixture();
        f.agent.setK(true, NOW);
        f.receive(PinSyncCore.newDigestMsg(PinSyncCore.state(), true), PEER, NOW);
        f.agent.importLocal(state(item(1, NOW, false)), NOW);
        Map<String, Object> in = PinSyncCore.state();
        PinSyncCore.setFloor(in, "c", future);
        PinSyncCore.setFloor(in, "k", future);
        Map<String, Object> merged = PinSyncCore.merge(f.projected, in, NOW, true);
        require(PinSyncCore.list(merged, "drops").size() == 2
                && PinSyncCore.floor(MiniJson.asObject(merged.get("state")), "c") == 0
                && PinSyncCore.floor(MiniJson.asObject(merged.get("state")), "k") == 0, "merge rejects both future floors");
        f.receive(delta(List.of(), future, future), PEER, NOW);
        require(PinSyncCore.list(f.projected, "i").size() == 1 && PinSyncCore.floor(f.projected, "k") == 0, "delta cannot apply future floors");
        Map<String, Object> index = PinSyncCore.newIndexMsg(state(item(2, NOW, false)), "c");
        index.put("f", future);
        f.receive(index, PEER, NOW);
        require(f.wants(PEER, 2) == 1, "future index floor is treated as zero");
    }

    static void testPinSyncHashMismatchSuppressesWantForTenMinutes() {
        Fixture f = new Fixture();
        Map<String, Object> advertised = item(1, NOW, false);
        Map<String, Object> index = PinSyncCore.newIndexMsg(state(advertised), "c");
        f.receive(index, PEER, NOW);
        String expectedHash = PinSyncCore.contentHash(advertised, "i");
        Map<String, Object> different = item(1, NOW - 1, false);
        different.put("text", "different hash");
        require(!expectedHash.equals(PinSyncCore.contentHash(different, "i")), "different fixture hash");
        f.receive(delta(List.of(different), 0, 0), PEER, NOW + 1);
        f.receive(index, PEER, NOW + 599_999);
        require(f.wants(PEER, 1) == 1, "mismatched ch suppresses repeat");
        f.receive(index, PEER, NOW + 600_001);
        require(f.wants(PEER, 1) == 2, "mismatch expires after ten minutes");

        Map<String, Object> bad = item(2, NOW, false);
        Map<String, Object> index2 = PinSyncCore.newIndexMsg(state(bad), "c");
        f.receive(index2, PEER, NOW + 600_002);
        bad.put("text", "");
        f.receive(delta(List.of(bad), 0, 0), PEER, NOW + 600_003);
        f.receive(index2, PEER, NOW + 600_004);
        require(f.wants(PEER, 2) == 1, "invalid delta also suppresses repeat");

        Map<String, Object> late = item(3, NOW, false);
        Map<String, Object> index3 = PinSyncCore.newIndexMsg(state(late), "c");
        f.receive(index3, PEER, NOW + 600_005);
        f.receive(index3, OTHER, NOW + 630_006);
        late.put("text", "");
        f.receive(delta(List.of(late), 0, 0), PEER, NOW + 630_007);
        f.receive(index3, PEER, NOW + 630_008);
        require(f.wants(PEER, 3) == 1 && f.wants(OTHER, 3) == 1, "late mismatch keeps its original peer and hash");
    }

    static void testPinSyncCumulativeBulkDeleteGateAndWindowExpiry() {
        for (long elapsed : List.of(PinSyncCore.BULK_GATE_WINDOW_MS, PinSyncCore.BULK_GATE_WINDOW_MS + 1)) {
            Fixture f = new Fixture();
            Map<String, Object> local = PinSyncCore.state();
            List<Map<String, Object>> first = new ArrayList<>(), second = new ArrayList<>();
            for (int n = 1; n <= 20; n++) {
                Map<String, Object> item = item(n, NOW, false);
                PinSyncCore.list(local, "i").add(item);
                if (n <= 6) (n <= 3 ? first : second).add(PinSyncCore.tombstone(item, NOW + 1, PEER));
            }
            f.agent.importLocal(local, NOW);
            f.receive(delta(first, 0, 0), PEER, NOW + 1);
            require(f.prompts == 0, "first three deletions accepted");
            f.receive(delta(second, 0, 0), OTHER, NOW + 1 + elapsed);
            require(f.prompts == (elapsed == PinSyncCore.BULK_GATE_WINDOW_MS ? 1 : 0), "second batch follows window boundary");
        }
    }

    static void testPinSyncInflightWantUsesOnePeerAndClearsOnDisconnectArrivalAndExpiry() {
        Fixture f = new Fixture();
        Map<String, Object> rec = item(1, NOW, false);
        Map<String, Object> index = PinSyncCore.newIndexMsg(state(rec), "c");
        f.receive(index, PEER, NOW);
        f.receive(index, OTHER, NOW + 1);
        require(f.wants(PEER, 1) == 1 && f.wants(OTHER, 1) == 0, "single selected peer");
        f.peers(1, Set.of(PEER, OTHER), Set.of(OTHER), NOW + 2);
        f.receive(index, OTHER, NOW + 2);
        require(f.wants(OTHER, 1) == 1, "disconnect releases inflight entry");
        f.receive(delta(List.of(rec), 0, 0), OTHER, NOW + 3);
        Map<String, Object> newer = PinSyncCore.newIndexMsg(state(item(1, NOW + 4, false)), "c");
        f.receive(newer, OTHER, NOW + 4);
        require(f.wants(OTHER, 1) == 2, "arrival immediately releases request");
        f.peers(1, Set.of(PEER, OTHER), Set.of(PEER, OTHER), NOW + 5);
        f.receive(newer, PEER, NOW + 30_004);
        require(f.wants(PEER, 1) == 2, "request expires after 30 seconds");
    }

    static void testPinSyncPeerKBoundToEpochAndActiveRoster() {
        Fixture f = new Fixture();
        f.agent.setK(true, NOW);
        Map<String, Object> local = state(item(1, NOW, true));
        PinSyncCore.setFloor(local, "k", NOW - 1);
        f.agent.importLocal(local, NOW);
        Map<String, Object> optedIn = PinSyncCore.newDigestMsg(PinSyncCore.state(), true);
        f.receive(optedIn, PEER, NOW);
        f.receive(want(1), PEER, NOW);
        require(f.secretSends() == 1, "authenticated active opt-in permits directed k");
        f.peers(2, Set.of(PEER, OTHER), Set.of(PEER, OTHER), NOW + 1);
        f.receive(want(1), PEER, NOW + 1);
        require(f.secretSends() == 1, "epoch clears opt-in");
        f.receive(optedIn, PEER, NOW + 1);
        f.receive(want(1), PEER, NOW + 1);
        require(f.secretSends() == 2, "current epoch opt-in accepted");
        f.peers(2, Set.of(OTHER), Set.of(OTHER), NOW + 2);
        f.receive(optedIn, PEER, NOW + 2);
        f.receive(want(1), PEER, NOW + 2);
        f.peers(2, Set.of(PEER, OTHER), Set.of(PEER, OTHER), NOW + 3);
        f.receive(want(1), PEER, NOW + 3);
        require(f.secretSends() == 2, "roster removal prunes opt-in and ignores removed peer");
    }

    private static V3Sync.Group group(String device, String owner) {
        V3Sync.Group g = new V3Sync.Group();
        g.roomId = "11111111111111111111111111111111";
        g.deviceId = device;
        g.ownerDeviceId = owner;
        g.deviceSecret = new byte[32];
        g.groupSecret = new byte[32];
        g.epoch = 3;
        g.rosterRev = 4;
        for (String d : List.of(SELF, PEER)) {
            g.roster.add(new V3Crypto.RosterEntry(d, d, "android", d.equals(owner) ? "owner" : "member"));
        }
        return g;
    }

    private static class SilentHost implements V3Sync.Host {
        @Override public boolean persist(V3Sync.Group g) { return true; }
        @Override public void onText(String text, V3Sync.Sender sender) { throw new AssertionError("unexpected clipboard write"); }
        @Override public void onImage(byte[] image, String mime, V3Sync.Sender sender) { throw new AssertionError("unexpected image"); }
        @Override public void onEphemeral(String text, boolean otp, int ttl, V3Sync.Sender sender) { throw new AssertionError("unexpected ephemeral"); }
        @Override public void onChanged() {}
        @Override public void onWiped(String message) {}
        @Override public void log(String message) {}
    }

    private static String loopback(HttpServer server) { return "http://127.0.0.1:" + server.getAddress().getPort(); }

    static void testHigherEpochClipMailboxFetchIsRateLimited() throws Exception {
        HttpServer hub = HttpServer.create(new InetSocketAddress("127.0.0.1", 0), 0);
        AtomicInteger fetches = new AtomicInteger();
        hub.createContext("/api/mailbox", exchange -> {
            fetches.incrementAndGet();
            byte[] json = V3Crypto.utf8("{\"messages\":[]}");
            exchange.sendResponseHeaders(200, json.length);
            try (java.io.OutputStream out = exchange.getResponseBody()) { out.write(json); }
        });
        hub.start();
        try {
            V3Sync.Group current = group(SELF, PEER);
            current.hub = loopback(hub);
            V3Sync receiver = new V3Sync(new SilentHost(), "android", "Receiver", current);
            V3Sync.Group higher = group(PEER, PEER);
            higher.epoch += 1;
            V3Sync sender = new V3Sync(new SilentHost(), "android", "Sender", higher);
            for (int n = 0; n < 25; n++) {
                V3Crypto.Envelope e = sender.makeEnvelope("text", null, V3Crypto.utf8("fixture"), SELF, 0);
                require(receiver.handleEvent("clip", V3Crypto.str(e.toBytes()), null, false), "stream remains open");
            }
            require(fetches.get() == 1 && receiver.group().epoch == 3, "high epoch frames get at most one lookup per cooldown");
            receiver.handleEvent("mailbox", "{}", null, false);
            require(fetches.get() == 2, "explicit mailbox notification still triggers catch-up");
        } finally {
            hub.stop(0);
        }
    }

    static void testV3NetBoundedReadStopsAtFirstExcessByte() throws Exception {
        require(V3Net.readAll(new ByteArrayInputStream(new byte[16_385]), 16_385).length == 16_385, "exact cap accepted");
        require(V3Net.readAll(new ByteArrayInputStream(new byte[3]), 10).length == 3, "short response accepted");
        AtomicInteger read = new AtomicInteger();
        AtomicBoolean closed = new AtomicBoolean();
        InputStream stream = new InputStream() {
            @Override public int read() { read.incrementAndGet(); return 0; }
            @Override public void close() { closed.set(true); }
        };
        try {
            V3Net.readAll(stream, 16_385);
            throw new AssertionError("oversize should throw");
        } catch (IOException expected) {
            require(read.get() == 16_386 && closed.get(), "bounded memory/read and input closed");
        }
    }

    static void testKeystoreSealFailureSurfacesWarningAndPreventsPlaintextCommit() {
        GroupCredentialWrite write = new GroupCredentialWrite();
        List<String> commits = new ArrayList<>();
        require(!write.save("room secrets", body -> { throw new GeneralSecurityException("key unavailable"); }, commits::add),
                "seal failure reported to caller");
        require(commits.isEmpty() && write.warning().contains("Android Keystore"), "warning surfaced, no plaintext committed");
        require(write.save("room secrets", body -> "sealed", commits::add)
                && commits.equals(List.of("sealed")) && write.warning().isEmpty(), "success clears warning");
    }

    static void testScreenshotFilterUsesPathOrAlbumAndRejectsFilenameOnly() {
        require(ScreenshotSource.matches("Pictures/Screenshots/2026/", true, null), "relative screenshot folder");
        require(ScreenshotSource.matches("/storage/emulated/0/DCIM/Screenshots/img.png", false, null), "legacy parent directory");
        require(ScreenshotSource.matches(null, true, "截屏"), "localized screenshot album");
        require(!ScreenshotSource.matches("/storage/emulated/0/DCIM/Camera/Screenshot.png", false, "Camera"), "filename alone cannot match");
        require(!ScreenshotSource.matches("Pictures/NotScreenshots/", true, "Gallery"), "normal albums don't match");
    }

    static void testPinSyncRestoreRetriesAfterLockedVaultUnlocks() throws Exception {
        Path path = Files.createTempFile("polaclip-round3-vault-", ".pcv");
        try {
            SecretKeySpec key = new SecretKeySpec(new byte[32], "AES");
            SecretBox available = new SecretBox(() -> key);
            Files.write(path, available.seal(V3Crypto.utf8("{\"v\":1,\"history\":[],\"pins\":[],\"groups\":[]}")));
            AtomicBoolean keyReady = new AtomicBoolean(false);
            PinboardStore store = new PinboardStore(path.toFile(), new SecretBox(() -> {
                if (!keyReady.get()) throw new GeneralSecurityException("locked");
                return key;
            }));
            Fixture f = new Fixture(() -> !store.isLocked());
            f.saved = V3Crypto.utf8(MiniJson.stringify(Map.of("self", SELF, "state", state(item(1, NOW, false)))));
            require(store.isLocked(), "sealed fixture starts locked");
            f.agent.restore();
            require(f.loads == 0 && !f.agent.isRestored(), "no shadow restoration while locked");
            keyReady.set(true);
            require(store.retry(), "vault unlocked");
            f.agent.restore();
            require(f.loads == 1 && f.agent.isRestored() && PinSyncCore.list(f.projected, "i").size() == 1,
                    "same agent actually restores after unlock");
            f.agent.restore();
            require(f.loads == 1, "successful restore runs once");
        } finally {
            Files.deleteIfExists(path);
        }
    }

    public static void main(String[] args) throws Exception {
        int passed = 0, failed = 0;
        for (java.lang.reflect.Method method : AndroidRound3RegressionTest.class.getDeclaredMethods()) {
            if (!method.getName().startsWith("test")) continue;
            try {
                method.invoke(null);
                System.out.println("PASS " + method.getName());
                passed++;
            } catch (java.lang.reflect.InvocationTargetException e) {
                System.out.println("FAIL " + method.getName());
                e.getCause().printStackTrace(System.out);
                failed++;
            }
        }
        System.out.println("ROUND3 " + passed + "/" + (passed + failed) + " checks passed");
        if (failed != 0) System.exit(1);
    }
}
