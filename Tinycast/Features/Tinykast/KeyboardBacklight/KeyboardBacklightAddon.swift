import Foundation

/// Two commands for the keyboard's light: off and back to where it was, or straight to a percentage.
enum KeyboardBacklightAddon: TinykastAddon {
    static let switchID = "keyboardBacklight"
    static let section = TinykastSection.keyboard
    nonisolated static let searchKeywords = ["keyboard backlight", "key brightness"]

    static let switches = [
        TinykastSwitch(
            id: switchID,
            title: String(localized: "Keyboard backlight", table: "Tinykast"),
            subtitle: String(
                localized: "Two commands turn the keyboard backlight off and back on, or set it to a percentage.",
                table: "Tinykast"))
    ]

    static let commands = [
        TinykastCommand(
            slug: "toggle-keyboard-backlight",
            name: String(localized: "Toggle Keyboard Backlight", table: "Tinykast"),
            symbol: "keyboard", switchID: switchID, keywords: ["keyboard", "backlight", "brightness", "light"]
        ) { $0.module(KeyboardBacklightModule.self)?.toggle() },
        TinykastCommand(
            slug: "set-keyboard-backlight", name: String(localized: "Set Keyboard Backlight", table: "Tinykast"),
            symbol: "light.max", switchID: switchID, keywords: ["keyboard", "backlight", "brightness", "percent"]
        ) { $0.module(KeyboardBacklightModule.self)?.askLevel() },
    ]

    static func makeModule(_ context: TinykastContext) -> (any TinykastModule)? {
        KeyboardBacklightModule(context: context, system: .live)
    }
}
