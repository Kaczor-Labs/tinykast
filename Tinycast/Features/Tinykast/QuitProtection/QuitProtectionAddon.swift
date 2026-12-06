import SwiftUI

/// ⌘Q quits only when held, or pressed twice.
enum QuitProtectionAddon: TinykastAddon {
    static let switchID = "quitProtection"
    static let modeKey = "quitProtection.mode"
    static let title = String(localized: "Keyboard", table: "Tinykast")

    static let switches = [
        TinykastSwitch(
            id: switchID,
            title: String(localized: "Quit Protection", table: "Tinykast"),
            subtitle: String(localized: "Stops an app from quitting on a single slip.", table: "Tinykast"),
            needsAccessibility: true)
    ]

    static let settings = [
        TinykastSettingsRow(switchID: switchID) { AnyView(QuitProtectionSettingsView(values: $0.values)) }
    ]

    static func makeModule(_ context: TinykastContext) -> (any TinykastModule)? {
        QuitProtectionModule(context: context, system: .live)
    }

    @MainActor static func mode(in values: TinykastValueStore) -> QuitProtectionEngine.Mode {
        values.string(modeKey).flatMap(QuitProtectionEngine.Mode.init) ?? .hold
    }
}

struct QuitProtectionSettingsView: View {
    let values: TinykastValueStore

    var body: some View {
        Picker(String(localized: "Confirm by", table: "Tinykast"), selection: mode) {
            Text("Holding ⌘Q", tableName: "Tinykast").tag(QuitProtectionEngine.Mode.hold)
            Text("Pressing ⌘Q twice", tableName: "Tinykast").tag(QuitProtectionEngine.Mode.doublePress)
        }
    }

    private var mode: Binding<QuitProtectionEngine.Mode> {
        Binding(
            get: {
                _ = values.revision
                return QuitProtectionAddon.mode(in: values)
            },
            set: { values.set($0.rawValue, for: QuitProtectionAddon.modeKey) })
    }
}
