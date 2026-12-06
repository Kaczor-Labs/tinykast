import Foundation

/// Search a Bitwarden vault through `bw`; kept out of `TinykastRegistry` until its lock hooks land.
enum BitwardenAddon: TinykastAddon {
    static let title = String(localized: "Bitwarden", table: "Tinykast")

    static let switches = [
        TinykastSwitch(
            id: BitwardenModule.switchID,
            title: String(localized: "Bitwarden vault", table: "Tinykast"),
            subtitle: String(
                localized: "Unlock your vault with the Bitwarden CLI and search it. It locks when idle.",
                table: "Tinykast"))
    ]

    static let commands = [
        TinykastCommand(
            slug: BitwardenModule.pickerSlug, name: String(localized: "Search Bitwarden", table: "Tinykast"),
            symbol: "key", switchID: BitwardenModule.switchID, keywords: keywords
        ) { $0.module(BitwardenModule.self)?.openPicker() },
        TinykastCommand(
            slug: BitwardenModule.lockSlug, name: String(localized: "Lock Bitwarden", table: "Tinykast"),
            symbol: "lock", switchID: BitwardenModule.switchID, keywords: keywords
        ) { $0.module(BitwardenModule.self)?.lock() }
    ]

    static func makeModule(_ context: TinykastContext) -> (any TinykastModule)? {
        BitwardenModule(context: context, system: .live())
    }

    private static let keywords = ["bitwarden", "password", "vault", "login", "bw"]
}
