import Foundation

/// A random password kept out of clipboard history, and AirDrop for Finder's selection; one switch each.
enum SmallCommandsAddon: TinykastAddon {
    static let passwordSwitchID = "passwordGenerator"
    static let airDropSwitchID = "airDropSelection"
    static let section = TinykastSection.commands
    nonisolated static let searchKeywords = ["password", "airdrop"]

    static let switches = [
        TinykastSwitch(
            id: passwordSwitchID,
            title: String(localized: "Password generator", table: "Tinykast"),
            subtitle: String(
                localized: "Copy a random password that clipboard managers do not keep.", table: "Tinykast")),
        TinykastSwitch(
            id: airDropSwitchID,
            title: String(localized: "AirDrop Selected Files", table: "Tinykast"),
            subtitle: String(localized: "Send the files selected in Finder with AirDrop.", table: "Tinykast")),
    ]

    static let commands = [
        TinykastCommand(
            slug: "generate-password", name: String(localized: "Generate Password", table: "Tinykast"),
            symbol: "key", switchID: passwordSwitchID, keywords: ["random", "secure", "password"]
        ) { $0.module(SmallCommandsModule.self)?.run(.password) },
        TinykastCommand(
            slug: "airdrop-selection", name: String(localized: "AirDrop Selected Files", table: "Tinykast"),
            symbol: "dot.radiowaves.left.and.right", switchID: airDropSwitchID, keywords: ["share", "finder", "airdrop"]
        ) { $0.module(SmallCommandsModule.self)?.run(.airDrop) },
    ]

    static func makeModule(_ context: TinykastContext) -> (any TinykastModule)? {
        SmallCommandsModule(context: context, system: .live)
    }
}
