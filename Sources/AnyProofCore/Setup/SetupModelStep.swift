import AnyProofKit
import SwiftUI

/// Saved model connections: pick the one in use, add Claude keys or models, Ollama, or any OpenAI-compatible server.
struct SetupModelStep: View {
    let settings: AppSettings
    let credentials: KeychainCredentialSource
    let onModelChange: () -> Void
    @State private var connections: [ModelConnection] = []
    @State private var selection: String?
    @State private var inUseId: String?
    @State private var keyText = ""
    @State private var hasKey = false
    @State private var replacingKey = false
    @State private var status = ""
    @State private var busy = false
    @State private var models: [String] = []
    /// Set when the connection in use was edited; applied once typing ends, not on every keystroke.
    @State private var inUseEdited = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Choose the model").font(.title2)
            Text("Save as many connections as you like and pick the one in use. Keys stay in your Keychain.")
                .foregroundStyle(.secondary)
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 6) {
                    SetupRows(items: connections, selected: selection, onSelect: { selection = $0.id }) { connection in
                        Label(connection.name, systemImage: connection.id == inUseId ? "checkmark.circle.fill" : "circle")
                    }
                    // Plain buttons rather than a pop-up menu: SwiftUI pop-ups failed to open on a second display.
                    Text("Add a connection").font(.caption).foregroundStyle(.secondary)
                    HStack(spacing: 4) {
                        Button("Claude") { add(ModelConnection(kind: .claude, name: "Claude 2", model: AnthropicProvider.defaultModel)) }
                            .help("Another Claude key or model")
                        Button("OpenAI") { add(.openAI()) }
                            .help("OpenAI with your key; reasoning models are asked for the lowest effort")
                        Button("Server") { add(.server()) }
                            .help("Any OpenAI-compatible server. Starts with Ollama on this Mac; change the address for LM Studio, vLLM, RunPod or OpenRouter")
                    }
                    .controlSize(.small)
                }
                .frame(width: 190)
                if let connection = selected { detail(connection) } else { Spacer() }
            }
        }
        .onAppear {
            connections = settings.connections
            inUseId = settings.connectionInUse?.id
            selection = inUseId ?? connections.first?.id
            refreshKey()
        }
        .onDisappear { applyPendingEdit() }
        .onChange(of: selection) { _, _ in
            applyPendingEdit()
            keyText = ""
            replacingKey = false
            status = ""
            models = []
            refreshKey()
        }
    }

    private var selected: ModelConnection? { connections.first { $0.id == selection } }

    /// Scrolls when a connection's settings are taller than the window.
    @ViewBuilder private func detail(_ connection: ModelConnection) -> some View {
        ScrollView { detailFields(connection).padding(.trailing, 8) }
    }

    @ViewBuilder private func detailFields(_ connection: ModelConnection) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if connection.isBuiltIn {
                Text(connection.name).font(.headline)
            } else {
                TextField("Name", text: field(\.name))
            }
            switch connection.kind {
            case .apple:
                Text(ConnectionProviders.appleAvailable ? "Runs on this Mac: free, and nothing you type leaves it."
                     : "Not available on this Mac. It needs Apple Intelligence on macOS 26 or later.")
                    .foregroundStyle(.secondary)
            case .claude, .openAI, .openAICompatible:
                if connection.kind == .openAICompatible {
                    TextField("Server address, e.g. http://localhost:11434/v1", text: field(\.baseURL))
                        .onSubmit { applyPendingEdit() }
                    if let problem = ConnectionURLPolicy.problem(connection.baseURL) {
                        Text(problem).font(.caption).foregroundStyle(.red)
                    }
                }
                keySection(optional: connection.kind == .openAICompatible)
                HStack {
                    TextField("Model", text: field(\.model))
                        .onSubmit { applyPendingEdit() }
                    Button("Load models") { loadModels(connection) }.disabled(busy)
                }
                if !models.isEmpty {
                    Text(models.contains(connection.model) ? "Available models" : "Available models: click one to use it")
                        .font(.caption).foregroundStyle(.secondary)
                    SetupRows(items: models.map(SetupTextItem.init), selected: connection.model,
                              onSelect: { field(\.model, applyNow: true).wrappedValue = $0.id }) { Text($0.id) }
                        .frame(height: min(CGFloat(models.count) * 26 + 12, 114))
                }
                if connection.kind == .claude {
                    Toggle("Prompt caching", isOn: promptCaching)
                    Text("Repeat requests within 5 minutes pay about a tenth for the instructions; the first costs a quarter more. Short instructions are not cached.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            HStack {
                Button("Use this model") { use(connection) }
                    .disabled(missing(connection) != nil || connection.id == inUseId)
                if connection.kind != .apple { Button("Test") { test(connection) }.disabled(busy) }
                if !connection.isBuiltIn { Button("Remove") { remove(connection) } }
            }
            if connection.id != inUseId, let missing = missing(connection) {
                Text(missing).font(.caption).foregroundStyle(.secondary)
            }
            Text(status).foregroundStyle(.secondary)
            Spacer()
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }

    @ViewBuilder private func keySection(optional: Bool) -> some View {
        Text(optional ? "API key (only if the server needs one)" : "API key").font(.caption).foregroundStyle(.secondary)
        if hasKey && !replacingKey {
            HStack {
                Text("Saved in your Keychain").foregroundStyle(.secondary)
                Button("Replace") { replacingKey = true }
                Button("Remove") { removeKey() }
            }
        } else {
            HStack {
                SecureField("Paste the key", text: $keyText)
                Button("Save") { saveKey() }.disabled(AnthropicProvider.normalized(keyText).isEmpty)
                if replacingKey { Button("Cancel") { replacingKey = false; keyText = "" } }
            }
        }
    }

    /// Edits are saved at once; the running model is rebuilt only after typing ends (or at once for a list pick).
    private func field(_ keyPath: WritableKeyPath<ModelConnection, String>, applyNow: Bool = false) -> Binding<String> {
        Binding(get: { selected?[keyPath: keyPath] ?? "" }, set: { value in
            guard let index = connections.firstIndex(where: { $0.id == selection }) else { return }
            connections[index][keyPath: keyPath] = value
            settings.save(connections[index])
            if connections[index].id == inUseId { inUseEdited = true }
            if applyNow { applyPendingEdit() }
        })
    }

    private var promptCaching: Binding<Bool> {
        Binding(get: { selected?.promptCaching ?? false }, set: { value in
            guard let index = connections.firstIndex(where: { $0.id == selection }) else { return }
            connections[index].promptCaching = value
            settings.save(connections[index])
            if connections[index].id == inUseId { apply() }
        })
    }

    private func applyPendingEdit() {
        guard inUseEdited else { return }
        inUseEdited = false
        apply()
    }

    private func add(_ connection: ModelConnection) {
        connections.append(connection)
        settings.save(connection)
        selection = connection.id
    }

    private func remove(_ connection: ModelConnection) {
        credentials.remove(providerId: connection.id)
        connections.removeAll { $0.id == connection.id }
        settings.connections = connections
        selection = connections.first?.id
        if connection.id == inUseId { apply() }
    }

    /// What still stops a connection from being used, in words; nil when it can be used. A typed key counts, since
    /// Use this model saves it.
    private func missing(_ connection: ModelConnection) -> String? {
        let typedKey = !AnthropicProvider.normalized(keyText).isEmpty
        switch connection.kind {
        case .apple:
            return ConnectionProviders.appleAvailable ? nil : "Apple's model is not available on this Mac"
        case .claude, .openAI:
            if !hasKey && !typedKey { return "Paste a key first" }
            return connection.model.isEmpty ? "Choose a model first" : nil
        case .openAICompatible:
            if ConnectionURLPolicy.problem(connection.baseURL) != nil { return "Enter a valid server address first" }
            return connection.model.isEmpty ? "Choose a model first" : nil
        }
    }

    private func use(_ connection: ModelConnection) {
        if !AnthropicProvider.normalized(keyText).isEmpty { saveKey() }
        inUseEdited = false
        settings.activeConnectionId = connection.id
        apply()
        status = settings.connectionInUse?.id == connection.id ? "In use" : "Could not switch to this connection"
    }

    private func apply() {
        onModelChange()
        inUseId = settings.connectionInUse?.id
    }

    private func refreshKey() {
        hasKey = selection.map { credentials.hasCredential(providerId: $0) } ?? false
    }

    /// The key just typed, else the saved one; nil when there is neither.
    private func currentKey(_ connection: ModelConnection) -> String? {
        let typed = AnthropicProvider.normalized(keyText)
        if !typed.isEmpty { return typed }
        return (try? credentials.credential(providerId: connection.id)).map(AnthropicProvider.normalized)
    }

    private func saveKey() {
        guard let id = selection else { return }
        do {
            try credentials.store(AnthropicProvider.normalized(keyText), providerId: id)
            keyText = ""
            replacingKey = false
            status = "Key saved"
        } catch {
            status = "Could not save the key"
        }
        refreshKey()
        if id == inUseId || inUseId == nil { apply() }
    }

    private func removeKey() {
        guard let id = selection else { return }
        credentials.remove(providerId: id)
        refreshKey()
        status = "Key removed"
        if id == inUseId { apply() }
    }

    private func test(_ connection: ModelConnection) {
        let key = currentKey(connection)
        busy = true
        status = "Testing\u{2026}"
        Task {
            let result: ConnectionTest
            switch connection.kind {
            case .claude:
                if let key { result = await AnthropicProvider.test(key: key, model: connection.model) } else { result = .invalidKey }
            case .openAI:
                if let key {
                    result = await OpenAICompatibleProvider.test(baseURL: OpenAICompatibleProvider.openAIURL, model: connection.model, key: key)
                } else {
                    result = .invalidKey
                }
            case .openAICompatible:
                if let url = URL(string: connection.baseURL), ConnectionURLPolicy.problem(connection.baseURL) == nil {
                    result = await OpenAICompatibleProvider.test(baseURL: url, model: connection.model, key: key)
                } else {
                    result = .failed
                }
            case .apple:
                result = .works
            }
            busy = false
            status = Self.describe(result)
        }
    }

    private func loadModels(_ connection: ModelConnection) {
        let key = currentKey(connection)
        busy = true
        status = "Loading models\u{2026}"
        Task {
            var found: [String]?
            switch connection.kind {
            case .claude:
                if let key { found = await AnthropicProvider.models(key: key)?.filter { $0.hasPrefix("claude") } }
            case .openAI:
                if let key {
                    found = await OpenAICompatibleProvider.models(baseURL: OpenAICompatibleProvider.openAIURL, key: key)
                        .map(OpenAICompatibleProvider.chatModels)
                }
            case .openAICompatible:
                if let url = URL(string: connection.baseURL), ConnectionURLPolicy.problem(connection.baseURL) == nil {
                    found = await OpenAICompatibleProvider.models(baseURL: url, key: key)
                }
            case .apple:
                found = nil
            }
            busy = false
            models = found ?? []
            status = found == nil ? "Could not load models: check the address and key" : "\(models.count) models found"
        }
    }

    private static func describe(_ result: ConnectionTest) -> String {
        switch result {
        case .works: return "Works"
        case .invalidKey: return "The key was refused or is missing"
        case .noNetwork: return "Cannot reach the server"
        case .rateLimited: return "Rate limited: try again shortly"
        case .modelNotFound: return "Model not found on this server"
        case .failed: return "Failed"
        }
    }
}
