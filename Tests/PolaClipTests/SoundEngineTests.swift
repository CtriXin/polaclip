import XCTest
@testable import PolaClip

final class SoundEngineTests: XCTestCase {
    func testSynthesizedWAVsAreDeterministicAndWithinHeadroom() throws {
        let sounds: [(name: String, duration: Double, render: () -> Data)] = [
            ("Leica shutter", 0.130, SoundEngine.leicaShutterWAV),
            ("Polaroid shutter", 0.240, SoundEngine.polaroidShutterWAV),
            ("Paper pen", 0.145, SoundEngine.paperPenWriteWAV),
            ("Image copy", 0.075, SoundEngine.softImageCopyWAV),
            ("Stamp", 0.085, SoundEngine.stampWAV)
        ]
        for sound in sounds {
            let wav = sound.render()
            XCTAssertEqual(wav, sound.render(), sound.name)
            guard wav.count >= 44 else {
                XCTFail("Incomplete WAV header: \(sound.name)")
                continue
            }
            func integer<T: FixedWidthInteger>(at offset: Int, as type: T.Type) -> T {
                wav.withUnsafeBytes { T(littleEndian: $0.loadUnaligned(fromByteOffset: offset, as: type)) }
            }
            XCTAssertEqual(String(decoding: wav[0..<4], as: UTF8.self), "RIFF")
            XCTAssertEqual(integer(at: 4, as: UInt32.self), UInt32(wav.count - 8))
            XCTAssertEqual(String(decoding: wav[8..<16], as: UTF8.self), "WAVEfmt ")
            XCTAssertEqual(integer(at: 16, as: UInt32.self), 16)
            XCTAssertEqual(integer(at: 20, as: UInt16.self), 1)
            XCTAssertEqual(integer(at: 22, as: UInt16.self), 1)
            XCTAssertEqual(integer(at: 24, as: UInt32.self), 44_100)
            XCTAssertEqual(integer(at: 28, as: UInt32.self), 88_200)
            XCTAssertEqual(integer(at: 32, as: UInt16.self), 2)
            XCTAssertEqual(integer(at: 34, as: UInt16.self), 16)
            XCTAssertEqual(String(decoding: wav[36..<40], as: UTF8.self), "data")
            XCTAssertEqual(integer(at: 40, as: UInt32.self), UInt32(wav.count - 44))
            XCTAssertEqual((wav.count - 44) % 2, 0)
            let amplitude = stride(from: 44, to: wav.count - 1, by: 2).map {
                Double(integer(at: $0, as: Int16.self)) / Double(Int16.max)
            }
            XCTAssertEqual(Double(amplitude.count) / 44_100, sound.duration, accuracy: 0.001)
            XCTAssertTrue(amplitude.allSatisfy(\.isFinite), sound.name)
            let peak = try XCTUnwrap(amplitude.map(abs).max(), sound.name)
            XCTAssertGreaterThan(peak, 0.60, sound.name)
            XCTAssertLessThan(peak, 0.98, sound.name)
            XCTAssertEqual(amplitude.first, 0, sound.name)
            XCTAssertEqual(amplitude.last, 0, sound.name)
        }
    }
}

@MainActor
final class CaptureFeedbackSettingsTests: XCTestCase {
    func testDefaultsAndIndependentSelectionsSurviveRelaunch() {
        let suite = "polaclip.test.capture-feedback.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = PolaSettings(defaults: defaults)
        XCTAssertEqual(settings.shutterSoundStyle, .leica)
        XCTAssertEqual(settings.copySoundStyle, .paperPen)
        XCTAssertEqual(settings.screenshotAnimationStyle, .dynamicIsland)
        settings.shutterSoundStyle = .none
        settings.copySoundStyle = .stamp
        settings.screenshotAnimationStyle = .ghostLens
        let reloaded = PolaSettings(defaults: defaults)
        XCTAssertTrue(reloaded.sound)
        XCTAssertEqual(reloaded.shutterSoundStyle, .none)
        XCTAssertEqual(reloaded.copySoundStyle, .stamp)
        XCTAssertEqual(reloaded.screenshotAnimationStyle, .ghostLens)
    }
}
