import XCTest
import Darwin
@testable import PolaClip

/// DESIGN_SPEC §5: arrivals never open the drawer; capsules carry fixed,
/// desensitized copy only.
final class DiscreetFeedbackTests: XCTestCase {
    let code = "482913"
    let secretText = "password=hunter2-very-secret-9f3k"

    func testDefaults() {
        XCTAssertEqual(SyncFeedbackMode.default, .breathOnly)
        XCTAssertEqual(SyncFeedbackMode.resolve(nil), .breathOnly)
        XCTAssertEqual(SyncFeedbackMode.resolve(""), .breathOnly)
        XCTAssertEqual(SyncFeedbackMode.resolve("bogus"), .breathOnly)
        XCTAssertEqual(SyncFeedbackMode.resolve("capsule"), .capsule)
        XCTAssertEqual(SyncFeedbackMode.resolve("silent"), .silent)
        XCTAssertEqual(SyncFeedbackMode.resolve("breathOnly"), .breathOnly)
        XCTAssertFalse(DiscreetFeedback.showPlaintextOTPDefault)
        XCTAssertEqual(SyncFeedbackMode.allCases.map(\.label), ["顶边微光呼吸（克制）", "微光 + 脱敏文字胶囊", "完全静音"])
    }

    func testLocalCapturePulsesAndShowsOnlyFixedCopy() throws {
        let p = DiscreetFeedback.plan(for: .localCapture, mode: .capsule, showPlaintextOTP: false, drawerOpen: false)
        XCTAssertTrue(p.absorbPulse)
        let c = try XCTUnwrap(p.capsule)
        XCTAssertEqual(c.title, "已收入拍立贴")
        XCTAssertNil(c.detail)
        XCTAssertEqual(c.duration, 1.2)
        XCTAssertEqual(DiscreetFeedback.absorbPulseDuration, 0.8)

        let breath = DiscreetFeedback.plan(for: .localCapture, mode: .breathOnly, showPlaintextOTP: false, drawerOpen: false)
        XCTAssertTrue(breath.absorbPulse)
        XCTAssertNil(breath.capsule)
        XCTAssertEqual(DiscreetFeedback.plan(for: .localCapture, mode: .silent, showPlaintextOTP: false, drawerOpen: false), .none)
    }

    func testRemoteArrivalCopyHasNoContent() throws {
        let text = try XCTUnwrap(DiscreetFeedback.plan(for: .remoteArrival(device: "Office PC", isImage: false),
                                                       mode: .capsule, showPlaintextOTP: true, drawerOpen: false).capsule)
        XCTAssertEqual(text.title, "来自 Office PC · 收到 1 项新内容")
        XCTAssertNil(text.detail)
        XCTAssertEqual(text.duration, 1.8)
        let image = try XCTUnwrap(DiscreetFeedback.plan(for: .remoteArrival(device: "Fold", isImage: true),
                                                        mode: .capsule, showPlaintextOTP: false, drawerOpen: false).capsule)
        XCTAssertEqual(image.title, "来自 Fold · 收到新照片")

        // The other modes and an open drawer add no capsule; the drawer is never opened by a plan.
        for mode in [SyncFeedbackMode.breathOnly, .silent] {
            XCTAssertNil(DiscreetFeedback.plan(for: .remoteArrival(device: "Fold", isImage: true), mode: mode,
                                               showPlaintextOTP: false, drawerOpen: false).capsule)
        }
        XCTAssertNil(DiscreetFeedback.plan(for: .remoteArrival(device: "Fold", isImage: false), mode: .capsule,
                                           showPlaintextOTP: false, drawerOpen: true).capsule)
    }

    func testLongDeviceNamesAreShortened() {
        let t = DiscreetFeedback.remoteTitle(device: "Xin's Extremely Long MacBook Pro 16", isImage: false)
        XCTAssertTrue(t.hasPrefix("来自 Xin's Extre…"), t)
        XCTAssertEqual(DiscreetFeedback.shortDeviceName("  "), "其它设备")
    }

    func testOTPCapsuleHidesDigitsByDefault() throws {
        let c = try XCTUnwrap(DiscreetFeedback.plan(for: .otp(code: code, ttl: 60, device: "Fold"), mode: .capsule,
                                                    showPlaintextOTP: false, drawerOpen: false).capsule)
        XCTAssertEqual(c.title, "验证码已就绪 · 60秒后自动清除")
        XCTAssertEqual(c.detail, "来自 Fold · 按 ⌘V 直接粘贴")
        let shown = c.title + (c.detail ?? "")
        XCTAssertFalse(shown.contains(code))
        // Not even a fragment of the code (other than the "60" countdown).
        XCTAssertFalse(shown.contains("4829") || shown.contains("2913"))

        let opted = try XCTUnwrap(DiscreetFeedback.plan(for: .otp(code: code, ttl: 60, device: "Fold"), mode: .capsule,
                                                        showPlaintextOTP: true, drawerOpen: false).capsule)
        XCTAssertTrue(opted.title.contains(code))
        XCTAssertTrue(opted.title.contains("60秒后自动清除"))

        XCTAssertNil(DiscreetFeedback.plan(for: .otp(code: code, ttl: 60, device: "Fold"), mode: .silent,
                                           showPlaintextOTP: true, drawerOpen: false).capsule)
        XCTAssertNil(DiscreetFeedback.plan(for: .otp(code: code, ttl: 60, device: "Fold"), mode: .breathOnly,
                                           showPlaintextOTP: true, drawerOpen: false).capsule)
    }

    func testNoCapsuleEverCarriesContent() {
        // Whatever arrives, capsule copy is built from fixed strings and the
        // device name only.
        let events: [DiscreetEvent] = [
            .localCapture,
            .localTextCapture,
            .remoteArrival(device: "Fold", isImage: false),
            .remoteArrival(device: "Fold", isImage: true),
            .otp(code: code, ttl: 60, device: "Fold"),
        ]
        for e in events {
            for mode in SyncFeedbackMode.allCases {
                let c = DiscreetFeedback.plan(for: e, mode: mode, showPlaintextOTP: false, drawerOpen: false).capsule
                let shown = (c?.title ?? "") + (c?.detail ?? "")
                XCTAssertFalse(shown.contains(code), "\(e) \(mode)")
                XCTAssertFalse(shown.contains("hunter2"), "\(e) \(mode)")
            }
        }
    }

    @MainActor
    func testEphemeralClipsNeverReachTheDrawer() {
        let f = IncomingClipFields(kind: "text", text: "Your code is 771204", device: "Fold", deviceID: "f1",
                                   platform: "android", ephemeral: true)
        XCTAssertEqual(IncomingRouter.route(f, localDeviceID: "m1", localDeviceName: "Mac"), .otp(code: "771204", ttl: 60))
        let junk = IncomingClipFields(kind: "text", text: secretText, device: "Fold", deviceID: "f1", ephemeral: true)
        XCTAssertEqual(IncomingRouter.route(junk, localDeviceID: "m1", localDeviceName: "Mac"), .ignoreEmpty)
        let store = ClipStore(limit: 10)
        store.ingest(decision: IncomingRouter.route(f, localDeviceID: "m1", localDeviceName: "Mac"),
                     sender: ClipSender(name: "Fold", id: "f1", platform: "android"))
        XCTAssertTrue(store.items.isEmpty)
    }

    func testTargetIDWinsOverName() {
        let f = IncomingClipFields(kind: "text", text: "hi", device: "Fold", deviceID: "f1",
                                   targetDevice: "Mac", targetDeviceID: "other-mac")
        XCTAssertEqual(IncomingRouter.route(f, localDeviceID: "m1", localDeviceName: "Mac"), .ignoreNotForMe)
        let byName = IncomingClipFields(kind: "text", text: "hi", device: "Fold", deviceID: "f1", targetDevice: "Mac")
        XCTAssertEqual(IncomingRouter.route(byName, localDeviceID: "m1", localDeviceName: "Mac"), .text("hi"))
    }

    @MainActor
    func testLongTextKeepsFullOriginal() {
        let long = String(repeating: "长文本 line\n", count: 5000)
        let store = ClipStore(limit: 10)
        let item = store.addText(long, sender: ClipSender(name: "Mac"), isRemote: false)
        XCTAssertEqual(item?.text, long)
    }
}
