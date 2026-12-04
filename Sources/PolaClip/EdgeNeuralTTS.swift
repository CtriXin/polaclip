import AVFoundation
import Foundation

/// Pure-Swift Microsoft Edge Read Aloud free Neural TTS engine (zero API key, zero external binaries).
///
/// Implements Microsoft's current v2 `Sec-MS-GEC` handshake (`CS64-SHA256` + `muid` cookie +
/// RFC 2616 `Date` clock-skew auto-correction), sentence-aware chunked WebSocket synthesis over
/// `URLSessionWebSocketTask`, and low-latency in-memory MP3 playback via `AVAudioPlayer`.
enum EdgeNeuralVoice: String, CaseIterable, Sendable {
    case xiaoxiao = "zh-CN-XiaoxiaoNeural"
    case yunxi = "zh-CN-YunxiNeural"
    case xiaoyi = "zh-CN-XiaoyiNeural"
    case yunjian = "zh-CN-YunjianNeural"
    case emmaMultilingual = "en-US-EmmaMultilingualNeural"

    var displayName: String {
        switch self {
        case .xiaoxiao: return "晓晓"
        case .yunxi: return "云希"
        case .xiaoyi: return "晓伊"
        case .yunjian: return "云健"
        case .emmaMultilingual: return "Emma"
        }
    }

    var xmlLang: String {
        switch self {
        case .emmaMultilingual: return "en-US"
        default: return "zh-CN"
        }
    }

    /// Picks the best natural neural voice based on script composition.
    static func preferred(for text: String, chineseDefault: EdgeNeuralVoice = .xiaoxiao) -> EdgeNeuralVoice {
        let hasCJK = text.unicodeScalars.contains { scalar in
            (0x4E00...0x9FFF).contains(scalar.value)
                || (0x3400...0x4DBF).contains(scalar.value)
                || (0x3000...0x303F).contains(scalar.value)
        }
        return hasCJK ? chineseDefault : .emmaMultilingual
    }
}

/// Microsoft Edge Read Aloud v2 DRM token generator (`Sec-MS-GEC-Version: 2-143.0.3650.75`).
/// Ported bit-for-bit from upstream `edge-tts` so WebSocket handshakes succeed reliably.
enum EdgeTTSDRM {
    static let trustedClientToken = "6A5AA1D4EAFF4E9FB37E23D68491D6F4"
    static let chromiumFullVersion = "143.0.3650.75"
    static let chromiumMajorVersion = "143"
    static let secMSGECVersion = "2-\(chromiumFullVersion)"
    static let wssBaseURL = "wss://speech.platform.bing.com/consumer/speech/synthesize/readaloud/edge/v1"
    static let originHeader = "chrome-extension://jdiccldimpdaibmpdkjnbmckianbfold"
    static let userAgent = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/\(chromiumMajorVersion).0.0.0 Safari/537.36 Edg/\(chromiumMajorVersion).0.0.0"

    private static let winEpoch: Double = 11_644_473_600.0
    private static let lock = NSLock()
    private static var clockSkewSeconds: Double = 0.0

    private static let sha256Initial: [UInt32] = [
        0x6A09E667, 0xBB67AE85, 0x3C6EF372, 0xA54FF53A,
        0x510E527F, 0x9B05688C, 0x1F83D9AB, 0x5BE0CD19
    ]
    private static let sha256State: [UInt32] = [
        0xFD9FBEA2, 0x91243CE7, 0xBE499094, 0xCD2E1E0A,
        0x6C006F49, 0x04BD35AB, 0xFEB0A7E4, 0x03EFFBD2
    ]
    private static let sha256Schedule: [UInt32] = [
        0xEB24BF9E, 0x1558691F, 0xA0C09EE2, 0x0CFA32BA,
        0xA622EE8C, 0xD1DD9491, 0xC0DD25A0, 0xF9E70AB6,
        0xF0C31573, 0x7058CE4E, 0x7188E606, 0x00E5AB33,
        0xD258B060, 0x72766564
    ]
    private static let sha256RoundConstants: [UInt32] = [
        0x428A2F98, 0x71374491, 0xB5C0FBCF, 0xE9B5DBA5, 0x3956C25B, 0x59F111F1, 0x923F82A4, 0xAB1C5ED5,
        0xD807AA98, 0x12835B01, 0x243185BE, 0x550C7DC3, 0x72BE5D74, 0x80DEB1FE, 0x9BDC06A7, 0xC19BF174,
        0xE49B69C1, 0xEFBE4786, 0x0FC19DC6, 0x240CA1CC, 0x2DE92C6F, 0x4A7484AA, 0x5CB0A9DC, 0x76F988DA,
        0x983E5152, 0xA831C66D, 0xB00327C8, 0xBF597FC7, 0xC6E00BF3, 0xD5A79147, 0x06CA6351, 0x14292967,
        0x27B70A85, 0x2E1B2138, 0x4D2C6DFC, 0x53380D13, 0x650A7354, 0x766A0ABB, 0x81C2C92E, 0x92722C85,
        0xA2BFE8A1, 0xA81A664B, 0xC24B8B70, 0xC76C51A3, 0xD192E819, 0xD6990624, 0xF40E3585, 0x106AA070,
        0x19A4C116, 0x1E376C08, 0x2748774C, 0x34B0BCB5, 0x391C0CB3, 0x4ED8AA4A, 0x5B9CCA4F, 0x682E6FF3,
        0x748F82EE, 0x78A5636F, 0x84C87814, 0x8CC70208, 0x90BEFFFA, 0xA4506CEB, 0xBEF9A3F7, 0xC67178F2
    ]
    private static let sha256Adjustment: UInt32 = 0xC9DC06A7
    private static let sha256BlockConstants: [UInt32] = {
        var arr = sha256RoundConstants
        arr[14] = sha256Adjustment
        return arr
    }()
    private static let sha256Sigma0Adjustment: UInt32 = 0x059C0B80
    private static let sha256Sigma1Adjustment: UInt32 = 0x000B92C0

    private static let cs64Coefficients: [(UInt32, UInt32)] = [
        (0xE82E91B1, 0xB32700D0),
        (0x44DE24C6, 0x88DFF51D),
        (0x3BEB65BC, 0x29514038),
        (0xC89C5933, 0xB328CBDF),
        (0x8D1EC211, 0xD405B4D5),
        (0x314EF5D5, 0x26E55F3C),
        (0xE92491B1, 0x607801C6),
        (0xF0A5B9D5, 0x82B2C1FB),
        (0x06064CF3, 0xFA51A3DA),
        (0xDA79FA60, 0x207CC464),
        (0xBED20560, 0x3C3C74F3),
        (0x89F9C9F8, 0xD2D14B61),
        (0x35FA38C6, 0xBB04A2C1),
        (0xCB49E3C6, 0xC5626167)
    ]
    private static let cs64Factor: UInt32 = 0x82893933
    private static let cs64Adjustment0: UInt32 = 0xF2F90B1A
    private static let cs64Adjustment1: UInt32 = 0x0B1A0000

    static func currentUnixTimestamp() -> Double {
        lock.lock()
        let skew = clockSkewSeconds
        lock.unlock()
        return Date().timeIntervalSince1970 + skew
    }

    static func adjustClockSkew(fromServerDateHeader dateStr: String) -> Bool {
        let fmts = [
            "EEE, dd MMM yyyy HH:mm:ss zzz",
            "EEEE, dd-MMM-yy HH:mm:ss zzz",
            "EEE MMM d HH:mm:ss yyyy"
        ]
        var parsed: Date?
        for f in fmts {
            let df = DateFormatter()
            df.locale = Locale(identifier: "en_US_POSIX")
            df.timeZone = TimeZone(secondsFromGMT: 0)
            df.dateFormat = f
            if let d = df.date(from: dateStr) {
                parsed = d
                break
            }
        }
        guard let serverDate = parsed else { return false }
        lock.lock()
        let clientNow = Date().timeIntervalSince1970 + clockSkewSeconds
        clockSkewSeconds += serverDate.timeIntervalSince1970 - clientNow
        lock.unlock()
        return true
    }

    static func generateMUID() -> String {
        var bytes = [UInt8](repeating: 0, count: 16)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        return bytes.map { String(format: "%02X", $0) }.joined()
    }

    private static func rotr(_ v: UInt32, _ n: UInt32) -> UInt32 {
        (v >> n) | (v << (32 - n))
    }

    private static func rol16(_ v: UInt32) -> UInt32 {
        (v << 16) | (v >> 16)
    }

    private static func sigma0(_ v: UInt32) -> UInt32 {
        rotr(v, 7) ^ rotr(v, 18) ^ (v >> 3)
    }

    private static func sigma1(_ v: UInt32) -> UInt32 {
        rotr(v, 17) ^ rotr(v, 19) ^ (v >> 10)
    }

    private static func expandSchedule(_ words: inout [UInt32], firstWord: Int = 16) {
        for idx in firstWord..<64 {
            let w = sigma1(words[idx - 2]) &+ words[idx - 7] &+ sigma0(words[idx - 15]) &+ words[idx - 16]
            words.append(w)
        }
    }

    private static func sha256Rounds(_ state: [UInt32], words: [UInt32], firstRound: Int = 0) -> [UInt32] {
        var a = state[0], b = state[1], c = state[2], d = state[3]
        var e = state[4], f = state[5], g = state[6], h = state[7]
        let constants = (firstRound == 14) ? sha256BlockConstants : sha256RoundConstants
        for idx in firstRound..<64 {
            let s1 = rotr(e, 6) ^ rotr(e, 11) ^ rotr(e, 25)
            let ch = g ^ (e & (f ^ g))
            let t1 = h &+ s1 &+ ch &+ constants[idx] &+ words[idx]
            let s0 = rotr(a, 2) ^ rotr(a, 13) ^ rotr(a, 22)
            let maj = (a & b) | (c & (a | b))
            let t2 = s0 &+ maj
            h = g
            g = f
            f = e
            e = d &+ t1
            d = c
            c = b
            b = a
            a = t1 &+ t2
        }
        return [a, b, c, d, e, f, g, h]
    }

    private static func sha256Init(_ prefix7: [UInt8]) -> [UInt32] {
        var words = [UInt32](repeating: 0, count: 14)
        let w14 = (UInt32(prefix7[0]) << 16) | (UInt32(prefix7[1]) << 8) | UInt32(prefix7[2])
        let w15 = (UInt32(prefix7[3]) << 24) | (UInt32(prefix7[4]) << 16) | (UInt32(prefix7[5]) << 8) | UInt32(prefix7[6])
        words.append(w14)
        words.append(w15)
        for idx in 16..<30 {
            var value = sha256Schedule[idx - 16]
            if idx - 2 >= 14 {
                let s1 = sigma1(words[idx - 2])
                value = value &+ (idx == 16 ? (s1 ^ sha256Sigma1Adjustment) : s1)
            }
            if idx - 7 >= 14 {
                value = value &+ words[idx - 7]
            }
            if idx - 15 >= 14 {
                let s0 = sigma0(words[idx - 15])
                value = value &+ (idx == 29 ? (s0 ^ sha256Sigma0Adjustment) : s0)
            }
            words.append(value)
        }
        let w30 = sigma1(words[28]) &+ words[23] &+ sigma0(words[15]) &+ words[14] &+ sha256Adjustment &- sha256RoundConstants[14]
        words.append(w30)
        expandSchedule(&words, firstWord: 31)
        let working = sha256Rounds(sha256State, words: words, firstRound: 14)
        return zip(sha256Initial, working).map { $0 &+ $1 }
    }

    private static func sha256Digest(_ data: [UInt8]) -> [UInt8] {
        precondition(data.count >= 7)
        let length = 57 + data.count
        var padded = Array(data[7...])
        padded.append(0x80)
        let zeroCount = ((55 - length) % 64 + 64) % 64
        padded.append(contentsOf: repeatElement(UInt8(0), count: zeroCount))
        let bitLen = UInt64(length) * 8
        for shift in stride(from: 56, through: 0, by: -8) {
            padded.append(UInt8((bitLen >> shift) & 0xFF))
        }

        var state = sha256Init(Array(data[0..<7]))
        var offset = 0
        while offset < padded.count {
            var words: [UInt32] = []
            words.reserveCapacity(64)
            for i in 0..<16 {
                let base = offset + i * 4
                let w = (UInt32(padded[base]) << 24)
                    | (UInt32(padded[base + 1]) << 16)
                    | (UInt32(padded[base + 2]) << 8)
                    | UInt32(padded[base + 3])
                words.append(w)
            }
            expandSchedule(&words)
            let working = sha256Rounds(state, words: words)
            state = zip(state, working).map { $0 &+ $1 }
            offset += 64
        }

        var out: [UInt8] = []
        out.reserveCapacity(32)
        for word in state {
            out.append(UInt8((word >> 24) & 0xFF))
            out.append(UInt8((word >> 16) & 0xFF))
            out.append(UInt8((word >> 8) & 0xFF))
            out.append(UInt8(word & 0xFF))
        }
        return out
    }

    private static func wordsLE4Even(_ data: [UInt8]) -> [UInt32] {
        var padded = data
        let rem = (4 - (padded.count % 4)) % 4
        if rem > 0 {
            padded.append(contentsOf: repeatElement(UInt8(0), count: rem))
        }
        if padded.isEmpty { return [] }
        var words: [UInt32] = []
        words.reserveCapacity(padded.count / 4 + 1)
        for i in stride(from: 0, to: padded.count, by: 4) {
            let w = UInt32(padded[i])
                | (UInt32(padded[i + 1]) << 8)
                | (UInt32(padded[i + 2]) << 16)
                | (UInt32(padded[i + 3]) << 24)
            words.append(w)
        }
        if words.count % 2 != 0 {
            words.append(0)
        }
        return words
    }

    private static func cs64Digest(_ data: [UInt8], digest: [UInt8]) -> (UInt32, UInt32) {
        let rawA = UInt32(digest[0]) | (UInt32(digest[1]) << 8) | (UInt32(digest[2]) << 16) | (UInt32(digest[3]) << 24)
        let rawB = UInt32(digest[4]) | (UInt32(digest[5]) << 8) | (UInt32(digest[6]) << 16) | (UInt32(digest[7]) << 24)
        let keyA = rawA | 1
        let keyB = rawB | 1
        let factor0 = keyA &* cs64Factor
        let factor1 = keyB &* cs64Factor

        var terms: [UInt32] = []
        var offsets: [UInt32] = []
        for (idx, (coeff, off)) in cs64Coefficients.enumerated() {
            terms.append(coeff &* (idx % 2 == 0 ? factor0 : factor1))
            offsets.append(off)
        }

        var prefixed: [UInt8] = [0]
        prefixed.append(contentsOf: data)
        for (idx, word) in wordsLE4Even(prefixed).enumerated() {
            var term = word &* (idx % 2 == 0 ? keyA : keyB)
            var off = rol16(word) &* (idx % 2 == 0 ? 0xEF0569FB : 0xC31713DB)
            if idx == 0 {
                term = term &+ (cs64Adjustment0 &* factor0)
                off = off &+ cs64Adjustment1
            }
            terms.append(term)
            offsets.append(off)
        }

        var swapAcc: UInt32 = 0
        var swapLast: UInt32 = 0
        var state: UInt32 = 0
        var acc: UInt32 = 0

        for idx in stride(from: 0, to: terms.count, by: 2) {
            let x = terms[idx]
            let y = terms[idx + 1]
            var t = rol16(offsets[idx] &+ x)
            var q = t &* 0x76F50F34
            swapAcc = swapAcc &+ (rol16(q) &* 0xC3EFEA97 &+ q)
            t = rol16(offsets[idx + 1] &+ y)
            q = t &* 0x1881CE3C
            swapLast = rol16(q) &* 0x35BD1EC9 &+ q
            swapAcc = swapAcc &+ swapLast

            state = (state &* keyA) &+ x
            state = rol16(state) &* 0xCF98B111
            state = rol16(state) &* 0x87085B9F
            state = rol16(state) &* 0x12CEB96D
            state = rol16(state) &* 0x257E1D83
            acc = acc &+ state

            t = (state &* keyB) &+ y
            t = rol16(t) &* 0xA27416F5
            t = rol16(t) &* 0xD38396FF
            state = rol16(rol16(t) &* 0x7C932B89) &* 0xBFA49F69
            acc = acc &+ state
        }
        return (swapLast ^ state, swapAcc ^ acc)
    }

    static func generateSecMSGECv2(unixTimestamp: Double? = nil) -> String {
        var ticks = unixTimestamp ?? currentUnixTimestamp()
        ticks += winEpoch
        ticks -= ticks.truncatingRemainder(dividingBy: 300.0)
        // Integer Windows 100ns ticks
        let ticksInt = Int64(ticks.rounded(.down)) * 10_000_000
        let inputStr = "\(ticksInt)\(trustedClientToken)"
        let bytes = Array(inputStr.utf8)
        let digest = sha256Digest(bytes)
        let (lo, hi) = cs64Digest(bytes, digest: digest)
        var csBytes = [UInt8](repeating: 0, count: 8)
        csBytes[0] = UInt8(lo & 0xFF)
        csBytes[1] = UInt8((lo >> 8) & 0xFF)
        csBytes[2] = UInt8((lo >> 16) & 0xFF)
        csBytes[3] = UInt8((lo >> 24) & 0xFF)
        csBytes[4] = UInt8(hi & 0xFF)
        csBytes[5] = UInt8((hi >> 8) & 0xFF)
        csBytes[6] = UInt8((hi >> 16) & 0xFF)
        csBytes[7] = UInt8((hi >> 24) & 0xFF)
        let csHex = csBytes.map { String(format: "%02X", $0) }.joined()
        let shaHex = digest.map { String(format: "%02X", $0) }.joined()
        return "\(csHex)-\(shaHex)"
    }
}

/// Text sanitization, SSML building, binary frame stripping, and live WebSocket MP3 synthesis.
enum EdgeNeuralTTSSynthesizer {
    enum SynthesisError: Error {
        case invalidURL
        case emptyAudio
        case handshakeRejected(status: Int, serverDate: String?)
        case cancelled
    }

    /// Escapes XML entities and strips control characters illegal in SSML 1.0.
    static func escapeSSML(_ text: String) -> String {
        var out = ""
        out.reserveCapacity(text.count + 16)
        for scalar in text.unicodeScalars {
            let v = scalar.value
            if v < 0x20 && v != 0x09 && v != 0x0A && v != 0x0D {
                continue
            }
            switch scalar {
            case "&": out.append("&amp;")
            case "<": out.append("&lt;")
            case ">": out.append("&gt;")
            case "\"": out.append("&quot;")
            case "'": out.append("&apos;")
            default: out.unicodeScalars.append(scalar)
            }
        }
        return out
    }

    /// Splits long text along natural sentence boundaries so first audio plays in <1s.
    static func splitIntoChunks(_ text: String, maxLength: Int = 420) -> [String] {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        guard trimmed.count > maxLength else { return [trimmed] }

        let separators = CharacterSet(charactersIn: "。！？.!?\n;；")
        var chunks: [String] = []
        var current = ""

        for ch in trimmed {
            current.append(ch)
            let isBoundary = ch.unicodeScalars.allSatisfy { separators.contains($0) }
            if (isBoundary && current.count >= maxLength / 2) || current.count >= maxLength {
                let piece = current.trimmingCharacters(in: .whitespacesAndNewlines)
                if !piece.isEmpty { chunks.append(piece) }
                current = ""
            }
        }
        let tail = current.trimmingCharacters(in: .whitespacesAndNewlines)
        if !tail.isEmpty { chunks.append(tail) }
        return chunks
    }

    /// Strips Microsoft Edge binary WebSocket message header (2-byte BE length + header text) to extract pure MP3 bytes.
    static func extractAudioPayload(from binaryFrame: Data) -> Data? {
        guard binaryFrame.count > 2 else { return nil }
        let headerLen = (Int(binaryFrame[binaryFrame.startIndex]) << 8) | Int(binaryFrame[binaryFrame.startIndex + 1])
        let payloadStart = 2 + headerLen
        guard payloadStart < binaryFrame.count else { return nil }
        return binaryFrame.subdata(in: payloadStart..<binaryFrame.count)
    }

    private static let cacheLock = NSLock()
    private static var mp3Cache: [String: Data] = [:]
    private static var mp3CacheOrder: [String] = []
    private static let maxCacheEntries = 16

    static func synthesizeMP3(text: String, voice: EdgeNeuralVoice, rate: String = "+4%") async throws -> Data {
        let cacheKey = "\(voice.rawValue)|\(rate)|\(text)"
        cacheLock.lock()
        if let hit = mp3Cache[cacheKey] {
            cacheLock.unlock()
            return hit
        }
        cacheLock.unlock()

        do {
            let data = try await synthesizeOnce(text: text, voice: voice, rate: rate)
            storeCache(key: cacheKey, data: data)
            return data
        } catch SynthesisError.handshakeRejected(let status, let serverDate) where status == 403 {
            if let serverDate, EdgeTTSDRM.adjustClockSkew(fromServerDateHeader: serverDate) {
                let data = try await synthesizeOnce(text: text, voice: voice, rate: rate)
                storeCache(key: cacheKey, data: data)
                return data
            }
            throw SynthesisError.handshakeRejected(status: status, serverDate: serverDate)
        }
    }

    private static func storeCache(key: String, data: Data) {
        cacheLock.lock()
        if mp3Cache[key] == nil {
            mp3CacheOrder.append(key)
            if mp3CacheOrder.count > maxCacheEntries {
                let oldest = mp3CacheOrder.removeFirst()
                mp3Cache.removeValue(forKey: oldest)
            }
        }
        mp3Cache[key] = data
        cacheLock.unlock()
    }

    private static func synthesizeOnce(text: String, voice: EdgeNeuralVoice, rate: String) async throws -> Data {
        let gec = EdgeTTSDRM.generateSecMSGECv2()
        let connId = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        let urlStr = "\(EdgeTTSDRM.wssBaseURL)?TrustedClientToken=\(EdgeTTSDRM.trustedClientToken)&Sec-MS-GEC=\(gec)&Sec-MS-GEC-Version=\(EdgeTTSDRM.secMSGECVersion)&ConnectionId=\(connId)"
        guard let url = URL(string: urlStr) else { throw SynthesisError.invalidURL }

        var request = URLRequest(url: url, timeoutInterval: 8)
        request.setValue(EdgeTTSDRM.originHeader, forHTTPHeaderField: "Origin")
        request.setValue("no-cache", forHTTPHeaderField: "Pragma")
        request.setValue("no-cache", forHTTPHeaderField: "Cache-Control")
        request.setValue(EdgeTTSDRM.userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("en-US,en;q=0.9", forHTTPHeaderField: "Accept-Language")
        request.setValue("muid=\(EdgeTTSDRM.generateMUID());", forHTTPHeaderField: "Cookie")

        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 8
        cfg.timeoutIntervalForResource = 15
        let session = URLSession(configuration: cfg)
        let ws = session.webSocketTask(with: request)
        ws.resume()
        defer {
            ws.cancel(with: .normalClosure, reason: nil)
            session.invalidateAndCancel()
        }

        let speechConfig = """
        Content-Type:application/json; charset=utf-8\r
        Path:speech.config\r
        \r
        {"context":{"synthesis":{"audio":{"metadataoptions":{"sentenceBoundaryEnabled":"false","wordBoundaryEnabled":"false"},"outputFormat":"audio-24khz-48kbitrate-mono-mp3"}}}}
        """

        let reqId = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        let escaped = escapeSSML(text)
        let ssml = """
        X-RequestId:\(reqId)\r
        Content-Type:application/ssml+xml\r
        Path:ssml\r
        \r
        <speak version='1.0' xmlns='http://www.w3.org/2001/10/synthesis' xml:lang='\(voice.xmlLang)'><voice name='\(voice.rawValue)'><prosody pitch='+0Hz' rate='\(rate)' volume='+0%'>\(escaped)</prosody></voice></speak>
        """

        do {
            try await ws.send(.string(speechConfig))
            try await ws.send(.string(ssml))
        } catch {
            if let httpResp = ws.response as? HTTPURLResponse {
                throw SynthesisError.handshakeRejected(
                    status: httpResp.statusCode,
                    serverDate: httpResp.value(forHTTPHeaderField: "Date")
                )
            }
            throw error
        }

        var audio = Data()
        while !Task.isCancelled {
            let msg: URLSessionWebSocketTask.Message
            do {
                msg = try await ws.receive()
            } catch {
                if !audio.isEmpty { break }
                if let httpResp = ws.response as? HTTPURLResponse {
                    throw SynthesisError.handshakeRejected(
                        status: httpResp.statusCode,
                        serverDate: httpResp.value(forHTTPHeaderField: "Date")
                    )
                }
                throw error
            }
            switch msg {
            case .string(let txt):
                if txt.contains("Path:turn.end") {
                    guard !audio.isEmpty else { throw SynthesisError.emptyAudio }
                    return audio
                }
            case .data(let frame):
                if let chunk = extractAudioPayload(from: frame) {
                    audio.append(chunk)
                }
            @unknown default:
                break
            }
        }

        if Task.isCancelled { throw SynthesisError.cancelled }
        guard !audio.isEmpty else { throw SynthesisError.emptyAudio }
        return audio
    }
}

/// Manages chunked streaming synthesis + AVAudioPlayer playback on MainActor with clean cancellation.
@MainActor
final class EdgeNeuralAudioPlayer: NSObject, AVAudioPlayerDelegate {
    private var player: AVAudioPlayer?
    private var finishContinuation: CheckedContinuation<Void, Never>?

    func play(mp3Data: Data) async throws {
        stop()
        let p = try AVAudioPlayer(data: mp3Data)
        p.delegate = self
        p.prepareToPlay()
        self.player = p
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            self.finishContinuation = cont
            if !p.play() {
                self.finishContinuation = nil
                cont.resume()
            }
        }
    }

    func stop() {
        player?.delegate = nil
        player?.stop()
        player = nil
        if let cont = finishContinuation {
            finishContinuation = nil
            cont.resume()
        }
    }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.player = nil
            if let cont = self.finishContinuation {
                self.finishContinuation = nil
                cont.resume()
            }
        }
    }

    nonisolated func audioPlayerDecodeErrorDidOccur(_ player: AVAudioPlayer, error: Error?) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.player = nil
            if let cont = self.finishContinuation {
                self.finishContinuation = nil
                cont.resume()
            }
        }
    }
}
