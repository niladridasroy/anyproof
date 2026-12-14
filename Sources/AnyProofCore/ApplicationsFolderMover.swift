import AppKit
import AnyProofKit

/// Offers to move AnyProof into /Applications when it is opened straight from the disk image, then relaunches the
/// moved copy and ejects the disk image.
@MainActor
enum ApplicationsFolderMover {
    private static let destination = URL(fileURLWithPath: "/Applications/AnyProof.app")
    private static let bundleName = "AnyProof.app"
    // Waits for this process to exit, ejects the disk image if one was found, then opens the moved copy.
    private static let relaunchScript = """
        while kill -0 "$1" 2>/dev/null; do sleep 0.2; done
        if [ -n "$3" ]; then hdiutil detach -quiet "$3"; fi
        open "$2"
        """

    /// Returns true when the app moved itself and is about to quit; the caller should stop launching.
    static func offerMove() -> Bool {
        guard InstallLocation.isTemporary(bundlePath: Bundle.main.bundlePath) else { return false }
        NSApp.activate(ignoringOtherApps: true)
        let offer = NSAlert()
        offer.messageText = "Move AnyProof to Applications?"
        offer.informativeText = "AnyProof is running from the disk image. In Applications it can start at login and keep itself up to date."
        offer.addButton(withTitle: "Move to Applications")
        offer.addButton(withTitle: "Not Now")
        guard offer.runModal() == .alertFirstButtonReturn else { return false }
        do {
            try moveToApplications()
        } catch {
            NSLog("AnyProof move to Applications failed: \(error.localizedDescription)")
            let failure = NSAlert()
            failure.messageText = "AnyProof couldn't be moved to Applications"
            failure.informativeText = "\(error.localizedDescription)\n\nDrag AnyProof onto Applications in the disk image window instead."
            failure.runModal()
            return false
        }
        relaunch()
        return true
    }

    private static func moveToApplications() throws {
        let files = FileManager.default
        if files.fileExists(atPath: destination.path) { try files.trashItem(at: destination, resultingItemURL: nil) }
        try files.copyItem(at: Bundle.main.bundleURL, to: destination)
        // The copy keeps the disk image's download flag, which would ask the user to confirm opening it a second time.
        let clearFlag = Process()
        clearFlag.executableURL = URL(fileURLWithPath: "/usr/bin/xattr")
        clearFlag.arguments = ["-dr", "com.apple.quarantine", destination.path]
        try clearFlag.run()
        clearFlag.waitUntilExit()
    }

    private static func relaunch() {
        let script = Process()
        script.executableURL = URL(fileURLWithPath: "/bin/sh")
        script.arguments = ["-c", relaunchScript, "sh", String(ProcessInfo.processInfo.processIdentifier),
                            destination.path, diskImageVolume()?.path ?? ""]
        do {
            try script.run()
        } catch {
            NSLog("AnyProof relaunch failed: \(error.localizedDescription)")
            NSWorkspace.shared.open(destination)
        }
    }

    /// The mounted disk image holding AnyProof. A translocated copy hides the real path, so this looks for a
    /// read-only volume with AnyProof at its root rather than reading the bundle path.
    private static func diskImageVolume() -> URL? {
        let keys: [URLResourceKey] = [.volumeIsReadOnlyKey]
        let volumes = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: keys, options: [.skipHiddenVolumes]) ?? []
        return volumes.first { volume in
            let readOnly = (try? volume.resourceValues(forKeys: Set(keys)))?.volumeIsReadOnly ?? false
            return readOnly && volume.path.hasPrefix("/Volumes/")
                && FileManager.default.fileExists(atPath: volume.appendingPathComponent(bundleName).path)
        }
    }
}
