import XCTest
@testable import PolaClip

@MainActor
final class SecretRevealDurationTests: XCTestCase {
    func testCodableRoundTrip() throws {
        let encoder = JSONEncoder()
        let decoder = JSONDecoder()
        for duration in SecretRevealDuration.allCases {
            let data = try encoder.encode(duration)
            XCTAssertEqual(try decoder.decode(SecretRevealDuration.self, from: data), duration)
        }
    }

    func testUnknownAndMissingValuesDecodeToBackwardsCompatibleDefault() throws {
        let decoder = JSONDecoder()
        XCTAssertEqual(try decoder.decode(SecretRevealDuration.self, from: Data("99".utf8)), .three)

        let defaults = UserDefaults(suiteName: "polaclip.test.reveal.\(UUID().uuidString)")!
        let settings = PolaSettings(defaults: defaults)
        XCTAssertEqual(settings.secretRevealSeconds, 3)
        settings.secretRevealSeconds = 0
        XCTAssertEqual(PolaSettings(defaults: defaults).secretRevealSeconds, 0)
    }
}
