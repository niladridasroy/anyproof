import Foundation

/// One saved way to reach a model: Claude with the user's key, any OpenAI-compatible server, or Apple's on-device
/// model. The key, when there is one, lives in the Keychain under the connection's id, never here.
public struct ModelConnection: Codable, Equatable, Identifiable {
    public enum Kind: String, Codable { case claude, openAI, openAICompatible, apple }

    public var id: String
    public var kind: Kind
    public var name: String
    public var baseURL: String
    public var model: String
    /// Claude only: mark the fixed instructions for Anthropic's prompt cache.
    public var promptCaching: Bool

    public init(id: String = UUID().uuidString, kind: Kind, name: String, baseURL: String = "", model: String = "",
                promptCaching: Bool = false) {
        self.id = id
        self.kind = kind
        self.name = name
        self.baseURL = baseURL
        self.model = model
        self.promptCaching = promptCaching
    }

    private enum CodingKeys: String, CodingKey { case id, kind, name, baseURL, model, promptCaching }

    /// Connections saved before a field existed still load, with that field at its default.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        kind = try container.decode(Kind.self, forKey: .kind)
        name = try container.decode(String.self, forKey: .name)
        baseURL = try container.decodeIfPresent(String.self, forKey: .baseURL) ?? ""
        model = try container.decodeIfPresent(String.self, forKey: .model) ?? ""
        promptCaching = try container.decodeIfPresent(Bool.self, forKey: .promptCaching) ?? false
    }

    /// Its id is the Keychain account the Claude key was saved under before connections existed.
    public static let claude = ModelConnection(id: AnthropicProvider.providerName, kind: .claude, name: "Claude",
                                               model: AnthropicProvider.defaultModel)
    public static let apple = ModelConnection(id: "apple", kind: .apple, name: "Apple on-device")
    public static let builtIns = [claude, apple]
    public static let ollamaURL = "http://localhost:11434/v1"

    /// A new server connection starts as Ollama on this Mac, the most common one; any other address can replace it.
    public static func server() -> ModelConnection {
        ModelConnection(kind: .openAICompatible, name: "Ollama on this Mac", baseURL: ollamaURL)
    }

    public static func openAI() -> ModelConnection {
        ModelConnection(kind: .openAI, name: "OpenAI", baseURL: OpenAICompatibleProvider.openAIURL.absoluteString)
    }

    public var isBuiltIn: Bool { Self.builtIns.contains { $0.id == id } }

    /// Settings are complete enough to send a request; whether a key or the Apple model is present is checked apart.
    public var isConfigured: Bool {
        switch kind {
        case .claude, .openAI: return !model.isEmpty
        case .openAICompatible: return !model.isEmpty && ConnectionURLPolicy.problem(baseURL) == nil
        case .apple: return true
        }
    }

    /// The stored connection when usable, else Claude, else Apple's model, else none.
    public static func active(storedId: String?, in connections: [ModelConnection],
                              isUsable: (ModelConnection) -> Bool) -> ModelConnection? {
        let stored = connections.first { $0.id == storedId }
        let candidates = [stored] + [claude, apple].map { fallback in connections.first { $0.id == fallback.id } }
        return candidates.compactMap { $0 }.first(where: isUsable)
    }
}

/// Which server addresses may receive the user's text: any https server, but plain http only on this Mac or the
/// local network, since unencrypted text must not cross the internet.
public enum ConnectionURLPolicy {
    /// A reason the address cannot be used, or nil when it can.
    public static func problem(_ text: String) -> String? {
        guard let url = URL(string: text.trimmingCharacters(in: .whitespacesAndNewlines)), let scheme = url.scheme?.lowercased(),
              let host = url.host, !host.isEmpty else { return "Enter a full address, such as http://localhost:11434/v1" }
        switch scheme {
        case "https": return nil
        case "http": return isLocal(host) ? nil : "Use https:// for a server outside this Mac and your local network"
        default: return "The address must start with http:// or https://"
        }
    }

    static func isLocal(_ host: String) -> Bool {
        let lowered = host.lowercased()
        if lowered == "localhost" || lowered.hasSuffix(".local") || lowered == "::1" || lowered == "[::1]" { return true }
        let parts = lowered.split(separator: ".").compactMap { Int($0) }
        guard parts.count == 4, parts.allSatisfy({ (0...255).contains($0) }) else { return false }
        switch (parts[0], parts[1]) {
        case (127, _), (10, _), (192, 168), (169, 254): return true
        case (172, 16...31): return true
        default: return false
        }
    }
}
