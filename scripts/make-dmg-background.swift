// Draws the PolaClip disk image background: warm archival paper, a film
// strip along the top and a hand-drawn arrow from the app to Applications.
// Usage: swift scripts/make-dmg-background.swift out.png <scale>
import AppKit

let args = CommandLine.arguments
guard args.count >= 3, let scale = Double(args[2]) else {
    print("usage: make-dmg-background.swift out.png scale"); exit(1)
}
let w = 600.0, h = 408.0
let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(w * scale), pixelsHigh: Int(h * scale),
                           bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                           colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
rep.size = NSSize(width: w, height: h)
NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)

NSColor(calibratedRed: 0xF7 / 255, green: 0xF4 / 255, blue: 0xEE / 255, alpha: 1).setFill()
NSRect(x: 0, y: 0, width: w, height: h).fill()

// Film strip with sprocket holes.
NSColor(calibratedWhite: 0.16, alpha: 1).setFill()
NSRect(x: 0, y: h - 34, width: w, height: 34).fill()
let colors: [NSColor] = [NSColor(calibratedWhite: 0.8, alpha: 1), NSColor(calibratedRed: 0.13, green: 0.83, blue: 0.93, alpha: 1),
                         .white, NSColor(calibratedRed: 0.65, green: 0.55, blue: 0.98, alpha: 1)]
var x = 10.0, i = 0
while x < w {
    colors[(i / 6) % colors.count].withAlphaComponent(0.9).setFill()
    NSBezierPath(roundedRect: NSRect(x: x, y: h - 12, width: 9, height: 6), xRadius: 1.5, yRadius: 1.5).fill()
    NSBezierPath(roundedRect: NSRect(x: x, y: h - 28, width: 9, height: 6), xRadius: 1.5, yRadius: 1.5).fill()
    x += 18; i += 1
}

// Arrow.
let arrow = NSBezierPath()
arrow.move(to: NSPoint(x: 232, y: 232))
arrow.curve(to: NSPoint(x: 372, y: 232), controlPoint1: NSPoint(x: 270, y: 262), controlPoint2: NSPoint(x: 334, y: 262))
arrow.lineWidth = 3
arrow.lineCapStyle = .round
arrow.setLineDash([2, 7], count: 2, phase: 0)
NSColor(calibratedRed: 0.24, green: 0.56, blue: 1, alpha: 1).setStroke()
arrow.stroke()
let head = NSBezierPath()
head.move(to: NSPoint(x: 358, y: 244))
head.line(to: NSPoint(x: 374, y: 231))
head.line(to: NSPoint(x: 356, y: 222))
head.lineWidth = 3
head.lineCapStyle = .round
head.lineJoinStyle = .round
head.stroke()

let style = NSMutableParagraphStyle()
style.alignment = .center
let title: [NSAttributedString.Key: Any] = [
    .font: NSFont(name: "Noteworthy-Bold", size: 17) ?? NSFont.boldSystemFont(ofSize: 17),
    .foregroundColor: NSColor(calibratedWhite: 0.25, alpha: 1), .paragraphStyle: style]
("拖到 Applications 安装 PolaClip" as NSString).draw(in: NSRect(x: 0, y: 70, width: w, height: 30), withAttributes: title)
let sub: [NSAttributedString.Key: Any] = [
    .font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor(calibratedWhite: 0.45, alpha: 1), .paragraphStyle: style]
("可与 Clipline 同时安装、互不影响" as NSString).draw(in: NSRect(x: 0, y: 48, width: w, height: 20), withAttributes: sub)

NSGraphicsContext.restoreGraphicsState()
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: args[1]))
