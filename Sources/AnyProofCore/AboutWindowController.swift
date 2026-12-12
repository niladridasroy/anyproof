import AppKit
import AnyProofKit
import SwiftUI

/// The About window from the menu: version, update check, copyright, licence and where to find the project.
@MainActor
final class AboutWindowController {
    private let onCheckForUpdates: () -> Void
    private var window: NSWindow?

    init(onCheckForUpdates: @escaping () -> Void) {
        self.onCheckForUpdates = onCheckForUpdates
    }

    func show() {
        if window == nil {
            let newWindow = NSWindow(contentViewController: NSHostingController(rootView: AboutView(onCheckForUpdates: onCheckForUpdates)))
            newWindow.title = "About AnyProof"
            newWindow.styleMask = [.titled, .closable]
            newWindow.isReleasedWhenClosed = false
            newWindow.center()
            window = newWindow
        }
        NSApp.activate()
        window?.makeKeyAndOrderFront(nil)
    }
}

struct AboutView: View {
    let onCheckForUpdates: () -> Void

    private static let repository = "https://github.com/niladridasroy/anyproof"

    private var info: [String: Any] { Bundle.main.infoDictionary ?? [:] }
    private var version: String { "Version \(info["CFBundleShortVersionString"] as? String ?? "?")" }

    var body: some View {
        VStack(spacing: 10) {
            Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 96, height: 96).accessibilityHidden(true)
            Text("AnyProof").font(.title).bold()
            Text(version).foregroundStyle(.secondary).textSelection(.enabled)
            Text("A writing assistant for macOS that works with the AI model you choose.")
                .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
            Button("Check for Updates\u{2026}", action: onCheckForUpdates)
            HStack(spacing: 16) {
                Link("⭐ Star AnyProof on GitHub", destination: URL(string: Self.repository)!)
                if let report = IssueReport.url(title: "", body: IssueReport.generalBody(environment: IssueReport.environment)) {
                    Link("Report an issue", destination: report)
                }
            }
            Divider()
            Text(info["NSHumanReadableCopyright"] as? String ?? "")
            Text("Free software under the GNU General Public License, version 3.")
                .font(.caption).foregroundStyle(.secondary)
            Text("Grammar and spelling checks by [Harper](https://github.com/Automattic/harper), Apache License 2.0.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .padding(24)
        .frame(width: 380)
    }
}
