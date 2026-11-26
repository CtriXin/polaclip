import Foundation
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
        testPiPAudioFollowsCompileCondition(s)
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

    private func testPiPAudioFollowsCompileCondition(_ s: Suite) {
        let root = URL(fileURLWithPath: iosRoot), base = root.appendingPathComponent("PolaClip/Info.plist")
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        for (conditions, expected) in [("DEBUG", nil), ("DEBUG POLACLIP_ENABLE_PIP_AUDIO", ["audio"])] as [(String, [String]?)] {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/bin/bash")
            process.arguments = [root.appendingPathComponent("scripts/prepare-app-info.sh").path, base.path, file.path, conditions]
            do {
                try process.run()
                process.waitUntilExit()
                let plist = try PropertyListSerialization.propertyList(from: Data(contentsOf: file), format: nil) as? [String: Any]
                s.check(process.terminationStatus == 0 && plist?["UIBackgroundModes"] as? [String] == expected,
                        "testPiPAudioFollowsCompileCondition: \(conditions)")
            } catch { s.check(false, "testPiPAudioFollowsCompileCondition: \(error)") }
        }
    }

    private func item(_ n: Int, rev: Int64 = 100, secret: Bool = false) -> PinItem {
        PinItem(id: String(format: "%08x-0000-4000-8000-000000000000", n), rev: rev,
                by: String(repeating: "a", count: 32), gid: secret ? "secret" : "common",
                title: "", text: "test \(n)", secret: secret, cat: 1, ord: 1)
    }

    private func testIndexFloorDiffAndSecretDeltaTarget(_ s: Suite) {
        let common = item(1, rev: 30), secret = item(2, secret: true), remote = item(3, rev: 15)
        let state = PinboardSnapshot(items: [common, secret], fc: 20, fk: 10)
        let index = PinSyncCore.index(state, scope: "c")
        let versions = PinSyncCore.versions(index["i"])
        let legacy = [[common.id, common.rev, common.by, 0] as [Any]]
        s.check(index["f"] as? Int64 == 20 && versions?[common.id] == common.version
                && PinSyncCore.versions(legacy)?[common.id]?.ch == "",
                "testIndexFloorDiffAndSecretDeltaTarget: five columns, floor, legacy fallback")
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
