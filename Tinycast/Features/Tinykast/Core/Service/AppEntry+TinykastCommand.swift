import Foundation

extension AppEntry {
    /// A `.command` row the catalog does not know, so it names its own tile and owning pane.
    init(_ command: TinykastCommand) {
        self.init(
            id: command.id, name: command.name,
            url: URL(filePath: "/").appending(path: command.id), bundleID: nil, kind: .command,
            settingsOwner: .tinykast, keywords: command.keywords,
            iconOverride: .tile(symbol: command.symbol, tint: SettingsTab.tinykast.tint))
    }
}
