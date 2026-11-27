// Draws the PolaClip disk image background: warm archival Polaroid paper,
// dark-graphite I-Type film strip header with signature vermilion accents,
// subtle icon drop silhouettes, and a curved vermilion arrow from PolaClip to Applications.
// Usage: swift scripts/make-dmg-background.swift out.png <scale>
import AppKit

let args = CommandLine.arguments
guard args.count >= 3, let scale = Double(args[2]) else {
    print("usage: make-dmg-background.swift out.png scale"); exit(1)
}
let w = 600.0, h = 408.0
let rep = NSBitmapImageRep(
    bitmapDataPlanes: nil,
    pixelsWide: Int(w * scale),
    pixelsHigh: Int(h * scale),
    bitsPerSample: 8,
    samplesPerPixel: 4,
    hasAlpha: true,
    isPlanar: false,
    colorSpaceName: .deviceRGB,
    bytesPerRow: 0,
    bitsPerPixel: 0
)!
rep.size = NSSize(width: w, height: h)
NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)

let vermilion = NSColor(srgbRed: 0.91, green: 0.30, blue: 0.17, alpha: 1.0)
let ink = NSColor(srgbRed: 0.16, green: 0.15, blue: 0.14, alpha: 1.0)
let warmPaper = NSColor(srgbRed: 0.972, green: 0.955, blue: 0.922, alpha: 1.0)
let warmPaperBottom = NSColor(srgbRed: 0.945, green: 0.920, blue: 0.875, alpha: 1.0)

// Warm archival paper gradient backdrop
if let grad = NSGradient(starting: warmPaper, ending: warmPaperBottom) {
    grad.draw(in: NSRect(x: 0, y: 0, width: w, height: h), angle: -90)
} else {
    warmPaper.setFill()
    NSRect(x: 0, y: 0, width: w, height: h).fill()
}

// Subtle architectural etched lens watermark in the lower-right corner
let watermark = NSColor(srgbRed: 0.18, green: 0.16, blue: 0.14, alpha: 0.045)
watermark.setStroke()
for (diam, width, dashed) in [(260.0, 1.5, false), (190.0, 1.0, true), (108.0, 1.0, false)] {
    let r = NSRect(x: w - diam * 0.56, y: -diam * 0.32, width: diam, height: diam)
    let p = NSBezierPath(ovalIn: r)
    p.lineWidth = width
    if dashed { p.setLineDash([4, 4], count: 2, phase: 0) }
    p.stroke()
}

// Top dark-graphite film strip header with warm ivory & vermilion sprocket holes
let stripH = 44.0
NSColor(srgbRed: 0.13, green: 0.125, blue: 0.12, alpha: 1.0).setFill()
NSRect(x: 0, y: h - stripH, width: w, height: stripH).fill()

// Signature 2.5pt vermilion accent rail under the film strip
vermilion.setFill()
NSRect(x: 0, y: h - stripH - 2.5, width: w, height: 2.5).fill()

// Sprocket perforations across top & bottom of film strip
var sx = 12.0
var idx = 0
while sx < w - 12 {
    let holeColor = (idx % 7 == 0) ? vermilion.withAlphaComponent(0.92) : NSColor(srgbRed: 0.96, green: 0.94, blue: 0.89, alpha: 0.72)
    holeColor.setFill()
    NSBezierPath(roundedRect: NSRect(x: sx, y: h - 11.5, width: 9, height: 5.5), xRadius: 1.4, yRadius: 1.4).fill()
    NSBezierPath(roundedRect: NSRect(x: sx, y: h - stripH + 6.0, width: 9, height: 5.5), xRadius: 1.4, yRadius: 1.4).fill()
    sx += 20.0
    idx += 1
}

// Centered film-strip brand header text
let style = NSMutableParagraphStyle()
style.alignment = .center
let filmHeaderAttrs: [NSAttributedString.Key: Any] = [
    .font: NSFont.monospacedSystemFont(ofSize: 10.5, weight: .bold),
    .foregroundColor: NSColor(srgbRed: 0.97, green: 0.95, blue: 0.90, alpha: 0.88),
    .kern: 2.4,
    .paragraphStyle: style,
]
("POLACLIP  ·  拍 立 贴  ·  I-TYPE" as NSString).draw(
    in: NSRect(x: 0, y: h - stripH + 14.5, width: w, height: 16),
    withAttributes: filmHeaderAttrs
)

// Subtle target framing tiles behind left (PolaClip.app @ 160,198) & right (Applications @ 440,198)
// Note: Finder icon Y is measured top-down (198 => AppKit bottom-up y = 408 - 198 = 210)
let iconCenterY = h - 198.0
for (cx, isTarget) in [(160.0, false), (440.0, true)] {
    let box = NSRect(x: cx - 72, y: iconCenterY - 72, width: 144, height: 144)
    let card = NSBezierPath(roundedRect: box, xRadius: 24, yRadius: 24)
    (isTarget ? vermilion.withAlphaComponent(0.055) : NSColor.white.withAlphaComponent(0.55)).setFill()
    card.fill()
    if isTarget {
        vermilion.withAlphaComponent(0.38).setStroke()
        card.lineWidth = 1.6
        card.setLineDash([6, 4], count: 2, phase: 0)
    } else {
        NSColor(srgbRed: 0.16, green: 0.15, blue: 0.14, alpha: 0.08).setStroke()
        card.lineWidth = 1.1
    }
    card.stroke()
}

// Curved vermilion dashed arrow from PolaClip (left) -> Applications (right)
let arrow = NSBezierPath()
arrow.move(to: NSPoint(x: 246, y: iconCenterY + 6))
arrow.curve(
    to: NSPoint(x: 352, y: iconCenterY + 6),
    controlPoint1: NSPoint(x: 276, y: iconCenterY + 34),
    controlPoint2: NSPoint(x: 322, y: iconCenterY + 34)
)
arrow.lineWidth = 3.2
arrow.lineCapStyle = .round
arrow.setLineDash([5, 6], count: 2, phase: 0)
vermilion.setStroke()
arrow.stroke()

let head = NSBezierPath()
head.move(to: NSPoint(x: 339, y: iconCenterY + 18))
head.line(to: NSPoint(x: 354, y: iconCenterY + 5))
head.line(to: NSPoint(x: 337, y: iconCenterY - 4))
head.lineWidth = 3.2
head.lineCapStyle = .round
head.lineJoinStyle = .round
head.stroke()

// Clean bottom installation instruction
let titleAttrs: [NSAttributedString.Key: Any] = [
    .font: NSFont.systemFont(ofSize: 16, weight: .bold),
    .foregroundColor: ink,
    .paragraphStyle: style,
]
("拖动 PolaClip 到右侧 Applications 完成安装" as NSString).draw(
    in: NSRect(x: 0, y: 66, width: w, height: 26),
    withAttributes: titleAttrs
)
let subAttrs: [NSAttributedString.Key: Any] = [
    .font: NSFont.systemFont(ofSize: 11.5, weight: .medium),
    .foregroundColor: ink.withAlphaComponent(0.55),
    .paragraphStyle: style,
]
("打开后轻触屏幕顶部边缘即可唤出跨设备拍立贴暗盒" as NSString).draw(
    in: NSRect(x: 0, y: 42, width: w, height: 20),
    withAttributes: subAttrs
)

NSGraphicsContext.restoreGraphicsState()
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: args[1]))
