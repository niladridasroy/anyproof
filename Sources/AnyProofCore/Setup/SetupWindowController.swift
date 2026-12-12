import AppKit
import AnyProofKit
import Sparkle
import SwiftUI

@MainActor
final class SetupFlowState: ObservableObject {
    @Published var step = 0
    @Published var tourPage = 0
    /// Set by a step that must save or refuse before the window moves on; returns whether leaving is allowed.
    var leaveGuard: (() -> Bool)?
    static let stepTitles = ["Accessibility", "Model", "Tones", "Language", "Tour"]
    static let modelStep = 1
    static let tonesStep = 2
    static let dictionaryStep = 3
    private var onTour: Bool { step == Self.stepTitles.count - 1 }
    var isLastPage: Bool { onTour && tourPage == SetupTourStep.pageCount - 1 }

    /// Inside the tour, Next and Back move between its pages before leaving it.
    func next() {
        if onTour { return tourPage = min(tourPage + 1, SetupTourStep.pageCount - 1) }
        guard leaveGuard?() ?? true else { return }
        step += 1
        tourPage = 0
    }

    func back() {
        if onTour, tourPage > 0 { return tourPage -= 1 }
        step -= 1
    }
}

/// The single setup window: shown on first run and from the menu; the app is a regular app only while it is open.
@MainActor
final class SetupWindowController: NSObject, NSWindowDelegate {
    private let updater: SPUUpdater
    private let settings: AppSettings
    private let tones: ToneCatalog
    private let dictionary: PersonalDictionary
    private let onDictionaryChange: () -> Void
    private let onVariantChange: () -> Void
    private let credentials: KeychainCredentialSource
    private let onModelChange: () -> Void
    private let onToneChange: () -> Void
    private let flow = SetupFlowState()
    private var window: NSWindow?

    init(updater: SPUUpdater, settings: AppSettings, tones: ToneCatalog, dictionary: PersonalDictionary, credentials: KeychainCredentialSource,
         onModelChange: @escaping () -> Void, onToneChange: @escaping () -> Void, onDictionaryChange: @escaping () -> Void,
         onVariantChange: @escaping () -> Void) {
        self.updater = updater
        self.onVariantChange = onVariantChange
        self.dictionary = dictionary
        self.onDictionaryChange = onDictionaryChange
        self.settings = settings
        self.tones = tones
        self.credentials = credentials
        self.onModelChange = onModelChange
        self.onToneChange = onToneChange
    }

    func show(step: Int = 0) {
        if window == nil {
            let root = SetupRootView(flow: flow, updater: updater, settings: settings, tones: tones, dictionary: dictionary,
                                     onDictionaryChange: onDictionaryChange, onVariantChange: onVariantChange, credentials: credentials,
                                     onModelChange: onModelChange,
                                     onToneChange: onToneChange, onDone: { [weak self] in self?.window?.close() })
            let newWindow = SetupWindow(contentViewController: NSHostingController(rootView: root))
            newWindow.title = "AnyProof Setup"
            newWindow.styleMask = [.titled, .closable]
            newWindow.delegate = self
            newWindow.isReleasedWhenClosed = false
            newWindow.center()
            window = newWindow
        }
        // Opening from the menu goes to that step even when the window is already open.
        if flow.leaveGuard?() ?? true {
            flow.step = step
            flow.tourPage = 0
        }
        // Without an Edit menu, Cmd-V and the other editing shortcuts never reach the key field.
        if NSApp.mainMenu == nil { NSApp.mainMenu = Self.editingMenu() }
        NSApp.setActivationPolicy(.regular)
        // The policy change lands on the next turn of the run loop; activating before it leaves the window without
        // keyboard focus, so pop-up menus and typing fail.
        DispatchQueue.main.async { [weak self] in
            NSApp.activate()
            self?.window?.makeKeyAndOrderFront(nil)
        }
    }

    private static func editingMenu() -> NSMenu {
        let main = NSMenu()
        let appItem = NSMenuItem()
        appItem.submenu = NSMenu(title: "AnyProof")
        appItem.submenu?.addItem(withTitle: "Close Setup", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        let editItem = NSMenuItem()
        editItem.submenu = NSMenu(title: "Edit")
        editItem.submenu?.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        editItem.submenu?.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "Z")
        editItem.submenu?.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editItem.submenu?.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editItem.submenu?.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editItem.submenu?.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        main.addItem(appItem)
        main.addItem(editItem)
        return main
    }

    func windowWillClose(_ notification: Notification) {
        settings.setupCompleted = true
        window = nil
        NSApp.setActivationPolicy(.accessory)
    }
}

struct SetupRootView: View {
    @ObservedObject var flow: SetupFlowState
    let updater: SPUUpdater
    let settings: AppSettings
    let tones: ToneCatalog
    let dictionary: PersonalDictionary
    let onDictionaryChange: () -> Void
    let onVariantChange: () -> Void
    let credentials: KeychainCredentialSource
    let onModelChange: () -> Void
    let onToneChange: () -> Void
    let onDone: () -> Void

    @Environment(\.colorScheme) private var colorScheme

    /// The wordmark with dark text on a light window and light text on a dark one.
    private var logo: NSImage? {
        Bundle.main.image(forResource: colorScheme == .dark ? "Logo-dark" : "Logo-light")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if let logo {
                Image(nsImage: logo).resizable().scaledToFit().frame(height: 40).accessibilityLabel("AnyProof")
            }
            HStack(spacing: 8) {
                ForEach(Array(SetupFlowState.stepTitles.enumerated()), id: \.offset) { index, title in
                    Text("\(index + 1). \(title)")
                        .fontWeight(index == flow.step ? .bold : .regular)
                        .foregroundStyle(index == flow.step ? Color.primary : Color.secondary)
                }
            }
            Divider()
            Group {
                switch flow.step {
                case 0: SetupAccessibilityStep(updater: updater)
                case 1: SetupModelStep(settings: settings, credentials: credentials, onModelChange: onModelChange)
                case SetupFlowState.tonesStep: SetupTonesStep(settings: settings, tones: tones, flow: flow, onToneChange: onToneChange)
                case SetupFlowState.dictionaryStep: SetupDictionaryStep(settings: settings, dictionary: dictionary, onChange: onDictionaryChange,
                                                                         onVariantChange: onVariantChange)
                default: SetupTourStep(page: flow.tourPage)
                }
            }
            // A step taller than the window is cut off here rather than pushing Back and Next off screen.
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .clipped()
            Divider()
            HStack {
                Button("Back") { flow.back() }.disabled(flow.step == 0)
                Spacer()
                if !flow.isLastPage {
                    if flow.step == SetupFlowState.stepTitles.count - 1 {
                        Button("Skip tour") { onDone() }
                    }
                    Button("Next") { flow.next() }.keyboardShortcut(.defaultAction)
                } else {
                    Button("Done") { onDone() }.keyboardShortcut(.defaultAction)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .layoutPriority(1)
        }
        .padding(20)
        .frame(width: 640, height: 580)
    }
}

/// A click on the setup window while AnyProof is not active would only bring it forward, so lists and buttons
/// needed a second click; the window comes forward first and then handles that same click.
final class SetupWindow: NSWindow {
    override func sendEvent(_ event: NSEvent) {
        if event.type == .leftMouseDown, !isKeyWindow || !NSApp.isActive {
            NSApp.activate()
            makeKeyAndOrderFront(nil)
        }
        super.sendEvent(event)
    }
}
