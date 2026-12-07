import SwiftUI

/// Spotify inside the launcher: Spotify's own Soloist player plays, a small helper searches. Off until
/// the user turns it on, and nothing of it runs while it is off.
enum SpotifyAddon: TinykastAddon {
    static let switchID = "spotify.enabled"
    /// Written by the main app for the Settings pane: a `SpotifyStatus`.
    static let statusKey = "spotify.status"
    /// Sent by the Settings pane after it stored or removed the key, so the main app starts over.
    static let keyChangedSignal = "spotify.keyRevision"

    static let section = TinykastSection.spotify
    nonisolated static let searchKeywords = ["spotify", "soloist", "music player"]

    static let switches = [
        TinykastSwitch(
            id: switchID, title: String(localized: "Spotify player", table: "Tinykast"),
            subtitle: String(
                localized: "Plays Spotify with Spotify Soloist. Needs Spotify Premium and your own Soloist API key.",
                table: "Tinykast"))
    ]

    static let commands = [
        command(.search, String(localized: "Search Spotify", table: "Tinykast"), "magnifyingglass"),
        command(.playPause, String(localized: "Play or Pause Spotify", table: "Tinykast"), "playpause.fill"),
        command(.next, String(localized: "Next Spotify Track", table: "Tinykast"), "forward.fill"),
        command(.previous, String(localized: "Previous Spotify Track", table: "Tinykast"), "backward.fill"),
        command(.save, String(localized: "Save Current Spotify Track", table: "Tinykast"), "heart.fill"),
        command(.volumeUp, String(localized: "Turn Spotify Volume Up", table: "Tinykast"), "speaker.plus.fill"),
        command(.volumeDown, String(localized: "Turn Spotify Volume Down", table: "Tinykast"), "speaker.minus.fill"),
        command(.status, String(localized: "Show Spotify Status", table: "Tinykast"), "hifispeaker.fill"),
        command(.setUp, String(localized: "Set Up Spotify", table: "Tinykast"), "key.fill")
    ]

    static let settings = [
        TinykastSettingsRow(switchID: switchID) { AnyView(SpotifySettingsRows(context: $0)) }
    ]

    /// `<scheme>://addons/spotify/<action>`, the add-on's own corner of the app's links.
    static func claim(_ url: URL) -> String? {
        guard !url.isFileURL, url.host(percentEncoded: false)?.lowercased() == TinykastLink.host,
            url.pathComponents.first(where: { $0 != "/" }) == "spotify"
        else { return nil }
        return switchID
    }

    static func makeModule(_ context: TinykastContext) -> (any TinykastModule)? {
        SpotifyModule(context, environment: .live(values: context.values))
    }

    private static func command(_ action: SpotifyAction, _ name: String, _ symbol: String) -> TinykastCommand {
        TinykastCommand(
            slug: "spotify-\(action.rawValue)", name: name, symbol: symbol, switchID: switchID,
            keywords: ["spotify", "music", "soloist", "song", "like", "login", "api key", "device"]
        ) { $0.module(SpotifyModule.self)?.run(action) }
    }
}

/// Every sentence the add-on shows in the HUD or a dialog.
enum SpotifyText {
    static var searchTitle: String { String(localized: "Search Spotify", table: "Tinykast") }
    static var searchConfirm: String { String(localized: "Search", table: "Tinykast") }
    static var searching: String { String(localized: "Searching Spotify…", table: "Tinykast") }
    static var nothingPlaying: String { String(localized: "No Spotify track is playing", table: "Tinykast") }
    static var notRunning: String { String(localized: "Spotify is not running yet", table: "Tinykast") }
    static var starting: String { String(localized: "Spotify is starting…", table: "Tinykast") }
    static var failed: String { String(localized: "Spotify could not start", table: "Tinykast") }
    static var ready: String { String(localized: "Spotify is ready", table: "Tinykast") }
    static var waiting: String { String(localized: "Waiting for Spotify…", table: "Tinykast") }
    static var needsPremium: String { String(localized: "Spotify Premium is required", table: "Tinykast") }
    static var timedOut: String { String(localized: "Spotify did not answer in time", table: "Tinykast") }
    static var unreachable: String { String(localized: "Spotify is not reachable", table: "Tinykast") }
    static var searchConnected: String { String(localized: "Spotify search is connected", table: "Tinykast") }
    static var pairTitle: String { String(localized: "Connect Spotify search", table: "Tinykast") }
    static var pairConfirm: String { String(localized: "Open Spotify", table: "Tinykast") }

    static var needsKey: String {
        String(localized: "Add your Soloist API key in Settings › Tinykast", table: "Tinykast")
    }

    static var helperMissing: String {
        String(localized: "This build has no Spotify helper", table: "Tinykast")
    }

    static var expired: String {
        String(localized: "This Soloist build expired and no newer one is available yet", table: "Tinykast")
    }

    static var needsLogin: String {
        String(localized: "Run Set Up Spotify to log in for search", table: "Tinykast")
    }

    static var needsPairing: String {
        String(localized: "Choose “Tinykast” as the device in the Spotify app to connect", table: "Tinykast")
    }

    static func noResults(_ query: String) -> String {
        String(localized: "No Spotify results for “\(query)”", table: "Tinykast")
    }

    static func results(_ query: String) -> String {
        String(localized: "Spotify results for “\(query)”", table: "Tinykast")
    }

    static func playing(_ title: String) -> String { String(localized: "Playing \(title)", table: "Tinykast") }

    static func saved(_ title: String) -> String {
        String(localized: "Saved \(title) to Your Library", table: "Tinykast")
    }

    static func volume(_ percent: Int) -> String {
        String(localized: "Spotify volume \(percent)%", table: "Tinykast")
    }

    static func pairMessage(_ code: String) -> String {
        String(localized: "Spotify shows a page where you confirm the code \(code).", table: "Tinykast")
    }

    static func renewalDue(_ days: Int) -> String {
        String(localized: "Days left before this Soloist build stops working: \(days)", table: "Tinykast")
    }

    static func status(_ device: String, _ volume: Int, _ track: String?) -> String {
        guard let track, !track.isEmpty else {
            return String(localized: "\(device) · volume \(volume)%", table: "Tinykast")
        }
        return String(localized: "\(device) · volume \(volume)% · \(track)", table: "Tinykast")
    }
}
