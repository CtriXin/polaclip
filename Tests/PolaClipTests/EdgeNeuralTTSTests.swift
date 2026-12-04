import XCTest
@testable import PolaClip

final class EdgeNeuralTTSTests: XCTestCase {
    func testSecMSGECv2MatchesUpstreamGoldenVector() {
        // Verified directly against upstream edge-tts drm.py generate_sec_ms_gec_v2(1700000000.0)
        let token = EdgeTTSDRM.generateSecMSGECv2(unixTimestamp: 1_700_000_000.0)
        XCTAssertEqual(
            token,
            "2CD23A2CA0B2595A-F3C846C370E05F9CC83ACC5F995C5F5D87A4D0F14CE8936A0F902E64099E38A2"
        )
    }

    func testVoiceAutoSelectionPicksXiaoxiaoForChineseAndEmmaForEnglish() {
        XCTAssertEqual(EdgeNeuralVoice.preferred(for: "你好，拍立贴"), .xiaoxiao)
        XCTAssertEqual(EdgeNeuralVoice.preferred(for: "PolaClip 2026 中文混排"), .xiaoxiao)
        XCTAssertEqual(EdgeNeuralVoice.preferred(for: "Hello PolaClip, natural speech test!"), .emmaMultilingual)
    }

    func testSSMLEscapingAndSentenceChunking() {
        let escaped = EdgeNeuralTTSSynthesizer.escapeSSML("a < b & c > \"d\" 'e'\u{0007}")
        XCTAssertEqual(escaped, "a &lt; b &amp; c &gt; &quot;d&quot; &apos;e&apos;")

        let longText = Array(repeating: "这是一句用于测试分段朗读的中文句子。", count: 35).joined()
        let chunks = EdgeNeuralTTSSynthesizer.splitIntoChunks(longText, maxLength: 120)
        XCTAssertGreaterThan(chunks.count, 3)
        XCTAssertTrue(chunks.allSatisfy { !$0.isEmpty && $0.count <= 120 })
        XCTAssertEqual(chunks.joined(), longText)
    }

    func testBinaryAudioFrameHeaderStripping() throws {
        let header = Data("X-RequestId:abc\r\nContent-Type:audio/mpeg\r\nPath:audio\r\n".utf8)
        let mp3 = Data([0xFF, 0xF3, 0x64, 0xC4, 0x01, 0x02, 0x03])
        var frame = Data([UInt8((header.count >> 8) & 0xFF), UInt8(header.count & 0xFF)])
        frame.append(header)
        frame.append(mp3)
        let extracted = try XCTUnwrap(EdgeNeuralTTSSynthesizer.extractAudioPayload(from: frame))
        XCTAssertEqual(extracted, mp3)
    }

    func testLiveEdgeSynthesisWhenEnabled() async throws {
        guard ProcessInfo.processInfo.environment["POLACLIP_LIVE_EDGE_TTS"] == "1" else {
            throw XCTSkip("Set POLACLIP_LIVE_EDGE_TTS=1 to run live network synthesis check")
        }
        let mp3 = try await EdgeNeuralTTSSynthesizer.synthesizeMP3(
            text: "你好，拍立贴微软自然语音已就绪。",
            voice: .xiaoxiao
        )
        XCTAssertGreaterThan(mp3.count, 4000)
        // MPEG audio frame sync starts with 0xFF 0xF?
        XCTAssertEqual(mp3[0], 0xFF)
    }
}
