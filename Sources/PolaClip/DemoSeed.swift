import AppKit
import ImageIO
import UniformTypeIdentifiers

/// The cards on the demo stage. Everything is made up here: a landscape
/// drawn with CoreGraphics, a checklist, a labelled secret, a link and a
/// clip "from" the scripted iPhone. Nothing is read from this Mac.
@MainActor
enum DemoSeed {
    static let photoPixelSize = CGSize(width: 1600, height: 1100)
    static let photoName = "Golden hour"

    static let checklist = """
        ## Launch checklist
        - [x] Notarize build
        - [x] Sydney relay
        - [x] E2EE pairing
        - [ ] Hero video
        - [ ] Release notes
        """
    static let secretTitle = "Staging API key"
    /// Never shown: the card stays face down (CONFIDENTIAL) for the whole take.
    static let secretText = "pk_demo_0000000000000000_not_a_real_key"
    static let link = "https://github.com/ctrixin/polaclip/releases/latest"
    static let remoteText = "Gate B12 · boarding 18:40\nSeat 14A, see you in Sydney"
    /// What "arrives" at the end of the loop (announced, never shown).
    static let arrivingText = "Landed. Taxi in ten."

    static var phoneSender: ClipSender {
        ClipSender(name: DemoMode.phone.name, id: DemoMode.phone.deviceID, platform: DemoMode.phone.platform)
    }

    /// The strip, leftmost first: photo, checklist, secret, (link,) iPhone clip.
    /// The photo is written into `clipsFolder`.
    static func makeItems(profile: DemoMode.Profile, clipsFolder: URL, me: ClipSender,
                          now: Date = Date()) throws -> [ClipItem] {
        let png = try landscapePNG()
        try FileManager.default.createDirectory(at: clipsFolder, withIntermediateDirectories: true)
        let photoURL = clipsFolder.appendingPathComponent(photoName).appendingPathExtension("png")
        try png.write(to: photoURL, options: .atomic)

        func ago(_ minutes: Double) -> Date { now.addingTimeInterval(-minutes * 60) }
        func hash(_ text: String) -> String { ClipStore.hash(Data(text.utf8), kind: "text") }

        var items = [
            ClipItem(kind: .image, text: nil, imageURL: photoURL, imageSize: photoPixelSize, sender: me,
                     isRemote: false, sourceApp: L10n.tr("截图"), contentHash: ClipStore.hash(png, kind: "image"), date: ago(1)),
            ClipItem(kind: .text, text: checklist, imageURL: nil, sender: me, isRemote: false, sourceApp: L10n.tr("备忘录"),
                     contentHash: hash(checklist), date: ago(4)),
            ClipItem(kind: .secret, text: secretText, imageURL: nil, sender: me, isRemote: false,
                     contentHash: hash(secretText), date: ago(9), title: secretTitle,
                     pinColorHex: PinColor.vermilion.hex),
        ]
        if profile.includesLinkCard {
            items.append(ClipItem(kind: .link, text: link, imageURL: nil, sender: me, isRemote: false,
                                  sourceApp: "Safari", contentHash: hash(link), date: ago(16)))
        }
        items.append(ClipItem(kind: .text, text: remoteText, imageURL: nil, sender: phoneSender, isRemote: true,
                              contentHash: hash(remoteText), date: ago(27)))
        return items
    }

    // MARK: The photo

    /// A warm lakeside dusk: sky gradient, low sun, three ridgelines and
    /// their reflection. Deterministic, so every take shows the same print.
    static func landscapePNG() throws -> Data {
        let w = Int(photoPixelSize.width), h = Int(photoPixelSize.height)
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            throw CocoaError(.fileWriteUnknown)
        }
        let W = CGFloat(w), H = CGFloat(h)
        let horizon = H * 0.36
        func rgb(_ hex: UInt32, _ a: CGFloat = 1) -> CGColor {
            CGColor(colorSpace: space, components: [CGFloat((hex >> 16) & 0xFF) / 255, CGFloat((hex >> 8) & 0xFF) / 255,
                                                    CGFloat(hex & 0xFF) / 255, a])!
        }
        func gradient(_ stops: [(UInt32, CGFloat, CGFloat)]) -> CGGradient {
            CGGradient(colorsSpace: space, colors: stops.map { rgb($0.0, $0.1) } as CFArray, locations: stops.map(\.2))!
        }

        // Sky: dusk blue down to a gold horizon.
        ctx.saveGState()
        ctx.clip(to: CGRect(x: 0, y: horizon, width: W, height: H - horizon))
        ctx.drawLinearGradient(gradient([(0x2B3A6B, 1, 0), (0x8A5A8C, 1, 0.42), (0xF08A5D, 1, 0.74), (0xFFD9A0, 1, 1)]),
                               start: CGPoint(x: 0, y: H), end: CGPoint(x: 0, y: horizon), options: [])
        // The sun and its bloom.
        let sun = CGPoint(x: W * 0.64, y: horizon + H * 0.085)
        ctx.drawRadialGradient(gradient([(0xFFF3D0, 0.95, 0), (0xFFC978, 0.55, 0.28), (0xFF9A5A, 0, 1)]),
                               startCenter: sun, startRadius: 0, endCenter: sun, endRadius: H * 0.42, options: [])
        ctx.setFillColor(rgb(0xFFF6DC))
        ctx.fillEllipse(in: CGRect(x: sun.x - H * 0.045, y: sun.y - H * 0.045, width: H * 0.09, height: H * 0.09))
        // Two soft cloud bands.
        for (y, alpha, phase) in [(H * 0.80, 0.16, 0.0), (H * 0.69, 0.12, 2.1)] as [(CGFloat, CGFloat, Double)] {
            let band = CGMutablePath()
            band.move(to: CGPoint(x: 0, y: y))
            for i in 0...40 {
                let x = W * CGFloat(i) / 40
                band.addLine(to: CGPoint(x: x, y: y + CGFloat(sin(Double(i) * 0.55 + phase)) * H * 0.012))
            }
            band.addLine(to: CGPoint(x: W, y: y - H * 0.03))
            band.addLine(to: CGPoint(x: 0, y: y - H * 0.022))
            band.closeSubpath()
            ctx.addPath(band)
            ctx.setFillColor(rgb(0xFFE1C4, alpha))
            ctx.fillPath()
        }
        ctx.restoreGState()

        // Ridgelines, far to near: a few fixed sines, no randomness.
        let ridges: [(base: CGFloat, amp: CGFloat, color: UInt32, f: [Double], p: [Double])] = [
            (0.50, 0.105, 0x7A5C86, [1.3, 3.1, 7.9], [0.4, 1.9, 0.2]),
            (0.445, 0.085, 0x553F68, [1.9, 4.3, 9.7], [2.2, 0.3, 1.1]),
            (0.395, 0.050, 0x2E2540, [2.6, 5.9, 13.1], [0.9, 2.7, 4.0]),
        ]
        func ridgeY(_ r: (base: CGFloat, amp: CGFloat, color: UInt32, f: [Double], p: [Double]), _ u: Double) -> CGFloat {
            let s = 0.58 * sin(u * r.f[0] * 2 * .pi + r.p[0]) + 0.29 * sin(u * r.f[1] * 2 * .pi + r.p[1])
                + 0.13 * sin(u * r.f[2] * 2 * .pi + r.p[2])
            return H * r.base + H * r.amp * CGFloat(0.5 + 0.5 * s)
        }
        for r in ridges {
            let path = CGMutablePath()
            path.move(to: CGPoint(x: 0, y: horizon))
            for i in 0...160 {
                let u = Double(i) / 160
                path.addLine(to: CGPoint(x: W * CGFloat(u), y: ridgeY(r, u)))
            }
            path.addLine(to: CGPoint(x: W, y: horizon))
            path.closeSubpath()
            ctx.addPath(path)
            ctx.setFillColor(rgb(r.color))
            ctx.fillPath()
        }
        // Haze where the mountains meet the water.
        ctx.drawLinearGradient(gradient([(0xFFC48A, 0.42, 0), (0xFFC48A, 0, 1)]),
                               start: CGPoint(x: 0, y: horizon), end: CGPoint(x: 0, y: horizon + H * 0.14), options: [])

        // The lake: the sky mirrored and deepened, with the sun's glitter path.
        ctx.saveGState()
        ctx.clip(to: CGRect(x: 0, y: 0, width: W, height: horizon))
        ctx.drawLinearGradient(gradient([(0xF5B487, 1, 0), (0xA86A82, 1, 0.34), (0x3A3A68, 1, 0.78), (0x1F2548, 1, 1)]),
                               start: CGPoint(x: 0, y: horizon), end: .zero, options: [])
        for r in ridges {
            let path = CGMutablePath()
            path.move(to: CGPoint(x: 0, y: horizon))
            for i in 0...160 {
                let u = Double(i) / 160
                path.addLine(to: CGPoint(x: W * CGFloat(u), y: horizon - (ridgeY(r, u) - horizon) * 0.82))
            }
            path.addLine(to: CGPoint(x: W, y: horizon))
            path.closeSubpath()
            ctx.addPath(path)
            ctx.setFillColor(rgb(r.color, 0.42))
            ctx.fillPath()
        }
        var y = horizon - 6
        var k = 0
        while y > H * 0.03 {
            let depth = (horizon - y) / horizon
            let half = W * (0.018 + 0.085 * depth) * CGFloat(0.72 + 0.28 * sin(Double(k) * 1.7))
            let thick = 2.2 + 6.5 * depth
            let x = sun.x + CGFloat(sin(Double(k) * 0.9)) * W * 0.012 * depth
            ctx.setFillColor(rgb(0xFFE7B8, 0.78 * (1 - depth * 0.72)))
            ctx.addPath(CGPath(roundedRect: CGRect(x: x - half, y: y - thick, width: half * 2, height: thick),
                               cornerWidth: thick / 2, cornerHeight: thick / 2, transform: nil))
            ctx.fillPath()
            y -= thick + 5 + 9 * depth
            k += 1
        }
        ctx.restoreGState()

        // A soft vignette pulls the eye in.
        ctx.drawRadialGradient(gradient([(0x000000, 0, 0), (0x000000, 0, 0.62), (0x0A0818, 0.34, 1)]),
                               startCenter: CGPoint(x: W / 2, y: H / 2), startRadius: 0,
                               endCenter: CGPoint(x: W / 2, y: H / 2), endRadius: hypot(W, H) / 2, options: [])

        guard let image = ctx.makeImage() else { throw CocoaError(.fileWriteUnknown) }
        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(out, UTType.png.identifier as CFString, 1, nil) else {
            throw CocoaError(.fileWriteUnknown)
        }
        CGImageDestinationAddImage(dest, image, nil)
        guard CGImageDestinationFinalize(dest) else { throw CocoaError(.fileWriteUnknown) }
        return out as Data
    }
}
