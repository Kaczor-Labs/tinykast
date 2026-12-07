import SwiftUI

/// Audio device priority and AirPods noise control; every switch is off until the user turns it on.
enum AudioAddon: TinykastAddon {
    static let outputPriority = "audio.priority.outputs"
    static let microphonePriority = "audio.priority.microphones"
    static let noiseControl = "audio.noise-control"

    static let section = TinykastSection.sound
    nonisolated static let searchKeywords = [
        "audio", "output", "device priority", "airpods", "beats", "noise control", "transparency"
    ]

    static let switches = [
        TinykastSwitch(
            id: outputPriority, title: String(localized: "Output device priority", table: "Tinykast"),
            subtitle: String(
                localized: "Uses the highest connected output on your list when a device connects or disconnects.",
                table: "Tinykast")),
        TinykastSwitch(
            id: microphonePriority, title: String(localized: "Microphone priority", table: "Tinykast"),
            subtitle: String(
                localized: "Uses the highest connected microphone on your list when a device connects or disconnects.",
                table: "Tinykast")),
        TinykastSwitch(
            id: noiseControl, title: String(localized: "AirPods noise control", table: "Tinykast"),
            subtitle: String(
                localized: "Adds commands that switch the listening mode of connected AirPods and Beats.",
                table: "Tinykast"))
    ]

    static let commands = [
        command(
            "noise-control-cycle", String(localized: "Cycle Noise Control", table: "Tinykast"),
            "arrow.triangle.2.circlepath", .cycle),
        command(
            "noise-control-noise-cancellation", String(localized: "Turn On Noise Cancellation", table: "Tinykast"),
            "person.fill", .set(.noiseCancellation)),
        command(
            "noise-control-transparency", String(localized: "Turn On Transparency", table: "Tinykast"),
            "person.wave.2.fill", .set(.transparency)),
        command(
            "noise-control-adaptive", String(localized: "Turn On Adaptive Audio", table: "Tinykast"), "sparkles",
            .set(.adaptive)),
        command(
            "noise-control-off", String(localized: "Turn Off Noise Control", table: "Tinykast"), "ear", .set(.off))
    ]

    static let settings = [
        TinykastSettingsRow(switchID: outputPriority) { AnyView(AudioPriorityRows(context: $0, direction: .output)) },
        TinykastSettingsRow(switchID: microphonePriority) { AnyView(AudioPriorityRows(context: $0, direction: .input)) }
    ]

    static func makeModule(_ context: TinykastContext) -> (any TinykastModule)? { AudioModule(context) }

    static func switchID(for direction: AudioPriorityDevice.Direction) -> String {
        switch direction {
        case .output: outputPriority
        case .input: microphonePriority
        }
    }

    private static func command(
        _ slug: String, _ name: String, _ symbol: String, _ request: NoiseControlRequest
    ) -> TinykastCommand {
        TinykastCommand(
            slug: slug, name: name, symbol: symbol, switchID: noiseControl,
            keywords: ["airpods", "beats", "headphones", "anc", "listening mode"]
        ) { $0.module(AudioModule.self)?.noiseControl.run(request) }
    }
}
