import Foundation

/// Quits Apple Music when a media key, not the user, opened it, and plays the last player instead.
enum MusicBlockAddon: TinykastAddon {
    static let switchID = "musicBlockAppleMusic"
    static let resumeSwitchID = "musicBlockResumeLastPlayer"
    static let lastPlayerKey = "musicBlock.lastPlayer"
    static let section = TinykastSection.sound
    nonisolated static let searchKeywords = ["apple music", "media keys"]

    static let switches = [
        TinykastSwitch(
            id: switchID,
            title: String(localized: "Stop Apple Music opening on media keys", table: "Tinykast"),
            needsAccessibility: true),
        TinykastSwitch(
            id: resumeSwitchID,
            title: String(localized: "Play key resumes the last player", table: "Tinykast"),
            subtitle: String(
                localized: "When nothing is playing, the play key resumes Spotify if you played it last.",
                table: "Tinykast"),
            dependencies: [switchID]),
    ]

    static func makeModule(_ context: TinykastContext) -> (any TinykastModule)? {
        MusicBlockModule(context: context, system: .live)
    }
}
