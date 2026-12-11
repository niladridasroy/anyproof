import Foundation

/// A named rewrite prompt sent to the AI model for blue improvement suggestions.
public struct Tone: Codable, Equatable {
    public let name: String
    public let prompt: String

    public init(name: String, prompt: String) {
        self.name = name
        self.prompt = prompt
    }

    private enum CodingKeys: String, CodingKey { case name, prompt, instruction }

    /// Older tones.json files carry only a short "instruction", which becomes the prompt.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        name = try container.decode(String.self, forKey: .name)
        prompt = try container.decodeIfPresent(String.self, forKey: .prompt)
            ?? container.decodeIfPresent(String.self, forKey: .instruction) ?? ""
    }

    /// A provider's system instructions with a tone's prompt added; any model takes a tone this way.
    public static func instructions(_ base: String, tonePrompt: String?) -> String {
        tonePrompt.map { "\(base) Rewrite goal: \($0)" } ?? base
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(name, forKey: .name)
        try container.encode(prompt, forKey: .prompt)
    }
}

public enum ToneSaveError: Error, Equatable {
    case unnamed
    case badPrompt(name: String)
    case duplicateName(String)
}

/// The four built-in tones, fixed in the app, followed by the user's custom tones from tones.json: reloaded when
/// edited, last good custom tones kept on a bad edit.
public final class ToneCatalog {
    private struct FileShape: Codable {
        var _note: String?
        var tones: [Tone]
    }

    public static let defaults: [Tone] = [
        Tone(name: "Simpler and clearer", prompt: ToneDefaultPrompts.simplerAndClearer),
        Tone(name: "More formal", prompt: ToneDefaultPrompts.moreFormal),
        Tone(name: "More neutral", prompt: ToneDefaultPrompts.moreNeutral),
        Tone(name: "Paraphrase", prompt: ToneDefaultPrompts.paraphrase),
    ]

    public static let maxPromptLength = 4_000

    private static let note = "Your own tones: a name and the prompt sent to the AI model. The four built-in tones are not listed here."

    public let fileURL: URL
    public private(set) var customTones: [Tone] = []
    /// The built-in tones first, then the custom ones.
    public var tones: [Tone] { Self.defaults + customTones }
    /// True while the file on disk could not be used (bad JSON, or an unnamed tone or bad prompt).
    public private(set) var lastLoadFailed = false
    private var lastReadDate: Date?

    public init(fileURL: URL) {
        self.fileURL = fileURL
        if !FileManager.default.fileExists(atPath: fileURL.path) { try? writeFile(tones: []) }
        _ = reloadIfChanged()
    }

    public static func isBuiltIn(_ name: String) -> Bool {
        defaults.contains { $0.name == name }
    }

    public func reloadIfChanged() -> Bool {
        guard let modified = modificationDate(), modified != lastReadDate else { return false }
        lastReadDate = modified
        // Older files also list the built-in tones; the app owns those, so they are dropped from the file.
        guard let data = try? Data(contentsOf: fileURL), let shape = Self.decode(data),
              case let custom = shape.tones.filter({ !Self.isBuiltIn($0.name) }),
              custom.allSatisfy({ !Self.trimmed($0.name).isEmpty && Self.isValidPrompt($0.prompt) }) else {
            lastLoadFailed = true
            return false
        }
        lastLoadFailed = false
        if custom.count != shape.tones.count {
            try? writeFile(tones: custom)
            lastReadDate = modificationDate()
        }
        guard custom != customTones else { return false }
        customTones = custom
        return true
    }

    /// Saves the custom tones; validates everything before writing, so a rejected save changes nothing.
    public func save(_ tones: [Tone]) throws {
        var seenNames = Set(Self.defaults.map(\.name))
        for tone in tones {
            let trimmedName = Self.trimmed(tone.name)
            guard !trimmedName.isEmpty else { throw ToneSaveError.unnamed }
            guard Self.isValidPrompt(tone.prompt) else { throw ToneSaveError.badPrompt(name: tone.name) }
            guard seenNames.insert(trimmedName).inserted else {
                throw ToneSaveError.duplicateName(tone.name)
            }
        }
        try writeFile(tones: tones)
        customTones = tones
        lastReadDate = modificationDate()
        lastLoadFailed = false
    }

    /// Falls back to straight quotes because TextEdit turns typed quotes curly, which breaks the JSON.
    private static func decode(_ data: Data) -> FileShape? {
        if let shape = try? JSONDecoder().decode(FileShape.self, from: data) { return shape }
        guard let text = String(data: data, encoding: .utf8) else { return nil }
        let straightened = text.replacingOccurrences(of: "\u{201C}", with: "\"").replacingOccurrences(of: "\u{201D}", with: "\"")
        return try? JSONDecoder().decode(FileShape.self, from: Data(straightened.utf8))
    }

    private static func trimmed(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func isValidPrompt(_ prompt: String) -> Bool {
        !trimmed(prompt).isEmpty && prompt.unicodeScalars.count <= maxPromptLength
    }

    public func tone(named name: String?) -> Tone? {
        tones.first { $0.name == name } ?? tones.first { $0.name == Self.defaults[0].name } ?? tones.first
    }

    private func modificationDate() -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: fileURL.path))?[.modificationDate] as? Date
    }

    private func writeFile(tones: [Tone]) throws {
        try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(FileShape(_note: Self.note, tones: tones)).write(to: fileURL, options: .atomic)
    }
}
