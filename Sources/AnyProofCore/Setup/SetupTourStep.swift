import AnyProofKit
import SwiftUI

/// The walkthrough: one page per idea, each with a drawing of what the user will see. The window's Next and Back
/// move between pages.
struct SetupTourStep: View {
    private static let pages: [(title: String, text: String)] = [
        ("Red and blue underlines",
         "Red underlines are mistakes to fix: spelling and grammar. Blue underlines are optional rewrites in the tone you picked; they appear once a sentence has no red left."),
        ("The corner indicator",
         "A small badge at the corner of the field shows what AnyProof is doing: a spinner while it checks, a red or blue tick when it found something, and the AnyProof mark when all is clear."),
        ("Accept a suggestion",
         "Point at an underline, or click into it, to see the suggestion. Click the new text to accept it, the bin to dismiss it, or \u{22EF} for more, such as Add to dictionary."),
        ("Everything in one list",
         "Click the tick to list every suggestion in the field. Resolve all accepts all the red fixes; blue ones are taken one at a time. You can switch the tone here too."),
        ("The menu bar",
         "The AnyProof icon in the menu bar switches the tone and the model, pauses AnyProof, opens your dictionary and runs this setup again."),
    ]
    static var pageCount: Int { pages.count }

    let page: Int

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(Self.pages[page].title).font(.title2)
            Text(Self.pages[page].text).fixedSize(horizontal: false, vertical: true)
            illustration
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(RoundedRectangle(cornerRadius: 10).fill(Color.secondary.opacity(0.08)))
                .accessibilityHidden(true)
            HStack(spacing: 6) {
                ForEach(0..<Self.pageCount, id: \.self) { index in
                    Circle().fill(index == page ? Color.accentColor : Color.secondary.opacity(0.3)).frame(width: 7, height: 7)
                }
                Text("\(page + 1) of \(Self.pageCount)").font(.caption).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity)
        }
    }

    @ViewBuilder private var illustration: some View {
        switch page {
        case 0: UnderlinesDrawing()
        case 1: IndicatorDrawing()
        case 2: CardDrawing()
        case 3: ListDrawing()
        default: MenuDrawing()
        }
    }
}

/// A wavy line like the ones drawn under text.
private struct Squiggle: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        let step: CGFloat = 3
        path.move(to: CGPoint(x: rect.minX, y: rect.midY))
        var x = rect.minX
        var up = true
        while x < rect.maxX {
            x += step
            path.addLine(to: CGPoint(x: min(x, rect.maxX), y: up ? rect.minY : rect.maxY))
            up.toggle()
        }
        return path
    }
}

private struct Marked: View {
    let text: String
    let colour: Color

    var body: some View {
        Text(text).overlay(alignment: .bottom) {
            Squiggle().stroke(colour, lineWidth: 1.4).frame(height: 3).offset(y: 3)
        }
    }
}

private struct FakeField<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) { content }
            .padding(12)
            .frame(width: 330, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 6).fill(Color(nsColor: .textBackgroundColor)))
            .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.secondary.opacity(0.4)))
    }
}

private struct Badge: View {
    let colour: Color?
    var allClear = false

    var body: some View {
        ZStack {
            Circle().fill(.white).overlay(Circle().stroke(Color.secondary.opacity(0.4)))
            if allClear, let symbol = Bundle.main.image(forResource: "Symbol") {
                Image(nsImage: symbol).resizable().scaledToFit().frame(width: 12, height: 12)
            } else if let colour {
                Image(systemName: "checkmark").font(.system(size: 10, weight: .bold)).foregroundStyle(colour)
            } else {
                Circle().trim(from: 0, to: 0.7).stroke(Color.gray, style: StrokeStyle(lineWidth: 2, lineCap: .round)).frame(width: 10, height: 10)
            }
        }
        .frame(width: 20, height: 20)
    }
}

private struct UnderlinesDrawing: View {
    var body: some View {
        FakeField {
            HStack(spacing: 0) {
                Text("We ")
                Marked(text: "shiped", colour: .red)
                Text(" the build, ")
                Marked(text: "its", colour: .red)
                Text(" ready.")
            }
            HStack(spacing: 0) {
                Marked(text: "Let me know if there is anything", colour: Color(nsColor: BrandColor.blue))
                Text(".")
            }
            HStack(spacing: 14) {
                Label("Fix", systemImage: "circle.fill").foregroundStyle(.red)
                Label("Improvement", systemImage: "circle.fill").foregroundStyle(Color(nsColor: BrandColor.blue))
            }
            .font(.caption)
            .padding(.top, 6)
        }
    }
}

private struct IndicatorDrawing: View {
    private let states: [(colour: Color?, label: String)] = [(nil, "Checking"), (.red, "Fixes"), (Color(nsColor: BrandColor.blue), "Improvements"), (.green, "All clear")]

    var body: some View {
        VStack(spacing: 14) {
            FakeField {
                Text("Thanks, I'll send it tomorow.")
                HStack {
                    Spacer()
                    Badge(colour: .red)
                }
            }
            HStack(spacing: 18) {
                ForEach(states, id: \.label) { state in
                    VStack(spacing: 4) {
                        Badge(colour: state.colour, allClear: state.label == "All clear")
                        Text(state.label).font(.caption)
                    }
                }
            }
        }
    }
}

private struct CardDrawing: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            FakeField {
                HStack(spacing: 0) {
                    Text("We ")
                    Marked(text: "shiped", colour: .red)
                    Text(" the build today.")
                }
            }
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("Spelling").font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Image(systemName: "trash").foregroundStyle(.secondary)
                    Image(systemName: "ellipsis.circle").foregroundStyle(.secondary)
                }
                HStack(spacing: 4) {
                    Text("shiped").strikethrough().foregroundStyle(.secondary)
                    Text("shipped").bold().foregroundStyle(Color.accentColor)
                }
            }
            .padding(10)
            .frame(width: 230)
            .background(RoundedRectangle(cornerRadius: 8).fill(Color(nsColor: .windowBackgroundColor)).shadow(radius: 3))
            .padding(.leading, 24)
        }
    }
}

private struct ListDrawing: View {
    var body: some View {
        HStack(alignment: .top, spacing: 16) {
            VStack(spacing: 6) {
                Badge(colour: .red)
                Image(systemName: "arrow.right").foregroundStyle(.secondary)
            }
            .padding(.top, 50)
            VStack(alignment: .leading, spacing: 8) {
                Text("Tone: Simpler and clearer \u{25BE}").font(.caption)
                row("Spelling", "shipped", .red)
                row("Grammar", "it's ready", .red)
                row("Simpler and clearer", "Tell me if you need anything.", Color(nsColor: BrandColor.blue))
                HStack {
                    Text("Resolve all").foregroundStyle(Color.accentColor)
                    Text("Dismiss all").foregroundStyle(.secondary)
                }
                .font(.caption)
            }
            .padding(10)
            .frame(width: 250, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 8).fill(Color(nsColor: .windowBackgroundColor)).shadow(radius: 3))
        }
    }

    private func row(_ detail: String, _ text: String, _ colour: Color) -> some View {
        HStack(spacing: 6) {
            RoundedRectangle(cornerRadius: 1).fill(colour).frame(width: 3, height: 26)
            VStack(alignment: .leading, spacing: 1) {
                Text(detail).font(.caption2).foregroundStyle(.secondary)
                Text(text).font(.caption).foregroundStyle(Color.accentColor)
            }
        }
    }
}

private struct MenuDrawing: View {
    var body: some View {
        VStack(alignment: .trailing, spacing: 2) {
            Image(systemName: "text.badge.checkmark").padding(.trailing, 14)
            VStack(alignment: .leading, spacing: 5) {
                Text("AI: Claude Haiku, general text").foregroundStyle(.secondary)
                Text("Tone: Simpler and clearer \u{25B8}")
                Divider()
                Text("\u{2713} Model: Claude Haiku")
                Text("   Model: Apple on-device")
                Divider()
                Text("Pause everywhere")
                Text("Re-run Setup\u{2026}")
                Text("Edit dictionary\u{2026}")
            }
            .font(.caption)
            .padding(10)
            .frame(width: 220, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 8).fill(Color(nsColor: .windowBackgroundColor)).shadow(radius: 3))
        }
    }
}
