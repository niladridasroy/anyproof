import AppKit

/// Every suggestion for one text box in a single panel: click a suggestion's text to accept it, or Resolve all.
/// Each row has the card's bin (Dismiss) and, when offered, its ⋯ menu; those leave the panel for the caller to refresh.
/// Like the card, it never activates the app or takes focus from the text box.
@MainActor
public final class SuggestionList {
    public struct Item {
        public let detail: String
        public let text: String
        /// The row's other choices: Dismiss and any ⋯ menu choices.
        public let choices: [SuggestionCard.Choice]
        public let isImprovement: Bool
        public init(detail: String, text: String, choices: [SuggestionCard.Choice], isImprovement: Bool = false) {
            self.isImprovement = isImprovement
            self.detail = detail
            self.text = text
            self.choices = choices
        }
    }

    private static let width: CGFloat = 420
    // shortcut: a fixed row cap instead of a scroll view, upgrade if real fields often have more fixes than this.
    public static let maxRows = 10
    private static let lineHeight: CGFloat = 17
    private static let detailHeight: CGFloat = 15
    private static let rowGap: CGFloat = 8

    public private(set) var isShowing = false
    private let panel: CardPanel

    public init() {
        panel = CardPanel(contentRect: NSRect(x: 0, y: 0, width: Self.width, height: 100),
                          styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.level = .popUpMenu
        panel.isFloatingPanel = true
        panel.becomesKeyOnlyIfNeeded = true
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        panel.backgroundColor = .windowBackgroundColor
    }

    /// Opens with its bottom-right corner at the top-right of `corner` (Cocoa screen coordinates), kept on screen.
    public func show(items: [Item], above corner: CGRect, tones: [String], selectedTone: String?,
                     onTone: @escaping (String?) -> Void, resolvableCount: Int, onPick: @escaping (Int, SuggestionCard.Choice) -> Void,
                     onResolveAll: @escaping () -> Void, onDismissAll: @escaping () -> Void) {
        let content = FirstMouseView(frame: .zero)
        let textWidth = Self.width - 24
        let resolve = FirstMouseButton(title: "Resolve all (\(resolvableCount))", target: nil, action: nil)
        resolve.sizeToFit()
        resolve.frame = NSRect(x: 12, y: 8, width: max(120, resolve.frame.width + 16), height: 26)
        resolve.isEnabled = resolvableCount > 0
        resolve.onPress = { [weak self] in
            self?.hide()
            onResolveAll()
        }
        let dismissAll = FirstMouseButton(title: "Dismiss all", target: nil, action: nil)
        dismissAll.sizeToFit()
        dismissAll.frame = NSRect(x: resolve.frame.maxX + 6, y: 8, width: max(100, dismissAll.frame.width + 16), height: 26)
        dismissAll.isEnabled = resolvableCount > 0
        dismissAll.onPress = { [weak self] in
            self?.hide()
            onDismissAll()
        }
        let close = FirstMouseButton(title: "Close", target: nil, action: nil)
        close.frame = NSRect(x: dismissAll.frame.maxX + 6, y: 8, width: 90, height: 26)
        close.onPress = { [weak self] in self?.hide() }
        [resolve, dismissAll, close].forEach(content.addSubview)
        var y: CGFloat = 42
        for (index, item) in items.prefix(Self.maxRows).enumerated().reversed() {
            let text = ClickableLabel(labelWithString: item.text)
            text.lineBreakMode = .byWordWrapping
            text.maximumNumberOfLines = 3
            text.preferredMaxLayoutWidth = textWidth
            text.font = .systemFont(ofSize: NSFont.systemFontSize, weight: .medium)
            text.textColor = item.isImprovement ? BrandColor.blue : .controlAccentColor
            text.isClickable = true
            text.onPress = { [weak self] in
                self?.hide()
                onPick(index, .accept)
            }
            let fitted = text.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: textWidth, height: .greatestFiniteMagnitude)).height
            let textHeight = min(fitted ?? Self.lineHeight, 3 * Self.lineHeight) + 2
            text.frame = NSRect(x: 12, y: y, width: textWidth, height: textHeight)
            let rowY = y + textHeight + 1
            var iconX = Self.width - 12 - SuggestionCard.iconSize
            if item.choices.contains(.dismiss) {
                let bin = FirstMouseButton(title: "", target: nil, action: nil)
                SuggestionCard.styleIcon(bin, symbol: "trash", name: "Dismiss")
                bin.frame = NSRect(x: iconX, y: rowY, width: SuggestionCard.iconSize, height: SuggestionCard.iconSize)
                bin.onPress = { onPick(index, .dismiss) }
                content.addSubview(bin)
                iconX -= SuggestionCard.iconSize + 6
            }
            let menuChoices = item.choices.filter(SuggestionCard.isMenuChoice)
            if !menuChoices.isEmpty {
                let more = FirstMouseButton(title: "", target: nil, action: nil)
                SuggestionCard.styleIcon(more, symbol: "ellipsis.circle", name: "More")
                more.frame = NSRect(x: iconX, y: rowY, width: SuggestionCard.iconSize, height: SuggestionCard.iconSize)
                more.onPress = { [weak more] in
                    guard let more else { return }
                    SuggestionCard.popUpMenu(menuChoices, from: more) { choice in onPick(index, choice) }
                }
                content.addSubview(more)
                iconX -= SuggestionCard.iconSize + 6
            }
            let detail = NSTextField(labelWithString: item.detail)
            detail.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
            detail.textColor = .secondaryLabelColor
            detail.lineBreakMode = .byTruncatingTail
            detail.frame = NSRect(x: 12, y: rowY + 1, width: max(0, iconX + SuggestionCard.iconSize - 12 - 6), height: Self.detailHeight)
            [text, detail].forEach(content.addSubview)
            y = rowY + SuggestionCard.iconSize + Self.rowGap
        }
        if items.count > Self.maxRows {
            let more = NSTextField(labelWithString: "\(items.count - Self.maxRows) more: resolve these first, then open the list again")
            more.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
            more.textColor = .secondaryLabelColor
            more.frame = NSRect(x: 12, y: y, width: textWidth, height: Self.detailHeight)
            content.addSubview(more)
            y += Self.detailHeight + Self.rowGap
        }
        if !tones.isEmpty { y = addTonePicker(to: content, at: y, tones: tones, selectedTone: selectedTone, onTone: onTone) }
        panel.contentView = content
        panel.setContentSize(NSSize(width: Self.width, height: y + 4))
        let visible = NSScreen.screens.first(where: { $0.frame.intersects(corner) })?.visibleFrame ?? .zero
        let origin = NSPoint(x: min(max(corner.maxX - Self.width, visible.minX), visible.maxX - Self.width),
                             y: min(corner.maxY + 4, visible.maxY - panel.frame.height))
        panel.setFrameOrigin(origin)
        panel.orderFrontRegardless()
        isShowing = true
    }

    /// The tone menu button under the rows; returns the y for whatever comes next.
    private func addTonePicker(to content: NSView, at y: CGFloat, tones: [String], selectedTone: String?,
                               onTone: @escaping (String?) -> Void) -> CGFloat {
        let tonePicker = FirstMouseButton(title: "\(selectedTone ?? "Off") ▾", target: nil, action: nil)
        tonePicker.sizeToFit()
        tonePicker.frame = NSRect(x: 12, y: y, width: max(120, tonePicker.frame.width + 16), height: 26)
        tonePicker.onPress = { [weak self, weak tonePicker] in
            guard let tonePicker else { return }
            let menu = NSMenu()
            for tone in tones {
                let item = ClosureMenuItem(title: tone) {
                    self?.hide()
                    onTone(tone)
                }
                item.state = tone == selectedTone ? .on : .off
                menu.addItem(item)
            }
            let off = ClosureMenuItem(title: "Off") {
                self?.hide()
                onTone(nil)
            }
            off.state = selectedTone == nil ? .on : .off
            menu.addItem(off)
            menu.popUp(positioning: nil, at: NSPoint(x: 0, y: tonePicker.bounds.height + 2), in: tonePicker)
        }
        content.addSubview(tonePicker)
        return y + 26 + Self.rowGap
    }

    public func hide() {
        guard isShowing else { return }
        panel.orderOut(nil)
        isShowing = false
    }
}
