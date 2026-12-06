import SwiftUI

/// The green button fills the screen's visible frame instead of entering full screen.
enum GreenMaximizeAddon: TinykastAddon {
    static let switchID = "greenMaximize"
    static let excludedAppsKey = "greenMaximize.excludedApps"
    static let title = String(localized: "Windows", table: "Tinykast")

    static let switches = [
        TinykastSwitch(
            id: switchID,
            title: String(localized: "Green button maximizes", table: "Tinykast"),
            subtitle: String(
                localized: "Click the green button to maximize or restore; hold Option for macOS behavior.",
                table: "Tinykast"),
            needsAccessibility: true)
    ]

    static let settings = [
        TinykastSettingsRow(switchID: switchID) { AnyView(GreenMaximizeSettingsView(values: $0.values)) }
    ]

    static func makeModule(_ context: TinykastContext) -> (any TinykastModule)? {
        GreenMaximizeModule(context: context)
    }

    @MainActor static func exclusions(in values: TinykastValueStore) -> Set<String> {
        GreenMaximizeClick.exclusions(values.string(excludedAppsKey) ?? "")
    }
}

struct GreenMaximizeSettingsView: View {
    let values: TinykastValueStore

    var body: some View {
        TextField(
            String(localized: "Excluded apps", table: "Tinykast"), text: excluded,
            prompt: Text("Bundle identifiers, separated by commas", tableName: "Tinykast"))
    }

    private var excluded: Binding<String> {
        Binding(
            get: {
                _ = values.revision
                return values.string(GreenMaximizeAddon.excludedAppsKey) ?? ""
            },
            set: { values.set($0.isEmpty ? nil : $0, for: GreenMaximizeAddon.excludedAppsKey) })
    }
}
