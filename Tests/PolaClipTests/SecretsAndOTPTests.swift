import XCTest
@testable import PolaClip

final class SecretsTests: XCTestCase {
    func testKnownTokensAreSecrets() {
        XCTAssertTrue(Secrets.isSecret("sk-proj-abcdefghijklmnopqrstuvwx1234"))
        XCTAssertTrue(Secrets.isSecret("ghp_aB3dEfGhIjKlMnOpQrStUvWxYz0123456789"))
        XCTAssertTrue(Secrets.isSecret("AKIAIOSFODNN7EXAMPLE"))
        XCTAssertTrue(Secrets.isSecret("password=hunter2isnotsafe"))
        XCTAssertTrue(Secrets.isSecret("Authorization: Bearer abcDEF1234567890xyz"))
        XCTAssertTrue(Secrets.isSecret("-----BEGIN RSA PRIVATE KEY-----\nMIIEow\n-----END RSA PRIVATE KEY-----"))
        XCTAssertTrue(Secrets.isSecret("x7Kp2mQ9vL4nR8sT1wZ6"))   // random-looking
    }

    func testOrdinaryTextIsNotSecret() {
        XCTAssertFalse(Secrets.isSecret("Hello world"))
        XCTAssertFalse(Secrets.isSecret("今天下午三点开会"))
        XCTAssertFalse(Secrets.isSecret("https://github.com/ctrixin/polaclip"))
        XCTAssertFalse(Secrets.isSecret("3f2c1a9b8e7d6c5b4a39281706f5e4d3c2b1a090"))   // git sha
        XCTAssertFalse(Secrets.isSecret("550e8400-e29b-41d4-a716-446655440000"))       // UUID
        XCTAssertFalse(Secrets.isSecret("The token endpoint is documented in our wiki, see the auth section for details on rotation."))
        XCTAssertFalse(Secrets.isSecret(""))
    }

    func testMaskHidesTheMiddle() {
        let (masked, hidden) = Secrets.mask("key: sk-abcdefghijklmnopqrstuvwxyz")
        XCTAssertTrue(hidden)
        XCTAssertFalse(masked.contains("ijklmnop"))
        XCTAssertTrue(masked.contains("••••••"))
        XCTAssertEqual(Secrets.mask("nothing here").1, false)
    }

    func testStrictOTPExtractionRejectsNonCodes() {
        XCTAssertEqual(Secrets.extractOTP("【淘宝网】验证码62467，您正在使用短信登录，15分钟内有效"), "62467")
        XCTAssertNil(Secrets.extractOTP("订单号 62467，验证码已发送"))
        XCTAssertNil(Secrets.extractOTP("银行卡尾号 62467，验证码已发送"))
        XCTAssertNil(Secrets.extractOTP("金额 62467 元，验证码已发送"))
        XCTAssertNil(Secrets.extractOTP("验证码发送于 2026 年"))
    }

    func testDiscreteSecretValueExtraction() {
        XCTAssertEqual(Secrets.extractSecretValue("password: /token"), "/token")
        let password = "pw" + "Value123"
        XCTAssertEqual(Secrets.extractSecretValue("password: \(password)"), password)
        XCTAssertEqual(Secrets.extractSecretValue("Authorization: Bearer bearerValue123456"), "bearerValue123456")
        XCTAssertEqual(Secrets.extractSecretValue("sk-abcdefghijklmnop"), "sk-abcdefghijklmnop")
        XCTAssertNil(Secrets.extractSecretValue("普通文本，没有离散密文"))
    }
}

final class OTPTests: XCTestCase {
    func testChineseSMS() {
        XCTAssertEqual(OTPParser.extractCode(from: "【某银行】您的验证码是482913，5分钟内有效，请勿泄露。"), "482913")
        XCTAssertEqual(OTPParser.extractCode(from: "验证码：7302（10分钟内有效）"), "7302")
    }

    func testEnglishMessages() {
        XCTAssertEqual(OTPParser.extractCode(from: "Your verification code is 1234."), "1234")
        XCTAssertEqual(OTPParser.extractCode(from: "G-583921 is your Google verification code."), "583921")
        XCTAssertEqual(OTPParser.extractCode(from: "123 456 is your login code"), "123456")
    }

    func testBareCode() {
        XCTAssertEqual(OTPParser.extractCode(from: "  839201 "), "839201")
        XCTAssertEqual(OTPParser.extractCode(from: "AB12CD34"), "AB12CD34")
    }

    func testPrefersCodeOverYear() {
        XCTAssertEqual(OTPParser.extractCode(from: "2026年 您的验证码 551203"), "551203")
    }

    func testNoCode() {
        XCTAssertNil(OTPParser.extractCode(from: "Meeting at 2026 in room 1203"))
        XCTAssertNil(OTPParser.extractCode(from: "Call me at 13800138000"))
        XCTAssertNil(OTPParser.extractCode(from: ""))
    }

    func testShoppingDoesNotMatchPin() {
        XCTAssertNil(OTPParser.extractCode(from: "shopping list 1234 apples"))
    }
}

final class IncomingRouterTests: XCTestCase {
    let me = "device-me"
    let myName = "Xin MacBook"

    func fields(kind: String = "text", text: String? = "hi", deviceID: String? = "other",
                targetID: String? = nil, target: String? = nil, ttl: Double? = nil) -> IncomingClipFields {
        IncomingClipFields(kind: kind, text: text, device: "Fold", deviceID: deviceID, platform: "android",
                           targetDevice: target, targetDeviceID: targetID, ttlSeconds: ttl)
    }

    func testSelfEchoIgnored() {
        XCTAssertEqual(IncomingRouter.route(fields(deviceID: me), localDeviceID: me, localDeviceName: myName), .ignoreSelf)
        var v1 = fields(deviceID: nil)
        v1.device = myName
        XCTAssertEqual(IncomingRouter.route(v1, localDeviceID: me, localDeviceName: myName), .ignoreSelf)
    }

    func testTargetedToAnotherDeviceIgnored() {
        XCTAssertEqual(IncomingRouter.route(fields(targetID: "someone-else"), localDeviceID: me, localDeviceName: myName), .ignoreNotForMe)
        XCTAssertEqual(IncomingRouter.route(fields(target: "Office PC"), localDeviceID: me, localDeviceName: myName), .ignoreNotForMe)
        XCTAssertEqual(IncomingRouter.route(fields(targetID: me), localDeviceID: me, localDeviceName: myName), .text("hi"))
        XCTAssertEqual(IncomingRouter.route(fields(target: myName), localDeviceID: me, localDeviceName: myName), .text("hi"))
        // Untargeted (broadcast, and every v1 client) still arrives.
        XCTAssertEqual(IncomingRouter.route(fields(), localDeviceID: me, localDeviceName: myName), .text("hi"))
    }

    func testBlockedSender() {
        XCTAssertEqual(IncomingRouter.route(fields(), localDeviceID: me, localDeviceName: myName, blockedDeviceIDs: ["other"]), .ignoreBlocked)
    }

    func testOTPByKindAndByTTL() {
        XCTAssertEqual(IncomingRouter.route(fields(kind: "otp", text: "您的验证码是 482913"), localDeviceID: me, localDeviceName: myName),
                       .otp(code: "482913", ttl: 60))
        XCTAssertEqual(IncomingRouter.route(fields(text: "551203", ttl: 30), localDeviceID: me, localDeviceName: myName),
                       .otp(code: "551203", ttl: 30))
        // TTL is clamped.
        XCTAssertEqual(IncomingRouter.route(fields(kind: "otp", text: "1234", ttl: 99999), localDeviceID: me, localDeviceName: myName),
                       .otp(code: "1234", ttl: 600))
        XCTAssertEqual(IncomingRouter.route(fields(kind: "otp", text: ""), localDeviceID: me, localDeviceName: myName), .ignoreEmpty)
    }

    func testImage() {
        XCTAssertEqual(IncomingRouter.route(fields(kind: "image", text: nil), localDeviceID: me, localDeviceName: myName), .image)
    }
}

final class FakePasteboard: EphemeralPasteboard {
    var changeCount = 10
    var contents: String?
    func writeConcealed(_ string: String) -> Int {
        changeCount += 1
        contents = string
        return changeCount
    }
    func clearContents() {
        changeCount += 1
        contents = nil
    }
    func userCopies(_ s: String) {
        changeCount += 1
        contents = s
    }
}

final class EphemeralOTPTests: XCTestCase {
    var pending: [(TimeInterval, () -> Void)] = []

    func make(_ pb: FakePasteboard) -> EphemeralOTPClipboard {
        EphemeralOTPClipboard(pasteboard: pb) { [unowned self] delay, work in self.pending.append((delay, work)) }
    }

    func testCodeIsClearedAfterTTLWhenUnchanged() {
        let pb = FakePasteboard()
        let otp = make(pb)
        otp.deliver(code: "482913", ttl: 60)
        XCTAssertEqual(pb.contents, "482913")
        XCTAssertEqual(pending.first?.0, 60)
        pending.first?.1()
        XCTAssertNil(pb.contents)
        XCTAssertEqual(otp.clearedCount, 1)
    }

    func testCodeIsKeptWhenUserCopiedSomethingElse() {
        let pb = FakePasteboard()
        let otp = make(pb)
        otp.deliver(code: "482913", ttl: 60)
        pb.userCopies("my own text")
        pending.first?.1()
        XCTAssertEqual(pb.contents, "my own text")
        XCTAssertEqual(otp.clearedCount, 0)
    }

    func testANewerCodeSupersedesTheOldTimer() {
        let pb = FakePasteboard()
        let otp = make(pb)
        otp.deliver(code: "111111", ttl: 60)
        otp.deliver(code: "222222", ttl: 60)
        pending[0].1()   // the first timer fires: stale, does nothing
        XCTAssertEqual(pb.contents, "222222")
        pending[1].1()
        XCTAssertNil(pb.contents)
    }

    @MainActor
    func testOTPNeverEntersHistory() {
        let store = ClipStore(limit: 10)
        let decision = IncomingRouter.route(
            IncomingClipFields(kind: "otp", text: "验证码 908172", device: "Fold", deviceID: "x", platform: "android"),
            localDeviceID: "me", localDeviceName: "Mac")
        guard case .otp = decision else { return XCTFail("expected otp, got \(decision)") }
        // The sync layer only adds .text / .image decisions to the store.
        store.ingest(decision: decision, sender: .init(name: "Fold", id: "x", platform: "android"))
        XCTAssertTrue(store.items.isEmpty)
    }
}

final class DismissPolicyTests: XCTestCase {
    let drawer = CGRect(x: 8, y: 200, width: 300, height: 500)

    func testCopyClosesAfter800msAndAnotherClickRestarts() {
        var p = DrawerDismissPolicy()
        p.cardCopied(at: 0)
        XCTAssertFalse(p.shouldDismiss(at: 0.5))
        p.cardCopied(at: 0.5)
        XCTAssertFalse(p.shouldDismiss(at: 0.9))
        XCTAssertTrue(p.shouldDismiss(at: 1.31))
    }

    func testExitBufferAndDelay() {
        var p = DrawerDismissPolicy()
        p.pointer(CGPoint(x: 340, y: 400), safeAreas: [drawer], at: 0)   // 32 pt out: within buffer
        XCTAssertNil(p.exitDeadline)
        p.pointer(CGPoint(x: 400, y: 400), safeAreas: [drawer], at: 1)   // 92 pt out
        XCTAssertFalse(p.shouldDismiss(at: 1.5))
        p.pointer(CGPoint(x: 200, y: 400), safeAreas: [drawer], at: 1.6) // back in: cancelled
        XCTAssertFalse(p.shouldDismiss(at: 3))
        p.pointer(CGPoint(x: 400, y: 400), safeAreas: [drawer], at: 3)
        XCTAssertTrue(p.shouldDismiss(at: 3.71))
    }

    func testPinAndDragOutKeepItOpen() {
        var p = DrawerDismissPolicy()
        p.pinned = true
        p.cardCopied(at: 0)
        p.pointer(CGPoint(x: 900, y: 400), safeAreas: [drawer], at: 0)
        XCTAssertFalse(p.shouldDismiss(at: 10))
        p.pinned = false
        p.draggingOut = true
        p.pointer(CGPoint(x: 900, y: 400), safeAreas: [drawer], at: 11)
        XCTAssertFalse(p.shouldDismiss(at: 20))
        p.draggingOut = false
        p.pointer(CGPoint(x: 900, y: 400), safeAreas: [drawer], at: 21)
        XCTAssertTrue(p.shouldDismiss(at: 21.8))
    }
}
