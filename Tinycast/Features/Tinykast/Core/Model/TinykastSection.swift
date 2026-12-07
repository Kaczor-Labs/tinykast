import Foundation

/// The Settings section an add-on's switches sit in; add-ons of one section share it.
enum TinykastSection: Sendable, Hashable {
    case keyboard, sound, spotify, trackpad, windows, finder, clipboard, commands, downloads, capture, editor
    case tailnet, bitwarden

    var title: String {
        switch self {
        case .keyboard: String(localized: "Keyboard", table: "Tinykast")
        case .sound: String(localized: "Sound", table: "Tinykast")
        case .spotify: "Spotify"
        case .trackpad: String(localized: "Trackpad", table: "Tinykast")
        case .windows: String(localized: "Windows", table: "Tinykast")
        case .finder: String(localized: "Finder", table: "Tinykast")
        case .clipboard: String(localized: "Clipboard", table: "Tinykast")
        case .commands: String(localized: "Commands", table: "Tinykast")
        case .downloads: String(localized: "Downloads", table: "Tinykast")
        case .capture: String(localized: "Capture", table: "Tinykast")
        case .editor: String(localized: "Editor", table: "Tinykast")
        case .tailnet: String(localized: "Tailnet", table: "Tinykast")
        case .bitwarden: String(localized: "Bitwarden", table: "Tinykast")
        }
    }
}
