import AppKit
import AnyProofKit

/// The text box's status at its bottom-right corner: spinner while checking, then a red or blue tick, or the
/// AnyProof symbol when all is clear.
/// Clicking the red or blue tick calls `onClick` (the list).
@MainActor
final class WorkingIndicator {
    enum State: Equatable { case working, suggestions, improvements, clean }

    private static let size: CGFloat = 20
    private static let badgePadding: CGFloat = 2
    private static let inset: CGFloat = 6
    /// The symbol sits further inside the round badge than the tick, which fills its own circle.
    private static let symbolPadding: CGFloat = 4

    private let panel: NSPanel
    private let spinner = NSProgressIndicator()
    private let tick = NSImageView()
    private static let checkmark = NSImage(systemSymbolName: "checkmark.circle.fill", accessibilityDescription: "Suggestions")
    private static let symbol = Bundle.main.image(forResource: "Symbol")
    private(set) var state: State?
    var onClick: (() -> Void)?
    private let clickTarget = IndicatorClickView()

    init() {
        panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: Self.size, height: Self.size),
                        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        // A light badge keeps the dark spinner and the ticks visible on black text boxes as well as white ones.
        panel.appearance = NSAppearance(named: .aqua)
        let frame = NSRect(x: 0, y: 0, width: Self.size, height: Self.size)
        let content = NSView(frame: frame)
        content.wantsLayer = true
        content.layer?.backgroundColor = NSColor.white.cgColor
        content.layer?.cornerRadius = Self.size / 2
        content.layer?.borderColor = NSColor.black.withAlphaComponent(0.15).cgColor
        content.layer?.borderWidth = 0.5
        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.frame = frame.insetBy(dx: Self.badgePadding, dy: Self.badgePadding)
        tick.frame = frame.insetBy(dx: Self.badgePadding / 2, dy: Self.badgePadding / 2)
        tick.image = Self.checkmark
        tick.imageScaling = .scaleProportionallyUpOrDown
        clickTarget.frame = frame
        content.addSubview(spinner)
        content.addSubview(tick)
        content.addSubview(clickTarget)
        panel.contentView = content
        clickTarget.onClick = { [weak self] in self?.onClick?() }
    }

    /// `field` is the text box's visible frame in top-left global (Quartz) coordinates.
    func show(_ newState: State, in field: CGRect) {
        let cocoa = OverlayController.toCocoa(field)
        panel.setFrameOrigin(NSPoint(x: cocoa.maxX - Self.size - Self.inset, y: cocoa.minY + Self.inset))
        guard newState != state else { return }
        spinner.isHidden = newState != .working
        tick.isHidden = newState == .working
        let frame = NSRect(x: 0, y: 0, width: Self.size, height: Self.size)
        switch newState {
        case .suggestions, .improvements:
            tick.image = Self.checkmark
            tick.contentTintColor = newState == .suggestions ? .systemRed : BrandColor.blue
            tick.frame = frame.insetBy(dx: Self.badgePadding / 2, dy: Self.badgePadding / 2)
        default:
            // All clear shows the brand symbol in its own colours; the green tick is the fallback without it.
            tick.image = Self.symbol ?? Self.checkmark
            tick.contentTintColor = Self.symbol == nil ? .systemGreen : nil
            tick.frame = frame.insetBy(dx: Self.symbolPadding, dy: Self.symbolPadding)
        }
        if newState == .working { spinner.startAnimation(nil) } else { spinner.stopAnimation(nil) }
        // Only the red and blue ticks have something to open; otherwise clicks fall through to the text box.
        panel.ignoresMouseEvents = newState != .suggestions && newState != .improvements
        if state == nil { panel.orderFrontRegardless() }
        state = newState
    }

    /// The indicator's frame in Cocoa screen coordinates.
    var frame: CGRect { panel.frame }

    func hide() {
        guard state != nil else { return }
        spinner.stopAnimation(nil)
        panel.orderOut(nil)
        state = nil
    }
}

/// Takes the click on the tick without activating the app, like the card's buttons.
private final class IndicatorClickView: NSView {
    var onClick: (() -> Void)?
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) { onClick?() }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }
}
