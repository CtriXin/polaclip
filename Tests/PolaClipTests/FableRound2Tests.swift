import AppKit
import Foundation
import XCTest
@testable import PolaClip

@MainActor
final class FableRound2SyncTests: XCTestCase {
    private typealias P = PinSyncCore

    private let ownerID = String(repeating: "a", count: 32)
    private let memberID = String(repeating: "b", count: 32)
    private let secondPeerID = String(repeating: "c", count: 32)

    private func withGroup(isOwner: Bool = true, secondPeer: Bool = false, _ body: (CrossSync, UserDefaults, V3GroupState) async throws -> Void) async throws {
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
            ] + (secondPeer ? [.init(deviceID: secondPeerID, name: "Second", platform: "mac", role: "member")] : []),
            ownerDeviceID: ownerID, relay: "", hub: "", ownerSecret: isOwner ? V3.random(32) : nil,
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

    func testAuthenticatedLeaveEnvelopeRotatesEpochAndUnauthDevicesLeftMarksUI() async throws {
        try await withGroup { sync, _, original in
            let endpoint = V3Endpoint(base: "http://127.0.0.1", prefix: "", deviceID: ownerID,
                                      devKey: V3.random(32), clock: V3ClockBox())
            let report = Data("{\"left\":\"\(memberID)\",\"devices\":[]}".utf8)
            _ = await sync.handleStreamEvent(.init(type: "devices", data: report), endpoint: endpoint, viaRelay: true)
            XCTAssertEqual(sync.relayReportedLeft, [memberID])
            XCTAssertEqual(sync.group, original)

            let member = try XCTUnwrap(original.activeMembers.first)
            let wrap = try V3.deviceKeys(roomID: original.roomID, deviceID: memberID, deviceSecret: member.deviceSecret).wrap
            let instance = V3.b64u(V3.random(8))
            let time = Int64(Date().timeIntervalSince1970)
            func envelope(seq: UInt64, proof: Data, target: String, kind: String = "leave") throws -> Data {
                let raw = Data("{\"v\":3,\"device_id\":\"\(memberID)\",\"epoch\":1,\"proof\":\"\(V3.b64u(proof))\"}".utf8)
                var env = V3.Envelope(roomID: original.roomID, keyEpoch: 1, senderDeviceID: memberID,
                                      instanceID: instance, seq: seq, ts: time, metaKind: "text",
                                      ephemeral: true, ttlSeconds: 60, targetDeviceID: target)
                try env.seal(contentKey: original.groupKeys().content, nonce: V3.random(12),
                             inner: V3.buildInner(kind: kind, mime: nil, raw: raw))
                return env.marshal()
            }
            let proof = V3.leaveProof(wrapKey: wrap, roomID: original.roomID, deviceID: memberID, epoch: 1)
            sync.onOTP = { _, _, _ in XCTFail("leave reached the clipboard") }
            sync.onRemoteText = { _, _ in XCTFail("leave reached the history") }
            sync.receive(try envelope(seq: 1, proof: V3.random(32), target: ownerID), via: .e2eeRelay)
            sync.receive(try envelope(seq: 2, proof: proof, target: ""), via: .e2eeRelay)
            await Task.yield()
            XCTAssertEqual(sync.group, original)
            XCTAssertEqual(sync.relayReportedLeft, [memberID])

            sync.receive(try envelope(seq: 3, proof: proof, target: ownerID), via: .e2eeRelay)
            try await settlePinTasks()
            XCTAssertEqual(sync.group?.epoch, 2)
            XCTAssertEqual(sync.group?.roster.map(\.deviceID), [ownerID])
            XCTAssertTrue(sync.relayReportedLeft.isEmpty)
        }
    }

    func testPinSyncV2SkipsIncompatiblePeerVersion() async throws {
        try await withGroup { sync, defaults, _ in
            defaults.set(true, forKey: PolaSettings.K.pinSyncSecrets)
            sync.pinboardOverride?.applySync(P.State(i: [item(1, secret: true)]))
            var sent: [String] = []
            sync.pinSendOverride = { data, _ in
                if let m = P.parseBody(data) { sent.append(m.type) }
            }
            let digest = P.digestMessage(P.State(), kEnabled: true)
            let index = P.indexMessage(P.State(), scope: "c")
            let delta = P.deltaMessage(i: [item(2)], wantI: [item(1).id])
            for version in [1, 3] {
                for body in [digest, index, delta] {
                    let old = body.replacingOccurrences(of: "\"v\":2", with: "\"v\":\(version)")
                    sync.handlePin(Data(old.utf8), from: memberID, instance: "m")
                }
            }
            try await settlePinTasks()
            XCTAssertTrue(sync.pinPeerK.isEmpty)
            XCTAssertTrue(sent.isEmpty)
            XCTAssertEqual(sync.pinboardOverride?.items.count, 1)

            sync.handlePin(Data(digest.utf8), from: memberID, instance: "m")
            try await settlePinTasks()
            XCTAssertEqual(sync.pinPeerK[memberID], 1)
            XCTAssertEqual(sent, ["index"])
        }
    }

    func testPinSyncRejectsFutureFloorsInMergeAndIndex() async throws {
        try await withGroup { sync, defaults, _ in
            defaults.set(true, forKey: PolaSettings.K.pinSyncSecrets)
            let now = Pinboard.nowMS()
            let future = now + P.futureSkewMS + 60_000
            let (merged, drops) = P.merge(P.State(), P.State(floorC: future, floorK: future), nowMS: now, kEnabled: true)
            XCTAssertEqual(merged, P.State())
            XCTAssertEqual(drops, ["c", "k"].map { P.Drop(type: "f", id: $0, reason: "future_rev") })
            XCTAssertTrue(P.validFloor(now + P.futureSkewMS, nowMS: now))
            let record = item(1)
            sync.pinboardOverride?.applySync(P.State(i: [record]))
            var sent: [P.State] = []
            sync.pinSendOverride = { data, _ in
                if let msg = P.parseBody(data), msg.type == "delta" { sent.append(P.decodeState(msg.object)) }
            }
            sync.handlePin(Data(P.indexMessage(P.State(floorC: future), scope: "c").utf8), from: memberID, instance: "m")
            try await settlePinTasks()
            XCTAssertEqual(sent, [P.State(i: [record])])
        }
    }

    func testPinSyncHashMismatchSuppressesRepeatedWantUntilHashChanges() async throws {
        try await withGroup { sync, _, _ in
            var expected = item(1, rev: 10)
            var wants: [[String]] = []
            sync.pinSendOverride = { data, _ in
                if let m = P.parseBody(data), let want = m.object["want"] as? [String: [String]] {
                    wants.append(want["i"] ?? [])
                }
            }
            @MainActor func advertise() {
                let body = P.indexMessage(P.State(i: [expected]), scope: "c")
                sync.handlePin(Data(body.utf8), from: memberID, instance: "m")
            }
            advertise()
            try await settlePinTasks()
            var wrong = item(1, rev: 1)
            wrong.text = "different payload"
            sync.handlePin(Data(P.deltaMessage(i: [wrong]).utf8), from: memberID, instance: "m")
            advertise()
            try await settlePinTasks()
            XCTAssertEqual(wants, [[expected.id]])
            expected.text += " changed"
            advertise()
            try await settlePinTasks()
            XCTAssertEqual(wants, [[expected.id], [expected.id]])
        }
    }

    func testPinSyncInflightWantUsesSinglePeerUntilRecordArrives() async throws {
        try await withGroup(secondPeer: true) { sync, _, _ in
            let record = item(1, rev: 4)
            let data = Data(P.indexMessage(P.State(i: [record]), scope: "c").utf8)
            var targets: [String] = []
            sync.pinSendOverride = { bytes, target in
                if P.parseBody(bytes)?.type == "delta", let target { targets.append(target) }
            }
            sync.handlePin(data, from: memberID, instance: "first")
            sync.handlePin(data, from: secondPeerID, instance: "second")
            try await settlePinTasks()
            XCTAssertEqual(targets, [memberID])

            // A mismatching arrival lifts the single-peer reservation but
            // suppresses that same hash from the original peer.
            sync.handlePin(Data(P.deltaMessage(i: [item(1)]).utf8), from: memberID, instance: "first")
            sync.handlePin(data, from: secondPeerID, instance: "second")
            try await settlePinTasks()
            XCTAssertEqual(targets, [memberID, secondPeerID])
        }
    }

    func testPinSyncPeerKRequiresCurrentEpochAndActiveRoster() async throws {
        try await withGroup { sync, defaults, original in
            defaults.set(true, forKey: PolaSettings.K.pinSyncSecrets)
            let digest = Data(P.digestMessage(P.State(), kEnabled: true).utf8)
            let outsider = String(repeating: "c", count: 32)
            sync.handlePin(digest, from: outsider, instance: "outsider")
            sync.handlePin(digest, from: memberID, instance: "member")
            XCTAssertEqual(sync.pinPeerK, [memberID: 1])
            let wrap = try original.deviceKeys().wrap
            var rekey = V3.MailboxMsg(kind: "rekey", roomID: original.roomID, deviceID: ownerID, keyEpoch: 2, rosterRev: 2)
            try rekey.seal(wrapKey: wrap, plaintext: V3.mailboxPlaintext(kind: "rekey", epoch: 2, rev: 2,
                           groupSecret: V3.random(32), roster: original.roster, issuedBy: ownerID, ts: 1))
            sync.applyMailbox([rekey], wrapKey: wrap)
            XCTAssertTrue(sync.pinPeerK.isEmpty)
            sync.handlePin(digest, from: memberID, instance: "member")
            XCTAssertEqual(sync.pinPeerK, [memberID: 2])

            var roster = V3.MailboxMsg(kind: "roster", roomID: original.roomID, deviceID: ownerID, keyEpoch: 2, rosterRev: 3)
            try roster.seal(wrapKey: wrap, plaintext: V3.mailboxPlaintext(kind: "roster", epoch: 2, rev: 3,
                            groupSecret: nil, roster: Array(original.roster.prefix(1)), issuedBy: ownerID, ts: 1))
            sync.applyMailbox([roster], wrapKey: wrap)
            sync.handlePin(digest, from: memberID, instance: "member")
            XCTAssertTrue(sync.pinPeerK.isEmpty)
        }
    }

    func testPinSyncDeterministicCapConvergesAndQuarantinesEvictions() {
        let a = P.State(i: (1...400).map { item($0, rev: 1) })
        let b = P.State(i: (401...501).map { item($0, rev: 2) })
        let (ab, _) = P.merge(a, b, nowMS: 10, kEnabled: false)
        let (ba, drops) = P.merge(b, a, nowMS: 10, kEnabled: false)
        XCTAssertEqual(ab.i.filter { (1...400).contains(Int($0.text.dropFirst(7)) ?? -1) }.count, 400)
        XCTAssertEqual(ba.i.filter { (401...501).contains(Int($0.text.dropFirst(7)) ?? -1) }.count, 101)
        XCTAssertEqual(ba.i.count, P.maxItems)
        XCTAssertEqual(ab.i.count, P.maxItems)
        XCTAssertEqual(drops.count, 101)
        XCTAssertTrue(drops.allSatisfy { $0.type == "i" && $0.reason == "limit_exceeded" })
        let batch = P.applyBatch(local: a, b, nowMS: 10, kEnabled: false)
        XCTAssertFalse(batch.triggered)
        XCTAssertEqual(batch.deletions, 0)
        XCTAssertEqual(batch.state.i.filter { (1...400).contains(Int($0.text.dropFirst(7)) ?? -1) }.count, 400)
    }

    func testPinSyncCumulativeBulkDeletesQuarantineAcrossBatches() async throws {
        try await withGroup { sync, _, _ in
            let live = (1...20).map { item($0) }
            sync.pinboardOverride?.applySync(P.State(i: live))
            let tombs = live.prefix(6).map { P.tombstone($0, rev: 2, by: ownerID) }
            for batch in [tombs.prefix(3), tombs.suffix(3)] {
                sync.handlePin(Data(P.deltaMessage(i: Array(batch)).utf8), from: memberID, instance: "m")
            }
            XCTAssertEqual(sync.pinboardOverride?.items.count, 17)
            XCTAssertEqual(sync.pinGate?.quarantined, Array(tombs.suffix(3)))

            var window: [P.DeletionEvent] = []
            let first = P.applyBatchWindowed(local: P.State(i: live), P.State(i: Array(tombs.prefix(3))),
                                             nowMS: 1_000, kEnabled: false, window: &window)
            let second = P.applyBatchWindowed(local: first.state, P.State(i: Array(tombs.suffix(3))),
                                              nowMS: 1_001 + P.bulkGateWindowMS, kEnabled: false, window: &window)
            XCTAssertFalse(second.triggered)
            XCTAssertEqual(second.state.i.filter { !$0.del }.count, 14)
        }
    }

    func testOCRWritesConcealedMarker() throws {
        let pb = NSPasteboard.withUniqueName()
        defer { pb.releaseGlobally() }
        DrawerController.writeOCRText("recognized text", to: pb)
        XCTAssertEqual(pb.string(forType: .string), "recognized text")
        XCTAssertNil(pb.data(forType: .init("org.nspasteboard.ConcealedType")))
        pb.clearContents()
        DrawerController.writeOCRText("password: secret-token-123", to: pb)
        XCTAssertEqual(pb.data(forType: .init("org.nspasteboard.ConcealedType")), Data())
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
            XCTAssertEqual(sent.count, 2)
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
            sync.handlePin(want, from: memberID, instance: "m")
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

    func testLockedPinboardRejectsVaultImportAndSyncMerge() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let vault = PinboardVault(directory: dir, keyBackend: nil)
        Pinboard(vault: vault).pin(text: "preserve original", title: "sample", group: "常用")
        let before = try Data(contentsOf: vault.dataURL)
        try PinboardVault.writeSecure(V3.random(32), to: vault.keyURL)
        let board = Pinboard(vault: vault)
        XCTAssertTrue(board.isLocked)
        var deletionWindow: [P.DeletionEvent] = []
        XCTAssertThrowsError(try board.mergeSync(P.State(), kEnabled: true, deletionWindow: &deletionWindow)) {
            XCTAssertEqual($0 as? P.VaultError, .locked)
        }
        do {
            try await board.importVault(from: dir.appendingPathComponent("unused.pcvault"), passphrase: "fixture pass")
            XCTFail("locked import succeeded")
        } catch {
            XCTAssertEqual(error as? P.VaultError, .locked)
        }
        XCTAssertEqual(try Data(contentsOf: vault.dataURL), before)
    }

    func testVaultImportRejectsBulkDeleteGateWithoutApplyingAnything() async throws {
        let board = Pinboard(vault: nil)
        let by = String(repeating: "a", count: 32)
        func item(_ n: Int, rev: Int64) -> P.Item {
            P.Item(id: String(format: "%08x-0000-4000-8000-000000000000", n), rev: rev,
                   by: by, gid: "common", text: "record \(n)")
        }
        let local = P.State(i: (1...400).map { item($0, rev: 1) })
        let incoming = (401...501).map { item($0, rev: 2) }
        board.applySync(local)
        var payload = plain()
        payload.i = incoming
        let file = try await P.runVaultWork { [payload] in try P.exportVault(payload, passphrase: "fixture pass") }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        try file.write(to: url)
        do {
            try await board.importVault(from: url, passphrase: "fixture pass")
            XCTFail("import bypassed the capacity gate")
        } catch {
            XCTAssertEqual(error as? P.VaultError, .capacity)
        }
        XCTAssertEqual(board.syncState(), local)
    }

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
