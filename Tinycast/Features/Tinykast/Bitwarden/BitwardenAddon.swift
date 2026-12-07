import SwiftUI

/// Search a Bitwarden vault through `bw` and copy a login's username, password or code.
enum BitwardenAddon: TinykastAddon {
    static let switchID = "bitwarden.enabled"
    static let pickerSlug = "bitwarden-search"
    static let lockSlug = "bitwarden-lock"
    static let setupSlug = "bitwarden-setup"
    static let section = TinykastSection.bitwarden
    nonisolated static let searchKeywords = ["bitwarden", "vault", "totp", "one-time code"]

    static let switches = [
        TinykastSwitch(
            id: BitwardenAddon.switchID,
            title: String(localized: "Bitwarden vault", table: "Tinykast"),
            subtitle: String(
                localized: "Copy logins and codes from your Bitwarden vault. It locks when idle, on sleep and on screen lock.",
                table: "Tinykast"))
    ]

    static let commands = [
        TinykastCommand(
            slug: BitwardenAddon.pickerSlug, name: String(localized: "Search Bitwarden", table: "Tinykast"),
            symbol: "key", switchID: BitwardenAddon.switchID, keywords: keywords
        ) { $0.module(BitwardenModule.self)?.openPicker() },
        TinykastCommand(
            slug: BitwardenAddon.lockSlug, name: String(localized: "Lock Bitwarden", table: "Tinykast"),
            symbol: "lock", switchID: BitwardenAddon.switchID, keywords: keywords
        ) { $0.module(BitwardenModule.self)?.lock() },
        TinykastCommand(
            slug: BitwardenAddon.setupSlug, name: String(localized: "Set Up Bitwarden", table: "Tinykast"),
            symbol: "terminal", switchID: BitwardenAddon.switchID, keywords: keywords + ["setup", "bw login"]
        ) { $0.module(BitwardenModule.self)?.openSetup() }
    ]

    static let settings = [
        TinykastSettingsRow(switchID: BitwardenAddon.switchID) { AnyView(BitwardenSettingsRows(context: $0)) }
    ]

    static func makeModule(_ context: TinykastContext) -> (any TinykastModule)? {
        BitwardenModule(context: context, system: .live())
    }

    private static let keywords = ["bitwarden", "password", "vault", "login", "bw", "totp"]
}
