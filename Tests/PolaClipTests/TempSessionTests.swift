import CryptoKit
import XCTest
@testable import PolaClip

final class TempSessionTests: XCTestCase {
    func testECDHRoomKeyWrapRoundTrip() throws {
        let host = P256.KeyAgreement.PrivateKey()
        let joiner = P256.KeyAgreement.PrivateKey()
        let roomKey = Data(repeating: 7, count: 32)
        let hostShared = try V3.ecdh(host, peer: joiner.publicKey.x963Representation).dh
        let joinerShared = try V3.ecdh(joiner, peer: host.publicKey.x963Representation).dh
        let sealed = try TempCrypto.sealRoomKey(roomKey: roomKey, sharedSecret: hostShared,
                                                sessionID: String(repeating: "a", count: 32), targetMemberID: "member")
        XCTAssertEqual(try TempCrypto.openRoomKey(nonce: sealed.nonce, sealed: sealed.sealed,
                                                  sharedSecret: joinerShared, sessionID: String(repeating: "a", count: 32),
                                                  targetMemberID: "member"), roomKey)
    }

    func testClipRoundTripAndWrongAADRejects() throws {
        let roomKey = Data(repeating: 9, count: 32)
        let sessionID = String(repeating: "b", count: 32)
        let sealed = try TempCrypto.sealClip(innerJSON: Data("{\"text\":\"hello\"}".utf8), roomKey: roomKey,
                                             sessionID: sessionID, senderID: "sender", metaKind: "text")
        XCTAssertEqual(try TempCrypto.openClip(nonce: sealed.nonce, ciphertext: sealed.ciphertext, roomKey: roomKey,
                                               sessionID: sessionID, senderID: "sender", metaKind: "text"),
                       Data("{\"text\":\"hello\"}".utf8))
        XCTAssertThrowsError(try TempCrypto.openClip(nonce: sealed.nonce, ciphertext: sealed.ciphertext, roomKey: roomKey,
                                                     sessionID: sessionID, senderID: "other", metaKind: "text"))
    }

    func testInviteLinkAndCodeFormatting() {
        let key = Data(repeating: 1, count: 32)
        let sid = String(repeating: "c", count: 32)
        let link = TempCrypto.buildInviteLink(relay: "https://relay.example.com/", sessionID: sid, roomKey: key)
        let invite = TempCrypto.parseInviteLink(link)
        XCTAssertEqual(invite?.relay, "https://relay.example.com")
        XCTAssertEqual(invite?.sessionID, sid)
        XCTAssertEqual(invite?.roomKey, key)
        XCTAssertEqual(TempCrypto.normalizeCode("ab1- 2c"), "AB12C")
        XCTAssertEqual(TempCrypto.formatCode("ABC123"), "ABC-123")
    }

    @MainActor
    func testAutomaticSecretSendIsBlocked() {
        let manager = TempSessionManager.shared
        manager.autoBidirectional = true
        manager.sendText("password: definitely-secret", manual: false)
        XCTAssertEqual(manager.statusMessage, "检测到敏感内容，自动互传已拦截")
        manager.autoBidirectional = false
    }
}
