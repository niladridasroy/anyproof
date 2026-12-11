import SwiftUI

/// One selectable row made of a plain button: SwiftUI's List spent the first click on taking keyboard focus from
/// the text fields beside it, so every row needed two clicks.
struct SetupRowButton<Label: View>: View {
    let isSelected: Bool
    let action: () -> Void
    @ViewBuilder let label: () -> Label

    var body: some View {
        Button(action: action) {
            label()
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .contentShape(Rectangle())
                .background(RoundedRectangle(cornerRadius: 5).fill(isSelected ? Color.accentColor.opacity(0.35) : .clear))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// A scrolling box of rows, styled like a list.
struct SetupRowBox<Content: View>: View {
    @ViewBuilder let content: () -> Content

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 2) { content() }.padding(4)
        }
        .background(RoundedRectangle(cornerRadius: 6).fill(Color(nsColor: .controlBackgroundColor)))
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(.separator))
    }
}

/// A selectable list of items, one row each.
struct SetupRows<Item: Identifiable, Row: View>: View {
    let items: [Item]
    let selected: Item.ID?
    let onSelect: (Item) -> Void
    @ViewBuilder let row: (Item) -> Row

    var body: some View {
        SetupRowBox {
            ForEach(items) { item in
                SetupRowButton(isSelected: item.id == selected, action: { onSelect(item) }) { row(item) }
            }
        }
    }
}

/// A plain string as a row item, for model names.
struct SetupTextItem: Identifiable {
    let id: String
}
