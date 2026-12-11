import AppKit

/// The menu bar icon: the colour AnyProof mark with a dot in its corner, green while AnyProof is checking the
/// app in front and grey when it is paused, off for that app, or not allowed to read text.
enum MenuBarIcon {
    private static let size = NSSize(width: 20, height: 18)
    private static let markSide: CGFloat = 16
    private static let dotDiameter: CGFloat = 6
    private static let dotRing: CGFloat = 1

    static func image(active: Bool) -> NSImage {
        guard let mark = Bundle.main.image(forResource: "Symbol") else {
            let fallback = NSImage(systemSymbolName: "text.badge.checkmark", accessibilityDescription: "AnyProof") ?? NSImage()
            fallback.isTemplate = true
            return fallback
        }
        let image = NSImage(size: size, flipped: false) { _ in
            mark.draw(in: NSRect(x: 0, y: (size.height - markSide) / 2, width: markSide, height: markSide))
            let dot = NSRect(x: size.width - dotDiameter, y: 0, width: dotDiameter, height: dotDiameter)
            // A ring in the menu bar's own colour keeps the dot readable where it overlaps the mark.
            NSColor.windowBackgroundColor.setFill()
            NSBezierPath(ovalIn: dot.insetBy(dx: -dotRing, dy: -dotRing)).fill()
            (active ? NSColor.systemGreen : NSColor.systemGray).setFill()
            NSBezierPath(ovalIn: dot).fill()
            return true
        }
        image.accessibilityDescription = active ? "AnyProof is on" : "AnyProof is off here"
        return image
    }
}
