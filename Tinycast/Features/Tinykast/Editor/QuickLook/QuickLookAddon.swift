import Foundation

/// The Finder preview of Markdown and text files, drawn by the bundled Quick Look extension.
enum QuickLookAddon: TinykastAddon {
    static let switchID = "editor.quicklook"
    static let section = TinykastSection.editor
    nonisolated static let searchKeywords = ["quick look", "finder preview"]

    static let switches = [
        TinykastSwitch(
            id: switchID,
            title: String(localized: "Preview in Finder", table: "Tinykast"),
            subtitle: String(
                localized: "Pressing Space on a Markdown (.md) file in Finder shows it the way the editor does.",
                table: "Tinykast"))
    ]

    static func makeModule(_ context: TinykastContext) -> (any TinykastModule)? {
        QuickLookModule(context: context)
    }

    /// macOS turns a new extension on by itself, so a switch that is off has to say so once.
    static func hostStarted(_ context: TinykastContext) {
        guard !context.isEnabled(switchID) else { return }
        election(context).apply(isOn: false)
    }

    @MainActor
    static func election(_ context: TinykastContext) -> QuickLookElection {
        QuickLookElection(
            extensionID: QuickLookElection.extensionID(bundleID: TinykastIdentity.bundleID),
            values: context.values, runTool: context.runTool)
    }
}
