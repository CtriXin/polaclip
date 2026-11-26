import Foundation
import XCTest
@testable import PolaClip

@MainActor
final class FableRound2SyncTests: XCTestCase {
    private typealias P = PinSyncCore

    private let ownerID = String(repeating: "a", count: 32)
    private let memberID = String(repeating: "b", count: 32)

    private func withGroup(isOwner: Bool = true, _ body: (CrossSync, UserDefaults, V3GroupState) async throws -> Void) async throws {
        let suite = "PolaClipTests.FableRound2.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: dir)
        }
        defaults.set(true, forKey: "sync.enabled")
        let memberSecret = V3.random(32)
        let state = V3GroupState(
            roomID: V3.randomHex32(), deviceID: isOwner ? ownerID : memberID,
            deviceSecret: isOwner ? V3.random(32) : memberSecret, groupSecret: V3.random(32),
            epoch: 1, rosterRev: 1, roster: [
                .init(deviceID: ownerID, name: "Owner", platform: "mac", role: "owner"),
                .init(deviceID: memberID, name: "Member", platform: "mac", role: "member"),
            ], ownerDeviceID: ownerID, relay: "", hub: "", ownerSecret: isOwner ? V3.random(32) : nil,
            members: isOwner ? [.init(deviceID: memberID, name: "Member", platform: "mac",
                                      deviceSecret: memberSecret, createdAt: "")] : [])
        XCTAssertTrue(V3SecureStore.save(state, directory: dir, keychain: false))
        let sync = CrossSync(defaults: defaults, tokenDirectory: dir, observeSystem: false)
        sync.pinboardOverride = Pinboard(vault: nil)
        defer { sync.stop() }
        try await body(sync, defaults, state)
    }

    func testOwnerDoesNotClearGroupOn403() async throws {
        try await withGroup { sync, _, original in
            XCTAssertFalse(sync.handleRevokedHTTP(status: 403, error: "revoked", deviceID: ownerID))
            XCTAssertEqual(sync.group, original)
            XCTAssertEqual(V3SecureStore.load(directory: sync.tokenDirectory, keychain: false), original)
            XCTAssertTrue(sync.isEnabled)
        }
        try await withGroup(isOwner: false) { sync, _, original in
            XCTAssertFalse(sync.handleRevokedHTTP(status: 403, error: "revoked", deviceID: ownerID))
            XCTAssertFalse(sync.handleRevokedHTTP(status: 403, error: "owner_required", deviceID: original.deviceID))
            XCTAssertTrue(sync.handleRevokedHTTP(status: 403, error: "revoked", deviceID: original.deviceID))
            XCTAssertNil(sync.group)
        }
    }

    func testOwnerIgnoresUnauthenticatedDevicesLeft() async throws {
        try await withGroup { sync, _, original in
            let endpoint = V3Endpoint(base: "http://127.0.0.1", prefix: "", deviceID: ownerID,
                                      devKey: V3.random(32), clock: V3ClockBox())
            let data = Data("{\"left\":\"\(memberID)\",\"devices\":[]}".utf8)
            let keepReading = await sync.handleStreamEvent(V3SSEEvent(type: "devices", data: data),
                                                          endpoint: endpoint, viaRelay: true)
            XCTAssertTrue(keepReading)
            try await Task.sleep(nanoseconds: 50_000_000)
            XCTAssertEqual(sync.group, original)
            XCTAssertTrue(sync.testHubOps.isEmpty)
        }
    }

    func testOwnerCrashRecoveryDoesNotResurrectKickedDevice() async throws {
        try await withGroup { sync, defaults, before in
            let wrap = try before.deviceKeys().wrap
            let newSecret = V3.random(32)
            let recoveredRoster = before.roster.filter { $0.deviceID != memberID }
            var rekey = V3.MailboxMsg(kind: "rekey", roomID: before.roomID, deviceID: ownerID, keyEpoch: 2, rosterRev: 2)
            try rekey.seal(wrapKey: wrap,
                           plaintext: V3.mailboxPlaintext(kind: "rekey", epoch: 2, rev: 2, groupSecret: newSecret,
                                                          roster: recoveredRoster, issuedBy: ownerID, ts: 1))
            sync.applyMailbox([rekey], wrapKey: wrap)
            XCTAssertEqual(sync.group?.roster, recoveredRoster)
            XCTAssertTrue(sync.group?.activeMembers.isEmpty == true)
            XCTAssertEqual(sync.group?.revoked, [memberID])
            XCTAssertEqual(sync.group?.groupSecret, newSecret)

            let restarted = CrossSync(defaults: defaults, tokenDirectory: sync.tokenDirectory, observeSystem: false)
            var staleMemberList = V3.MailboxMsg(kind: "roster", roomID: before.roomID, deviceID: ownerID, keyEpoch: 2, rosterRev: 3)
            try staleMemberList.seal(wrapKey: wrap,
                                     plaintext: V3.mailboxPlaintext(kind: "roster", epoch: 2, rev: 3, groupSecret: nil,
                                                                    roster: before.roster, issuedBy: ownerID, ts: 2))
            restarted.applyMailbox([staleMemberList], wrapKey: wrap)
            XCTAssertEqual(restarted.group?.roster, recoveredRoster)
            XCTAssertEqual(restarted.group?.revoked, [memberID])
            XCTAssertTrue(restarted.group?.activeMembers.isEmpty == true)
        }
    }

    private func item(_ number: Int, rev: Int64 = 1, secret: Bool = false) -> P.Item {
        P.Item(id: String(format: "%08x-0000-4000-8000-000000000000", number), rev: rev,
               by: ownerID, gid: secret ? P.groupSecret : P.groupCommon, text: "sample \(number)", secret: secret)
    }

    private func settlePinTasks() async throws {
        try await Task.sleep(nanoseconds: 100_000_000)
    }

    func testOutboundOffSuppressesPinDigestIndexProactiveDeltaAndWantReply() async throws {
        try await withGroup { sync, defaults, _ in
            let board = try XCTUnwrap(sync.pinboardOverride)
            let local = item(1), incoming = item(2)
            board.applySync(P.State(i: [local]))
            var messages: [(type: String, object: [String: Any])] = []
            sync.pinSendOverride = { data, _ in
                if let message = P.parseBody(data) { messages.append(message) }
            }
            @MainActor func exercise() {
                sync.sendPinDigest()
                sync.pinLocalEdit()
                sync.handlePin(Data(P.digestMessage(P.State(), kEnabled: false).utf8), from: memberID, instance: "m")
                sync.handlePin(Data(P.indexMessage(P.State(), scope: "c").utf8), from: memberID, instance: "m")
                let body = P.deltaMessage(i: [incoming], wantI: [local.id])
                sync.handlePin(Data(body.utf8), from: memberID, instance: "m")
            }
            defaults.set(false, forKey: PolaSettings.K.outboundSync)
            exercise()
            try await Task.sleep(nanoseconds: 950_000_000)
            XCTAssertTrue(messages.isEmpty)
            XCTAssertEqual(board.syncState().i, [local, incoming])

            defaults.set(true, forKey: PolaSettings.K.outboundSync)
            exercise()
            try await Task.sleep(nanoseconds: 950_000_000)
            XCTAssertEqual(messages.map(\.type), ["digest", "index", "delta", "delta", "delta"])
            guard messages.count == 5 else { return }
            XCTAssertEqual(P.decodeState(messages[2].object).i, [local, incoming])
            XCTAssertEqual(P.decodeState(messages[3].object).i, [local])
            XCTAssertEqual(P.decodeState(messages[4].object).i, [local, incoming])
        }
    }

    func testPinIndexComparesContentHashAndSendsFloorOnlyDelta() async throws {
        try await withGroup { sync, _, _ in
            let board = try XCTUnwrap(sync.pinboardOverride)
            board.applySync(P.State(floorC: 10))
            var sent: [P.State] = []
            sync.pinSendOverride = { data, target in
                XCTAssertEqual(target, self.memberID)
                if let m = P.parseBody(data), m.type == "delta" { sent.append(P.decodeState(m.object)) }
            }
            sync.handlePin(Data(P.indexMessage(P.State(floorC: 5), scope: "c").utf8), from: memberID, instance: "m")
            try await settlePinTasks()
            XCTAssertEqual(sent, [P.State(floorC: 10)])

            var first = item(1, rev: 11)
            var second = first
            second.text += " updated"
            if P.contentHash(first) < P.contentHash(second) { swap(&first, &second) }
            board.applySync(P.State(i: [first], floorC: 10))
            sync.handlePin(Data(P.indexMessage(P.State(i: [second], floorC: 10), scope: "c").utf8), from: memberID, instance: "m")
            try await settlePinTasks()
            XCTAssertEqual(sent.last, P.State(i: [first], floorC: 10))

            let legacy = "{\"v\":1,\"t\":\"index\",\"s\":\"c\",\"g\":[],\"i\":[[\"\(first.id)\",11,\"\(first.by)\",0]],\"f\":10}"
            sync.handlePin(Data(legacy.utf8), from: memberID, instance: "m")
            try await settlePinTasks()
            XCTAssertEqual(sent.count, 3)
            XCTAssertEqual(sent.last, P.State(i: [first], floorC: 10))
        }
    }

    func testPinSecretFloorsOnlyGoToOptedInTarget() async throws {
        try await withGroup { sync, defaults, _ in
            let board = try XCTUnwrap(sync.pinboardOverride)
            let secret = item(1, rev: 11, secret: true)
            board.applySync(P.State(i: [secret], floorK: 10))
            var sent: [(P.State, String?)] = []
            sync.pinSendOverride = { data, target in
                if let m = P.parseBody(data), m.type == "delta" { sent.append((P.decodeState(m.object), target)) }
            }
            let remoteIndex = Data(P.indexMessage(P.State(), scope: "k").utf8)
            let want = Data(P.deltaMessage(wantI: [secret.id]).utf8)
            @MainActor func ask() {
                sync.handlePin(remoteIndex, from: memberID, instance: "m")
                sync.handlePin(want, from: memberID, instance: "m")
            }
            sync.handlePin(Data(P.digestMessage(P.State(), kEnabled: true).utf8), from: memberID, instance: "m")
            ask()
            try await settlePinTasks()
            XCTAssertTrue(sent.isEmpty)
            defaults.set(true, forKey: PolaSettings.K.pinSyncSecrets)
            ask()
            try await settlePinTasks()
            XCTAssertEqual(sent.map { $0.0 }, [P.State(i: [secret], floorK: 10), P.State(i: [secret])])
            XCTAssertTrue(sent.allSatisfy { $0.1 == memberID })
            sync.handlePin(Data(P.digestMessage(P.State(), kEnabled: false).utf8), from: memberID, instance: "m")
            ask()
            try await settlePinTasks()
            XCTAssertEqual(sent.count, 2)
        }
    }

    func testIncomingPinBatchRejectsMessage65AndAcceptsMessage64() async throws {
        try await withGroup { sync, _, _ in
            let board = try XCTUnwrap(sync.pinboardOverride)
            let initial = item(1), second = item(2)
            for number in 1...P.maxBatchMessages {
                let frame = P.deltaMessage(i: number == 1 ? [initial] : [], more: number < P.maxBatchMessages)
                sync.handlePin(Data(frame.utf8), from: memberID, instance: "m")
                if number < P.maxBatchMessages { XCTAssertTrue(board.items.isEmpty) }
            }
            XCTAssertEqual(board.syncState().i, [initial])
            for number in 1...P.maxBatchMessages + 1 {
                let frame = P.deltaMessage(i: number == 1 ? [second] : [], more: number <= P.maxBatchMessages)
                sync.handlePin(Data(frame.utf8), from: memberID, instance: "m")
            }
            XCTAssertEqual(board.syncState().i, [initial])
            sync.handlePin(Data(P.deltaMessage(i: [second]).utf8), from: memberID, instance: "m")
            XCTAssertEqual(board.syncState().i, [initial, second])
        }
    }

    func testPinBatchFloorAndTombstonesShareBulkDeleteGate() async throws {
        try await withGroup { sync, _, _ in
            let board = try XCTUnwrap(sync.pinboardOverride)
            let live = (1...8).map { item($0, rev: $0 <= 3 ? 1 : 3) }
            board.applySync(P.State(i: live))
            let tombstones = live[3...5].map { P.tombstone($0, rev: 4, by: ownerID) }
            sync.handlePin(Data(P.deltaMessage(i: tombstones, more: true).utf8), from: memberID, instance: "m")
            XCTAssertEqual(board.items.count, 8)
            sync.handlePin(Data(P.deltaMessage(floorC: 2).utf8), from: memberID, instance: "m")
            XCTAssertEqual(board.syncState().floorC, 0)
            XCTAssertEqual(board.items.count, 8)
            XCTAssertEqual(sync.pinGate?.deletions, 6)
            XCTAssertEqual(sync.pinGate?.quarantined.filter { $0.rev == 2 }.map(\.by),
                           Array(repeating: P.systemBy, count: 3))
            sync.resolvePinGate(true)
            XCTAssertEqual(board.syncState().floorC, 2)
            XCTAssertEqual(board.items.count, 2)
        }
    }

    func testOCRShowsProgressSuppressesDuplicateAndClearsAfterFailure() async throws {
        try await withGroup { sync, defaults, _ in
            let drawer = DrawerController(store: ClipStore(limit: 4), sync: sync, settings: PolaSettings(defaults: defaults))
            let missing = sync.tokenDirectory.appendingPathComponent("missing.png")
            let image = ClipItem(kind: .image, text: nil, imageURL: missing, sender: ClipSender(name: "test"),
                                 isRemote: false, contentHash: "")
            var notices: [String] = []
            drawer.toast = { _, title, _ in notices.append(title) }
            drawer.model.recognizeText(image)
            drawer.model.recognizeText(image)
            XCTAssertEqual(drawer.model.recognizingIDs, [image.id])
            XCTAssertEqual(notices, ["正在识别中，稍后将会直接复制到剪贴板中"])
            for _ in 0..<100 where !drawer.model.recognizingIDs.isEmpty {
                try await Task.sleep(nanoseconds: 10_000_000)
            }
            XCTAssertTrue(drawer.model.recognizingIDs.isEmpty)
            XCTAssertEqual(notices.last, "文字识别失败")
        }
    }
}

@MainActor
final class FableRound2VaultTests: XCTestCase {
    private typealias P = PinSyncCore

    private func plain() -> P.VaultPlain { P.VaultPlain(v: 1, exported_at: 0, sc: ["c"], g: [], i: []) }

    func testVaultExportRequiresEightUnicodeCharacters() async throws {
        let family = "👨‍👩‍👧‍👦"
        let board = Pinboard(vault: nil)
        let short = String(repeating: family, count: 7)
        do {
            _ = try await board.exportVault(passphrase: short)
            XCTFail("七个字符应被拒绝")
        } catch {
            XCTAssertEqual(error as? P.VaultError, .passphraseTooShort)
        }
        let pass = short + family
        let data = try await board.exportVault(passphrase: pass)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        try data.write(to: url)
        try await Pinboard(vault: nil).importVault(from: url, passphrase: pass)
    }

    func testVaultRejectsIterationsAboveTwoMillion() throws {
        let validBase64 = V3.b64u(Data(repeating: 0, count: 16))
        let nonce = V3.b64u(Data(repeating: 0, count: 12))
        let file = """
        {"format":"pcvault","v":1,"kdf":"PBKDF2-SHA256","iterations":2000001,"salt":"\(validBase64)","nonce":"\(nonce)","payload":"\(validBase64)"}
        """
        XCTAssertThrowsError(try P.openVault(Data(file.utf8), password: Data())) {
            XCTAssertEqual($0 as? P.VaultError, .format)
        }
    }

    func testVaultRejectsOversizedFileBeforeLoadingAndInMemory() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        try Data().write(to: url)
        let file = try FileHandle(forWritingTo: url)
        try file.truncate(atOffset: UInt64(P.vaultMaxFileBytes + 1))
        try file.close()
        do {
            try await Pinboard(vault: nil).importVault(from: url, passphrase: "example-pass")
            XCTFail("超出 64 MiB 的文件应在读取前被拒绝")
        } catch {
            XCTAssertEqual(error as? P.VaultError, .fileTooLarge)
        }
        XCTAssertThrowsError(try P.openVault(Data(count: P.vaultMaxFileBytes + 1), password: Data())) {
            XCTAssertEqual($0 as? P.VaultError, .fileTooLarge)
        }
    }

    func testVaultKDFRunsOffMainThread() async throws {
        let fromMainActor = try await P.runVaultWork {
            let key = P.pbkdf2(password: Data("example".utf8), salt: Data("salt".utf8), rounds: 2, dkLen: 32)
            return (Thread.isMainThread, key.count)
        }
        XCTAssertFalse(fromMainActor.0)
        XCTAssertEqual(fromMainActor.1, 32)
    }

    func testVaultImportRejectsCapsIncludingCombinedScopeCount() throws {
        let board = Pinboard(vault: nil)
        let by = String(repeating: "a", count: 32)
        func id(_ n: Int) -> String { String(format: "%08x-0000-4000-8000-000000000000", n) }
        let common = (1...P.maxItems).map { P.Item(id: id($0), rev: 1, by: by, gid: "common", text: "note \($0)") }
        var backup = plain()
        backup.g = (1...P.maxGroups + 1).map { P.Group(id: id($0), rev: 1, by: by, name: "group \($0)", color: "#ABCDEF") }
        XCTAssertThrowsError(try board.validateVaultImport(backup)) { XCTAssertEqual($0 as? P.VaultError, .capacity) }
        backup.g = []
        let secret = P.Item(id: id(P.maxItems + 1), rev: 1, by: by, gid: "secret", text: "sample", secret: true)
        backup.sc = ["c", "k"]
        backup.i = common + [secret]
        XCTAssertThrowsError(try board.validateVaultImport(backup)) { XCTAssertEqual($0 as? P.VaultError, .capacity) }
        board.applySync(P.State(i: common))
        backup.sc = ["k"]
        backup.i = [secret]
        XCTAssertThrowsError(try board.validateVaultImport(backup)) { XCTAssertEqual($0 as? P.VaultError, .capacity) }
        XCTAssertEqual(board.syncState().i, common)
    }

    func testPinboardRoundTripsBothFloorsAndLocalWritesBeatFloor() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let vault = PinboardVault(directory: dir, keyBackend: nil)
        let floor = Pinboard.nowMS() + 60_000
        Pinboard(vault: vault).applySync(P.State(floorC: floor, floorK: floor + 1))
        let board = Pinboard(vault: vault)
        XCTAssertEqual(board.syncState(), P.State(floorC: floor, floorK: floor + 1))
        XCTAssertNotNil(board.pin(text: "note", title: "", group: Pinboard.commonGroupName))
        XCTAssertNotNil(board.pin(text: "secret sample", title: "label", group: Pinboard.secretGroupName))
        let state = board.syncState()
        XCTAssertEqual(state.i.first { !$0.secret }?.rev, floor + 1)
        XCTAssertEqual(state.i.first { $0.secret }?.rev, floor + 2)
    }

    func testDemoLaunchSkipsRealPinboardRetention() {
        var applications = 0
        AppDelegate.applyLaunchRetention(isDemo: true) { applications += 1 }
        XCTAssertEqual(applications, 0)
        AppDelegate.applyLaunchRetention(isDemo: false) { applications += 1 }
        XCTAssertEqual(applications, 1)
    }
}
