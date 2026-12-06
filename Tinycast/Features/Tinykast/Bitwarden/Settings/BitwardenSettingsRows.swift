import SwiftUI

/// The Settings process's view of Bitwarden: published status and plain values, never `bw` or a secret.
struct BitwardenSettingsRows: View {
    static let clearChoices = [10, 20, 30, 45, 60, 90, 120]

    let context: TinykastContext
    /// Bumped by every change, the app's own published status included.
    @State private var tick = 0
    @State private var observer: UUID?

    var body: some View {
        let status = status
        LabeledContent {
            Text(verbatim: Self.label(status?.state))
        } label: {
            Text("Status", tableName: "Tinykast")
        }
        .onAppear {
            guard observer == nil else { return }
            observer = context.values.observe { tick += 1 }
        }
        .onDisappear {
            if let observer { context.values.removeObserver(observer) }
            observer = nil
        }
        if let version = status?.bwVersion {
            LabeledContent {
                Text(verbatim: version)
            } label: {
                Text("Bitwarden CLI", tableName: "Tinykast")
            }
        }
        if let error = status?.lastError, error != .notLoggedIn { BitwardenErrorText(code: error) }
        Picker(selection: clearAfter) {
            ForEach(Self.clearChoices, id: \.self) { seconds in
                Text("After \(seconds) s", tableName: "Tinykast").tag(String(seconds))
            }
            Text("Never", tableName: "Tinykast").tag(ClipboardClearPolicy.never)
        } label: {
            Text("Clear copied secrets", tableName: "Tinykast")
        }
        VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
            Text("Log in once in Terminal with this command, then unlock here:", tableName: "Tinykast")
                .foregroundStyle(.secondary)
            Text(verbatim: Self.loginLine())
                .font(.system(.caption, design: .monospaced))
                .textSelection(.enabled)
        }
    }

    /// The same per-channel folder the add-on uses, as a path only: nothing is created or run.
    static func loginLine(applicationSupport: URL = AppPaths.applicationSupport()) -> String {
        BitwardenCommand.loginLine(
            appData: BitwardenDataDirectory.appData(in: applicationSupport).path(percentEncoded: false))
    }

    static func label(_ state: BitwardenStatus.State?) -> String {
        switch state {
        case .unlocked: String(localized: "Unlocked", table: "Tinykast")
        case .locked: String(localized: "Locked", table: "Tinykast")
        case .unconfigured, nil: String(localized: "Not set up", table: "Tinykast")
        }
    }

    private var status: BitwardenStatus? {
        _ = tick
        return BitwardenStatus(reading: context.values.string)
    }

    private var clearAfter: Binding<String> {
        Binding(
            get: {
                _ = tick
                return ClipboardClearPolicy.seconds(stored: context.values.string(ClipboardClearPolicy.settingKey))
                    .map(String.init) ?? ClipboardClearPolicy.never
            },
            set: { context.values.set($0, for: ClipboardClearPolicy.settingKey) })
    }
}
