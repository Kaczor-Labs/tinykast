import SwiftUI

/// The one notice a window shows under its title, with the choices that settle it.
struct EditorBanner: View {
    struct Actions {
        var reload: () -> Void
        var keepMine: () -> Void
        var save: () -> Void
        var saveAs: () -> Void
        var close: () -> Void
    }

    let session: EditorSession
    let actions: Actions

    var body: some View {
        switch session.banner {
        case .deleted:
            row(Text("Deleted on disk.", tableName: "Tinykast"), symbol: "trash") {
                if session.kind.canRecreate { button("Save", actions.save) }
                button("Save As…", actions.saveAs)
                button("Close", actions.close)
            }
        case .changed:
            row(Text("Changed on disk.", tableName: "Tinykast"), symbol: "arrow.triangle.2.circlepath") {
                button("Reload", actions.reload)
                button("Keep Mine", actions.keepMine)
                button("Save As…", actions.saveAs)
            }
        case .readOnly:
            row(Text("Read-only.", tableName: "Tinykast"), symbol: "lock") {
                button("Save As…", actions.saveAs)
            }
        case .largeFile:
            row(Text("Large file — Plain", tableName: "Tinykast"), symbol: "doc.plaintext") {
                button("Dismiss") { session.dismissLargeFileNote() }
            }
        case nil:
            EmptyView()
        }
    }

    private func row(_ title: Text, symbol: String, @ViewBuilder buttons: () -> some View) -> some View {
        HStack(spacing: Theme.Spacing.md) {
            Image(systemName: symbol).foregroundStyle(Theme.Colors.textSecondary)
            title
            Spacer(minLength: Theme.Spacing.md)
            buttons()
        }
        .controlSize(.small)
        .padding(.horizontal, Theme.Spacing.lg)
        .padding(.vertical, Theme.Spacing.sm)
        .frame(maxWidth: .infinity)
        .background(Theme.Colors.controlSurface)
    }

    private func button(_ title: LocalizedStringKey, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { Text(title, tableName: "Tinykast") }
    }
}
