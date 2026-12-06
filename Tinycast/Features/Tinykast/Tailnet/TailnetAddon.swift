import SwiftUI

/// Taildrop both ways with the user's other Tailscale devices, through their own `tailscale` CLI.
enum TailnetAddon: TinykastAddon {
    static let title = String(localized: "Tailnet", table: "Tinykast")
    /// A device's stable id, written by the Settings process and read by the app at each send.
    static let defaultDeviceKey = "tailnet.defaultDevice"
    /// Written by the main app for the Settings pane: a `TailnetReceiveStatus`, never a file name.
    static let receiveStatusKey = "tailnet.receiveStatus"
    /// Changed by the Settings pane on Try Again, so the main app probes again.
    static let retryTokenKey = "tailnet.retryToken"
    /// A folder's path, or nothing for the user's Downloads folder.
    static let receiveFolderKey = "tailnet.receiveFolder"

    static let switches = [
        TinykastSwitch(
            id: TailnetModule.sendSwitchID,
            title: String(localized: "Send files to your devices", table: "Tinykast"),
            subtitle: String(
                // swiftlint:disable:next line_length
                localized: "Send Finder's selection, copied files or picked files to another of your Tailscale devices with Taildrop.",
                table: "Tinykast")),
        TinykastSwitch(
            id: TailnetModule.receiveSwitchID,
            title: String(localized: "Receive files automatically", table: "Tinykast"),
            subtitle: String(
                localized: "Files your devices send with Taildrop are saved to the folder below without asking each time.",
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
        TinykastCommand(
            slug: TailnetModule.revealSlug, name: String(localized: "Reveal Last Received File", table: "Tinykast"),
            symbol: "tray.and.arrow.down", switchID: TailnetModule.receiveSwitchID,
            keywords: ["tailscale", "taildrop", "tailnet", "receive", "received", "inbox"]
        ) { $0.module(TailnetModule.self)?.revealLastReceived() },
    ]

    static let settings = [
        TinykastSettingsRow(switchID: TailnetModule.sendSwitchID) { context in
            AnyView(TailnetSettingsView(system: .live(), values: context.values))
        },
        TinykastSettingsRow(switchID: TailnetModule.receiveSwitchID) {
            AnyView(TailnetReceiveSettingsView(context: $0, system: .live()))
        }
    ]

    static func makeModule(_ context: TinykastContext) -> (any TinykastModule)? {
        TailnetModule(context: context, system: .live(), receive: .live())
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
