import SwiftUI

/// Saves copied links as video, audio, transcripts or Markdown, distils them into notes, and runs torrents.
enum DownloadsAddon: TinykastAddon {
    nonisolated static let switchID = "downloads.enabled"
    nonisolated static let aria2SwitchID = "downloads.aria2"
    nonisolated static let distillSwitchID = "downloads.distill"
    nonisolated static let timestampsSwitchID = "downloads.distillTimestamps"
    nonisolated static let torrentsSwitchID = "downloads.torrents"
    nonisolated static let keepSharingSwitchID = "downloads.keepSharing"
    nonisolated static let bondingSwitchID = "downloads.useIPhone"
    static let section = TinykastSection.downloads
    nonisolated static let searchKeywords = [
        "downloads", "video", "transcript", "webpage", "markdown", "distill", "torrents", "magnet", "aria2c",
        "yt-dlp", "iphone", "hotspot"
    ]

    static let switches = [
        TinykastSwitch(
            id: DownloadsAddon.switchID,
            title: String(localized: "Downloads", table: "Tinykast"),
            subtitle: [
                String(
                    localized: "Download video, audio, transcripts and webpages from clipboard links, with yt-dlp and ffmpeg.",
                    table: "Tinykast"),
                String(localized: "A single X post is read through api.fxtwitter.com.", table: "Tinykast")
            ].joined(separator: " ")),
        TinykastSwitch(
            id: DownloadsAddon.aria2SwitchID,
            title: String(localized: "Fast Downloads with aria2c", table: "Tinykast"),
            subtitle: String(localized: "Media downloads only, when aria2c is installed.", table: "Tinykast"),
            dependencies: [DownloadsAddon.switchID]),
        TinykastSwitch(
            id: DownloadsAddon.distillSwitchID,
            title: String(localized: "Distill", table: "Tinykast"),
            subtitle: String(
                localized: "Save links as Markdown and transcribe media with your Dictation model.", table: "Tinykast"),
            dependencies: [DownloadsAddon.switchID]),
        TinykastSwitch(
            id: DownloadsAddon.timestampsSwitchID,
            title: String(localized: "Distill Timestamps", table: "Tinykast"),
            subtitle: String(localized: "Approximate, one per chunk.", table: "Tinykast"),
            dependencies: [DownloadsAddon.distillSwitchID]),
        TinykastSwitch(
            id: DownloadsAddon.torrentsSwitchID,
            title: String(localized: "Torrents", table: "Tinykast"),
            subtitle: String(
                localized: "Default app for magnet links and .torrent files; downloads them with aria2c.",
                table: "Tinykast"),
            dependencies: [DownloadsAddon.switchID]),
        TinykastSwitch(
            id: DownloadsAddon.keepSharingSwitchID,
            title: String(localized: "Keep sharing until ratio 1.0", table: "Tinykast"),
            subtitle: String(
                localized: "Upload as much as you downloaded before stopping. Off stops sharing once complete.",
                table: "Tinykast"),
            dependencies: [DownloadsAddon.torrentsSwitchID]),
        TinykastSwitch(
            id: DownloadsAddon.bondingSwitchID,
            title: String(localized: "Use Wi-Fi and a plugged-in iPhone together", table: "Tinykast"),
            subtitle: [
                String(
                    localized: "Fast Downloads use both while the iPhone shares Personal Hotspot over USB.",
                    table: "Tinykast"),
                String(localized: "This uses mobile data.", table: "Tinykast")
            ].joined(separator: " "),
            dependencies: [DownloadsAddon.switchID])
    ]

    static let commands =
        DownloadsModule.Action.allCases.map { action in
            TinykastCommand(
                slug: action.slug, name: action.name, symbol: action.symbol, switchID: action.switchID,
                keywords: action.keywords
            ) {
                $0.module(DownloadsModule.self)?.perform(action)
            }
        }
        + DownloadsModule.QueueCommand.allCases.map { command in
            TinykastCommand(
                slug: command.slug, name: command.name, symbol: command.symbol, switchID: DownloadsAddon.switchID
            ) {
                $0.module(DownloadsModule.self)?.perform(command)
            }
        }
        + DownloadsModule.TorrentCommand.allCases.map { command in
            TinykastCommand(
                slug: command.slug, name: command.name, symbol: command.symbol,
                switchID: DownloadsAddon.torrentsSwitchID
            ) {
                $0.module(DownloadsModule.self)?.perform(command)
            }
        }

    static let settings = [
        TinykastSettingsRow(switchID: DownloadsAddon.switchID) { AnyView(DownloadsFolderSettingsView(context: $0)) },
        TinykastSettingsRow(switchID: DownloadsAddon.distillSwitchID) { AnyView(DistillSettingsView(context: $0)) }
    ]

    /// A magnet link or `.torrent` file opened with the app; a web link never arrives this way.
    static func claim(_ url: URL) -> String? {
        switch TorrentInput.classify(url) {
        case .magnet, .file: DownloadsAddon.torrentsSwitchID
        case .remote, nil: nil
        }
    }

    static func makeModule(_ context: TinykastContext) -> (any TinykastModule)? {
        DownloadsModule(context: context, environment: .live(values: context.values))
    }
}

extension DownloadsModule.QueueCommand {
    var slug: String {
        switch self {
        case .show: "show-downloads"
        case .cancelAll: "cancel-downloads"
        }
    }

    var name: String {
        switch self {
        case .show: String(localized: "Show Downloads", table: "Tinykast")
        case .cancelAll: String(localized: "Cancel Downloads", table: "Tinykast")
        }
    }

    var symbol: String {
        switch self {
        case .show: "arrow.down.circle"
        case .cancelAll: "xmark.circle"
        }
    }
}

extension DownloadsModule.TorrentCommand {
    var slug: String {
        switch self {
        case .clipboard: "download-torrent-from-clipboard"
        case .file: "open-torrent-file"
        case .cancelAll: "cancel-all-torrents"
        }
    }

    var name: String {
        switch self {
        case .clipboard: String(localized: "Download Torrent from Clipboard", table: "Tinykast")
        case .file: String(localized: "Open Torrent File…", table: "Tinykast")
        case .cancelAll: String(localized: "Cancel All Torrents", table: "Tinykast")
        }
    }

    var symbol: String {
        switch self {
        case .clipboard: "arrow.down.doc"
        case .file: "doc.badge.arrow.up"
        case .cancelAll: "xmark.circle"
        }
    }
}

extension DownloadsModule.Action {
    var slug: String {
        switch self {
        case .video: "download-video"
        case .audio: "download-audio"
        case .transcript: "download-transcript"
        case .webpage: "save-webpage-as-markdown"
        case .addDistill: "add-links-to-distill"
        case .runDistill: "run-distill"
        }
    }

    var name: String {
        switch self {
        case .video: String(localized: "Download Video", table: "Tinykast")
        case .audio: String(localized: "Download Audio", table: "Tinykast")
        case .transcript: String(localized: "Download Transcript", table: "Tinykast")
        case .webpage: String(localized: "Save Webpage as Markdown", table: "Tinykast")
        case .addDistill: String(localized: "Add Links to Distill", table: "Tinykast")
        case .runDistill: String(localized: "Run Distill", table: "Tinykast")
        }
    }

    /// Search words the name leaves out: most transcripts come from YouTube.
    var keywords: [String] { self == .transcript ? ["youtube", "captions"] : [] }

    var symbol: String {
        switch self {
        case .video: "video"
        case .audio: "waveform"
        case .transcript: "text.bubble"
        case .webpage: "doc.text"
        case .addDistill: "text.badge.plus"
        case .runDistill: "play"
        }
    }
}
