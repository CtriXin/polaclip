import Foundation

struct Build10Tests {
    func run() -> Suite {
        let s = Suite("Build10Tests")
        let positives = [
            ("【淘宝网】验证码62467，您正在使用短信登录，15分钟内有效", "62467"),
            ("【银行】您尾号1234的卡本次验证码为 567890，请勿泄露", "567890"),
            ("验证码：1234", "1234"), ("动态码 87654321 用于登录", "87654321"),
            ("Your verification code is 305912. Do not share.", "305912"),
            ("G-445566 is your Google verification code", "445566"),
            ("Use code 998877 to sign in", "998877"), ("123456是您的校验码", "123456"),
            ("Your OTP: 7788", "7788"), ("Your Apple ID code is: 482913. Don't share it with anyone.", "482913"),
            ("Your login code: 7788 (expires in 10 minutes)", "7788"),
            ("【美团】登录验证码 2468，5分钟内有效", "2468"),
            ("[Steam] Your sign-in code is 90817", "90817"),
            ("PIN 4821 to verify your account", "4821"), ("One-time password 55667788", "55667788"),
        ]
        for (text, code) in positives { s.eq(PolaClipSecurity.extractOTP(text), code, "OTP positive") }
        let negatives = [
            "您尾号1234的卡消费200元", "快递已到，取件码 6-3-2201", "Call me at 13800138000 tonight",
            "验证码 123456789 过长", "明天下午3点开会", "【顺丰速运】您的快递单号 SF1234567 已签收",
            "您的运单号 75312345 已发出", "订单号 20241125 已发货，预计明天送达", "邮编 518000 广东省深圳市",
            "zip code 10001 New York", "Your order #45678 has shipped. Tracking code 99887766",
            "Promo code 2025 gets you 20% off", "Error code 4040: please retry",
            "您尾号 6789 的银行卡消费 128.00 元", "Card ending in 4321 was charged $25.00",
            "客服电话 95588，号码 0755-8820", "请致电 400-820-8820 或 13800138000",
            "双十一 2024年 大促，满 3000 元减 300", "Your code 2024 promo ends soon", "Meeting room 1203 at 10:30",
            "验证码 卡号 123456", "验证码 金额5000元", "验证码 2024年", "验证码 订单号12345678",
            "verification code AB123456", "verification code 123456AB", "verification code $123456",
            "verification code 1234.56", "verification code 2024/11", "verification code 1234-56",
            "login zip code 10001", "login error code 4040", "shopping 123456", "123456", "",
            String(repeating: "x", count: 601) + "验证码123456",
        ]
        for text in negatives { s.eq(PolaClipSecurity.extractOTP(text), nil, "OTP rejects non-code number") }
        s.eq(PolaClipSecurity.extractOTP(nil), nil, "OTP nil")

        let secret = "Ab9!exampleValue"
        for label in ["password", "passwd", "pwd", "secret", "token", "api_key", "密码", "口令", "密钥"] {
            s.eq(PolaClipSecurity.extractSecretValue("\(label): \(secret)"), secret, "keyed secret")
            s.eq(PolaClipSecurity.extractSecretValue("{\"\(label)\": \"\(secret)\"}"), secret, "JSON secret")
        }
        for value in ["sk-" + String(repeating: "a1", count: 12), "ghp_" + String(repeating: "a1", count: 18),
                      "AKIA1234567890ABCDEF", "eyJabcdefghi.abcdefghijk.abcdefghijk"] {
            s.eq(PolaClipSecurity.extractSecretValue(value), nil, "bare secret not extracted")
            s.eq(PolaClipSecurity.extractSecretValue("Use this credential: \(value)"), value, "known token in prose")
            s.check(PolaClipSecurity.looksSecret(value), "known token still protected")
        }
        s.eq(PolaClipSecurity.extractSecretValue("Authorization: Bearer abcdefghijklmnop1234"), "abcdefghijklmnop1234", "Bearer value")
        for text in [secret, "plain text", "password: null", "token: https://example.com", "token: <your-token>",
                     "password: alpha1234 token: beta5678", "password: ****"] {
            s.eq(PolaClipSecurity.extractSecretValue(text), nil, "low-confidence or ambiguous extraction")
        }
        let uuid = "91b28b49-93b4-494e-a930-4cad39f05b6f"
        for text in [uuid, "mcp:\(uuid)", "thread:\(uuid)", "urn:uuid:\(uuid)", "prefix-\(uuid)-suffix",
                     "sha256:" + String(repeating: "a1", count: 32), "这是一个包含Abc123!的普通中文句子",
                     "中文Abcd123!", String(repeating: "a1b2c3d4", count: 5)] {
            s.check(!PolaClipSecurity.looksSecret(text), "non-secret prose/hash/UUID")
        }
        s.check(PolaClipSecurity.looksSecret("password: \(uuid)"), "explicit password label beats UUID exemption")
        s.check(PolaClipSecurity.looksSecret("Abc7!xyZ9"), "ASCII strong password still protected")

        let suiteName = "Build10Tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        s.eq(SecretRevealDuration.load(from: defaults), .three, "unset reveal duration defaults to 3s")
        for duration in SecretRevealDuration.allCases {
            defaults.set(duration.rawValue, forKey: SecretRevealDuration.preferenceKey)
            s.eq(SecretRevealDuration.load(from: defaults), duration, "duration round trip")
            s.eq(duration.autoHideDelay, duration == .permanent ? nil : Double(duration.rawValue), "permanent has no hide timer")
        }
        defaults.set(42, forKey: SecretRevealDuration.preferenceKey)
        s.eq(SecretRevealDuration.load(from: defaults), .three, "invalid duration fails to default")
        defaults.removeObject(forKey: SecretRevealDuration.preferenceKey)
        s.eq(SecretRevealDuration.permanent.title, "永久", "permanent label")

        for granularity in TokenGranularity.allCases {
            for sample in ["Europe 欧洲\nLondon 伦敦", "L3B 第十讲\nNew York 纽约", "你好，世界！", "emoji 👨‍👩‍👧‍👦 test", "a\r\nb\rc"] {
                let tokens = TextTokenizer.explode(sample, granularity: granularity)
                s.eq(TextTokenizer.joinSelected(tokens, selectedIDs: Set(tokens.map(\.id))),
                     sample.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n"), "full token join")
                s.eq(Set(tokens.map(\.id)).count, tokens.count, "unique token IDs")
                s.eq(TextTokenizer.joinSelected(tokens, selectedIDs: []), "", "empty selection")
            }
        }
        let characters = TextTokenizer.explode("New York 纽约", granularity: .character)
        s.eq(characters.map(\.text), ["New", "York", "纽", "约"], "ASCII words intact, CJK split")
        s.eq(TextTokenizer.joinSelected(characters, selectedIDs: [0, 3]), "New 约", "disjoint cross-script spacing")
        s.eq(TextTokenizer.explode(" \n ").count, 0, "blank tokenizer")
        let fitted = ImageOCR.fittedRect(image: CGSize(width: 200, height: 100), container: CGSize(width: 300, height: 300))
        s.eq(fitted, CGRect(x: 0, y: 75, width: 300, height: 150), "horizontal letterbox")
        s.check(abs(ImageOCR.displayRect(CGRect(x: 0.1, y: 0.7, width: 0.5, height: 0.2), in: fitted).minY - 90) < 0.0001, "Vision bottom-left flipped")
        s.eq(ImageOCR.fittedRect(image: .zero, container: CGSize(width: 300, height: 300)), .zero, "empty image geometry")

        let guideSuiteName = "GuideStateTests.\(UUID().uuidString)"
        let guideDefaults = UserDefaults(suiteName: guideSuiteName)!
        defer { guideDefaults.removePersistentDomain(forName: guideSuiteName) }
        let guide = GuideState(defaults: guideDefaults, currentBuild: 11)
        s.eq(guide.presentation(), .onboarding, "fresh install presents onboarding")
        guide.finishOnboarding()
        s.check(guide.onboardingDone, "finishing onboarding persists completion")
        s.eq(guide.lastSeenGuideBuild, 11, "finishing onboarding marks current build")
        s.eq(guide.presentation(), .none, "completed fresh install does not stack What's New")

        let legacySuiteName = "GuideStateLegacyTests.\(UUID().uuidString)"
        let legacyDefaults = UserDefaults(suiteName: legacySuiteName)!
        defer { legacyDefaults.removePersistentDomain(forName: legacySuiteName) }
        let legacy = GuideState(defaults: legacyDefaults, currentBuild: 11)
        s.eq(
            legacy.presentation(for: GuideLegacyUsage(hasClips: true, previousBuild: 10)),
            .whatsNew,
            "Build 10 user with existing clips gets What's New"
        )
        s.check(legacy.onboardingDone, "legacy upgrade is auto-marked onboarding complete")
        legacy.dismissWhatsNew()
        s.eq(legacy.presentation(), .none, "dismissing What's New is silent on repeat launch")

        let upgradeSuiteName = "GuideStateUpgradeTests.\(UUID().uuidString)"
        let upgradeDefaults = UserDefaults(suiteName: upgradeSuiteName)!
        defer { upgradeDefaults.removePersistentDomain(forName: upgradeSuiteName) }
        upgradeDefaults.set(true, forKey: GuideState.onboardingDoneKey)
        upgradeDefaults.set(10, forKey: GuideState.lastSeenGuideBuildKey)
        let upgrade = GuideState(defaults: upgradeDefaults, currentBuild: 11)
        s.eq(upgrade.presentation(), .whatsNew, "normal upgrade shows What's New once")
        upgrade.dismissWhatsNew()
        s.eq(upgrade.presentation(), .none, "normal upgrade stays silent after dismissal")

        let replay = GuideState(defaults: upgradeDefaults, currentBuild: 11)
        s.eq(replay.presentation(), .none, "manual replay keeps launch state silent")
        s.eq(GuideOCRSelection.selectedText(in: CGRect(x: 10, y: 10, width: 120, height: 60)), GuideDemoContent.ocrText as String?,
             "sample OCR region returns local bilingual sample")
        s.eq(GuideOCRSelection.selectedText(in: CGRect(x: 0, y: 0, width: 4, height: 4)), nil,
             "tiny OCR region is ignored")
        let guideTokens = TextTokenizer.explode(GuideDemoContent.ocrText)
        s.check(guideTokens.contains(where: { $0.text == "849201" }), "guide OCR sample exposes OTP token")
        s.eq(TextTokenizer.joinSelected(guideTokens, selectedIDs: Set(guideTokens.map(\.id))),
             GuideDemoContent.ocrText, "guide OCR sample round-trips through tokenizer")

        let cacheDefaultsName = "CacheHealthTests.\(UUID().uuidString)"
        let cacheDefaults = UserDefaults(suiteName: cacheDefaultsName)!
        defer { cacheDefaults.removePersistentDomain(forName: cacheDefaultsName) }
        s.eq(CacheHealthManager.retentionDays(from: cacheDefaults), 7, "cache retention defaults to 7 days")
        cacheDefaults.set(3, forKey: CacheHealthManager.retentionKey)
        s.eq(CacheHealthManager.retentionDays(from: cacheDefaults), 3, "cache retention persists supported value")
        cacheDefaults.set(999, forKey: CacheHealthManager.retentionKey)
        s.eq(CacheHealthManager.retentionDays(from: cacheDefaults), 7, "invalid cache retention normalizes to default")
        s.eq(CacheRetentionOption.allCases.map(\.title), ["1 天", "3 天", "7 天（默认）", "14 天", "30 天"],
             "cache retention labels are complete")
        s.eq(CacheHealthManager.formattedSize(30 * 1024 * 1024), "30.0 MB", "cache size formatter")

        let cacheRoot = FileManager.default.temporaryDirectory.appendingPathComponent("CacheHealthTests-\(UUID().uuidString)", isDirectory: true)
        let primary = cacheRoot.appendingPathComponent("PolaClipRecentImages", isDirectory: true)
        let outbox = cacheRoot.appendingPathComponent("ShareOutbox", isDirectory: true)
        let lruDirectory = cacheRoot.appendingPathComponent("LRU", isDirectory: true)
        let vault = cacheRoot.appendingPathComponent("PinboardVault", isDirectory: true)
        try? FileManager.default.createDirectory(at: primary, withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(at: outbox, withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(at: lruDirectory, withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(at: vault, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: cacheRoot) }
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        func seed(_ name: String, bytes count: Int, in directory: URL, age: TimeInterval) -> URL {
            let url = directory.appendingPathComponent(name)
            try? Data(repeating: 0x41, count: count).write(to: url)
            try? FileManager.default.setAttributes([.modificationDate: now.addingTimeInterval(-age)], ofItemAtPath: url.path)
            return url
        }

        let expired = seed("expired.img", bytes: 10, in: primary, age: 8 * 86_400)
        let orphan = seed("orphan.img", bytes: 10, in: primary, age: 61)
        let active = seed("active.img", bytes: 10, in: primary, age: 8 * 86_400)
        let fresh = seed("fresh.img", bytes: 10, in: outbox, age: 10)
        let protectedVault = seed("vault.pcvault", bytes: 10, in: vault, age: 8 * 86_400)
        let manager = CacheHealthManager(defaults: cacheDefaults)
        _ = manager.runAutomaticCleanup(directories: [primary, outbox, vault], primaryCacheDir: primary,
                                        activeReferencedPaths: [active.path], retentionDays: 7, maxBytes: 30 * 1024 * 1024, now: now)
        s.check(!FileManager.default.fileExists(atPath: expired.path), "retention removes expired temporary cache")
        s.check(!FileManager.default.fileExists(atPath: orphan.path), "orphan image older than 60 seconds is collected")
        s.check(FileManager.default.fileExists(atPath: active.path), "active referenced cache remains available")
        s.check(FileManager.default.fileExists(atPath: fresh.path), "fresh outbox cache remains available")
        s.check(FileManager.default.fileExists(atPath: protectedVault.path), "Pinboard vault file is protected")

        let lruOld = seed("lru-old.img", bytes: 16 * 1024 * 1024, in: lruDirectory, age: 3_000)
        _ = seed("lru-new.img", bytes: 16 * 1024 * 1024, in: lruDirectory, age: 2_000)
        _ = seed("lru-latest.img", bytes: 4 * 1024 * 1024, in: lruDirectory, age: 1_000)
        _ = manager.runAutomaticCleanup(directories: [lruDirectory], primaryCacheDir: primary,
                                        retentionDays: 30, maxBytes: 30 * 1024 * 1024, now: now)
        s.check(!FileManager.default.fileExists(atPath: lruOld.path), "30 MB cap evicts oldest cache first")
        s.check(manager.totalCacheBytes(directories: [lruDirectory]) <= 30 * 1024 * 1024, "30 MB cap is enforced")

        _ = seed("manual.img", bytes: 128, in: primary, age: 1)
        _ = manager.clearAllTemporaryCaches(directories: [primary, outbox, vault])
        s.eq(manager.totalCacheBytes(directories: [primary, outbox]), 0, "manual clear removes temporary cache files")
        s.check(FileManager.default.fileExists(atPath: protectedVault.path), "manual clear preserves Pinboard vault files")

        let recentDefaultsName = "CacheRecentTests.\(UUID().uuidString)"
        let recentDefaults = UserDefaults(suiteName: recentDefaultsName)!
        defer { recentDefaults.removePersistentDomain(forName: recentDefaultsName) }
        PolaClipSharedStore.remember(.init(id: 1, kind: "text", text: "old", device: "test", createdAt: now.addingTimeInterval(-8 * 86_400)), defaults: recentDefaults)
        PolaClipSharedStore.remember(.init(id: 2, kind: "text", text: "fresh", device: "test", createdAt: now), defaults: recentDefaults)
        s.eq(PolaClipSharedStore.pruneExpiredRecent(retentionDays: 7, now: now, defaults: recentDefaults), 1,
             "expired recent records are pruned without touching settings")
        s.eq(PolaClipSharedStore.recent(defaults: recentDefaults).map(\.text), ["fresh"], "fresh recent record remains")
        return s
    }
}
