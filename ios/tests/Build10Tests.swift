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
        return s
    }
}
