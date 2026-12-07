/// Every compiled-in add-on, in Settings order; an add-on joins by adding its type here.
enum TinykastRegistry {
    static let addons: [any TinykastAddon.Type] = [
        HideCommandMAddon.self, ShowDesktopAddon.self, QuitProtectionAddon.self, KeyboardBacklightAddon.self,
        MicrophoneAddon.self, MusicBlockAddon.self, AudioAddon.self, SpotifyAddon.self, MiddleClickAddon.self,
        GreenMaximizeAddon.self, FinderToolsAddon.self, CopyPathAddon.self, PastePlainTextAddon.self,
        SmallCommandsAddon.self, DownloadsAddon.self, CaptureAddon.self, EditorAddon.self, QuickLookAddon.self,
        TailnetAddon.self, BitwardenAddon.self,
    ]

    @MainActor static var commandActions: [HotKeyAction] {
        addons.flatMap { $0.commands }.map { .tinykastCommand(entryID: $0.id) }
    }

    /// Empty while no add-on is registered, so Settings shows no empty tab.
    static var settingsTabs: [SettingsTab] { addons.isEmpty ? [] : [.tinykast] }

    static var searchEntries: [SettingsSearchEntry] {
        settingsTabs.map {
            SettingsSearchEntry(
                pane: $0,
                keywords: ["add-ons", "addons", "plugins"] + addons.flatMap { $0.searchKeywords })
        }
    }
}
