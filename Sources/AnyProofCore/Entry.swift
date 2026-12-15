import AppKit
import AnyProofKit
import Sparkle
import WaCore

private let refreshSeconds = 0.5

@MainActor
private var retained: [AnyObject] = []

/// Entry point called by the launcher in Contents/MacOS.
@_cdecl("anyproof_main")
public func anyproofMain() {
    let application = NSApplication.shared
    application.setActivationPolicy(.accessory)
    MainActor.assumeIsolated {
        if ApplicationsFolderMover.offerMove() { exit(0) }
        let dataFolder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("AnyProof")
        let counters = OutcomeCounterStore(fileURL: dataFolder.appendingPathComponent("outcome-counts.json"))
        let settings = AppSettings()
        settings.applyStartAtLoginDefault()
        let tones = ToneCatalog(fileURL: dataFolder.appendingPathComponent("tones.json"))
        let dictionary = PersonalDictionary(fileURL: dataFolder.appendingPathComponent("dictionary.txt"))
        let assistant = FieldAssistant(settings: settings, counters: counters, provider: nil, tones: tones, dictionary: dictionary)
        if !assistant.diagnosticFiles.enabled { assistant.diagnosticFiles.removeAll() }
        // The chosen connection when usable, else Claude with a key, else Apple's on-device model.
        let applyModel = {
            let credentials = KeychainCredentialSource()
            assistant.keyRejected = false
            let resolved = ModelConnection.active(storedId: settings.activeConnectionId, in: settings.connections) {
                ConnectionProviders.isUsable($0, credentials: credentials)
            }
            settings.connectionInUse = resolved
            guard let resolved else { return assistant.useProvider(nil, toned: { _ in nil }) }
            assistant.useProvider(ConnectionProviders.make(resolved), toned: { ConnectionProviders.make(resolved, instruction: $0) })
        }
        applyModel()
        let readyUpdate = ReadyUpdateDelegate()
        let updater = SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: readyUpdate, userDriverDelegate: nil)
        let setup = SetupWindowController(updater: updater.updater, settings: settings, tones: tones, dictionary: dictionary, credentials: KeychainCredentialSource(),
                                          onModelChange: applyModel,
                                          onToneChange: { assistant.applyTone(settings.selectedTone) },
                                          onDictionaryChange: { assistant.rerunCurrentFieldUncached() },
                                          onVariantChange: { assistant.useEnglishVariant() })
        let about = AboutWindowController(onCheckForUpdates: { updater.checkForUpdates(nil) })
        let menu = MenuBarController(assistant: assistant, settings: settings, counters: counters,
                                     onModelChange: applyModel, onSetup: { setup.show(step: $0) },
                                     onCheckForUpdates: { updater.checkForUpdates(nil) }, onAbout: { about.show() },
                                     readyUpdate: readyUpdate)
        let center = NSWorkspace.shared.notificationCenter
        let activated = center.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            MainActor.assumeIsolated { assistant.activate(app) }
        }
        let terminating = NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil,
                                                                 queue: .main) { _ in
            MainActor.assumeIsolated {
                assistant.shutdown()
            }
        }
        var wasTrusted = AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary)
        let timer = Timer.scheduledTimer(withTimeInterval: refreshSeconds, repeats: true) { _ in
            MainActor.assumeIsolated {
                let trusted = AXIsProcessTrusted()
                if trusted && !wasTrusted { assistant.refresh() }
                if !trusted && wasTrusted { assistant.detach() }
                wasTrusted = trusted
                if trusted { assistant.resyncFocus() }
                assistant.expireWatches()
                assistant.reloadTonesIfChanged()
                if dictionary.reloadIfChanged() { assistant.rerunCurrentFieldUncached() }
                if assistant.overlay.isShowing { assistant.redraw() }
                menu.refreshIcon()
            }
        }
        let hover = NSEvent.addGlobalMonitorForEvents(matching: .mouseMoved) { _ in
            MainActor.assumeIsolated { assistant.hover(at: NSEvent.mouseLocation) }
        }
        retained = [menu, setup, about, updater, readyUpdate, activated, terminating, timer] + (hover.map { [$0 as AnyObject] } ?? [])
        assistant.refresh()
        if !settings.setupCompleted { setup.show() }
    }
    application.run()
}
