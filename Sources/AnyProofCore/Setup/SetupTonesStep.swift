import AnyProofKit
import SwiftUI

struct SetupTonesStep: View {
    private struct CustomRow: Identifiable {
        let id = UUID()
        var name: String
        var prompt: String
    }

    private enum Choice: Hashable {
        case off
        case builtIn(String)
        case custom(UUID)
    }

    let settings: AppSettings
    let tones: ToneCatalog
    @ObservedObject var flow: SetupFlowState
    let onToneChange: () -> Void
    @State private var customRows: [CustomRow] = []
    @State private var selection: Choice = .off
    @State private var message = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Tones").font(.title2)
            Text("The tone in use decides how blue suggestions rewrite your text. Built-in tones are fixed; tones you add can be edited or removed.")
                .foregroundStyle(.secondary)
            HStack(alignment: .top, spacing: 12) {
                SetupRowBox {
                    toneRow("Off", choice: .off)
                    Text("Built-in").font(.caption).foregroundStyle(.secondary).padding(.top, 6).padding(.leading, 8)
                    ForEach(ToneCatalog.defaults, id: \.name) { tone in
                        toneRow(tone.name, icon: "lock", choice: .builtIn(tone.name))
                    }
                    Text("Yours").font(.caption).foregroundStyle(.secondary).padding(.top, 6).padding(.leading, 8)
                    ForEach(customRows) { row in
                        toneRow(row.name.isEmpty ? "Untitled" : row.name, choice: .custom(row.id))
                    }
                }
                .frame(width: 190)
                detail.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
            HStack {
                Button("Add custom tone") {
                    let row = CustomRow(name: "New tone", prompt: "")
                    customRows.append(row)
                    selection = .custom(row.id)
                }
                Button("Save") { save() }
                Text(message).foregroundStyle(.secondary)
            }
        }
        .onAppear {
            customRows = tones.customTones.map { CustomRow(name: $0.name, prompt: $0.prompt) }
            selection = choice(named: settings.selectedTone)
            flow.leaveGuard = { saveIfEdited() }
        }
        .onDisappear { flow.leaveGuard = nil }
        .onChange(of: selection) { _, chosen in
            guard let name = savedName(of: chosen) else { return }
            let newTone = name.isEmpty ? nil : name
            guard newTone != settings.selectedTone else { return }
            settings.selectedTone = newTone
            onToneChange()
        }
    }

    @ViewBuilder private var detail: some View {
        switch selection {
        case .off:
            Text("No blue suggestions: only spelling and grammar.").foregroundStyle(.secondary)
        case .builtIn(let name):
            VStack(alignment: .leading, spacing: 6) {
                Text(name).font(.headline)
                ScrollView {
                    Text(ToneCatalog.defaults.first { $0.name == name }?.prompt ?? "")
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .overlay(RoundedRectangle(cornerRadius: 4).stroke(.separator))
            }
        case .custom(let id):
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    TextField("Name", text: field(id, \.name))
                    Button("Remove") {
                        customRows.removeAll { $0.id == id }
                        selection = .off
                    }
                }
                TextEditor(text: field(id, \.prompt))
                    .font(.body)
                    .overlay(RoundedRectangle(cornerRadius: 4).stroke(.separator))
                    .accessibilityLabel("Prompt")
            }
        }
    }

    private func toneRow(_ title: String, icon: String? = nil, choice: Choice) -> some View {
        SetupRowButton(isSelected: selection == choice, action: { selection = choice }) {
            if let icon { Label(title, systemImage: icon) } else { Text(title) }
        }
    }

    private func choice(named name: String?) -> Choice {
        guard let name else { return .off }
        if ToneCatalog.isBuiltIn(name) { return .builtIn(name) }
        return customRows.first { $0.name == name }.map { .custom($0.id) } ?? .off
    }

    /// The tone name a choice turns on ("" for Off); nil for a custom tone not saved yet.
    private func savedName(of choice: Choice) -> String? {
        switch choice {
        case .off: return ""
        case .builtIn(let name): return name
        case .custom(let id):
            let name = customRows.first { $0.id == id }?.name
            return tones.customTones.contains { $0.name == name } ? name : nil
        }
    }

    private func field(_ id: UUID, _ keyPath: WritableKeyPath<CustomRow, String>) -> Binding<String> {
        Binding(get: { customRows.first { $0.id == id }?[keyPath: keyPath] ?? "" },
                set: { text in if let index = customRows.firstIndex(where: { $0.id == id }) { customRows[index][keyPath: keyPath] = text } })
    }

    private func saveIfEdited() -> Bool {
        customRows.map { Tone(name: $0.name, prompt: $0.prompt) } == tones.customTones || save()
    }

    @discardableResult
    private func save() -> Bool {
        let trimmed = customRows.map {
            Tone(name: $0.name.trimmingCharacters(in: .whitespacesAndNewlines), prompt: $0.prompt.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        do {
            try tones.save(trimmed)
            for index in customRows.indices {
                customRows[index].name = trimmed[index].name
                customRows[index].prompt = trimmed[index].prompt
            }
            if let name = savedName(of: selection) {
                settings.selectedTone = name.isEmpty ? nil : name
            }
            message = "Saved"
            onToneChange()
            return true
        } catch ToneSaveError.unnamed {
            message = "Every tone needs a name"
        } catch ToneSaveError.badPrompt(let name) {
            message = "Tone \"\(name)\" needs a prompt of up to \(ToneCatalog.maxPromptLength) characters"
        } catch ToneSaveError.duplicateName(let name) {
            message = "A tone named \"\(name)\" already exists"
        } catch {
            message = "Could not save the tones"
        }
        return false
    }
}
