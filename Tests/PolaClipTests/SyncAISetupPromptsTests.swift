import XCTest
@testable import PolaClip

final class SyncAISetupPromptsTests: XCTestCase {

    func testVPSRelayPromptIncludesRequiredExactFlagsAndHealthCheck() {
        let p = SyncAISetupPrompts.prompt(for: .vpsRelay, deviceName: "Macmini-M4", tailscaleIP: nil)
        XCTAssertTrue(p.contains("https://github.com/CtriXin/polaclip.git"))
        XCTAssertTrue(p.contains("./cmd/polaclip-relay"))
        XCTAssertTrue(p.contains("-profile private"))
        XCTAssertTrue(p.contains("-admin-token-file"))
        XCTAssertTrue(p.contains("chmod 600"))
        XCTAssertTrue(p.contains("127.0.0.1:8768"))
        XCTAssertTrue(p.contains("flush_interval -1"))
        XCTAssertTrue(p.contains("proxy_buffering off"))
        XCTAssertTrue(p.contains("/api/health"))
        XCTAssertTrue(p.contains("\"protocol\": 3"))
    }

    func testTailscalePromptIncludesLanHubPortAndDetectedIP() {
        let p = SyncAISetupPrompts.prompt(
            for: .tailscaleDirect,
            deviceName: "MacBook-Pro",
            tailscaleIP: "100.64.12.34"
        )
        XCTAssertTrue(p.contains("8766"))
        XCTAssertTrue(p.contains("100.64.12.34"))
        XCTAssertTrue(p.contains("`MacBook-Pro`"))
        XCTAssertTrue(p.contains("tailscale status"))
        XCTAssertTrue(p.contains("100.64.0.0/10"))
    }

    func testAutoChoosePromptCoversBothVPSAndTailscaleInEnglish() {
        let p = SyncAISetupPrompts.prompt(for: .autoChoose, deviceName: nil, tailscaleIP: nil)
        XCTAssertTrue(p.contains("Tailscale"))
        XCTAssertTrue(p.contains("polaclip-relay"))
        XCTAssertTrue(p.contains("8766"))
        XCTAssertTrue(p.contains("8768"))
        XCTAssertTrue(p.contains("AES-256-GCM"))
    }
}
