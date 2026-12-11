import Foundation
import AnyProofKit
import WaCore

/// Turns a saved connection into the provider that talks to it, and says whether it can run right now.
@MainActor
enum ConnectionProviders {
    static var appleAvailable: Bool {
        if #available(macOS 26.0, *) { return AppleFMProvider.isAvailable }
        return false
    }

    /// `instruction` is a tone's prompt, for the blue layer; nil is the plain red layer.
    static func make(_ connection: ModelConnection, instruction: String? = nil) -> AssistProvider? {
        switch connection.kind {
        case .claude:
            return AnthropicProvider(model: connection.model, credentialId: connection.id, instruction: instruction,
                                     promptCaching: connection.promptCaching)
        case .openAI:
            return OpenAICompatibleProvider(baseURL: OpenAICompatibleProvider.openAIURL, model: connection.model, credentialId: connection.id,
                                            instruction: instruction, openAI: true)
        case .openAICompatible:
            return URL(string: connection.baseURL.trimmingCharacters(in: .whitespacesAndNewlines)).map {
                OpenAICompatibleProvider(baseURL: $0, model: connection.model, credentialId: connection.id, instruction: instruction)
            }
        case .apple:
            if #available(macOS 26.0, *), AppleFMProvider.isAvailable { return AppleFMProvider(instruction: instruction) }
            return nil
        }
    }

    static func isUsable(_ connection: ModelConnection, credentials: KeychainCredentialSource) -> Bool {
        guard connection.isConfigured else { return false }
        switch connection.kind {
        case .claude, .openAI: return credentials.hasCredential(providerId: connection.id)
        case .openAICompatible: return true
        case .apple: return appleAvailable
        }
    }

    /// The menu's and status line's name for a connection, with its model when it has one.
    static func label(_ connection: ModelConnection) -> String {
        connection.model.isEmpty ? connection.name : "\(connection.name) (\(connection.model))"
    }
}
