package io.github.ctrixin.polaclip;

import java.io.ByteArrayInputStream;
import java.io.InputStream;
import java.nio.file.Files;
import java.util.*;
import java.util.concurrent.atomic.AtomicBoolean;
import javax.crypto.spec.SecretKeySpec;

public final class AndroidRound2RegressionTest {
    private static final String SELF = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa";
    private static final String PEER = "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb";
    private static final List<Map<String, Object>> NO_RECORDS = Collections.emptyList();
    private static final List<String> NO_IDS = Collections.emptyList();

    interface Test { void run() throws Exception; }

    private static void require(boolean condition) {
        if (!condition) throw new AssertionError("regression assertion failed");
    }

    static void testOwnerIgnoresNonClosedRevokedAnd403() {
        V3Sync owner = v3(true);
        require(owner.handleEvent("revoked", MiniJson.stringify(Map.of("reason", "kicked", "device_id", SELF)), null, true));
        require(!owner.handleRevokedResponse(owner.group().roomId, SELF,
                new V3Net.Response(403, V3Crypto.utf8("{\"error\":\"revoked\"}"), Collections.emptyMap())));
        require(owner.hasGroup() && owner.group().isOwner());
        require(!owner.handleEvent("revoked", "{\"reason\":\"closed\"}", null, true));
        require(owner.group().relayClosed);
    }

    static void testRevokedChecksDeviceIdMatchesSelf() {
        V3Sync member = v3(false);
        require(member.handleEvent("revoked", "{\"reason\":\"kicked\"}", null, true));
        require(member.handleEvent("revoked", MiniJson.stringify(Map.of("reason", "left", "device_id", PEER)), null, true));
        require(member.hasGroup());
        require(!member.handleEvent("revoked", MiniJson.stringify(Map.of("reason", "kicked", "device_id", SELF)), null, true));
        require(!member.hasGroup());
    }

    static void testOwnerIgnoresUnauthenticatedDevicesLeft() {
        V3Sync owner = v3(true);
        String before = owner.group().toJson();
        require(owner.handleEvent("devices", MiniJson.stringify(Map.of("left", PEER, "devices", Collections.emptyList())), null, true));
        require(before.equals(owner.group().toJson()));
        require(owner.group().activeMembers().size() == 1 && owner.group().inRoster(PEER));
        require(owner.relayReportedLeft().equals(java.util.Set.of(PEER)));
        owner.handleEvent("devices", MiniJson.stringify(Map.of("devices", List.of(Map.of("device_id", PEER, "online", true)))),
                null, true);
        require(owner.relayReportedLeft().isEmpty());
    }

    private static V3Sync v3(boolean owner) {
        V3Sync.Group group = new V3Sync.Group();
        group.roomId = "11111111111111111111111111111111";
        group.epoch = 3;
        group.rosterRev = 4;
        group.deviceId = SELF;
        group.ownerDeviceId = owner ? SELF : PEER;
        group.ownerSecret = owner ? new byte[32] : null;
        group.deviceSecret = new byte[32];
        group.groupSecret = new byte[32];
        group.roster.add(new V3Crypto.RosterEntry(SELF, "Self", "android", owner ? "owner" : "member"));
        group.roster.add(new V3Crypto.RosterEntry(PEER, "Peer", "macos", owner ? "member" : "owner"));
        if (owner) {
            V3Sync.Member member = new V3Sync.Member();
            member.deviceId = PEER;
            member.deviceSecret = new byte[32];
            member.name = "Peer";
            member.platform = "macos";
            member.createdAt = "2026-01-01T00:00:00Z";
            group.members.add(member);
        }
        return new V3Sync(new V3Sync.Host() {
            public boolean persist(V3Sync.Group value) { return true; }
            public void onText(String text, V3Sync.Sender sender) {}
            public void onImage(byte[] image, String mime, V3Sync.Sender sender) {}
            public void onEphemeral(String text, boolean otp, int ttl, V3Sync.Sender sender) {}
            public void onChanged() {}
            public void onWiped(String message) {}
            public void log(String message) {}
        }, "android", "Self", group);
    }

    static void testShareActivityRequiresConfirmationBeforeSendingText() {
        List<Runnable> confirmations = new ArrayList<>();
        List<String> sends = new ArrayList<>();
        require(!ShareIntake.confirmText(" ", confirmations::add, sends::add));
        require(ShareIntake.confirmText("quoted text", confirmations::add, sends::add));
        require(sends.isEmpty() && confirmations.size() == 1);
        confirmations.clear(); // dismiss
        require(sends.isEmpty());
        require(ShareIntake.confirmText("send this", confirmations::add, sends::add));
        confirmations.get(0).run();
        require(sends.equals(List.of("send this")));
    }

    static void testWipeAndClearHistoryClearImageCache() throws Exception {
        ImageCache cache = new ImageCache(Files.createTempDirectory("round2-images").toFile(), 24, 1024);
        PinboardStore store = new PinboardStore();
        store.setImageCacheClearer(cache::clear, cache::clear);
        for (Runnable wipe : List.<Runnable>of(store::clearHistory, store::wipeLocal, store::eraseVault,
                () -> store.applyRetention(PinboardStore.RETENTION_CLEAR_ON_LAUNCH, "1"))) {
            cache.put("stale.png", new byte[]{1});
            wipe.run();
            require(cache.count() == 0);
        }
    }

    private static final class Fixture implements PinSyncAgent.Persister, PinSyncAgent.Sink {
        final long now = System.currentTimeMillis();
        final AtomicBoolean outbound = new AtomicBoolean(true);
        final List<Map<String, Object>> sent = new ArrayList<>();
        final List<String> targets = new ArrayList<>();
        final Queue<Runnable> tasks = new ArrayDeque<>();
        final PinboardStore store = new PinboardStore();
        byte[] persisted;
        int projections;
        int quarantined;

        PinSyncAgent create(boolean paired) {
            PinSyncAgent agent = new PinSyncAgent((body, target) -> {
                sent.add(MiniJson.asObject(MiniJson.parse(V3Crypto.str(body))));
                targets.add(target);
                return new V3Sync.SendResult(V3Sync.Outcome.SENT, null, null);
            }, this, (delay, work) -> tasks.add(work), this, outbound::get);
            if (paired) {
                agent.setSelf(SELF, "Self");
                agent.updatePeers(1, java.util.Set.of(PEER), java.util.Set.of(PEER), true, now);
                sent.clear();
                targets.clear();
            }
            return agent;
        }

        void drainScheduled() {
            int n = tasks.size();
            for (int i = 0; i < n; i++) tasks.remove().run();
        }

        void receive(PinSyncAgent agent, Map<String, Object> body, boolean directed) {
            agent.onMessage(V3Crypto.utf8(MiniJson.stringify(body)), PEER, "Peer", directed, now);
        }

        public byte[] load() { return persisted; }
        public void save(byte[] blob) { persisted = blob; }
        public void applyState(Map<String, Object> state) { projections++; store.applyPinSyncState(state); }
        public void onQuarantine(int count, String peer) { quarantined = count; }
        public void log(String message) {}
    }

    private static String id(int n) { return String.format("00000000-0000-4000-8000-%012d", n); }

    private static Map<String, Object> item(int n, long rev, boolean secret) {
        return new LinkedHashMap<>(Map.of("id", id(n), "rev", rev, "by", PEER, "del", false,
                "gid", secret ? "secret" : "common", "text", "sample " + n,
                "secret", secret, "src", "E", "cat", 1L, "ord", (long) n));
    }

    private static Map<String, Object> want(int id) {
        return PinSyncCore.newDeltaMsg(NO_RECORDS, NO_RECORDS, NO_IDS, List.of(id(id)), false);
    }

    static void testOutboundDisabledSuppressesPinSyncDigestIndexDeltaAndWant() {
        Fixture f = new Fixture();
        f.outbound.set(false);
        PinSyncAgent agent = f.create(true);
        agent.restore();
        agent.updatePeers(1, java.util.Set.of(PEER), java.util.Set.of(PEER), true, f.now);
        Map<String, Object> local = PinSyncCore.state();
        PinSyncCore.list(local, "i").add(item(1, f.now, false));
        agent.importLocal(local, f.now);
        Map<String, Object> empty = PinSyncCore.state();
        f.receive(agent, PinSyncCore.newDigestMsg(empty, false), false);
        f.receive(agent, PinSyncCore.newIndexMsg(empty, "c"), true);
        f.receive(agent, want(1), true);
        f.drainScheduled();
        require(f.sent.isEmpty());
        f.outbound.set(true);
        agent.updatePeers(2, java.util.Set.of(PEER), java.util.Set.of(PEER), true, f.now);
        f.receive(agent, PinSyncCore.newDigestMsg(empty, false), false);
        f.receive(agent, want(1), true);
        f.drainScheduled();
        for (String type : List.of("digest", "index", "delta"))
            require(f.sent.stream().anyMatch(msg -> type.equals(msg.get("t"))));
    }

    static void testLocalKDisabledBlocksSecretProactiveAndWantReplies() {
        Fixture f = new Fixture();
        PinSyncAgent agent = f.create(true);
        Map<String, Object> local = PinSyncCore.state();
        PinSyncCore.list(local, "i").add(item(1, f.now, true));
        PinSyncCore.setFloor(local, "k", f.now - 1);
        agent.importLocal(local, f.now);
        f.receive(agent, PinSyncCore.newDigestMsg(PinSyncCore.state(), true), false);
        f.receive(agent, want(1), true);
        f.drainScheduled();
        require(f.sent.stream().noneMatch(AndroidRound2RegressionTest::carriesSecrets));
        agent.setK(true, f.now);
        f.receive(agent, PinSyncCore.newIndexMsg(PinSyncCore.state(), "k"), true);
        f.receive(agent, want(1), true);
        require(f.sent.stream().anyMatch(AndroidRound2RegressionTest::carriesSecrets));
        for (int i = 0; i < f.sent.size(); i++) {
            if (carriesSecrets(f.sent.get(i))) require(PEER.equals(f.targets.get(i)));
        }
    }

    private static boolean carriesSecrets(Map<String, Object> msg) {
        return "delta".equals(msg.get("t")) && (PinSyncCore.floor(msg, "k") > 0
                || PinSyncCore.list(msg, "i").stream().anyMatch(r -> PinSyncCore.bool(r, "secret")));
    }

    static void testPinSyncAgentRestoreDoesNotClearPinsWhenUnpaired() {
        Fixture f = new Fixture();
        f.store.pin(new ClipItem("text", "local pin", "Local", "", "", "fixture", f.now, 0, 9), "common", "saved");
        require(f.store.pinCount() == 1);
        f.persisted = V3Crypto.utf8(MiniJson.stringify(Map.of("state", PinSyncCore.state())));
        f.create(false).restore();
        require(f.store.pinCount() == 1 && f.projections == 0);
    }

    static void testLeaveGroupDoesNotResurrectDeletedItemsFromShadow() {
        Fixture f = new Fixture();
        PinSyncAgent original = f.create(true);
        Map<String, Object> local = PinSyncCore.state();
        PinSyncCore.list(local, "i").add(item(1, f.now, false));
        original.importLocal(local, f.now);
        require(f.store.pinCount() == 1);
        original.onLeft();
        require(f.store.unpin(id(1)));
        f.create(false).restore();
        PinSyncAgent nextGroup = f.create(true);
        nextGroup.setSelf(PEER, "New group");
        nextGroup.restore();
        nextGroup.importLocal(f.store.pinSyncRecords(), f.now);
        f.drainScheduled();
        require(f.store.pinCount() == 0);
    }

    static void testIndexDiffPropagatesFloorWithV2Tuples() {
        Fixture f = new Fixture();
        PinSyncAgent agent = f.create(true);
        Map<String, Object> local = PinSyncCore.state();
        PinSyncCore.setFloor(local, "c", f.now - 10);
        agent.importLocal(local, f.now);
        Map<String, Object> oldIndex = PinSyncCore.newIndexMsg(PinSyncCore.state(), "c");
        oldIndex.remove("f");
        String hash = PinSyncCore.contentHash(item(2, f.now, false), "i");
        oldIndex.put("i", List.of(List.of(id(1), f.now - 11, PEER, 0L, hash), List.of(id(2), f.now - 9, PEER, 0L, hash)));
        f.receive(agent, oldIndex, true);
        Map<String, Object> reply = f.sent.get(f.sent.size() - 1);
        require(PinSyncCore.floor(reply, "c") == f.now - 10);
        require(MiniJson.asObject(reply.get("want")).get("i").equals(List.of(id(2))));
    }

    static void testDeltaBatchLimitAndFloorDeleteQuarantine() {
        Fixture f = new Fixture();
        PinSyncAgent agent = f.create(true);
        Map<String, Object> local = PinSyncCore.state();
        for (int i = 1; i <= 6; i++) PinSyncCore.list(local, "i").add(item(i, f.now, false));
        agent.importLocal(local, f.now);
        Map<String, Object> more = PinSyncCore.newDeltaMsg(NO_RECORDS, NO_RECORDS, NO_IDS, NO_IDS, true, f.now, 0);
        for (int i = 0; i < PinSyncCore.MAX_BATCH_MESSAGES; i++) f.receive(agent, more, true);
        f.receive(agent, PinSyncCore.newDeltaMsg(NO_RECORDS, NO_RECORDS, NO_IDS, NO_IDS, false), true);
        require(f.quarantined == 0 && f.store.pinCount() == 6);
        f.receive(agent, PinSyncCore.newDeltaMsg(NO_RECORDS, NO_RECORDS, NO_IDS, NO_IDS, false, f.now, 0), true);
        require(f.quarantined == 6 && f.store.pinCount() == 6
                && PinSyncCore.floor(f.store.pinSyncRecords(), "c") == 0);
        agent.resolveQuarantine(true, f.now);
        require(f.store.pinCount() == 0 && PinSyncCore.floor(f.store.pinSyncRecords(), "c") == f.now);
    }

    static void testPinSyncFloorsPersistAndVaultImportAppliesCaps() throws Exception {
        Fixture f = new Fixture();
        Map<String, Object> incoming = PinSyncCore.state();
        PinSyncCore.setFloor(incoming, "c", f.now - 10);
        PinSyncCore.setFloor(incoming, "k", f.now - 5);
        for (int i = PinSyncCore.PIN_MAX_ITEMS + 1; i > 0; i--)
            PinSyncCore.list(incoming, "i").add(item(i, f.now, false));
        for (int i = PinSyncCore.PIN_MAX_GROUPS + 1; i > 0; i--) {
            PinSyncCore.list(incoming, "g").add(Map.of("id", id(1000 + i), "rev", f.now, "by", PEER,
                    "del", false, "name", "Group " + i, "color", "#123456", "ord", i));
        }
        char[] pw = "test passphrase".toCharArray();
        byte[] blob = VaultExport.seal(MiniJson.stringify(incoming), pw);
        java.io.File file = Files.createTempDirectory("round2-floor").resolve("vault").toFile();
        PinboardStore store = new PinboardStore(file, new SecretBox(() -> new SecretKeySpec(new byte[32], "AES")));
        require(store.importVault(blob, pw) && store.save());
        store = new PinboardStore(file, new SecretBox(() -> new SecretKeySpec(new byte[32], "AES")));
        require(store.pinCount() == 400 && store.groups().size() == 14);
        Map<String, Object> ranked = MiniJson.asObject(PinSyncCore.merge(
                PinSyncCore.state(), incoming, f.now, true).get("state"));
        for (Map<String, Object> g : PinSyncCore.list(ranked, "g")) require(store.group(PinSyncCore.str(g, "id")) != null);
        for (Map<String, Object> i : PinSyncCore.list(ranked, "i")) require(store.unpin(PinSyncCore.str(i, "id")));
        require(PinSyncCore.floor(store.pinSyncRecords(), "c") == f.now - 10
                && PinSyncCore.floor(store.pinSyncRecords(), "k") == f.now - 5);
    }

    static void testNotSecretOverrideUsesDeviceKeyAndRemovesLegacyHashes() throws Exception {
        byte[] a = new byte[32], b = new byte[32];
        b[0] = 1;
        String text = " local test content ";
        String preimage = "POLACLIP-NOT-SECRET\n" + text.trim();
        String aTag = NotSecretOverrides.tag(text, () -> new SecretKeySpec(a, "HmacSHA256"));
        javax.crypto.Mac independent = javax.crypto.Mac.getInstance("HmacSHA256");
        independent.init(new SecretKeySpec(a, "HmacSHA256"));
        require(aTag.equals(V3Crypto.b64u(independent.doFinal(V3Crypto.utf8(preimage)))));
        require(!aTag.equals(V3Crypto.b64u(V3Crypto.sha256(V3Crypto.utf8(preimage)))));
        require(!aTag.equals(NotSecretOverrides.tag(text, () -> new SecretKeySpec(b, "HmacSHA256"))));
        Map<String, Object> prefs = new HashMap<>(Map.of("not_secret_hashes", Set.of("legacy"),
                NotSecretOverrides.STORE_KEY, Set.of(aTag)));
        NotSecretOverrides.removeLegacy(prefs::remove);
        require(prefs.equals(Map.of(NotSecretOverrides.STORE_KEY, Set.of(aTag))));
    }

    static void testVaultRequiresEightUnicodeCodepoints() throws Exception {
        String seven = "😀😀😀😀😀😀😀";
        require(!VaultExport.validExportPassphrase(seven));
        require(VaultExport.validExportPassphrase(seven + "好"));
        try {
            VaultExport.seal("{}", seven.toCharArray());
            throw new AssertionError("accepted seven codepoints");
        } catch (IllegalArgumentException expected) { require(expected.getMessage().contains("short")); }
    }

    static void testOpenVaultRejectsExcessIterationsAndFileSize() throws Exception {
        byte[] high = V3Crypto.utf8(MiniJson.stringify(Map.of("format", "pcvault", "v", 1,
                "kdf", "PBKDF2-SHA256", "iterations", 2_000_001, "salt", "", "nonce", "", "payload", "")));
        for (byte[] input : List.of(high, new byte[VaultExport.VAULT_MAX_FILE_BYTES + 1])) {
            try {
                VaultExport.open(input, "test passphrase".toCharArray());
                throw new AssertionError("accepted invalid vault");
            } catch (IllegalArgumentException expected) {
                require(expected.getMessage().equals(input == high ? "iterations" : "bad vault size"));
            }
        }
    }

    static void testVaultBoundedReaderRejectsKnownAndUnreportedOversize() throws Exception {
        class Stream extends InputStream {
            long bytesRead;
            public int read() { bytesRead++; return 0; }
            public int read(byte[] buffer, int off, int len) { bytesRead += len; return len; }
        }
        Stream known = new Stream(), unknown = new Stream();
        long oversize = VaultExport.VAULT_MAX_FILE_BYTES + 1L;
        for (Stream stream : List.of(known, unknown)) {
            try {
                VaultExport.readBounded(stream, stream == known ? oversize : -1);
                throw new AssertionError("accepted oversized stream");
            } catch (VaultExport.SizeException expected) {
                require(stream.bytesRead == (stream == known ? 0 : oversize));
            }
        }
        byte[] small = V3Crypto.utf8("small input");
        require(Arrays.equals(small, VaultExport.readBounded(new ByteArrayInputStream(small), -1)));
    }

    public static void main(String[] args) throws Exception {
        Map<String, Test> tests = new LinkedHashMap<>();
        tests.put("testOwnerIgnoresNonClosedRevokedAnd403", AndroidRound2RegressionTest::testOwnerIgnoresNonClosedRevokedAnd403);
        tests.put("testRevokedChecksDeviceIdMatchesSelf", AndroidRound2RegressionTest::testRevokedChecksDeviceIdMatchesSelf);
        tests.put("testOwnerIgnoresUnauthenticatedDevicesLeft", AndroidRound2RegressionTest::testOwnerIgnoresUnauthenticatedDevicesLeft);
        tests.put("testShareActivityRequiresConfirmationBeforeSendingText", AndroidRound2RegressionTest::testShareActivityRequiresConfirmationBeforeSendingText);
        tests.put("testWipeAndClearHistoryClearImageCache", AndroidRound2RegressionTest::testWipeAndClearHistoryClearImageCache);
        tests.put("testOutboundDisabledSuppressesPinSyncDigestIndexDeltaAndWant", AndroidRound2RegressionTest::testOutboundDisabledSuppressesPinSyncDigestIndexDeltaAndWant);
        tests.put("testLocalKDisabledBlocksSecretProactiveAndWantReplies", AndroidRound2RegressionTest::testLocalKDisabledBlocksSecretProactiveAndWantReplies);
        tests.put("testPinSyncAgentRestoreDoesNotClearPinsWhenUnpaired", AndroidRound2RegressionTest::testPinSyncAgentRestoreDoesNotClearPinsWhenUnpaired);
        tests.put("testLeaveGroupDoesNotResurrectDeletedItemsFromShadow", AndroidRound2RegressionTest::testLeaveGroupDoesNotResurrectDeletedItemsFromShadow);
        tests.put("testIndexDiffPropagatesFloorWithV2Tuples", AndroidRound2RegressionTest::testIndexDiffPropagatesFloorWithV2Tuples);
        tests.put("testDeltaBatchLimitAndFloorDeleteQuarantine", AndroidRound2RegressionTest::testDeltaBatchLimitAndFloorDeleteQuarantine);
        tests.put("testPinSyncFloorsPersistAndVaultImportAppliesCaps", AndroidRound2RegressionTest::testPinSyncFloorsPersistAndVaultImportAppliesCaps);
        tests.put("testNotSecretOverrideUsesDeviceKeyAndRemovesLegacyHashes", AndroidRound2RegressionTest::testNotSecretOverrideUsesDeviceKeyAndRemovesLegacyHashes);
        tests.put("testVaultRequiresEightUnicodeCodepoints", AndroidRound2RegressionTest::testVaultRequiresEightUnicodeCodepoints);
        tests.put("testOpenVaultRejectsExcessIterationsAndFileSize", AndroidRound2RegressionTest::testOpenVaultRejectsExcessIterationsAndFileSize);
        tests.put("testVaultBoundedReaderRejectsKnownAndUnreportedOversize", AndroidRound2RegressionTest::testVaultBoundedReaderRejectsKnownAndUnreportedOversize);
        int passed = 0;
        for (Map.Entry<String, Test> test : tests.entrySet()) {
            try {
                test.getValue().run();
                passed++;
                System.out.println("PASS " + test.getKey());
            } catch (Exception | AssertionError failure) {
                System.out.println("FAIL " + test.getKey());
                failure.printStackTrace(System.out);
            }
        }
        System.out.println("ROUND2 " + passed + "/" + tests.size() + " checks passed");
        if (passed != tests.size()) System.exit(1);
    }
}
