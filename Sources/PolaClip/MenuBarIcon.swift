import AppKit

/// The menu bar icon: two polaroids, one copied behind the other, drawn as a
/// crisp monochrome template so it follows the menu bar's appearance.
enum MenuBarIcon {
    static func make(unread: Bool = false) -> NSImage {
        let size = NSSize(width: 18, height: 18)
        let image = NSImage(size: size, flipped: false) { _ in
            NSColor.black.set()
            // Back print, offset up and right; only its visible part is drawn.
            let back = NSRect(x: 6.2, y: 5.2, width: 9.6, height: 11.2)
            let front = NSRect(x: 2.2, y: 1.6, width: 9.8, height: 11.6)
            NSGraphicsContext.saveGraphicsState()
            let clip = NSBezierPath(rect: NSRect(origin: .zero, size: size))
            clip.append(NSBezierPath(roundedRect: front.insetBy(dx: -1.3, dy: -1.3), xRadius: 2.2, yRadius: 2.2).reversed)
            clip.addClip()
            let backPath = NSBezierPath(roundedRect: back, xRadius: 1.6, yRadius: 1.6)
            backPath.lineWidth = 1.3
            backPath.stroke()
            NSGraphicsContext.restoreGraphicsState()

            // Front print: outline, photo window, thick chin.
            let frontPath = NSBezierPath(roundedRect: front, xRadius: 1.6, yRadius: 1.6)
            frontPath.lineWidth = 1.4
            frontPath.stroke()
            let photo = NSRect(x: front.minX + 1.9, y: front.minY + 3.6, width: front.width - 3.8, height: front.height - 5.5)
            NSBezierPath(roundedRect: photo, xRadius: 0.6, yRadius: 0.6).fill()
            if unread {
                // A small dot cut into the photo: something new arrived.
                NSGraphicsContext.current?.compositingOperation = .clear
                NSBezierPath(ovalIn: NSRect(x: photo.midX - 1.4, y: photo.midY - 1.4, width: 2.8, height: 2.8)).fill()
                NSGraphicsContext.current?.compositingOperation = .sourceOver
            }
            return true
        }
        image.isTemplate = true
        return image
    }
}
