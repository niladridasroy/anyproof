import Foundation
import Sparkle

/// Holds an update Sparkle has downloaded in the background, so the menu can offer to install it right away.
/// Taking over the install keeps Sparkle's install-on-quit as well, so the update still lands if the item is never used.
final class ReadyUpdateDelegate: NSObject, SPUUpdaterDelegate {
    private(set) var readyVersion: String?
    private var install: (() -> Void)?

    func updater(_ updater: SPUUpdater, willInstallUpdateOnQuit item: SUAppcastItem,
                 immediateInstallationBlock immediateInstallHandler: @escaping () -> Void) -> Bool {
        readyVersion = item.displayVersionString
        install = immediateInstallHandler
        return true
    }

    /// Quits AnyProof, installs the update and opens the new version.
    func relaunchToUpdate() {
        install?()
    }
}
