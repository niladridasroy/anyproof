import AppKit

/// Every item and type on a pasteboard, as raw bytes, so a restore can be checked byte for byte.
public struct PasteboardContents: Equatable {
    public let items: [[NSPasteboard.PasteboardType: Data]]

    public init(items: [[NSPasteboard.PasteboardType: Data]]) { self.items = items }
}

public enum PasteboardGuard {
    /// nspasteboard.org markers: clipboard managers should neither keep nor show this entry.
    public static let transientType = NSPasteboard.PasteboardType("org.nspasteboard.TransientType")
    public static let concealedType = NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType")

    public static func capture(_ pasteboard: NSPasteboard) -> PasteboardContents {
        PasteboardContents(items: (pasteboard.pasteboardItems ?? []).map { item in
            Dictionary(uniqueKeysWithValues: item.types.compactMap { type in item.data(forType: type).map { (type, $0) } })
        })
    }

    public static func restore(_ contents: PasteboardContents, to pasteboard: NSPasteboard) {
        pasteboard.clearContents()
        pasteboard.writeObjects(contents.items.map { types in
            let item = NSPasteboardItem()
            for (type, data) in types { item.setData(data, forType: type) }
            return item
        })
    }

    /// Writes the replacement and returns the change count that identifies our write.
    public static func writeReplacement(_ text: String, to pasteboard: NSPasteboard) -> Int {
        pasteboard.clearContents()
        let item = NSPasteboardItem()
        item.setString(text, forType: .string)
        item.setData(Data(), forType: transientType)
        item.setData(Data(), forType: concealedType)
        pasteboard.writeObjects([item])
        return pasteboard.changeCount
    }
}
