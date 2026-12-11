import AnyProofKit
import SwiftUI
import WaCore

/// The writer's English variant, and the user's own words: never marked as misspelled and never changed by an AI rewrite.
struct SetupDictionaryStep: View {
    private static let filterThreshold = 12

    let settings: AppSettings
    let dictionary: PersonalDictionary
    let onChange: () -> Void
    let onVariantChange: () -> Void
    @State private var variant: EnglishVariant = .american
    @State private var entries: [String] = []
    @State private var newWord = ""
    @State private var filter = ""
    @State private var message = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Language").font(.title2)
            Text("Your English").font(.headline)
            Picker("Your English", selection: $variant) {
                ForEach(EnglishVariantChoice.all, id: \.self) { Text(EnglishVariantChoice.name($0)).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            Text(variantNote).font(.caption).foregroundStyle(.secondary)
            Divider()
            Text("Dictionary").font(.headline)
            Text("Words here are never marked as misspelled and never changed by an AI rewrite: names, product terms, version numbers. Case does not matter.")
                .foregroundStyle(.secondary)
            HStack {
                TextField("Add a word", text: $newWord).onSubmit(add)
                Button("Add", action: add).disabled(newWord.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            if entries.count > Self.filterThreshold {
                TextField("Filter", text: $filter)
            }
            if entries.isEmpty {
                Text("No words yet. You can also add one from a spelling suggestion's \u{22EF} menu.")
                    .foregroundStyle(.secondary)
                Spacer()
            } else {
                SetupRowBox {
                    ForEach(shown, id: \.self) { word in
                        HStack {
                            Text(word)
                            Spacer()
                            Button { remove(word) } label: { Image(systemName: "xmark.circle.fill") }
                                .buttonStyle(.plain)
                                .foregroundStyle(.secondary)
                                .help("Remove \u{201C}\(word)\u{201D}")
                                .accessibilityLabel("Remove \(word)")
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                    }
                }
            }
            Text(message).font(.caption).foregroundStyle(.secondary)
        }
        .onAppear {
            dictionary.reloadIfChanged()
            entries = dictionary.entries
            variant = settings.englishVariant
        }
        .onChange(of: variant) { _, chosen in
            guard chosen != settings.englishVariant else { return }
            settings.englishVariant = chosen
            onVariantChange()
        }
    }

    private var variantNote: String {
        let fromMac = settings.englishVariantChosen ? "" : " Taken from your Mac's language settings."
        return "Spelling is checked and rewritten in \(EnglishVariantChoice.name(variant)) English; the AI never switches it.\(fromMac)"
    }

    private var shown: [String] {
        let query = filter.trimmingCharacters(in: .whitespaces)
        return query.isEmpty ? entries : entries.filter { $0.localizedCaseInsensitiveContains(query) }
    }

    private func add() {
        let word = newWord.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !word.isEmpty else { return }
        if dictionary.contains(word) {
            message = "\u{201C}\(word)\u{201D} is already in the dictionary"
            return
        }
        do {
            try dictionary.add(word)
            newWord = ""
            message = "Added \u{201C}\(word)\u{201D}"
            refresh()
        } catch {
            message = "Could not save the dictionary"
        }
    }

    private func remove(_ word: String) {
        do {
            try dictionary.remove(word)
            message = "Removed \u{201C}\(word)\u{201D}"
            refresh()
        } catch {
            message = "Could not save the dictionary"
        }
    }

    private func refresh() {
        entries = dictionary.entries
        onChange()
    }
}
