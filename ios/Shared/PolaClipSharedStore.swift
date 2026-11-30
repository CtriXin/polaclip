import Foundation

/// App Group storage shared by the app, keyboard, share extension and intents.
/// Only plain text / link cards live here, so the keyboard can offer them.
/// One-time codes (`otp` / `ephemeral`) and detected secrets are never written here (the container is readable by
/// the keyboard extension and ends up in device backups). The sync token lives in the Keychain, not here.
enum PolaClipSharedStore {
    static let groupID = "group.io.github.ctrixin.polaclip"
    static var defaults: UserDefaults { UserDefaults(suiteName: groupID) ?? .standard }

    struct RecentClip: Codable, Identifiable, Hashable {
        let id: Int64
        let kind: String
        let text: String
        let device: String
        let createdAt: Date

        init(id: Int64, kind: String, text: String, device: String, createdAt: Date = Date()) {
            self.id = id
            self.kind = kind
            self.text = text
            self.device = device
            self.createdAt = createdAt
        }

        private enum CodingKeys: String, CodingKey { case id, kind, text, device, createdAt }

        init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            id = try values.decode(Int64.self, forKey: .id)
            kind = try values.decode(String.self, forKey: .kind)
            text = try values.decode(String.self, forKey: .text)
            device = try values.decode(String.self, forKey: .device)
            createdAt = try values.decodeIfPresent(Date.self, forKey: .createdAt) ?? .distantPast
        }

        func encode(to encoder: Encoder) throws {
            var values = encoder.container(keyedBy: CodingKeys.self)
            try values.encode(id, forKey: .id)
            try values.encode(kind, forKey: .kind)
            try values.encode(text, forKey: .text)
            try values.encode(device, forKey: .device)
            try values.encode(createdAt, forKey: .createdAt)
        }
    }

    struct ShareOutboxItem: Codable, Hashable {
        let kind: String
        let text: String?
        let mime: String?
        let imageFileName: String?
        let hash: String
        let device: String
        let sentAt: Date
    }

    private static let recentKey = "recentTextClips"
    private static let shareOutboxKey = "shareOutbox"
    private static let shareOutboxDirectory = "ShareOutbox"
    private static let recentLimit = 20
    private static let shareOutboxLimit = 10
    private static let maxRememberedTextLength = 16_384

    /// Recent text cards, secrets filtered out (also purges any written by an older version).
    static func recent(defaults: UserDefaults = Self.defaults) -> [RecentClip] {
        guard let data = defaults.data(forKey: recentKey) else { return [] }
        let all = (try? JSONDecoder().decode([RecentClip].self, from: data)) ?? []
        let safe = all.filter { !PolaClipSecurity.looksSecret($0.text) }
        if safe.count != all.count, let d = try? JSONEncoder().encode(safe) { defaults.set(d, forKey: recentKey) }
        return safe
    }

    static func remember(_ clip: RecentClip, defaults: UserDefaults = Self.defaults) {
        guard clip.kind == "text" || clip.kind == "link", clip.text.utf8.count <= maxRememberedTextLength,
              !PolaClipSecurity.looksSecret(clip.text) else { return }
        var list = recent(defaults: defaults).filter { $0.id != clip.id && $0.text != clip.text }
        list.insert(clip, at: 0)
        if let data = try? JSONEncoder().encode(Array(list.prefix(recentLimit))) { defaults.set(data, forKey: recentKey) }
    }

    @discardableResult
    static func pruneExpiredRecent(retentionDays: Int, now: Date = Date(),
                                   defaults: UserDefaults = Self.defaults) -> Int {
        let cutoff = now.addingTimeInterval(-Double(max(0, retentionDays)) * 86_400)
        let all = recent(defaults: defaults)
        let kept = all.filter { $0.createdAt >= cutoff }
        let removed = all.count - kept.count
        if removed > 0, let data = try? JSONEncoder().encode(kept) { defaults.set(data, forKey: recentKey) }
        return removed
    }

    static func enqueueShareOutboxText(_ text: String, kind: String, device: String,
                                       defaults: UserDefaults = Self.defaults) {
        guard !text.isEmpty, !PolaClipSecurity.looksSecret(text) else { return }
        let item = ShareOutboxItem(kind: kind, text: text, mime: nil, imageFileName: nil,
                                   hash: shareHash(Data(text.utf8)), device: device, sentAt: Date())
        appendShareOutbox(item, defaults: defaults, containerURL: nil)
    }

    static func enqueueShareOutboxImage(_ data: Data, mime: String, device: String,
                                        defaults: UserDefaults = Self.defaults,
                                        containerURL: URL? = nil) {
        guard !data.isEmpty else { return }
        let dir = shareOutboxURL(containerURL: containerURL)
        ensureShareOutboxDirectory(dir)
        let fileName = UUID().uuidString + ".img"
        let fileURL = dir.appendingPathComponent(fileName)
        do {
            try data.write(to: fileURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            excludeFromBackup(fileURL)
        } catch {
            return
        }
        let item = ShareOutboxItem(kind: "image", text: nil, mime: mime, imageFileName: fileName,
                                   hash: shareHash(data), device: device, sentAt: Date())
        appendShareOutbox(item, defaults: defaults, containerURL: containerURL)
    }

    static func drainShareOutbox(defaults: UserDefaults = Self.defaults,
                                 containerURL: URL? = nil) -> [(item: ShareOutboxItem, imageData: Data?)] {
        let dir = shareOutboxURL(containerURL: containerURL)
        let items = (try? JSONDecoder().decode([ShareOutboxItem].self, from: defaults.data(forKey: shareOutboxKey) ?? Data())) ?? []
        // Clear the queue before returning so a crash after ingestion cannot replay an image.
        defaults.removeObject(forKey: shareOutboxKey)
        var drained: [(item: ShareOutboxItem, imageData: Data?)] = []
        for item in items {
            let imageData: Data?
            if let fileName = item.imageFileName {
                imageData = try? Data(contentsOf: dir.appendingPathComponent(fileName))
                try? FileManager.default.removeItem(at: dir.appendingPathComponent(fileName))
            } else {
                imageData = nil
            }
            drained.append((item: item, imageData: imageData))
        }
        return drained
    }

    static func wipe(defaults: UserDefaults = Self.defaults) {
        defaults.removeObject(forKey: recentKey)
        _ = drainShareOutbox(defaults: defaults)
    }

    private static func appendShareOutbox(_ item: ShareOutboxItem, defaults: UserDefaults, containerURL: URL?) {
        let existing = (try? JSONDecoder().decode([ShareOutboxItem].self, from: defaults.data(forKey: shareOutboxKey) ?? Data())) ?? []
        let items = Array(([item] + existing).prefix(shareOutboxLimit))
        let kept = Set(items.map { $0.hash })
        let dir = shareOutboxURL(containerURL: containerURL)
        for dropped in existing where !kept.contains(dropped.hash) {
            if let fileName = dropped.imageFileName {
                try? FileManager.default.removeItem(at: dir.appendingPathComponent(fileName))
            }
        }
        if let data = try? JSONEncoder().encode(items) { defaults.set(data, forKey: shareOutboxKey) }
    }

    private static func shareOutboxURL(containerURL: URL?) -> URL {
        let container = containerURL ?? FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: groupID)
            ?? FileManager.default.temporaryDirectory
        return container.appendingPathComponent(shareOutboxDirectory, isDirectory: true)
    }

    private static func ensureShareOutboxDirectory(_ url: URL) {
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        excludeFromBackup(url)
    }

    private static func excludeFromBackup(_ url: URL) {
        var mutable = url
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? mutable.setResourceValues(values)
    }

    private static func shareHash(_ data: Data) -> String {
        let constants: [UInt32] = [
            0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5,
            0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
            0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
            0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
            0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
            0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
            0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
            0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2
        ]
        var message = Array(data) + [0x80]
        while message.count % 64 != 56 { message.append(0) }
        let bitLength = UInt64(data.count) * 8
        message.append(contentsOf: (0..<8).reversed().map { UInt8((bitLength >> (UInt64($0) * 8)) & 0xff) })

        var state: [UInt32] = [0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a,
                               0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19]
        func rotateRight(_ value: UInt32, _ amount: UInt32) -> UInt32 {
            (value >> amount) | (value << (32 - amount))
        }
        func choose(_ x: UInt32, _ y: UInt32, _ z: UInt32) -> UInt32 { (x & y) ^ (~x & z) }
        func majority(_ x: UInt32, _ y: UInt32, _ z: UInt32) -> UInt32 { (x & y) ^ (x & z) ^ (y & z) }
        func smallSigma0(_ x: UInt32) -> UInt32 { rotateRight(x, 7) ^ rotateRight(x, 18) ^ (x >> 3) }
        func smallSigma1(_ x: UInt32) -> UInt32 { rotateRight(x, 17) ^ rotateRight(x, 19) ^ (x >> 10) }
        func bigSigma0(_ x: UInt32) -> UInt32 { rotateRight(x, 2) ^ rotateRight(x, 13) ^ rotateRight(x, 22) }
        func bigSigma1(_ x: UInt32) -> UInt32 { rotateRight(x, 6) ^ rotateRight(x, 11) ^ rotateRight(x, 25) }

        for offset in stride(from: 0, to: message.count, by: 64) {
            var schedule = [UInt32](repeating: 0, count: 64)
            for index in 0..<16 {
                let start = offset + index * 4
                schedule[index] = UInt32(message[start]) << 24 | UInt32(message[start + 1]) << 16
                    | UInt32(message[start + 2]) << 8 | UInt32(message[start + 3])
            }
            for index in 16..<64 {
                schedule[index] = smallSigma1(schedule[index - 2]) &+ schedule[index - 7]
                    &+ smallSigma0(schedule[index - 15]) &+ schedule[index - 16]
            }
            var working = state
            for index in 0..<64 {
                let temp1 = working[7] &+ bigSigma1(working[4]) &+ choose(working[4], working[5], working[6])
                    &+ constants[index] &+ schedule[index]
                let temp2 = bigSigma0(working[0]) &+ majority(working[0], working[1], working[2])
                working = [temp1 &+ temp2, working[0], working[1], working[2], working[3] &+ temp1,
                           working[4], working[5], working[6]]
            }
            for index in 0..<8 { state[index] &+= working[index] }
        }
        var digest = Data()
        for word in state {
            digest.append(UInt8((word >> 24) & 0xff))
            digest.append(UInt8((word >> 16) & 0xff))
            digest.append(UInt8((word >> 8) & 0xff))
            digest.append(UInt8(word & 0xff))
        }
        return digest.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}
