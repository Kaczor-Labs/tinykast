import SwiftUI

/// Sends files to the user's other Tailscale devices with Taildrop, through their own `tailscale` CLI.
enum TailnetAddon: TinykastAddon {
    static let title = String(localized: "Tailnet", table: "Tinykast")
    /// A device's stable id, written by the Settings process and read by the app at each send.
    static let defaultDeviceKey = "tailnet.defaultDevice"

    static let switches = [
        TinykastSwitch(
            id: TailnetModule.sendSwitchID,
            title: String(localized: "Send files to your devices", table: "Tinykast"),
            subtitle: String(
                // swiftlint:disable:next line_length
                localized: "Send Finder's selection, copied files or picked files to another of your Tailscale devices with Taildrop.",
                table: "Tinykast"))
    ]

    static let commands = [
        send("tailnet-send-selection", String(localized: "Send Selected Files to Device", table: "Tinykast"),
             "paperplane", .selection),
        send("tailnet-send-clipboard", String(localized: "Send Copied Files to Device", table: "Tinykast"),
             "doc.on.clipboard", .clipboard),
        send("tailnet-send-file", String(localized: "Send File to Device…", table: "Tinykast"), "folder", .file),
        TinykastCommand(
            slug: TailnetModule.cancelSlug, name: String(localized: "Cancel Tailnet Transfer", table: "Tinykast"),
            symbol: "xmark.circle", switchID: TailnetModule.sendSwitchID, keywords: keywords
        ) { $0.module(TailnetModule.self)?.cancel() },
    ]

    static let settings = [
        TinykastSettingsRow(switchID: TailnetModule.sendSwitchID) { context in
            AnyView(TailnetSettingsView(system: .live(), values: context.values))
        }
    ]

    static func makeModule(_ context: TinykastContext) -> (any TinykastModule)? {
        TailnetModule(context: context, system: .live())
    }

    private static let keywords = ["tailscale", "taildrop", "tailnet", "send", "share", "device"]

    private static func send(
        _ slug: String, _ name: String, _ symbol: String, _ source: TailnetModule.Source
    ) -> TinykastCommand {
        TinykastCommand(slug: slug, name: name, symbol: symbol, switchID: TailnetModule.sendSwitchID, keywords: keywords) {
            $0.module(TailnetModule.self)?.send(source)
        }
    }
}
