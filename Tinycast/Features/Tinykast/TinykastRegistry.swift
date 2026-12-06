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
                keywords: [
                    "add-ons", "addons", "plugins", "hide", "show desktop", "f3", "quit protection", "microphone",
                    "mute", "apple music", "media keys", "middle click", "trackpad", "green button", "maximize",
                    "audio", "output", "device priority", "airpods", "beats", "noise control", "transparency",
                    "finder", "cut", "move files", "paste image", "copy path", "plain text", "password", "airdrop",
                    "downloads", "video", "transcript", "webpage", "markdown", "distill", "torrents", "magnet",
                    "aria2c", "yt-dlp", "iphone", "hotspot",
                    "spotify", "soloist", "music player",
                    "screenshot", "screen recording", "gif", "color picker", "capture text", "qr code", "pin",
                    "editor", "text file", "notes folder", "quick look", "finder preview",
                    "tailnet", "tailscale", "taildrop", "send files", "receive files",
                    "keyboard backlight", "key brightness",
                    "bitwarden", "vault", "totp", "one-time code",
                ])
        }
    }
}
