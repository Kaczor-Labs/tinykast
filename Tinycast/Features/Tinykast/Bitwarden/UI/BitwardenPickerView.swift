import SwiftUI

/// Unlock, then live search over the in-memory index; a password is never drawn.
struct BitwardenPickerView: View {
    let module: BitwardenModule

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if module.showsSetup || module.state.phase == .unconfigured(.notLoggedIn) {
                BitwardenLoginHint(appData: module.appData)
            }
            switch module.state.phase {
            case .starting, .loading:
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            case .unconfigured(let code):
                if code == .notLoggedIn {
                    BitwardenUnlockForm(module: module)
                } else {
                    BitwardenErrorText(code: code)
                        .padding(Theme.Spacing.lg)
                }
            case .locked, .unlocking:
                BitwardenUnlockForm(module: module)
            case .unlocked:
                BitwardenSearch(module: module)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(BitwardenWindowGuard { [weak module] in module?.pickerClosed() })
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
            List(module.results, selection: $module.selection) { item in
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
            if let item = module.results.first(where: { $0.id == module.selection }) {
                Divider()
                BitwardenItemActions(module: module, item: item)
            }
        }
    }
}

/// The selected item's copies and its live code; a `reprompt` item asks for the password first.
private struct BitwardenItemActions: View {
    let module: BitwardenModule
    let item: BitwardenItemSummary

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.md) {
            if let request = module.reprompt, request.itemID == item.id {
                BitwardenRepromptForm(module: module)
            } else {
                HStack(spacing: Theme.Spacing.md) {
                    Button { module.copy(.username, itemID: item.id) } label: {
                        Text("Copy Username", tableName: "Tinykast")
                    }
                    .disabled(item.username == nil)
                    Button { module.copy(.password, itemID: item.id) } label: {
                        Text("Copy Password", tableName: "Tinykast")
                    }
                    .keyboardShortcut(.defaultAction)
                    if item.hasTotp {
                        Button { module.copy(.totp, itemID: item.id) } label: {
                            Text("Copy Code", tableName: "Tinykast")
                        }
                        if module.codeItemID != item.id {
                            Button { module.showCode(itemID: item.id) } label: {
                                Text("Show Code", tableName: "Tinykast")
                            }
                        }
                    }
                }
                if module.codeItemID == item.id {
                    TimelineView(.periodic(from: .now, by: 1)) { timeline in
                        if let reading = module.codeReading(at: timeline.date) {
                            HStack(spacing: Theme.Spacing.md) {
                                Text(verbatim: reading.code)
                                    .font(.system(.title2, design: .monospaced))
                                    .textSelection(.disabled)
                                Text("Changes in \(reading.remaining) s", tableName: "Tinykast")
                                    .foregroundStyle(Theme.Colors.textSecondary)
                            }
                        }
                    }
                }
            }
        }
        .padding(Theme.Spacing.lg)
    }
}

private struct BitwardenRepromptForm: View {
    let module: BitwardenModule
    @State private var password = ""

    var body: some View {
        Text("This item asks for the master password again.", tableName: "Tinykast")
            .foregroundStyle(Theme.Colors.textSecondary)
        SecureField(text: $password) {
            Text("Master password", tableName: "Tinykast")
        }
        .textFieldStyle(.roundedBorder)
        .onSubmit(submit)
        .disabled(module.verifying)
        HStack {
            if let error = module.repromptError { BitwardenErrorText(code: error) }
            Spacer()
            Button { module.cancelReprompt() } label: {
                Text("Cancel", tableName: "Tinykast")
            }
            .keyboardShortcut(.cancelAction)
            Button(action: submit) {
                Text("Confirm", tableName: "Tinykast")
            }
            .keyboardShortcut(.defaultAction)
            .disabled(module.verifying || password.isEmpty)
        }
    }

    private func submit() {
        let entered = password
        password = ""
        module.confirmReprompt(password: entered)
    }
}

private struct BitwardenLoginHint: View {
    let appData: URL?

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.md) {
            Text("Log in once in Terminal with this command, then unlock here:", tableName: "Tinykast")
                .foregroundStyle(Theme.Colors.textSecondary)
            Text(verbatim: appData.map { BitwardenCommand.loginLine(appData: $0.path(percentEncoded: false)) }
                ?? BitwardenSettingsRows.loginLine())
                .font(.system(.body, design: .monospaced))
                .textSelection(.enabled)
        }
        .padding(Theme.Spacing.lg)
    }
}

struct BitwardenErrorText: View {
    let code: BitwardenErrorCode

    var body: some View {
        Text(verbatim: code.message)
            .foregroundStyle(Theme.Colors.textSecondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}

extension BitwardenErrorCode {
    var message: String {
        switch self {
        case .binaryMissing: String(localized: "Install the Bitwarden CLI first: brew install bitwarden-cli", table: "Tinykast")
        case .binaryUnsafe:
            String(
                localized: "The bw program or a folder above it can be changed by other users, so it is not run.",
                table: "Tinykast")
        case .dataDirectoryUnsafe:
            String(localized: "The add-on's Bitwarden folder is not private to you, so it is not used.", table: "Tinykast")
        case .alreadyRunning: String(localized: "Another copy of the app is using this Bitwarden folder.", table: "Tinykast")
        case .notLoggedIn: String(localized: "Log in once in Terminal with this command, then unlock here:", table: "Tinykast")
        case .invalidPassword: String(localized: "Enter the master password on one line.", table: "Tinykast")
        case .wrongPassword: String(localized: "Wrong master password.", table: "Tinykast")
        case .timedOut: String(localized: "Bitwarden stopped responding.", table: "Tinykast")
        case .cliFailed: String(localized: "Bitwarden failed. Try again.", table: "Tinykast")
        case .decodeFailed: String(localized: "Bitwarden's answer could not be read.", table: "Tinykast")
        }
    }
}
