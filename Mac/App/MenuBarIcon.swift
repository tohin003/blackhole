import AppKit

/// The menu bar icon: a placeholder mark (a ring around a filled disc) drawn in code. A template image, so the menu
/// bar inks it for whatever it's drawn on; drawn to its rect, so it stays crisp at any size.
enum MenuBarIcon {
    @MainActor static let image: NSImage = {
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { rect in
            let unit = rect.width / 18
            NSColor.black.set()
            let ring = NSBezierPath(ovalIn: rect.insetBy(dx: 1.5 * unit, dy: 1.5 * unit))
            ring.lineWidth = 1.5 * unit
            ring.stroke()
            NSBezierPath(ovalIn: rect.insetBy(dx: 5.5 * unit, dy: 5.5 * unit)).fill()
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "Blackhole"
        return image
    }()
}
