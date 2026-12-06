import SwiftUI

/// Unlock, then live search over the in-memory index; a password is never drawn.
struct BitwardenPickerView: View {
    let module: BitwardenModule

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            switch module.state.phase {
            case .starting, .loading:
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            case .unconfigured(let code):
                BitwardenSetupHint(code: code, appData: module.appData)
                if code == .notLoggedIn { BitwardenUnlockForm(module: module) }
            case .locked, .unlocking:
                BitwardenUnlockForm(module: module)
            case .unlocked:
                BitwardenSearch(module: module)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(BitwardenWindowGuard())
    }
}

private struct BitwardenUnlockForm: View {
    let module: BitwardenModule
    @State private var password = ""

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.md) {
            SecureField(text: $password) {
                Text("Master password", tableName: "Tinykast")
            }
            .textFieldStyle(.roundedBorder)
            .onSubmit(submit)
            .disabled(module.state.phase == .unlocking)
            HStack {
                if let error = module.state.lastError, error != .notLoggedIn {
                    BitwardenErrorText(code: error)
                }
                Spacer()
                Button(action: submit) {
                    Text("Unlock", tableName: "Tinykast")
                }
                .keyboardShortcut(.defaultAction)
                .disabled(module.state.phase == .unlocking || password.isEmpty)
            }
        }
        .padding(Theme.Spacing.lg)
    }

    private func submit() {
        let entered = password
        password = ""
        module.unlock(password: entered)
    }
}

private struct BitwardenSearch: View {
    @Bindable var module: BitwardenModule

    var body: some View {
        HStack(spacing: Theme.Spacing.md) {
            TextField(text: $module.query) {
                Text("Search", tableName: "Tinykast")
            }
            .textFieldStyle(.roundedBorder)
            if module.state.offline {
                Text("Offline copy", tableName: "Tinykast")
                    .font(Theme.Typography.keyCap)
                    .foregroundStyle(Theme.Colors.textSecondary)
            }
            Button { module.sync() } label: {
                Text("Sync", tableName: "Tinykast")
            }
            Button { module.lock() } label: {
                Text("Lock", tableName: "Tinykast")
            }
        }
        .padding(Theme.Spacing.lg)
        Divider()
        if module.results.isEmpty {
            ContentUnavailableView {
                Label {
                    Text("No item matches", tableName: "Tinykast")
                } icon: {
                    Image(systemName: "key")
                }
            }
            .frame(maxHeight: .infinity)
        } else {
            List(module.results) { item in
                VStack(alignment: .leading, spacing: 0) {
                    Text(verbatim: item.name)
                        .font(Theme.Typography.rowTitle)
                        .lineLimit(1)
                    Text(verbatim: [item.username, item.uriHosts.first].compactMap(\.self).joined(separator: " · "))
                        .font(Theme.Typography.rowTrailing)
                        .foregroundStyle(Theme.Colors.textSecondary)
                        .lineLimit(1)
                }
            }
        }
    }
}

private struct BitwardenSetupHint: View {
    let code: BitwardenErrorCode
    let appData: URL?

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.md) {
            BitwardenErrorText(code: code)
            if code == .notLoggedIn, let appData {
                Text(verbatim: "BITWARDENCLI_APPDATA_DIR=\(Self.quoted(appData.path(percentEncoded: false))) bw login")
                    .font(.system(.body, design: .monospaced))
                    .textSelection(.enabled)
            }
        }
        .padding(Theme.Spacing.lg)
    }

    private static func quoted(_ path: String) -> String {
        "'" + path.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}

private struct BitwardenErrorText: View {
    let code: BitwardenErrorCode

    var body: some View {
        message
            .foregroundStyle(Theme.Colors.textSecondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var message: Text {
        switch code {
        case .binaryMissing: Text("Install the Bitwarden CLI first: brew install bitwarden-cli", tableName: "Tinykast")
        case .binaryUnsafe:
            Text("The bw program or a folder above it can be changed by other users, so it is not run.", tableName: "Tinykast")
        case .dataDirectoryUnsafe:
            Text("The add-on's Bitwarden folder is not private to you, so it is not used.", tableName: "Tinykast")
        case .alreadyRunning: Text("Another copy of the app is using this Bitwarden folder.", tableName: "Tinykast")
        case .notLoggedIn: Text("Log in once in Terminal with this command, then unlock here:", tableName: "Tinykast")
        case .invalidPassword: Text("Enter the master password on one line.", tableName: "Tinykast")
        case .wrongPassword: Text("Wrong master password.", tableName: "Tinykast")
        case .timedOut: Text("Bitwarden stopped responding.", tableName: "Tinykast")
        case .cliFailed: Text("Bitwarden failed. Try again.", tableName: "Tinykast")
        case .decodeFailed: Text("Bitwarden's answer could not be read.", tableName: "Tinykast")
        }
    }
}
