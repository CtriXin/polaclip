import AppKit

// Settings store these raw values independently so either channel can be muted.
enum ShutterSoundStyle: String, CaseIterable, Identifiable {
    case leica, polaroid, classic, none
    var id: Self { self }
    var title: String {
        switch self {
        case .leica: return "徕卡机械快门"
        case .polaroid: return "拍立得快门出片"
        case .classic: return "经典系统轻响（Tink）"
        case .none: return "静音"
        }
    }
}

enum CopySoundStyle: String, CaseIterable, Identifiable {
    case paperPen, stamp, classic, none
    var id: Self { self }
    var title: String {
        switch self {
        case .paperPen: return "纸笔轻划"
        case .stamp: return "拍立得盖章轻响"
        case .classic: return "经典系统轻响（Tink）"
        case .none: return "静音"
        }
    }
}

@MainActor
final class SoundEngine {
    static let shared = SoundEngine()
    private var shutter: NSSound?
    private var copy: NSSound?

    func stop() {
        shutter?.stop()
        copy?.stop()
    }

    func previewShutter() { playShutter() }
    func previewCopy() { playCopyText() }
    func playShutter() {
        let settings = PolaSettings.shared
        guard settings.sound else { return }
        switch settings.shutterSoundStyle {
        case .leica: play(Self.leicaData, on: &shutter, volume: 0.23)
        case .polaroid: play(Self.polaroidData, on: &shutter, volume: 0.23)
        case .classic: play(nil, on: &shutter, volume: 0.12)
        case .none: shutter?.stop()
        }
    }

    func playCopyText() { playCopy(isImage: false) }
    func playCopyImage() { playCopy(isImage: true) }

    private func playCopy(isImage: Bool) {
        let settings = PolaSettings.shared
        guard settings.sound else { return }
        switch settings.copySoundStyle {
        case .paperPen: play(isImage ? Self.imageData : Self.paperData, on: &copy, volume: 0.16)
        case .stamp: play(Self.stampData, on: &copy, volume: 0.16)
        case .classic: play(nil, on: &copy, volume: 0.12)
        case .none: copy?.stop()
        }
    }

    private func play(_ wav: Data?, on channel: inout NSSound?, volume: Float) {
        channel?.stop()
        if let wav {
            channel = NSSound(data: wav)
        } else {
            channel = NSSound(named: "Tink")?.copy() as? NSSound
        }
        channel?.volume = volume
        channel?.play()
    }

    private static let leicaData = leicaShutterWAV()
    private static let polaroidData = polaroidShutterWAV()
    private static let paperData = paperPenWriteWAV()
    private static let imageData = softImageCopyWAV()
    private static let stampData = stampWAV()

    nonisolated static func leicaShutterWAV() -> Data {
        render(duration: 0.130, peak: 0.76) { t, noise in
            let release = strike(t, at: 0.002, hz: 3_200, decay: 0.004) * 0.47
                + strike(t, at: 0.002, hz: 5_600, decay: 0.002) * 0.22
            let curtain = noise * envelope(t, at: 0.008, length: 0.038) * 0.24
            let catchClick = strike(t, at: 0.035, hz: 2_250, decay: 0.006) * 0.52
            let body = strike(t, at: 0.035, hz: 420, decay: 0.019) * 0.30
            return release + curtain + catchClick + body
        }
    }

    nonisolated static func polaroidShutterWAV() -> Data {
        render(duration: 0.240, peak: 0.73) { t, noise in
            let leaf = strike(t, at: 0.002, hz: 2_500, decay: 0.004) * 0.49
                + strike(t, at: 0.023, hz: 1_630, decay: 0.007) * 0.45
                + strike(t, at: 0.023, hz: 480, decay: 0.012) * 0.24
            let roller = envelope(t, at: 0.055, length: 0.180)
            let phase = 2 * Double.pi * (188 * t - 70 * t * t)
            let hum = sin(phase) * 0.078 + sin(phase * 2) * 0.026
            return leaf + roller * (hum + noise * 0.10)
        }
    }

    nonisolated static func paperPenWriteWAV() -> Data {
        render(duration: 0.145, peak: 0.67) { t, noise in
            let stroke = envelope(t, at: 0.003, length: 0.065)
                + envelope(t, at: 0.057, length: 0.084) * 0.84
            let grain = 0.79 + 0.13 * sin(t * 2 * .pi * 97) + 0.08 * sin(t * 2 * .pi * 163)
            return noise * stroke * grain
        }
    }

    nonisolated static func softImageCopyWAV() -> Data {
        render(duration: 0.075, peak: 0.66) { t, noise in
            strike(t, at: 0.001, hz: 1_380, decay: 0.009) * 0.34
                + strike(t, at: 0.010, hz: 650, decay: 0.013) * 0.26
                + noise * envelope(t, at: 0.003, length: 0.022) * 0.095
        }
    }

    nonisolated static func stampWAV() -> Data {
        render(duration: 0.085, peak: 0.71) { t, noise in
            strike(t, at: 0.002, hz: 235, decay: 0.014) * 0.63
                + strike(t, at: 0.002, hz: 590, decay: 0.008) * 0.22
                + strike(t, at: 0.034, hz: 1_200, decay: 0.007) * 0.25
                + noise * envelope(t, at: 0.031, length: 0.021) * 0.15
        }
    }

    nonisolated private static func strike(_ t: Double, at start: Double, hz: Double, decay: Double) -> Double {
        let age = t - start
        guard age >= 0 else { return 0 }
        return sin(2 * .pi * hz * age) * exp(-age / decay) * min(1, age / 0.001)
    }

    nonisolated private static func envelope(_ t: Double, at start: Double, length: Double) -> Double {
        let fraction = (t - start) / length
        guard (0...1).contains(fraction) else { return 0 }
        let sine = sin(.pi * fraction)
        return sine * sine
    }

    private struct Grain {
        var seed: UInt32 = 0xCF979565
        var x1 = 0.0, x2 = 0.0, y1 = 0.0, y2 = 0.0
        private let alpha = sin(2 * Double.pi * 2_880 / 44_100) / 2.06
        private let cosine = cos(2 * Double.pi * 2_880 / 44_100)

        // A bandpass centered near the geometric mean of 1.8 and 4.6 kHz.
        mutating func next() -> Double {
            seed = 1_664_525 &* seed &+ 1_013_904_223
            let x = Double(seed >> 8) / 8_388_608 - 1
            let y = (alpha * (x - x2) + 2 * cosine * y1 - (1 - alpha) * y2) / (1 + alpha)
            x2 = x1
            x1 = x
            y2 = y1
            y1 = y
            return y
        }
    }

    nonisolated private static func render(duration: Double, peak: Double, sample: (Double, Double) -> Double) -> Data {
        let rate: UInt32 = 44_100
        let count = Int((Double(rate) * duration).rounded())
        var grain = Grain()
        var samples: [Double] = []
        samples.reserveCapacity(count)
        for index in 0..<count {
            let t = Double(index) / Double(rate)
            let fade = min(1, t / 0.002, Double(count - 1 - index) / (Double(rate) * 0.009))
            samples.append(sample(t, grain.next()) * fade)
        }
        let gain = peak / max(samples.lazy.map(abs).max() ?? 0, .leastNonzeroMagnitude)
        let bytes = UInt32(count * 2)
        var data = Data("RIFF".utf8)
        func append<T: FixedWidthInteger>(_ value: T) {
            var littleEndian = value.littleEndian
            withUnsafeBytes(of: &littleEndian) { data.append(contentsOf: $0) }
        }
        append(bytes + 36)
        data.append(contentsOf: "WAVEfmt ".utf8)
        append(UInt32(16))
        append(UInt16(1)) // PCM
        append(UInt16(1)) // Mono
        append(rate)
        append(rate * 2)
        append(UInt16(2))
        append(UInt16(16))
        data.append(contentsOf: "data".utf8)
        append(bytes)
        for value in samples { append(Int16((value * gain * Double(Int16.max)).rounded())) }
        return data
    }
}
