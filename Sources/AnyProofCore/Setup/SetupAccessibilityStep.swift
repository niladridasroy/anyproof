import AppKit
import AnyProofKit
import Sparkle
import SwiftUI

struct SetupAccessibilityStep: View {
    let updater: SPUUpdater
    @State private var trusted = AXIsProcessTrusted()
    @State private var autoUpdateOff = false
    private let poll = Timer.publish(every: 0.5, on: .main, in: .common).autoconnect()
    private static let settingsURL = "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Allow Accessibility").font(.title2)
            Text("AnyProof reads the text field you are typing in to underline mistakes. Turn AnyProof on under Privacy & Security > Accessibility.")
            Label(trusted ? "Allowed" : "Not allowed yet", systemImage: trusted ? "checkmark.circle.fill" : "circle")
                .foregroundStyle(trusted ? Color.green : Color.secondary)
            Button("Open Accessibility settings") {
                if let url = URL(string: Self.settingsURL) { NSWorkspace.shared.open(url) }
            }
            Divider()
            Toggle("Turn off auto update", isOn: $autoUpdateOff)
                .onChange(of: autoUpdateOff) { updater.automaticallyDownloadsUpdates = !autoUpdateOff }
        }
        .onAppear { autoUpdateOff = !updater.automaticallyDownloadsUpdates }
        .onReceive(poll) { _ in trusted = AXIsProcessTrusted() }
    }
}
