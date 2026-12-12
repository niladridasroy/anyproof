import AppKit
import AnyProofKit
import ServiceManagement

/// The menu-bar item: a ready update, status, the three controls, start at login, about, issue reports, updates, the counts file and quit.
@MainActor
final class MenuBarController: NSObject, NSMenuDelegate {
    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let assistant: FieldAssistant
    private let settings: AppSettings
    private let counters: OutcomeCounterStore

    private let onModelChange: () -> Void
    private let onSetup: (Int) -> Void
    private let onCheckForUpdates: () -> Void
    private let onAbout: () -> Void
    private let readyUpdate: ReadyUpdateDelegate
    private var iconActive: Bool?

    init(assistant: FieldAssistant, settings: AppSettings, counters: OutcomeCounterStore,
         onModelChange: @escaping () -> Void, onSetup: @escaping (Int) -> Void, onCheckForUpdates: @escaping () -> Void,
         onAbout: @escaping () -> Void, readyUpdate: ReadyUpdateDelegate) {
        self.assistant = assistant
        self.settings = settings
        self.counters = counters
        self.onModelChange = onModelChange
        self.onSetup = onSetup
        self.onCheckForUpdates = onCheckForUpdates
        self.onAbout = onAbout
        self.readyUpdate = readyUpdate
        super.init()
        refreshIcon()
        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu
    }

    /// Green while AnyProof is checking the app in front; grey when paused, off for that app, an app it never
    /// checks (terminals), or without Accessibility permission. Redraws only when that changes.
    func refreshIcon() {
        let active = AXIsProcessTrusted() && !settings.paused && assistant.app != nil
        guard active != iconActive else { return }
        iconActive = active
        statusItem.button?.image = MenuBarIcon.image(active: active)
        statusItem.button?.toolTip = active ? "AnyProof is on" : "AnyProof is off here"
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        if let version = readyUpdate.readyVersion {
            addItem(menu, "Relaunch to Update to \(version)", checked: false) { [self] in readyUpdate.relaunchToUpdate() }
            menu.addItem(.separator())
        }
        let status = !AXIsProcessTrusted() ? "Accessibility permission needed"
            : assistant.provider == nil || settings.connectionInUse == nil ? "AI unavailable: grammar only"
            : "AI: \(settings.connectionInUse.map(ConnectionProviders.label) ?? "")"
        menu.addItem(NSMenuItem(title: status, action: nil, keyEquivalent: ""))
        if assistant.keyRejected {
            addItem(menu, "Model connection refused the key \u{2014} open Setup\u{2026}", checked: false) { [self] in onSetup(SetupFlowState.modelStep) }
        }
        let inUse = assistant.toneInUse?.name
        let tone = NSMenuItem(title: "Tone: \(inUse ?? "Off")", action: nil, keyEquivalent: "")
        let toneMenu = NSMenu()
        for name in assistant.tones.tones.map(\.name) + [nil] {
            addItem(toneMenu, name ?? "Off", checked: name == inUse) { [self] in assistant.applyTone(name) }
        }
        tone.submenu = toneMenu
        menu.addItem(tone)
        if assistant.tones.lastLoadFailed {
            menu.addItem(NSMenuItem(title: "Tones file has an error \u{2014} last good tones in use", action: nil, keyEquivalent: ""))
        }
        if let outcome = assistant.lastAcceptOutcome { menu.addItem(NSMenuItem(title: "Last accept: \(outcome)", action: nil, keyEquivalent: "")) }
        menu.addItem(.separator())
        let credentials = KeychainCredentialSource()
        for connection in settings.connections {
            let usable = ConnectionProviders.isUsable(connection, credentials: credentials)
            let title = "Model: \(ConnectionProviders.label(connection))" + (usable ? "" : " (set up in Setup\u{2026})")
            addItem(menu, title, checked: settings.connectionInUse?.id == connection.id, enabled: usable) { [self] in
                settings.activeConnectionId = connection.id
                onModelChange()
            }
        }
        menu.addItem(.separator())
        addItem(menu, "Pause everywhere", checked: settings.paused) { [self] in
            settings.paused.toggle()
            assistant.refresh()
        }
        let lastApp = assistant.app ?? NSWorkspace.shared.frontmostApplication
        if let bundleID = lastApp?.bundleIdentifier, bundleID != Bundle.main.bundleIdentifier {
            addItem(menu, "Off in \(lastApp?.localizedName ?? bundleID)", checked: settings.offBundles.contains(bundleID)) { [self] in
                settings.toggleOff(bundleID)
                assistant.refresh()
            }
        }
        if let element = assistant.current?.identity.element {
            addItem(menu, "This field is technical (AI off)", checked: settings.isTechnical(element)) { [self] in
                settings.toggleTechnical(element)
                assistant.resetCurrentField()
            }
        }
        menu.addItem(.separator())
        addItem(menu, settings.setupCompleted ? "Re-run Setup\u{2026}" : "Setup\u{2026}", checked: false) { [self] in onSetup(0) }
        addItem(menu, "Edit tones\u{2026}", checked: false) { [self] in onSetup(SetupFlowState.tonesStep) }
        addItem(menu, "Edit dictionary\u{2026}", checked: false) { [self] in onSetup(SetupFlowState.dictionaryStep) }
        addItem(menu, "Start at login", checked: SMAppService.mainApp.status == .enabled) {
            if SMAppService.mainApp.status == .enabled { try? SMAppService.mainApp.unregister() } else { try? SMAppService.mainApp.register() }
        }
        addItem(menu, "Show outcome counts", checked: false) { [self] in
            NSWorkspace.shared.activateFileViewerSelecting([counters.fileURL])
        }
        menu.addItem(.separator())
        addItem(menu, "About AnyProof", checked: false) { [self] in onAbout() }
        addItem(menu, "Report an Issue\u{2026}", checked: false) {
            if let url = IssueReport.url(title: "", body: IssueReport.generalBody(environment: IssueReport.environment)) { NSWorkspace.shared.open(url) }
        }
        addItem(menu, "Check for Updates\u{2026}", checked: false) { [self] in onCheckForUpdates() }
        menu.addItem(.separator())
        addItem(menu, "Quit", checked: false) { NSApp.terminate(nil) }
    }

    private func addItem(_ menu: NSMenu, _ title: String, checked: Bool, enabled: Bool = true, action: @escaping @MainActor () -> Void) {
        let item = NSMenuItem(title: title, action: #selector(MenuAction.run), keyEquivalent: "")
        let target = MenuAction(action)
        item.target = target
        item.representedObject = target
        item.state = checked ? .on : .off
        item.isEnabled = enabled
        menu.addItem(item)
    }
}

/// Holds one menu item's closure; the item keeps it alive through `representedObject`.
private final class MenuAction: NSObject {
    private let action: @MainActor () -> Void
    init(_ action: @escaping @MainActor () -> Void) { self.action = action }
    @MainActor @objc func run() { action() }
}
