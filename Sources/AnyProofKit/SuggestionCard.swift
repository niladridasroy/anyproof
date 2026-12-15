import AppKit

/// Suggestion card that must never activate AnyProof or take focus from the target app.
/// The suggested text itself is the Accept target, as in Grammarly. The top row holds the explanation, a bin icon
/// (Dismiss) and, when offered, a ⋯ menu with the remaining choices.
@MainActor
public final class SuggestionCard {
    public enum Choice: CaseIterable { case accept, dismiss, noBetter, changedMeaning, addToDictionary, reportIssue }

    public private(set) var isShowing = false
    private let panel: CardPanel
    private let label = ClickableLabel(labelWithString: "")
    private let detail = NSTextField(labelWithString: "")
    private let dismissButton = FirstMouseButton(title: "", target: nil, action: nil)
    private let moreButton = FirstMouseButton(title: "", target: nil, action: nil)
    private var menuChoices: [Choice] = []
    private var onChoice: ((Choice) -> Void)?
    /// Hiding the card closes a menu opened from it, so a hide asked for meanwhile waits until the menu closes.
    private var menuIsOpen = false
    private var hideAfterMenu = false

    public init() {
        panel = CardPanel(contentRect: NSRect(x: 0, y: 0, width: Self.width, height: 72),
                          styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.level = .popUpMenu
        panel.isFloatingPanel = true
        panel.becomesKeyOnlyIfNeeded = true
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        panel.backgroundColor = .windowBackgroundColor
        let content = FirstMouseView(frame: panel.contentRect(forFrameRect: panel.frame))
        label.lineBreakMode = .byWordWrapping
        label.maximumNumberOfLines = Self.maxLines
        label.font = .systemFont(ofSize: NSFont.systemFontSize, weight: .medium)
        detail.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        detail.textColor = .secondaryLabelColor
        detail.lineBreakMode = .byTruncatingTail
        Self.styleIcon(dismissButton, symbol: "trash", name: "Dismiss")
        Self.styleIcon(moreButton, symbol: "ellipsis.circle", name: "More")
        [detail, label, dismissButton, moreButton].forEach(content.addSubview)
        panel.contentView = content
        label.onPress = { [weak self] in self?.choose(.accept) }
        dismissButton.onPress = { [weak self] in self?.choose(.dismiss) }
        moreButton.onPress = { [weak self] in self?.openMoreMenu() }
    }

    private static let width: CGFloat = 400
    private static let maxLines = 4
    private static let lineHeight: CGFloat = 17
    private static let rowHeight: CGFloat = 18
    static let iconSize: CGFloat = 18

    /// The bin and ⋯ icons, shared with the list of all fixes so both look the same.
    static func styleIcon(_ button: NSButton, symbol: String, name: String) {
        button.title = ""
        button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: name)
        button.isBordered = false
        button.imagePosition = .imageOnly
        button.contentTintColor = .secondaryLabelColor
        button.toolTip = name
    }

    /// The ⋯ menu: the choices that are neither Accept nor Dismiss, dropped down from `button`.
    static func popUpMenu(_ choices: [Choice], from button: NSView, onPick: @escaping (Choice) -> Void) {
        let menu = NSMenu()
        for choice in choices { menu.addItem(ClosureMenuItem(title: title(choice)) { onPick(choice) }) }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: button.bounds.height + 2), in: button)
    }

    /// Choices reached through the ⋯ menu rather than their own button.
    public static func isMenuChoice(_ choice: Choice) -> Bool {
        choice == .noBetter || choice == .changedMeaning || choice == .addToDictionary || choice == .reportIssue
    }

    private static func title(_ choice: Choice) -> String {
        switch choice {
        case .accept: return "Accept"
        case .dismiss: return "Dismiss"
        case .noBetter: return "No better"
        case .changedMeaning: return "Changed meaning"
        case .addToDictionary: return "Add to dictionary"
        case .reportIssue: return "Report issue\u{2026}"
        }
    }

    /// Sizes the card: the top row (explanation and icons) above the suggested text.
    private func layout(text: String, original: String?, detail detailText: String?, choices: [Choice]) {
        let width = Self.width
        menuChoices = choices.filter(Self.isMenuChoice)
        dismissButton.isHidden = !choices.contains(.dismiss)
        moreButton.isHidden = menuChoices.isEmpty
        let accepts = choices.contains(.accept)
        label.isClickable = accepts
        label.textColor = accepts ? .controlAccentColor : .labelColor
        label.stringValue = text
        if let original, !original.isEmpty, original != text {
            label.attributedStringValue = Self.inlineDiff(from: original, to: text, font: label.font ?? .systemFont(ofSize: NSFont.systemFontSize))
        }
        label.preferredMaxLayoutWidth = width - 24
        let fitted = label.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: width - 24, height: .greatestFiniteMagnitude)).height
        let labelHeight = min(fitted ?? Self.lineHeight, CGFloat(Self.maxLines) * Self.lineHeight) + 4
        label.frame = NSRect(x: 12, y: 10, width: width - 24, height: labelHeight)
        let rowY = 10 + labelHeight + 6
        var iconX = width - 12 - Self.iconSize
        for button in [dismissButton, moreButton] where !button.isHidden {
            button.frame = NSRect(x: iconX, y: rowY, width: Self.iconSize, height: Self.iconSize)
            iconX -= Self.iconSize + 6
        }
        detail.stringValue = detailText ?? ""
        detail.frame = NSRect(x: 12, y: rowY + 1, width: max(0, iconX + Self.iconSize - 12 - 6), height: Self.rowHeight - 2)
        panel.setContentSize(NSSize(width: width, height: rowY + Self.rowHeight + 8))
    }

    static func inlineDiff(from original: String, to replacement: String, font: NSFont) -> NSAttributedString {
        let bold = NSFontManager.shared.convert(font, toHaveTrait: .boldFontMask)
        let result = NSMutableAttributedString()
        for part in WordDiff.parts(from: original, to: replacement) {
            switch part {
            case .same(let text):
                result.append(NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: NSColor.labelColor]))
            case .removed(let text):
                result.append(NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: NSColor.secondaryLabelColor,
                                                                            .strikethroughStyle: NSUnderlineStyle.single.rawValue]))
                result.append(NSAttributedString(string: " ", attributes: [.font: font]))
            case .added(let text):
                result.append(NSAttributedString(string: text, attributes: [.font: bold, .foregroundColor: NSColor.controlAccentColor]))
            }
        }
        return result
    }

    /// The ⋯ menu with the choices that are not Accept or Dismiss.
    private func openMoreMenu() {
        // The choice belongs to the suggestion whose menu this is, even if the card was redrawn meanwhile.
        let handler = onChoice
        menuIsOpen = true
        Self.popUpMenu(menuChoices, from: moreButton) { [weak self] choice in
            self?.menuIsOpen = false
            self?.hide()
            handler?(choice)
        }
        menuIsOpen = false
        if hideAfterMenu { hide() }
    }

    /// The card's frame in Cocoa screen coordinates.
    public var frame: CGRect { panel.frame }

    /// Shows the card just below `anchor` (top-left global Quartz coordinates). With `.accept` among the choices,
    /// clicking `text` accepts it.
    /// With `original`, the text shows as an inline edit: replaced words struck out, new words beside them.
    public func show(text: String, original: String? = nil, detail: String? = nil, below anchor: CGRect,
                     choices: [Choice] = [.accept, .dismiss], onChoice: @escaping (Choice) -> Void) {
        self.onChoice = onChoice
        layout(text: text, original: original, detail: detail, choices: choices)
        let cocoa = OverlayController.toCocoa(anchor)
        let visible = NSScreen.screens.first(where: { $0.frame.intersects(cocoa) })?.visibleFrame ?? .zero
        let height = panel.frame.height
        // Composers often sit at the bottom of the screen: open above the word when there is no room below it.
        let top = cocoa.minY - 4 - height >= visible.minY ? cocoa.minY - 4 : cocoa.maxY + 4 + height
        let left = min(max(cocoa.minX, visible.minX), visible.maxX - panel.frame.width)
        panel.setFrameTopLeftPoint(NSPoint(x: left, y: top))
        panel.orderFrontRegardless()
        isShowing = true
    }

    public func hide() {
        guard isShowing else { return }
        hideAfterMenu = menuIsOpen
        if menuIsOpen { return }
        panel.orderOut(nil)
        isShowing = false
        onChoice = nil
    }

    /// Centre of a choice's click target in top-left global Quartz coordinates, for tests: the suggested text for
    /// Accept, the bin for Dismiss, the ⋯ button for the menu choices.
    public func buttonCentre(_ choice: Choice) -> CGPoint {
        let view: NSView = switch choice {
        case .accept: label
        case .dismiss: dismissButton
        case .noBetter, .changedMeaning, .addToDictionary, .reportIssue: moreButton
        }
        let inWindow = view.convert(NSRect(origin: .zero, size: view.bounds.size), to: nil)
        let onScreen = panel.convertToScreen(inWindow)
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        return CGPoint(x: onScreen.midX, y: primaryHeight - onScreen.midY)
    }

    public var isKeyWindow: Bool { panel.isKeyWindow }

    private func choose(_ choice: Choice) {
        let handler = onChoice
        hide()
        handler?(choice)
    }
}

/// A menu item that runs a closure, so the card needs no target object per item.
final class ClosureMenuItem: NSMenuItem {
    private let handler: () -> Void
    init(title: String, handler: @escaping () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(run), keyEquivalent: "")
        target = self
    }
    required init(coder: NSCoder) { fatalError("not used from a nib") }
    @objc private func run() { handler() }
}

/// Refusing key status keeps keyboard focus, and the caret, in the target app.
final class CardPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

final class FirstMouseView: NSView {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// Acts on mouse-up without going through the responder chain, which an inactive app may not route.
final class FirstMouseButton: NSButton {
    var onPress: (() -> Void)?
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) {
        guard isEnabled else { return }
        super.mouseDown(with: event)
        onPress?()
    }
}

/// The suggested text: a click on it accepts, with a pointing-hand cursor while it can.
final class ClickableLabel: NSTextField {
    var onPress: (() -> Void)?
    var isClickable = false
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) {
        guard isClickable else { return super.mouseDown(with: event) }
        onPress?()
    }
    override func resetCursorRects() {
        if isClickable { addCursorRect(bounds, cursor: .pointingHand) }
    }
}
