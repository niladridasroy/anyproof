import AppKit
import ApplicationServices

/// Click-through underline overlay that refuses to draw anything not keyed to the current snapshot.
@MainActor
public final class OverlayController {
    /// Draw requests refused because their revision or element was no longer current (the guard working).
    public private(set) var staleDrawsBlocked = 0
    /// Times an audit found the overlay showing for a revision or element that is no longer current (must stay 0).
    public private(set) var invariantViolations = 0
    public private(set) var isShowing = false

    private let panel: NSPanel
    private let view: UnderlineView
    private var shownRevision: Int?
    private var shownElement: AXUIElement?
    private let currentRevision: () -> Int?
    private let currentElement: () -> AXUIElement?

    public init(currentRevision: @escaping () -> Int?, currentElement: @escaping () -> AXUIElement?) {
        self.currentRevision = currentRevision
        self.currentElement = currentElement
        let frame = NSScreen.screens.first?.frame ?? .zero
        panel = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        view = UnderlineView(frame: NSRect(origin: .zero, size: frame.size))
        panel.contentView = view
    }

    /// Shows underlines for rects given in top-left global (Quartz) coordinates; returns render time in ms.
    @discardableResult
    public func show(rects: [CGRect], revision: Int, element: AXUIElement, blueRects: [CGRect] = []) -> Double {
        guard currentRevision() == revision, let focused = currentElement(), CFEqual(focused, element) else {
            staleDrawsBlocked += 1
            hide()
            return 0
        }
        let start = Clock.now()
        shownRevision = revision
        shownElement = element
        let global = rects.map(Self.toCocoa)
        let blueGlobal = blueRects.map(Self.toCocoa)
        // The panel covers one display; follow the field to its display, or underlines on another monitor are clipped away.
        let screen = (global + blueGlobal).first.flatMap { rect in NSScreen.screens.first { $0.frame.intersects(rect) } } ?? NSScreen.screens.first
        if let screen, panel.frame != screen.frame {
            panel.setFrame(screen.frame, display: false)
            view.frame = NSRect(origin: .zero, size: screen.frame.size)
        }
        view.underlines = global.map { $0.offsetBy(dx: -panel.frame.minX, dy: -panel.frame.minY) }
        view.blueUnderlines = blueGlobal.map { $0.offsetBy(dx: -panel.frame.minX, dy: -panel.frame.minY) }
        if !panel.isVisible { panel.orderFrontRegardless() }
        view.needsDisplay = true
        view.displayIfNeeded()
        CATransaction.flush()
        isShowing = true
        return Clock.ms(since: start)
    }

    public func hide() {
        view.underlines = []
        view.blueUnderlines = []
        view.needsDisplay = true
        view.displayIfNeeded()
        // Clearing the content hides the underlines; the empty transparent panel stays ordered in, because ordering it
        // out and back in on every edit delays the target app's accessibility notifications.
        shownRevision = nil
        shownElement = nil
        isShowing = false
    }

    /// Called on every value or selection change: hides before any new geometry pass.
    public func invalidate() { if isShowing { hide() } }

    /// Checks the drawn state against the current snapshot; any mismatch while showing is a violation.
    public func audit() {
        guard isShowing else { return }
        let elementMatches = shownElement.flatMap { shown in currentElement().map { CFEqual($0, shown) } } ?? false
        if shownRevision != currentRevision() || !elementMatches { invariantViolations += 1 }
    }

    public static func toCocoa(_ rect: CGRect) -> CGRect {
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        return CGRect(x: rect.minX, y: primaryHeight - rect.maxY, width: rect.width, height: rect.height)
    }
}

final class UnderlineView: NSView {
    var underlines: [CGRect] = []
    var blueUnderlines: [CGRect] = []

    override func draw(_ dirtyRect: NSRect) {
        NSColor.clear.setFill()
        dirtyRect.fill()
        NSColor.systemRed.setFill()
        for rect in underlines {
            NSRect(x: rect.minX, y: rect.minY, width: rect.width, height: 2).fill()
        }
        BrandColor.blue.setFill()
        for rect in blueUnderlines {
            NSRect(x: rect.minX, y: rect.minY, width: rect.width, height: 2).fill()
        }
    }
}
