import AppKit

/// The menu bar icon: the final PolaClip brand glyph
/// (`assets/brand/PolaClip-menubar-template.svg`): a brushed eyelet clip
/// gripping the top of a square instant-photo card, three left-aligned text
/// lines (the third shortest) and the short chin dash. Drawn as a crisp
/// 18 × 18 pt monochrome template so it follows the menu bar's appearance.
enum MenuBarIcon {
    static let size = NSSize(width: 18, height: 18)

    static func make(unread: Bool = false) -> NSImage {
        // Flipped, so the coordinates read exactly like the SVG's viewBox.
        let image = NSImage(size: size, flipped: true) { _ in
            NSColor.black.set()
            clip().fill()
            card().stroke()
            for line in lines {
                NSBezierPath(roundedRect: line, xRadius: line.height / 2, yRadius: line.height / 2).fill()
            }
            NSBezierPath(roundedRect: chinDash, xRadius: chinDash.height / 2, yRadius: chinDash.height / 2).fill()
            if unread {
                // Something new arrived: a dot on the card's top-right corner,
                // cut free of the frame so it reads at 18 pt.
                let ctx = NSGraphicsContext.current
                ctx?.compositingOperation = .clear
                NSBezierPath(ovalIn: NSRect(x: 12.4, y: 1.6, width: 5.4, height: 5.4)).fill()
                ctx?.compositingOperation = .sourceOver
                NSBezierPath(ovalIn: NSRect(x: 13.3, y: 2.5, width: 3.6, height: 3.6)).fill()
            }
            return true
        }
        image.isTemplate = true
        return image
    }

    /// The eyelet clip: a rounded tab over a wider jaw, with a round eyelet hole.
    static func clip() -> NSBezierPath {
        let p = NSBezierPath()
        p.windingRule = .evenOdd
        p.move(to: NSPoint(x: 6.9, y: 2.35))
        p.curve(to: NSPoint(x: 9, y: 0.45), controlPoint1: NSPoint(x: 6.9, y: 1.15), controlPoint2: NSPoint(x: 7.8, y: 0.45))
        p.curve(to: NSPoint(x: 11.1, y: 2.35), controlPoint1: NSPoint(x: 10.2, y: 0.45), controlPoint2: NSPoint(x: 11.1, y: 1.15))
        p.line(to: NSPoint(x: 11.1, y: 2.75))
        p.line(to: NSPoint(x: 12.1, y: 2.75))
        p.curve(to: NSPoint(x: 12.9, y: 3.55), controlPoint1: NSPoint(x: 12.55, y: 2.75), controlPoint2: NSPoint(x: 12.9, y: 3.1))
        p.line(to: NSPoint(x: 12.9, y: 4.8))
        p.curve(to: NSPoint(x: 12.1, y: 5.6), controlPoint1: NSPoint(x: 12.9, y: 5.25), controlPoint2: NSPoint(x: 12.55, y: 5.6))
        p.line(to: NSPoint(x: 5.9, y: 5.6))
        p.curve(to: NSPoint(x: 5.1, y: 4.8), controlPoint1: NSPoint(x: 5.45, y: 5.6), controlPoint2: NSPoint(x: 5.1, y: 5.25))
        p.line(to: NSPoint(x: 5.1, y: 3.55))
        p.curve(to: NSPoint(x: 5.9, y: 2.75), controlPoint1: NSPoint(x: 5.1, y: 3.1), controlPoint2: NSPoint(x: 5.45, y: 2.75))
        p.line(to: NSPoint(x: 6.9, y: 2.75))
        p.close()
        p.appendOval(in: NSRect(x: 9 - 0.85, y: 2.3 - 0.85, width: 1.7, height: 1.7))
        return p
    }

    /// The square instant-photo frame, open at the top where the clip grips it.
    static func card() -> NSBezierPath {
        let p = NSBezierPath()
        p.move(to: NSPoint(x: 4.1, y: 4.0))
        p.line(to: NSPoint(x: 3.35, y: 4.0))
        p.curve(to: NSPoint(x: 2.35, y: 5.0), controlPoint1: NSPoint(x: 2.8, y: 4.0), controlPoint2: NSPoint(x: 2.35, y: 4.45))
        p.line(to: NSPoint(x: 2.35, y: 15.6))
        p.curve(to: NSPoint(x: 3.35, y: 16.6), controlPoint1: NSPoint(x: 2.35, y: 16.15), controlPoint2: NSPoint(x: 2.8, y: 16.6))
        p.line(to: NSPoint(x: 14.65, y: 16.6))
        p.curve(to: NSPoint(x: 15.65, y: 15.6), controlPoint1: NSPoint(x: 15.2, y: 16.6), controlPoint2: NSPoint(x: 15.65, y: 16.15))
        p.line(to: NSPoint(x: 15.65, y: 5.0))
        p.curve(to: NSPoint(x: 14.65, y: 4.0), controlPoint1: NSPoint(x: 15.65, y: 4.45), controlPoint2: NSPoint(x: 15.2, y: 4.0))
        p.line(to: NSPoint(x: 13.9, y: 4.0))
        p.lineWidth = 1.35
        p.lineCapStyle = .round
        p.lineJoinStyle = .round
        return p
    }

    /// Three bold left-aligned text lines, the third shortest.
    static let lines: [NSRect] = [
        NSRect(x: 4.8, y: 7.15, width: 7.2, height: 1.35),
        NSRect(x: 4.8, y: 9.4, width: 8.4, height: 1.35),
        NSRect(x: 4.8, y: 11.65, width: 5.1, height: 1.35),
    ]

    /// The short chin dash (vermilion in the colour logo).
    static let chinDash = NSRect(x: 7.35, y: 14.3, width: 3.3, height: 1.0)
}
