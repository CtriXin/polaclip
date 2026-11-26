import Foundation
import ImageIO
import UniformTypeIdentifiers
import Security

@MainActor
struct Track3Tests {
    let iosRoot: String

    private let prefs = UserDefaults(suiteName: "polaclip.track3.tests.\(UUID())")!

    func run() async -> Suite {
        let s = Suite("Track3Tests")
        testIntentAuthenticationAndConcealedPolicy(s)
        testTimestampSkewAtInt64Bounds(s)
        testKeychainUpdateBeforeAdd(s)
        testSecureEraseClearsSharedHistory(s)
        testNotSecretHMACAndLegacyCleanup(s)
        testDefaultProjectConfigDisablesPiPAudioAndOmitsAudioBackgroundMode(s)
        testShareExtensionRejectsFileURLAndOversizedImage(s)
        testScreenshotAndVaultAuthorization(s)
        testIOSPinSyncWindowedBulkDeleteAndCapQuarantine(s)
        await testIOSBadCredentialsKeepsHistoryAndLeaveFailurePreservesKeysWithPrompt(s)
        testIndexFloorDiffAndSecretDeltaTarget(s)
        testQuarantinedFloorRetryAndLocalKeep(s)
        testPinSyncTombstoneFloorsPersistAndConstrainEdits(s)
        testImportCapsPreserveOtherScopes(s)
        await testVaultPassphraseFileLimitsAndBackgroundKDF(s)
        return s
    }

    private func source(_ path: String) -> String {
        (try? String(contentsOfFile: iosRoot + "/" + path, encoding: .utf8)) ?? ""
    }

    private func testIntentAuthenticationAndConcealedPolicy(_ s: Suite) {
        let sourceText = source("PolaClip/Intents/PolaClipIntents.swift")
        let intents = sourceText.components(separatedBy: ": AppIntent {").dropFirst()
        s.check(intents.count == 2 && intents.allSatisfy {
            $0.contains("authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication")
        }, "testIntentAuthenticationAndConcealedPolicy: every AppIntent requires local authentication")
        let branding = #"(?i)\b(iPhone|iPad|Mac|iOS|Apple|Siri|Watch)\b"#
        let metadata = sourceText.split(separator: "\n").filter {
            $0.contains("var title:") || $0.contains("IntentDescription(") || $0.contains("phrases:") || $0.contains("shortTitle:")
        }
        s.check(metadata.allSatisfy {
            $0.range(of: branding, options: .regularExpression) == nil
        }, "testIntentAuthenticationAndConcealedPolicy: zero Apple trademarks in AppIntent metadata")
        let clipboard = String(intents.first ?? "")
        let concealed = clipboard.range(of: "guard !PolaClipSyncClient.isConcealed(pb)")
        let payload = clipboard.range(of: "if let text = pb.string")
        s.check(concealed.map { lhs in payload.map { lhs.lowerBound < $0.lowerBound } ?? false } == true,
                "testIntentAuthenticationAndConcealedPolicy: shortcut rejects concealed items before reading")
        s.check(source("PolaClip/Views/PolaroidFeedView.swift").contains("PolaClipSyncClient.isConcealed(.general)")
                && source("Shared/PolaClipSyncClient.swift").contains("item[concealedPasteboardType] = Data()"),
                "testIntentAuthenticationAndConcealedPolicy: foreground checks the same marker that sensitive copies write")
    }

    private func testTimestampSkewAtInt64Bounds(_ s: Suite) {
        s.eq(V3.timestampSkew(Int64.min, now: Int64.max), Int64.min, "testTimestampSkewAtInt64Bounds: saturate negative")
        s.eq(V3.timestampSkew(Int64.max, now: Int64.min), Int64.max, "testTimestampSkewAtInt64Bounds: saturate positive")
        s.check(!V3.skewOK(Int64.min, now: 1) && !V3.skewOK(Int64.max, now: -1),
                "testTimestampSkewAtInt64Bounds: both extremes rejected")
        s.check(V3.skewOK(Int64.max, now: Int64.max - 60) && !V3.skewOK(Int64.max, now: Int64.max - 61),
                "testTimestampSkewAtInt64Bounds: boundary remains inclusive")
    }

    private func testKeychainUpdateBeforeAdd(_ s: Suite) {
        let old = Data([1]), replacement = Data([2])
        var stored = old, events: [String] = []
        let failure = PolaClipKeychain.writeData(replacement, account: "test", update: { _, _ in
            events.append("update"); return errSecInteractionNotAllowed
        }, add: { _, _ in events.append("add"); return errSecSuccess })
        s.check(!failure && stored == old && events == ["update"], "testKeychainUpdateBeforeAdd: failed update preserves old value")
        events = []
        let added = PolaClipKeychain.writeData(replacement, account: "test", update: { _, _ in
            events.append("update"); return errSecItemNotFound
        }, add: { (q, _) in
            events.append("add")
            let attributes = q as NSDictionary
            stored = attributes[kSecValueData] as? Data ?? Data()
            return (attributes[kSecAttrAccessible] as? String) == (kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly as String)
                ? errSecSuccess : errSecParam
        })
        s.check(added && stored == replacement && events == ["update", "add"], "testKeychainUpdateBeforeAdd: add only if missing, device-only")
    }

    private func testSecureEraseClearsSharedHistory(_ s: Suite) {
        let store = PinboardStore(vault: nil, prefs: prefs, sharedDefaults: prefs)
        PolaClipSharedStore.remember(.init(id: 3, kind: "text", text: "before erase", device: "test"), defaults: prefs)
        s.check(!PolaClipSharedStore.recent(defaults: prefs).isEmpty && store.secureErase()
                && PolaClipSharedStore.recent(defaults: prefs).isEmpty,
                "testSecureEraseClearsSharedHistory: secure erase clears App Group history")
    }

    private func testNotSecretHMACAndLegacyCleanup(_ s: Suite) {
        var stored: Data?
        let first = NotSecretOverrides.loadKey(read: { stored }, create: { stored = $0; return $0 })
        let again = NotSecretOverrides.loadKey(read: { stored }, create: { _ in nil })
        s.check(first?.count == 32 && first == again, "testNotSecretHMACAndLegacyCleanup: generated key is reused")
        let a = Data(repeating: 1, count: 32), b = Data(repeating: 2, count: 32)
        let text = "模拟口令"
        let preimage = Data(("POLACLIP-NOT-SECRET\n" + text).utf8)
        let tag = NotSecretOverrides.tag("  " + text + "\n", key: a)
        s.eq(tag, V3.b64u(V3.hmac(a, preimage)), "testNotSecretHMACAndLegacyCleanup: contextual keyed digest, trimmed UTF-8")
        s.check(tag != V3.b64u(V3.sha256(Data(text.utf8))) && tag != NotSecretOverrides.tag(text, key: b),
                "testNotSecretHMACAndLegacyCleanup: distinct from plain SHA256 and a different device key")
        let suite = "track3.\(UUID())"
        let prefs = UserDefaults(suiteName: suite)!
        defer { prefs.removePersistentDomain(forName: suite) }
        NotSecretOverrides.legacyKeys.forEach { prefs.set(["old"], forKey: $0) }
        NotSecretOverrides.removeLegacyPreferences(prefs)
        s.check(NotSecretOverrides.legacyKeys.allSatisfy { prefs.object(forKey: $0) == nil },
                "testNotSecretHMACAndLegacyCleanup: removes legacy defaults")
    }

    private func testDefaultProjectConfigDisablesPiPAudioAndOmitsAudioBackgroundMode(_ s: Suite) {
        let root = URL(fileURLWithPath: iosRoot), base = root.appendingPathComponent("PolaClip/Info.plist")
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        let project = source("project.yml")
        s.check(!project.contains("POLACLIP_ENABLE_PIP_AUDIO")
                && !source("Base.xcconfig").split(separator: "\n").contains { $0.trimmingCharacters(in: .whitespaces).hasPrefix("POLACLIP_ENABLE_PIP_AUDIO =") },
                "testDefaultProjectConfigDisablesPiPAudioAndOmitsAudioBackgroundMode: opt-in is unset")
        s.check(!source("PolaClip/Info.plist").contains("<string>audio</string>"),
                "testDefaultProjectConfigDisablesPiPAudioAndOmitsAudioBackgroundMode: source plist omits audio")
        for (conditions, expected) in [("DEBUG", nil), ("DEBUG POLACLIP_ENABLE_PIP_AUDIO", ["audio"])] as [(String, [String]?)] {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/bin/bash")
            process.arguments = [root.appendingPathComponent("scripts/prepare-app-info.sh").path, base.path, file.path, conditions]
            do {
                try process.run()
                process.waitUntilExit()
                let plist = try PropertyListSerialization.propertyList(from: Data(contentsOf: file), format: nil) as? [String: Any]
                s.check(process.terminationStatus == 0 && plist?["UIBackgroundModes"] as? [String] == expected,
                        "testDefaultProjectConfigDisablesPiPAudioAndOmitsAudioBackgroundMode: \(conditions)")
            } catch { s.check(false, "testDefaultProjectConfigDisablesPiPAudioAndOmitsAudioBackgroundMode: \(error)") }
        }
    }

    private func item(_ n: Int, rev: Int64 = 100, secret: Bool = false) -> PinItem {
        PinItem(id: String(format: "%08x-0000-4000-8000-000000000000", n), rev: rev,
                by: String(repeating: "a", count: 32), gid: secret ? "secret" : "common",
                title: "", text: "test \(n)", secret: secret, cat: 1, ord: 1)
    }

    private func testShareExtensionRejectsFileURLAndOversizedImage(_ s: Suite) {
        let name = "testShareExtensionRoutesImagesAndDownscalesOversizedPNG"
        func rejection<T>(_ block: () throws -> T) -> SharePayloadValidation.Rejection? {
            do { _ = try block(); return nil } catch { return error as? SharePayloadValidation.Rejection }
        }
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        s.eq(rejection { try SharePayloadValidation.webURL(file) }, .nonWebURL, "\(name): rejects file scheme")
        let https = URL(string: "https://example.com/")!
        s.eq(try? SharePayloadValidation.webURL(https), https, "\(name): accepts HTTPS")
        do {
            let big = Data(count: V3.maxRawBytes + 1)
            try big.write(to: file)
            s.eq(rejection { try SharePayloadValidation.imageSource(file: file) }, .imageTooLarge, "\(name): raw file cap is enforced before decode")
            s.eq(rejection { try SharePayloadValidation.imageSource(data: big) }, .imageTooLarge, "\(name): rejects oversized bytes")

            // A small, valid 8193×1 PNG exercises actual ImageIO metadata without a large bitmap.
            let width = 8_193
            let colors = CGColorSpaceCreateDeviceGray()
            let context = CGContext(data: nil, width: width, height: 1, bitsPerComponent: 8, bytesPerRow: width,
                                    space: colors, bitmapInfo: CGImageAlphaInfo.none.rawValue)!
            let png = NSMutableData()
            let dest = CGImageDestinationCreateWithData(png, UTType.png.identifier as CFString, 1, nil)!
            CGImageDestinationAddImage(dest, context.makeImage()!, nil)
            s.check(CGImageDestinationFinalize(dest), "\(name): writes pixel-limit fixture")
            try (png as Data).write(to: file)
            let share = source("PolaClipShare/ShareViewController.swift")
            s.check(share.contains("hasItemConformingToTypeIdentifier(UTType.image.identifier)")
                    && share.contains("registeredTypeIdentifiers.first(where: { UTType($0)?.conforms(to: .image) == true })"),
                    "\(name): an item conforming to public.image and public.file-url takes image branch")
            s.check(share.contains("jpegData(compressionQuality") && share.contains("\"image/jpeg\"")
                    && share.contains("kCGImageSourceThumbnailMaxPixelSize: 2_048"),
                    "\(name): oversized PNG falls back to bounded JPEG")
        } catch { s.check(false, "\(name): \(error)") }
    }

    private func testScreenshotAndVaultAuthorization(_ s: Suite) {
        let screenshot = source("PolaClip/Intents/PolaClipIntents.swift").components(separatedBy: "struct SendLatestScreenshotIntent").last ?? ""
        let guardIndex = screenshot.range(of: "guard ScreenshotCollector.isEnabled")?.lowerBound
        s.check(guardIndex.map { start in
            ["file.data", "requestAuthorizationIfNeeded()", "fetchLatestScreenshotData", "sync.send("].allSatisfy {
                screenshot.range(of: $0).map { start < $0.lowerBound } ?? false
            }
        } == true && screenshot.contains("截图同步已关闭"), "testScreenshotIntentHonorsCollectionToggle: guard precedes every input read or send")

        let views = source("PolaClip/Views/PinboardViews.swift")
        let restore = views.components(separatedBy: "private func restore(_ passphrase").last ?? ""
        let auth = restore.range(of: "await access.authorize")
        let decode = restore.range(of: "PinboardBackup.restore")
        s.check(auth.map { a in decode.map { a.lowerBound < $0.lowerBound } ?? false } == true && restore.contains(".allowsAction else"),
                "testVaultImportRequiresAuthorizationBeforeDecrypt: authorization precedes import")
        let access = source("PolaClip/Pinboard/PinboardAccess.swift")
        let gate = PinboardAuthGate(mode: .always)
        s.check(gate.decision(now: Date(), capability: .none, fresh: true) == .allowUnprotected
                && access.contains(".passcodeNotSet { done.resume(returning: .unprotected) }")
                && access.contains("var allowsAction: Bool { self != .denied }")
                && views.contains("导出常驻库密钥\", fresh: true)).allowsAction"),
                "testVaultSecretExportAllowsNoPasscode: no passcode permits encrypted export")
    }

    private func testIOSPinSyncWindowedBulkDeleteAndCapQuarantine(_ s: Suite) {
        let name = "testIOSPinSyncWindowedBulkDeleteAndCapQuarantine"
        let live = (1...16).map { item($0) }
        let local = PinboardSnapshot(items: live)
        let tombs = live.map { $0.tombstone(rev: 200, by: $0.by) }
        let (first, events) = PinSyncCore.applyBatchWindowed(local, .init(items: Array(tombs.prefix(4))),
                                                           now: 200, k: false, window: [])
        let next = PinboardSnapshot(items: Array(tombs[4..<6]))
        let (held, unchanged) = PinSyncCore.applyBatchWindowed(first.state, next, now: 600_200, k: false, window: events)
        s.check(!first.triggered && events.count == 4 && held.triggered && held.deletions == 2
                && held.state == first.state && events == unchanged, "\(name): cumulative boundary holds second batch")
        let (expired, _) = PinSyncCore.applyBatchWindowed(first.state, next, now: 600_201, k: false, window: events)
        s.check(!expired.triggered && expired.state.liveItems.count == 10, "\(name): window expires after boundary")

        let capped = PinboardSnapshot(items: (1...400).map { item($0) })
        let pushes = PinboardSnapshot(items: (401...501).map { item($0, rev: 200) })
        let capHeld = PinSyncCore.applyBatch(capped, pushes, now: 300, k: false)
        s.check(!capHeld.triggered && capHeld.deletions == 0 && capHeld.state.liveItems.count == 400
                && capHeld.deferred == nil && capHeld.quarantined.isEmpty
                && capHeld.drops.filter { $0.reason == "limit_exceeded" }.count == 101,
                "\(name): cap preserves local live items and drops excess incoming")
        let replay = PinSyncCore.applyBatchWindowed(capped, pushes, now: 350, k: false, window: [],
                                                   deferred: capHeld.deferred.map { [$0] } ?? []).0
        s.check(!replay.triggered && replay.state.liveItems.count == 400, "\(name): replay of excess live records does not prompt again")
    }

    private func testIOSBadCredentialsKeepsHistoryAndLeaveFailurePreservesKeysWithPrompt(_ s: Suite) async {
        let name = "testIOSBadCredentialsKeepsHistoryAndLeaveFailurePreservesKeysWithPrompt"
        let client = source("Shared/PolaClipSyncClient.swift")
        s.check(client.contains("V3SyncEngine.clearsHistory(for: reason)") &&
                !V3SyncEngine.clearsHistory(for: V3SyncEngine.badCredentials) &&
                !V3SyncEngine.clearsHistory(for: V3Migration.notice) &&
                V3SyncEngine.clearsHistory(for: V3SyncEngine.leftMessage) &&
                V3SyncEngine.clearsHistory(for: V3SyncEngine.kickedMessage),
                "\(name): actual client gate preserves history on bad credentials and migration")
        let view = source("PolaClip/Views/QRPairingView.swift")
        s.check(view.contains("case .failed: showLeaveFailure = true") && view.contains("Text(V3SyncEngine.leaveFailed)"),
                "\(name): failed result opens a retry prompt")
        for status in [500, 200, 403] {
            let capture = LeaveCapture()
            guard let server = TestHTTPServer(bindAll: false, handler: { request in
                capture.append(request)
                if request.path.hasSuffix("/devices/leave") {
                    return (status, Data((status == 403 ? "{\"error\":\"revoked\"}" : "{}").utf8))
                }
                return (200, Data("{}".utf8))
            }) else { s.check(false, "\(name): cannot start HTTP fixture"); return }
            defer { server.stop() }
            let id = String(repeating: "a", count: 32), owner = String(repeating: "b", count: 32)
            let grant = V3.Grant(roomID: String(repeating: "c", count: 32), relay: "http://127.0.0.1:\(server.port)", hub: "",
                                 deviceID: id, deviceSecret: Data(repeating: 1, count: 32), keyEpoch: 1, rosterRev: 1,
                                 groupSecret: Data(repeating: 2, count: 32),
                                 roster: [.init(deviceID: id, name: "member", platform: "ios", role: "member"),
                                          .init(deviceID: owner, name: "owner", platform: "macos", role: "owner")],
                                 ownerDeviceID: owner, issuedAt: 0)
            let store = V3MemoryStore()
            let original = V3GroupState(grant: grant)
            _ = store.save(original)
            PolaClipSharedStore.remember(.init(id: 1, kind: "text", text: "before leave", device: "test"), defaults: prefs)
            let engine = V3SyncEngine(store: store, defaults: prefs, deviceName: "test")
            let outcome = await engine.leave()
            let requests = capture.requests
            s.eq(requests.map { $0.path.components(separatedBy: "/api/").last }, ["clip", "devices/leave"],
                 "\(name): authenticated clip is first with HTTP \(status)")
            if status == 500 {
                s.check(outcome == .warning(V3SyncEngine.leaveFailed) && store.load() == nil && engine.group == nil &&
                        engine.lastActionMessage == V3SyncEngine.leaveFailed && PolaClipSharedStore.recent(defaults: prefs).isEmpty,
                        "\(name): unreachable relay wipes keys/history and reports failure")
            } else {
                s.check(outcome == .left && store.load() == nil && engine.group == nil &&
                        PolaClipSharedStore.recent(defaults: prefs).isEmpty, "\(name): HTTP \(status) wipes keys and history")
            }
            if let request = requests.first { testIOSAuthenticatedLeaveEnvelopeAndDevicesLeftHint(s, request: request, group: original) }
        }
    }

    private func testIOSAuthenticatedLeaveEnvelopeAndDevicesLeftHint(_ s: Suite, request: TestHTTPServer.Request, group: V3GroupState) {
        let name = "testIOSAuthenticatedLeaveEnvelopeAndDevicesLeftHint"
        do {
            guard let e = V3.parseEnvelope(request.body) else { throw V3.Failure.format }
            let clear = try e.open(contentKey: group.groupKeys().content)
            let (header, body) = try V3.parseInner(clear, metaKind: e.metaKind, ephemeral: e.ephemeral)
            let payload = V3.parseObject(body)
            let message = "POLA3-LEAVE\n\(group.roomID)\n\(group.deviceID)\n\(group.epoch)"
            let proof = V3.b64u(V3.hmac(try group.deviceKeys().wrap, Data(message.utf8)))
            s.check(e.metaKind == "text" && e.ephemeral && e.ttlSeconds == 60 && e.targetDeviceID == group.ownerDeviceID
                    && header.kind == "leave" && header.mime == nil && V3.int(payload?["v"]) == 3
                    && payload?["device_id"] as? String == group.deviceID && V3.int(payload?["epoch"]) == Int64(group.epoch)
                    && payload?["proof"] as? String == proof && payload?.count == 4,
                    "\(name): captures and independently opens owner-directed leave and verifies HMAC")

            var third = group
            third.deviceID = String(repeating: "d", count: 32)
            third.roster.append(.init(deviceID: third.deviceID, name: "other", platform: "ios", role: "member"))
            let store = V3MemoryStore()
            _ = store.save(third)
            let member = V3SyncEngine(store: store, defaults: prefs, deviceName: "test")
            var callbacks = 0
            member.onControl = { _, _, _ in callbacks += 1 }
            member.onText = { _, _ in callbacks += 1 }
            member.onImage = { _, _, _ in callbacks += 1 }
            member.onEphemeral = { _, _, _, _ in callbacks += 1 }
            var mistargeted = e
            mistargeted.targetDeviceID = third.deviceID
            try mistargeted.seal(contentKey: group.groupKeys().content, nonce: V3.random(12), inner: clear)
            member.receive(e.marshal(), via: .relay)
            member.receive(mistargeted.marshal(), via: .relay)
            member.updateDevices([], left: group.deviceID)
            s.check(callbacks == 0 && member.relayReportedLeft == [group.deviceID] && store.load() == third,
                    "\(name): member silently discards leave and keeps the roster after relay hint")
        } catch { s.check(false, "\(name): \(error)") }
    }

    private func testIndexFloorDiffAndSecretDeltaTarget(_ s: Suite) {
        let common = item(1, rev: 30), secret = item(2, secret: true), remote = item(3, rev: 15)
        let state = PinboardSnapshot(items: [common, secret], fc: 20, fk: 10)
        let index = PinSyncCore.index(state, scope: "c")
        let versions = PinSyncCore.versions(index["i"])
        let legacy = [[common.id, common.rev, common.by, 0] as [Any]]
        s.check(index["f"] as? Int64 == 20 && versions?[common.id] == common.version
                && PinSyncCore.versions(legacy) == nil,
                "testIndexFloorDiffAndSecretDeltaTarget: five columns, floor, reject short tuple")
        let diff = PinSyncCore.indexDiff(state, scope: "c", remoteG: [:], remoteI: [remote.id: remote.version],
                                         remoteFloor: 40, now: 100, blocked: [])
        s.check(!diff.shouldSend && diff.want.isEmpty && diff.items.isEmpty,
                "testIndexFloorDiffAndSecretDeltaTarget: max floor filters both directions")
        let floorOnly = PinSyncCore.indexDiff(.init(fc: 20), scope: "c", remoteG: [:], remoteI: [:],
                                              remoteFloor: 10, now: 100, blocked: [])
        s.check(floorOnly.shouldSend && floorOnly.floor == 20 && floorOnly.items.isEmpty,
                "testIndexFloorDiffAndSecretDeltaTarget: newer floor triggers a floor-only delta")
        let broadcast = PinSyncCore.deltaChunks(groups: [], items: [common, secret], fc: 20, fk: 10).messages
        let targeted = PinSyncCore.deltaChunks(groups: [], items: [common, secret], fc: 20, fk: 10, secretTarget: true).messages
        s.check(broadcast.first.flatMap(V3.parseObject)?["fk"] == nil
                && targeted.first.flatMap(V3.parseObject)?["fk"] as? Int64 == 10
                && (broadcast.first.flatMap(V3.parseObject)?["i"] as? [[String: Any]])?.count == 1,
                "testIndexFloorDiffAndSecretDeltaTarget: broadcasts exclude secret item and floor")
        let chunks = PinSyncCore.deltaChunks(groups: [], items: Array(repeating: common, count: 65), cap: 350)
        s.check(chunks.messages.count == 65 && [63, 64].allSatisfy {
            V3.parseObject(chunks.messages[$0])?["more"] as? Bool == false
        }, "testIndexFloorDiffAndSecretDeltaTarget: 65 messages are split into batches of 64 and 1")
    }

    private func testQuarantinedFloorRetryAndLocalKeep(_ s: Suite) {
        let before = PinboardSnapshot(items: (1...6).map { item($0) })
        let incoming = PinboardSnapshot(fc: 100)
        let first = PinSyncCore.applyBatch(before, incoming, now: 100, k: true)
        let replay = PinSyncCore.applyBatch(first.state, incoming, now: 100, k: true, quarantine: first.quarantined)
        s.check(first.quarantined.count == 6 && replay.quarantined.isEmpty && replay.state == first.state,
                "testQuarantinedFloorRetryAndLocalKeep: repeated held floor cannot delete items or duplicate a prompt")
        let st = PinboardStore(vault: nil, prefs: prefs, sharedDefaults: prefs)
        _ = st.applyRemote(PinSyncCore.merge(.init(), before, now: 100, k: true))
        s.check(st.resolveDeletes(first.quarantined, keep: true, syncSecrets: true)
                && st.items.count == 6 && st.items.allSatisfy { $0.rev > 100 },
                "testQuarantinedFloorRetryAndLocalKeep: keep advances same-revision live items above the held floor")
    }

    private func testPinSyncTombstoneFloorsPersistAndConstrainEdits(_ s: Suite) {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let vault = PinboardVault(directory: url, keyStore: MemoryKeyStore())
        let st = PinboardStore(vault: vault, prefs: prefs, sharedDefaults: prefs)
        let floors = PinSyncCore.merge(.init(), .init(fc: 110, fk: 120), now: 100, k: true)
        s.check(st.applyRemote(floors), "testPinSyncTombstoneFloorsPersistAndConstrainEdits: store floor-only merge")
        let reopened = PinboardStore(vault: vault, prefs: prefs, sharedDefaults: prefs)
        reopened.syncTime = { 100 }
        let snap = reopened.exportSnapshot()
        s.check(snap?.fc == 110 && snap?.fk == 120, "testPinSyncTombstoneFloorsPersistAndConstrainEdits: both floors survive reopen")
        s.eq(reopened.pin(text: "local", title: "", gid: "secret").item?.rev, 121,
             "testPinSyncTombstoneFloorsPersistAndConstrainEdits: new secret starts above its floor")
    }

    private func testImportCapsPreserveOtherScopes(_ s: Suite) {
        let st = PinboardStore(vault: nil, prefs: prefs, sharedDefaults: prefs)
        let existing = (1...399).map { item($0, secret: true) }
        _ = st.applyRemote(PinSyncCore.merge(.init(), .init(items: existing), now: 100, k: true))
        let a = item(400), b = item(401)
        var backup = PinboardSnapshot(items: [b, a])
        backup.backupScopes = ["c"]
        let result = try? st.applyImport(backup).get()
        s.check(result?.added == 1 && result?.skipped == 1 && st.items.count == 400
                && st.item(a.id) != nil && st.item(b.id) == nil && st.items.filter(\.secret).count == 399,
                "testImportCapsPreserveOtherScopes: first ID wins remaining slot and uncovered secrets survive")
    }

    private func testVaultPassphraseFileLimitsAndBackgroundKDF(_ s: Suite) async {
        let pass = String(repeating: "👩🏽‍💻", count: 8)
        func error(_ body: () throws -> Void) -> PinboardBackupError? {
            do { try body(); return nil } catch { return error as? PinboardBackupError }
        }
        s.eq(error { try PinboardBackup.validateExportPassphrase(String(pass.dropLast()), confirmation: pass) },
             .weakPassphrase, "testVaultPassphraseFileLimitsAndBackgroundKDF: seven Unicode characters rejected")
        s.eq(error { try PinboardBackup.validateExportPassphrase(pass, confirmation: pass + "!") },
             .confirmationMismatch, "testVaultPassphraseFileLimitsAndBackgroundKDF: confirmation must match")
        let derive: PinboardBackup.DeriveKey = { _, _, _, _ in
            Thread.isMainThread ? nil : Data(repeating: 1, count: 32)
        }
        do {
            let data = try await PinboardBackup.export(.init(), passphrase: pass, confirmation: pass, deriveKey: derive)
            let opened = try await PinboardBackup.restore(data, passphrase: pass, deriveKey: derive)
            s.check(opened.items.isEmpty, "testVaultPassphraseFileLimitsAndBackgroundKDF: export and import invoke KDF off-main")
            var box = try JSONDecoder().decode(PinboardBackup.Container.self, from: data)
            box.iterations = 2_000_001
            let tooSlow = try JSONEncoder().encode(box)
            s.eq(error { _ = try PinboardBackup.open(tooSlow, passphrase: pass) }, .unsupported("iter 2000001"),
                 "testVaultPassphraseFileLimitsAndBackgroundKDF: rejects 2,000,001 rounds")
            let big = Data(count: PinboardBackup.maxFileBytes + 1)
            s.eq(error { _ = try PinboardBackup.open(big, passphrase: pass) }, .fileTooLarge,
                 "testVaultPassphraseFileLimitsAndBackgroundKDF: open enforces 64 MiB")
            let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: file) }
            try data.write(to: file)
            s.eq(try PinboardBackup.readFile(file), data, "testVaultPassphraseFileLimitsAndBackgroundKDF: reads normal file")
            let handle = try FileHandle(forWritingTo: file)
            try handle.truncate(atOffset: UInt64(big.count))
            try handle.close()
            s.eq(error { _ = try PinboardBackup.readFile(file) }, .fileTooLarge,
                 "testVaultPassphraseFileLimitsAndBackgroundKDF: URL preflight rejects over 64 MiB")
        } catch { s.check(false, "testVaultPassphraseFileLimitsAndBackgroundKDF: \(error)") }
    }
}


private final class LeaveCapture: @unchecked Sendable {
    private let lock = NSLock()
    private var captured: [TestHTTPServer.Request] = []

    var requests: [TestHTTPServer.Request] {
        lock.lock()
        defer { lock.unlock() }
        return captured
    }

    func append(_ request: TestHTTPServer.Request) {
        lock.lock()
        defer { lock.unlock() }
        captured.append(request)
    }
}
