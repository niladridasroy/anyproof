import ApplicationServices
import Foundation
import ServiceManagement
import AnyProofKit
import WaCore

/// The menu controls: pause everywhere, off per app, and technical fields (AI off).
@MainActor
final class AppSettings {
    private static let offBundlesKey = "offBundles"
    private static let legacyModelKey = "aiModel"
    private static let connectionsKey = "connections"
    private static let activeConnectionKey = "activeConnection"
    private static let selectedToneKey = "selectedTone"
    private static let toneOff = "Off"

    private static let setupCompletedKey = "setupCompleted"
    private static let englishVariantKey = "englishVariant"
    private static let startAtLoginDefaultAppliedKey = "startAtLoginDefaultApplied"
    private static let diagnosticTracesKey = "diagnosticTraces"

    /// The writer's English; until the user picks one, the Mac's language settings decide.
    var englishVariant: EnglishVariant {
        get { UserDefaults.standard.string(forKey: Self.englishVariantKey).flatMap(EnglishVariantChoice.variant(named:)) ?? EnglishVariantChoice.fromMac() }
        set { UserDefaults.standard.set(EnglishVariantChoice.name(newValue), forKey: Self.englishVariantKey) }
    }

    /// Whether the variant was picked by the user rather than taken from the Mac.
    var englishVariantChosen: Bool { UserDefaults.standard.string(forKey: Self.englishVariantKey) != nil }

    /// Saved model connections; the built-in Claude and Apple ones are always present.
    var connections: [ModelConnection] {
        get {
            let saved = UserDefaults.standard.data(forKey: Self.connectionsKey)
                .flatMap { try? JSONDecoder().decode([ModelConnection].self, from: $0) } ?? []
            let missing = ModelConnection.builtIns.filter { builtIn in !saved.contains { $0.id == builtIn.id } }
            return missing + saved
        }
        set { UserDefaults.standard.set(try? JSONEncoder().encode(newValue), forKey: Self.connectionsKey) }
    }

    /// The connection the user chose; an older "haiku"/"apple" choice maps onto the built-in connections.
    var activeConnectionId: String? {
        get {
            if let id = UserDefaults.standard.string(forKey: Self.activeConnectionKey) { return id }
            switch UserDefaults.standard.string(forKey: Self.legacyModelKey) {
            case "haiku": return ModelConnection.claude.id
            case "apple": return ModelConnection.apple.id
            default: return nil
            }
        }
        set { UserDefaults.standard.set(newValue, forKey: Self.activeConnectionKey) }
    }

    /// The connection actually running after resolving the choice; the menu ticks this one.
    var connectionInUse: ModelConnection?

    func save(_ connection: ModelConnection) {
        var all = connections
        if let index = all.firstIndex(where: { $0.id == connection.id }) { all[index] = connection } else { all.append(connection) }
        connections = all
    }

    /// Set only by hand with `defaults write`, on a developer's Mac.
    var diagnosticTraces: Bool { UserDefaults.standard.bool(forKey: Self.diagnosticTracesKey) }

    var setupCompleted: Bool {
        get { UserDefaults.standard.bool(forKey: Self.setupCompletedKey) }
        set { UserDefaults.standard.set(newValue, forKey: Self.setupCompletedKey) }
    }

    /// The blue layer's tone name; nil is Off. Never chosen yet means the default tone.
    var selectedTone: String? {
        get {
            let stored = UserDefaults.standard.string(forKey: Self.selectedToneKey) ?? ToneCatalog.defaults[0].name
            return stored == Self.toneOff ? nil : stored
        }
        set { UserDefaults.standard.set(newValue ?? Self.toneOff, forKey: Self.selectedToneKey) }
    }

    var paused = false
    private(set) var offBundles: Set<String>
    // shortcut: technical marks live only as long as the field's AX element, upgrade to a stored field key if marks keep getting lost.
    private var technicalElements: [AXUIElement] = []

    init() {
        offBundles = Set(UserDefaults.standard.stringArray(forKey: Self.offBundlesKey) ?? [])
    }

    /// Turns Start at login on once, so a later choice in the menu is never overridden. Skipped while the app runs
    /// from the disk image or a translocated copy, where the login item would point at a path that goes away.
    func applyStartAtLoginDefault() {
        guard !UserDefaults.standard.bool(forKey: Self.startAtLoginDefaultAppliedKey),
              !InstallLocation.isTemporary(bundlePath: Bundle.main.bundlePath) else { return }
        try? SMAppService.mainApp.register()
        if SMAppService.mainApp.status == .enabled { UserDefaults.standard.set(true, forKey: Self.startAtLoginDefaultAppliedKey) }
    }

    func isEnabled(for bundleID: String) -> Bool { !paused && !offBundles.contains(bundleID) }

    func toggleOff(_ bundleID: String) {
        if offBundles.remove(bundleID) == nil { offBundles.insert(bundleID) }
        UserDefaults.standard.set(offBundles.sorted(), forKey: Self.offBundlesKey)
    }

    func isTechnical(_ element: AXUIElement) -> Bool { technicalElements.contains { CFEqual($0, element) } }

    func toggleTechnical(_ element: AXUIElement) {
        if let index = technicalElements.firstIndex(where: { CFEqual($0, element) }) {
            technicalElements.remove(at: index)
        } else {
            technicalElements.append(element)
        }
    }
}
