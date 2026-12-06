import SwiftUI

/// Under the Receive switch, in Settings' own process: a mirrored status, and a token to retry.
struct TailnetReceiveSettingsView: View {
    let context: TinykastContext
    let system: TailnetReceiveSystem
    @State private var folder: String?
    @State private var status: TailnetReceiveStatus?
    @State private var foundOtherReader = false
    @State private var observer: UUID?

    init(context: TinykastContext, system: TailnetReceiveSystem) {
        self.context = context
        self.system = system
        _folder = State(initialValue: context.values.string(TailnetAddon.receiveFolderKey))
    }

    var body: some View {
        SettingsRow(
            title: String(localized: "Receive folder", table: "Tinykast"),
            subtitle: folder ?? String(localized: "Your Downloads folder.", table: "Tinykast"), subtitleLineLimit: 2
        ) {
            if folder != nil {
                Button(String(localized: "Reset", table: "Tinykast")) { setFolder(nil) }
            }
            Button(String(localized: "Choose…", table: "Tinykast"), action: chooseFolder)
        }
        .onAppear(perform: watch)
        .onDisappear(perform: unwatch)
        // One look when the row appears, ended with it; the receiver's own look arrives in the status.
        .task { foundOtherReader = await system.hasOtherReader() }
        SettingsRow(
            title: String(localized: "Status", table: "Tinykast"),
            subtitle: status?.text ?? String(localized: "Starting…", table: "Tinykast"), subtitleLineLimit: 3
        ) {
            if status?.isStopped == true {
                Button(String(localized: "Try Again", table: "Tinykast")) {
                    context.values.set(UUID().uuidString, for: TailnetAddon.retryTokenKey)
                }
            }
        }
        if status?.otherReader == true || foundOtherReader {
            SettingsRow(
                title: String(localized: "Another program collects Taildrop files", table: "Tinykast"),
                subtitle: String(
                    // swiftlint:disable:next line_length
                    localized: "Another program on this Mac also collects Taildrop files. Turn it off, or files may arrive twice or in its folder. It is usually a login item or a LaunchAgent.",
                    table: "Tinykast"),
                subtitleLineLimit: 4
            ) { EmptyView() }
        }
        if let count = status?.unconfirmed, count > 0 {
            SettingsRow(
                title: String(localized: "Unconfirmed files: \(count)", table: "Tinykast"),
                subtitle: String(
                    localized: "A transfer was interrupted and these could not be checked. They are kept until you remove them.",
                    table: "Tinykast"),
                subtitleLineLimit: 3
            ) {
                Button(String(localized: "Reveal", table: "Tinykast")) { system.reveal([system.staging.unconfirmed]) }
            }
        }
        if status?.unmarked == true {
            SettingsRow(
                title: String(localized: "Downloaded mark", table: "Tinykast"),
                subtitle: String(localized: "This folder's volume cannot mark files as downloaded.", table: "Tinykast"),
                subtitleLineLimit: 2
            ) { EmptyView() }
        }
    }

    private func chooseFolder() {
        let start = folder.map { URL(filePath: $0, directoryHint: .isDirectory) } ?? system.downloads
        let message = String(localized: "Choose where received files are saved.", table: "Tinykast")
        if let chosen = FolderPicker.choose(message: message, startingAt: start) {
            setFolder(chosen.path(percentEncoded: false))
        }
    }

    private func setFolder(_ path: String?) {
        folder = path
        context.values.set(path, for: TailnetAddon.receiveFolderKey)
    }

    private func watch() {
        read()
        guard observer == nil else { return }
        observer = context.values.observe { read() }
    }

    private func unwatch() {
        if let observer { context.values.removeObserver(observer) }
        observer = nil
    }

    private func read() {
        status = context.values.string(TailnetAddon.receiveStatusKey).flatMap(TailnetReceiveStatus.init(stored:))
    }
}
