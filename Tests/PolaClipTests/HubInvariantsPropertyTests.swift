import XCTest
import AppKit
import CryptoKit
@testable import PolaClip

/// Deterministic SplitMix64 PRNG so every property test explores hundreds of
/// randomized cases while remaining 100% reproducible in CI.
private struct SeededRNG {
    private var state: UInt64
    init(seed: UInt64) { self.state = seed }

    mutating func nextUInt64() -> UInt64 {
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }

    mutating func nextInt(_ upperBound: Int) -> Int {
        precondition(upperBound > 0)
        return Int(nextUInt64() % UInt64(upperBound))
    }

    mutating func nextDouble(_ lo: Double = 0, _ hi: Double = 1) -> Double {
        let u = Double(nextUInt64() >> 11) / Double(1 << 53)
        return lo + u * (hi - lo)
    }

    mutating func nextBool() -> Bool { (nextUInt64() & 1) == 1 }

    mutating func nextBytes(_ count: Int) -> Data {
        var d = Data(capacity: count)
        for _ in 0..<count { d.append(UInt8(nextUInt64() & 0xFF)) }
        return d
    }

    mutating func nextASCII(_ length: Int) -> String {
        let alphabet = Array("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_.")
        return String((0..<length).map { _ in alphabet[nextInt(alphabet.count)] })
    }

    mutating func nextHex32() -> String {
        let hex = Array("0123456789abcdef")
        return String((0..<32).map { _ in hex[nextInt(16)] })
    }
}

/// Property-based invariant suite turning every historical PolaClip regression
/// and Hub / Sync / Drawer / Cache / Trigger invariant into executable proofs.
/// See `INVARIANTS.md` for full bug-to-invariant traceability.
final class HubInvariantsPropertyTests: XCTestCase {

    // MARK: - INV-01: Remote Silent Sync & Echo Loop Immunity

    @MainActor
    func testProperty_RemoteSilentSyncAndEchoSuppression() {
        defer { ClipboardWatcher.remoteSuppression.clear() }
        var rng = SeededRNG(seed: 0x0101_0038)
        let localID = rng.nextHex32()
        let localName = "Mac-Local"

        // 1. Every Apple Universal Clipboard / RemoteSync marker UTI must classify as remote.
        let remoteMarkers: [String] = [
            ClipboardWatcher.remoteSyncMarkerType.rawValue,
            "com.apple.is-remote-clipboard",
            "com.apple.universal-clipboard",
            "com.apple.remote-clipboard",
            "com.apple.handoff"
        ]
        for trial in 0..<60 {
            let marker = remoteMarkers[trial % remoteMarkers.count]
            var types: [String] = ["public.utf8-plain-text", "public.png"]
            if rng.nextBool() { types.append("public.rtf") }
            types.insert(marker, at: rng.nextInt(types.count + 1))
            XCTAssertTrue(
                ClipboardWatcher.isRemoteClipboardPasteboard(types: Set(types)),
                "INV-01 violated: marker \(marker) was not detected as remote"
            )

            let localOnly: Set<String> = ["public.utf8-plain-text", "public.png", "public.tiff", "public.html", "public.file-url"]
            XCTAssertFalse(ClipboardWatcher.isRemoteClipboardPasteboard(types: localOnly))
        }

        // 2. Recorded remote hashes must remain suppressed within 30s TTL and never match unrelated hashes.
        for _ in 0..<80 {
            let h = "remote-\(rng.nextHex32())"
            let other = "local-\(rng.nextHex32())"
            ClipboardWatcher.recordRemoteHash(h)
            XCTAssertTrue(ClipboardWatcher.isRecentlyRemoteHash(h), "INV-01 violated: fresh remote hash not suppressed")
            XCTAssertFalse(ClipboardWatcher.isRecentlyRemoteHash(other), "INV-01 violated: unrelated hash false-positive")
        }

        // 3. IncomingRouter must NEVER accept self-echoes, non-target unicasts, blocked senders, or blank text.
        for _ in 0..<120 {
            let peerID = rng.nextHex32()
            let blocked = rng.nextBool() ? Set([peerID]) : Set<String>()
            let body = rng.nextASCII(1 + rng.nextInt(40))

            let selfEcho = IncomingClipFields(kind: "text", text: body, device: "Other", deviceID: localID)
            XCTAssertEqual(IncomingRouter.route(selfEcho, localDeviceID: localID, localDeviceName: localName), .ignoreSelf)

            let otherTarget = rng.nextHex32()
            if otherTarget != localID {
                let wrongTarget = IncomingClipFields(kind: "text", text: body, device: "Peer", deviceID: peerID, targetDeviceID: otherTarget)
                XCTAssertEqual(IncomingRouter.route(wrongTarget, localDeviceID: localID, localDeviceName: localName), .ignoreNotForMe)
            }

            let fromPeer = IncomingClipFields(kind: "text", text: body, device: "Peer", deviceID: peerID)
            let decision = IncomingRouter.route(fromPeer, localDeviceID: localID, localDeviceName: localName, blockedDeviceIDs: blocked)
            if blocked.contains(peerID) {
                XCTAssertEqual(decision, .ignoreBlocked)
            } else {
                XCTAssertEqual(decision, .text(body))
            }

            // Ephemeral / OTP clips NEVER enter ClipStore
            let otpFields = IncomingClipFields(kind: "otp", text: "Code: 482910", device: "Phone", deviceID: peerID, ttlSeconds: 45, ephemeral: true)
            let otpDecision = IncomingRouter.route(otpFields, localDeviceID: localID, localDeviceName: localName)
            let store = ClipStore(limit: 10)
            let sender = ClipSender(name: "Phone", id: peerID, platform: "android")
            XCTAssertNil(store.ingest(decision: otpDecision, sender: sender), "INV-01 violated: OTP leaked into ClipStore")
            XCTAssertTrue(store.items.isEmpty)
        }
    }

    // MARK: - INV-02: Feishu / WeChat / Web Clipboard Image Capture

    func testProperty_ClipboardImageSniffAndHTMLParsing() {
        var rng = SeededRNG(seed: 0x0202_0039)

        // 1. Header-only dimension parsing & PNG conversion must succeed for arbitrary valid images >= 8x8.
        for _ in 0..<25 {
            let w = 8 + rng.nextInt(96)
            let h = 8 + rng.nextInt(96)
            let png = makeSolidPNG(width: w, height: h)
            let dims = ClipboardWatcher.imageDimensions(data: png)
            XCTAssertEqual(Int(dims.width), w)
            XCTAssertEqual(Int(dims.height), h)
            XCTAssertNotNil(ClipboardWatcher.pngData(png))

            // Base64 HTML img extraction must recover valid image bytes for single & double quotes.
            let b64 = png.base64EncodedString()
            let q = rng.nextBool() ? "\"" : "'"
            let html = "<html><body><div><img class=\(q)lark\(q) src=\(q)data:image/png;base64,\(b64)\(q)/></div></body></html>"
            let extracted = ClipboardWatcher.extractImageFromHTML(html)
            XCTAssertNotNil(extracted, "INV-02 violated: failed to extract base64 image from HTML")
            if case .inlineBytes(let bytes) = extracted {
                XCTAssertEqual(ClipboardWatcher.imageDimensions(data: bytes), CGSize(width: w, height: h))
            } else {
                XCTFail("INV-02 violated: expected .inlineBytes from HTML base64 img")
            }
        }

        // 2. Tiny spacer pixels (<8x8) in HTML must be rejected (no Feishu tracking pixel spam).
        for size in 1...7 {
            let tiny = makeSolidPNG(width: size, height: size)
            let html = "<img src=\"data:image/png;base64,\(tiny.base64EncodedString())\">"
            XCTAssertNil(ClipboardWatcher.extractImageFromHTML(html), "INV-02 violated: \(size)x\(size) spacer image was accepted")
        }

        // 3. Random non-image strings/bytes must never crash imageDimensions or extractImageFromHTML.
        for _ in 0..<80 {
            let garbage = rng.nextBytes(1 + rng.nextInt(256))
            _ = ClipboardWatcher.imageDimensions(data: garbage)
            XCTAssertNil(ClipboardWatcher.extractImageFromHTML(rng.nextASCII(32)))
        }
    }

    // MARK: - INV-03: ClipStore Capacity, Dedup & Pin Preservation

    @MainActor
    func testProperty_ClipStorePinPreservationAndDedup() {
        var rng = SeededRNG(seed: 0x0303_0041)
        let sender = ClipSender(name: "TestMac", id: "dev-1", platform: "macos")

        for _ in 0..<40 {
            let limit = 3 + rng.nextInt(8)
            let store = ClipStore(limit: limit)
            var pinnedCards: [ClipItem] = []

            let pinCount = 1 + rng.nextInt(min(2, limit - 1))
            for p in 0..<pinCount {
                let text = "pinned-content-\(p)-\(rng.nextASCII(8))"
                let hash = ClipStore.hash(Data(ClipStore.normalizedTextForHash(text).utf8), kind: "text")
                let card = ClipItem(
                    kind: .text, text: text, imageURL: nil, sender: sender,
                    isRemote: false, contentHash: hash, pinGroup: "常用"
                )
                pinnedCards.append(card)
            }
            store.seed(pinnedCards)
            let pinnedIDs = Set(pinnedCards.map(\.id))

            // Flood with 3x limit unpinned copies + duplicate copies with varying whitespace/CRLF
            for step in 0..<(limit * 3) {
                let base = "ephemeral-\(step % (limit + 2))"
                let variant = rng.nextBool() ? "  \(base)\r\n " : base
                _ = store.addText(variant, sender: sender, isRemote: rng.nextBool())

                // Invariant 3a: count never exceeds limit
                XCTAssertLessThanOrEqual(store.items.count, limit, "INV-03a violated: store exceeded limit")

                // Invariant 3b: no duplicate contentHash ever exists in store
                let hashes = store.items.map(\.contentHash)
                XCTAssertEqual(hashes.count, Set(hashes).count, "INV-03b violated: duplicate contentHash in ClipStore")

                // Invariant 3c: EVERY pinned item survives arbitrary unpinned bursts
                let currentIDs = Set(store.items.map(\.id))
                for pid in pinnedIDs {
                    XCTAssertTrue(currentIDs.contains(pid), "INV-03c violated: pinned item evicted during unpinned burst")
                }
            }

            // Invariant 3d: pruneExpired never removes pinned items even when cutoff is in the distant future
            store.pruneExpired(olderThan: Date().addingTimeInterval(3600))
            let survivingIDs = Set(store.items.map(\.id))
            for pid in pinnedIDs {
                XCTAssertTrue(survivingIDs.contains(pid), "INV-03d violated: pruneExpired deleted pinned item")
            }
        }
    }

    // MARK: - INV-04: CacheHealthManager Strict Whitelist & Hard Byte Ceiling

    func testProperty_CacheHealthWhitelistAndByteCeiling() throws {
        var rng = SeededRNG(seed: 0x0404_0041)
        let fm = FileManager.default

        for trial in 0..<25 {
            let root = fm.temporaryDirectory.appendingPathComponent("polaclip-prop-cache-\(trial)-\(UUID().uuidString)", isDirectory: true)
            let cacheDir = root.appendingPathComponent("Caches", isDirectory: true)
            let vaultDir = root.appendingPathComponent("ApplicationSupport/PolaClip/Pinboard", isDirectory: true)
            try fm.createDirectory(at: cacheDir, withIntermediateDirectories: true)
            try fm.createDirectory(at: vaultDir, withIntermediateDirectories: true)
            defer { try? fm.removeItem(at: root) }

            let vaultFile = vaultDir.appendingPathComponent("vault-\(trial).json")
            let vaultData = rng.nextBytes(512)
            try vaultData.write(to: vaultFile)

            let now = Date()
            let retentionChoices = CacheRetentionOption.allCases.map(\.rawValue)
            let retentionDays = retentionChoices[rng.nextInt(retentionChoices.count)]
            let maxBytes: Int64 = Int64(2048 + rng.nextInt(4096))

            let fileCount = 10 + rng.nextInt(15)
            var activePaths: Set<String> = []

            for i in 0..<fileCount {
                let f = cacheDir.appendingPathComponent("clip-\(i).bin")
                let sz = 128 + rng.nextInt(768)
                try rng.nextBytes(sz).write(to: f)

                let ageKind = rng.nextInt(4)
                let mtime: Date
                switch ageKind {
                case 0:
                    mtime = now.addingTimeInterval(-Double(1 + rng.nextInt(30)))
                case 1:
                    mtime = now.addingTimeInterval(-Double(120 + rng.nextInt(3600)))
                    activePaths.insert(f.path)
                case 2:
                    mtime = now.addingTimeInterval(-Double(120 + rng.nextInt(3600)))
                default:
                    mtime = now.addingTimeInterval(-Double(retentionDays + 2) * 86_400.0)
                }
                try fm.setAttributes([.modificationDate: mtime], ofItemAtPath: f.path)
            }

            let report = CacheHealthManager.runAutomaticCleanup(
                directories: [cacheDir],
                primaryCacheDir: cacheDir,
                activeReferencedPaths: activePaths,
                retentionDays: retentionDays,
                maxBytes: maxBytes,
                now: now
            )

            XCTAssertTrue(fm.fileExists(atPath: vaultFile.path), "INV-04a violated: vault file deleted")
            XCTAssertEqual(try Data(contentsOf: vaultFile), vaultData, "INV-04a violated: vault file modified")

            let actualBytes = CacheHealthManager.totalCacheBytes(directories: [cacheDir])
            XCTAssertEqual(report.remainingBytes, actualBytes, "INV-04b violated: report mismatch")
            XCTAssertLessThanOrEqual(actualBytes, maxBytes, "INV-04b violated: cache exceeded hard ceiling")

            XCTAssertEqual(CacheRetentionOption.normalize(-1), 7)
            XCTAssertEqual(CacheRetentionOption.normalize(0), 7)
            XCTAssertEqual(CacheRetentionOption.normalize(999), 7)
        }
    }

    // MARK: - INV-05: LocalSyncHub Security, Host Validation, Envelope JSON & HTTP Date

    func testProperty_LocalSyncHubSecurityAndEnvelopeFormat() throws {
        var rng = SeededRNG(seed: 0x0505_0041)

        // 1. Anti-DNS-rebinding Host validation
        let allowedHosts = ["localhost", "localhost:8766", "127.0.0.1", "127.0.0.1:8766", "192.168.1.42:8766", "[::1]:8766", "home-mini.local:8766"]
        for h in allowedHosts {
            XCTAssertTrue(LocalSyncHub.isAllowedHost(h), "INV-05a violated: legitimate host rejected: \(h)")
        }
        let forbiddenHosts = [nil, "", "evil.com", "evil.com:8766", "localhost.evil.com", "192.168.1.evil.com", "127.0.0.1.nip.io", "[invalid", "999.999.999.999"]
        for h in forbiddenHosts {
            XCTAssertFalse(LocalSyncHub.isAllowedHost(h), "INV-05a violated: DNS-rebinding host allowed: \(String(describing: h))")
        }

        // 2. Content-Length parser rejects smuggling, negatives, signs, non-digits, overflow
        let badCL = ["", "-1", "+10", "10, 10", "12abc", "99999999999999999999", " 10 20 "]
        for raw in badCL {
            XCTAssertNil(LocalSyncHub.parseContentLength(raw), "INV-05b violated: malformed Content-Length accepted: \(raw)")
        }
        for _ in 0..<60 {
            let n = rng.nextInt(V3.maxBody)
            XCTAssertEqual(LocalSyncHub.parseContentLength(String(n)), n)
        }

        // 3. Every valid V3.Envelope.marshal() MUST end with '}' and round-trip through parseEnvelopeStrict.
        for i in 0..<80 {
            let key = rng.nextBytes(32)
            let ephemeral = rng.nextBool()
            var env = V3.Envelope(
                roomID: rng.nextHex32(),
                keyEpoch: UInt32(1 + rng.nextInt(100)),
                senderDeviceID: rng.nextHex32(),
                instanceID: V3.b64u(rng.nextBytes(8)),
                seq: UInt64(1 + i),
                ts: Int64(1_700_000_000 + i),
                metaKind: rng.nextBool() ? "text" : "image",
                ephemeral: ephemeral,
                ttlSeconds: ephemeral ? (5 + rng.nextInt(300)) : 0,
                targetDeviceID: rng.nextBool() ? "" : rng.nextHex32()
            )
            try env.seal(contentKey: key, nonce: rng.nextBytes(12), inner: rng.nextBytes(1 + rng.nextInt(128)))
            let marshaled = env.marshal()
            XCTAssertEqual(marshaled.last, UInt8(ascii: "}"), "INV-05c violated: Envelope.marshal() did not end with '}'")
            switch V3.parseEnvelopeStrict(marshaled) {
            case .ok(let parsed):
                XCTAssertEqual(parsed, env)
            default:
                XCTFail("INV-05c violated: marshaled envelope failed strict parse")
            }
        }

        // 4. Shared httpDate() returns valid RFC-7231 GMT strings across repeated calls
        for _ in 0..<50 {
            let d = LocalSyncHub.httpDate()
            XCTAssertTrue(d.hasSuffix(" GMT"), "INV-05d violated: malformed HTTP date: \(d)")
            XCTAssertGreaterThanOrEqual(d.count, 25)
        }
    }

    // MARK: - INV-06: V3Crypto E2EE Confidentiality, Authenticity & Cross-Epoch Isolation

    func testProperty_V3CryptoRoundTripAndTamperRejection() throws {
        var rng = SeededRNG(seed: 0x0606_0041)

        for i in 0..<80 {
            let key = rng.nextBytes(32)
            let wrongKey = rng.nextBytes(32)
            let plaintext = rng.nextBytes(1 + rng.nextInt(512))
            let nonce = rng.nextBytes(12)

            var env = V3.Envelope(
                roomID: rng.nextHex32(),
                keyEpoch: UInt32(1 + rng.nextInt(50)),
                senderDeviceID: rng.nextHex32(),
                instanceID: V3.b64u(rng.nextBytes(8)),
                seq: UInt64(1 + i),
                ts: Int64(1_700_000_000 + i),
                metaKind: "text",
                ephemeral: false,
                ttlSeconds: 0,
                targetDeviceID: ""
            )
            try env.seal(contentKey: key, nonce: nonce, inner: plaintext)

            // Round-trip identity
            XCTAssertEqual(try env.open(contentKey: key), plaintext)

            // Wrong key MUST fail
            if wrongKey != key {
                XCTAssertThrowsError(try env.open(contentKey: wrongKey), "INV-06 violated: wrong key decrypted envelope")
            }

            // Cross-epoch AAD splice MUST fail
            var wrongEpoch = env
            wrongEpoch.keyEpoch &+= 1
            XCTAssertThrowsError(try wrongEpoch.open(contentKey: key), "INV-06 violated: tampered epoch accepted")

            // Cross-room AAD splice MUST fail
            var wrongRoom = env
            wrongRoom.roomID = rng.nextHex32()
            if wrongRoom.roomID != env.roomID {
                XCTAssertThrowsError(try wrongRoom.open(contentKey: key), "INV-06 violated: tampered roomID accepted")
            }

            // 1-bit ciphertext flip MUST fail
            if var ctBytes = V3.b64uDecode(env.ciphertext), !ctBytes.isEmpty {
                ctBytes[rng.nextInt(ctBytes.count)] ^= 0x01
                var tampered = env
                tampered.ciphertext = V3.b64u(ctBytes)
                XCTAssertThrowsError(try tampered.open(contentKey: key), "INV-06 violated: tampered ciphertext accepted")
            }
        }
    }

    // MARK: - INV-07: DrawerDismissPolicy & EdgeRebuildSignature Invariants

    @MainActor
    func testProperty_DrawerDismissAndEdgeRebuildSignature() {
        var rng = SeededRNG(seed: 0x0707_0041)

        // 1. DrawerDismissPolicy: pinned OR settingsPreview NEVER dismiss under any event sequence.
        for _ in 0..<80 {
            var policy = DrawerDismissPolicy.forDrawer(top: rng.nextBool(), sideHover: rng.nextBool())
            if rng.nextBool() { policy.pinned = true } else { policy.settingsPreview = true }

            let t0 = rng.nextDouble(0, 1000)
            policy.cardCopied(at: t0, keepOpen: false)
            policy.pointer(CGPoint(x: 99999, y: 99999), safeAreas: [CGRect(x: 0, y: 0, width: 200, height: 200)], at: t0)
            policy.outsideClick(draggingCard: false)
            XCTAssertFalse(policy.shouldDismiss(at: t0 + 100), "INV-07a violated: pinned/settingsPreview drawer dismissed")
        }

        // 2. EdgeRebuildSignature: unrelated settings mutations MUST NOT change edge signature.
        let suiteName = "prop-edge-sig-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let s = PolaSettings(defaults: defaults)
        let before = EdgeRebuildSignature(settings: s)
        s.hideFromScreenCapture.toggle()
        s.outboundSyncEnabled.toggle()
        s.remoteAutoWriteClipboard.toggle()
        s.cacheRetentionDays = 14
        s.hideMenuBarIcon.toggle()
        s.watchScreenshots.toggle()
        XCTAssertEqual(EdgeRebuildSignature(settings: s), before, "INV-07b violated: unrelated setting changed EdgeRebuildSignature")

        // Changing any edge-geometry field MUST change signature.
        s.edgeEnabled.toggle()
        XCTAssertNotEqual(EdgeRebuildSignature(settings: s), before, "INV-07b violated: edgeEnabled did not change EdgeRebuildSignature")
    }

    // MARK: - INV-08: PaperBurnMath Monotonicity & ReleaseNoteEntry Backward-Compat Schema

    func testProperty_PaperBurnMathAndReleaseNoteDecoding() throws {
        var rng = SeededRNG(seed: 0x0808_0041)

        // 1. PaperBurnMath invariants across random heights and x positions
        for _ in 0..<80 {
            let h = CGFloat(rng.nextDouble(80, 500))
            let nx = CGFloat(rng.nextDouble(0, 1))

            let yStart = PaperBurnMath.burnFrontY(nx: nx, progress: 0, height: h)
            let yEnd = PaperBurnMath.burnFrontY(nx: nx, progress: 1, height: h)
            XCTAssertTrue(yStart.isFinite && yEnd.isFinite)
            XCTAssertGreaterThan(yStart, h * 0.90, "INV-08a violated: t=0 paper not intact near bottom")
            XCTAssertLessThan(yEnd, 0, "INV-08a violated: t=1 paper not fully consumed past top")

            // Average burn front advances strictly upward as progress increases
            var prevAvg: CGFloat = .greatestFiniteMagnitude
            for step in 0...10 {
                let p = CGFloat(step) / 10.0
                var sum: CGFloat = 0
                for s in 0...8 {
                    sum += PaperBurnMath.burnFrontY(nx: CGFloat(s) / 8.0, progress: p, height: h)
                }
                let avg = sum / 9.0
                XCTAssertLessThanOrEqual(avg, prevAvg + 0.001, "INV-08a violated: burn front regressed downward")
                prevAvg = avg
            }
        }

        // 2. ReleaseNoteEntry backward-compat decoding: legacy notes-only maps cleanly without failing decode
        let legacyJSON = #"{"version":"1.0.0","build":30,"date":"2026-04-01","notes":["Legacy item A","Legacy item B"]}"#
        let legacy = try JSONDecoder().decode(ReleaseNoteEntry.self, from: Data(legacyJSON.utf8))
        XCTAssertFalse(legacy.features.isEmpty && legacy.improvements.isEmpty && legacy.fixes.isEmpty,
                       "INV-08b violated: legacy notes-only release entry decoded empty")

        let categorizedJSON = #"{"version":"1.0.0","build":40,"date":"2026-12-01","features":["Burn FX"],"improvements":["120fps"],"fixes":["Feishu img"]}"#
        let categorized = try JSONDecoder().decode(ReleaseNoteEntry.self, from: Data(categorizedJSON.utf8))
        XCTAssertEqual(categorized.features, ["Burn FX"])
        XCTAssertEqual(categorized.improvements, ["120fps"])
        XCTAssertEqual(categorized.fixes, ["Feishu img"])
    }

    // MARK: - Helpers

    private func makeSolidPNG(width: Int, height: Int) -> Data {
        let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: width,
            pixelsHigh: height,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        )!
        return rep.representation(using: .png, properties: [:])!
    }
}
