import Foundation

/// F4, F5 and the Dictation key mute every microphone at once.
enum MicrophoneAddon: TinykastAddon {
    static let switchID = "microphoneMute"
    static let section = TinykastSection.sound
    nonisolated static let searchKeywords = ["microphone", "mute"]

    static let switches = [
        TinykastSwitch(
            id: switchID,
            title: String(localized: "Mute microphones with F4 and F5", table: "Tinykast"),
            subtitle: String(
                localized: "Mutes every input at once, and takes the Dictation key for it.", table: "Tinykast"),
            needsAccessibility: true)
    ]

    static let commands = [
        command("mute-microphone", String(localized: "Mute Microphone", table: "Tinykast"), "mic.slash", muted: true),
        command("unmute-microphone", String(localized: "Unmute Microphone", table: "Tinykast"), "mic", muted: false),
    ]

    static func makeModule(_ context: TinykastContext) -> (any TinykastModule)? {
        let dictationKey = MicrophoneDictationKey(defaults: context.values.journal)
        return MicrophoneMuteModule(context: context, audio: CoreMicrophoneAudio()) { dictationKey.apply($0) }
    }

    /// Runs with the switch off too: a crash while muting must not leave Dictation dead.
    static func hostStarted(_ context: TinykastContext) {
        MicrophoneDictationKey(defaults: context.values.journal).clearLeftovers()
    }

    private static func command(_ slug: String, _ name: String, _ symbol: String, muted: Bool) -> TinykastCommand {
        TinykastCommand(slug: slug, name: name, symbol: symbol, switchID: switchID, keywords: ["mic", "audio"]) {
            $0.module(MicrophoneMuteModule.self)?.setMuted(muted)
        }
    }
}
