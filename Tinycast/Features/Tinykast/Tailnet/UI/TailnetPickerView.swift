import SwiftUI

/// The picker's list: one row per device, the selected one lit and kept in view.
struct TailnetPickerView: View {
    let session: TailnetPickerSession

    var body: some View {
        let rows = session.state.visible
        let selected = session.state.selected?.id
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider()
            if rows.isEmpty {
                ContentUnavailableView {
                    Label {
                        Text("No device matches", tableName: "Tinykast")
                    } icon: {
                        Image(systemName: "network")
                    }
                }
                .frame(maxHeight: .infinity)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: Theme.Spacing.xs) {
                            ForEach(Array(rows.enumerated()), id: \.element.id) { index, peer in
                                TailnetPickerRow(
                                    peer: peer, shortcut: session.state.shortcut(at: index), isSelected: peer.id == selected
                                )
                                .id(peer.id)
                                .onTapGesture { session.click(peer.id) }
                            }
                        }
                        .padding(Theme.Spacing.md)
                    }
                    .onChange(of: selected) { _, id in
                        if let id { proxy.scrollTo(id) }
                    }
                }
            }
            Divider()
            Text("↑↓ to move, Return to send, Esc to cancel. Type to filter.", tableName: "Tinykast")
                .font(Theme.Typography.keyCap)
                .foregroundStyle(Theme.Colors.textSecondary)
                .padding(Theme.Spacing.lg)
        }
        .background(TailnetPickerKeys(session: session))
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
            Text("Files to send: \(session.fileCount)", tableName: "Tinykast")
                .font(Theme.Typography.sectionHeader)
            if !session.state.query.isEmpty {
                Text(verbatim: session.state.query)
                    .font(Theme.Typography.rowTrailing)
                    .foregroundStyle(Theme.Colors.textSecondary)
                    .accessibilityLabel(Text("Filter", tableName: "Tinykast"))
                    .accessibilityValue(session.state.query)
            }
        }
        .padding(Theme.Spacing.lg)
    }
}

private struct TailnetPickerRow: View {
    let peer: TailnetPeer
    let shortcut: Int?
    let isSelected: Bool

    var body: some View {
        HStack(spacing: Theme.Spacing.lg) {
            Image(systemName: peer.symbol)
                .frame(width: Theme.Size.resultRowIcon, height: Theme.Size.resultRowIcon)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 0) {
                Text(verbatim: peer.name)
                    .font(Theme.Typography.rowTitle)
                    .lineLimit(1)
                Text(detail)
                    .font(Theme.Typography.keyCap)
                    .foregroundStyle(Theme.Colors.textSecondary)
                    .lineLimit(1)
            }
            Spacer()
            if let shortcut {
                Text(verbatim: "\(shortcut)")
                    .font(Theme.Typography.keyCap.monospacedDigit())
                    .foregroundStyle(Theme.Colors.textTertiary)
                    .accessibilityHidden(true)
            }
        }
        .padding(.horizontal, Theme.Spacing.md)
        .padding(.vertical, Theme.Spacing.sm)
        .background(
            RoundedRectangle(cornerRadius: Theme.Radius.row, style: .continuous)
                .fill(isSelected ? Theme.Colors.selection : Color.clear))
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }

    private var detail: String {
        peer.isRelayed ? peer.os + " · " + String(localized: "relayed", table: "Tinykast") : peer.os
    }
}

/// Puts the key view behind the list, where it is first responder without drawing anything.
private struct TailnetPickerKeys: NSViewRepresentable {
    let session: TailnetPickerSession

    func makeNSView(context: Context) -> TailnetPickerKeyView { TailnetPickerKeyView(session: session) }

    func updateNSView(_ view: TailnetPickerKeyView, context: Context) {}
}
