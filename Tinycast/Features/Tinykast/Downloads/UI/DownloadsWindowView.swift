import SwiftUI

/// The Downloads window: every job of both queues and every torrent, each with its own actions.
struct DownloadsWindowView: View {
    static let initialSize = CGSize(width: 560, height: 420)

    let module: DownloadsModule
    @State private var section: DownloadsList.Section?

    var body: some View {
        let all = module.rows
        let rows = all.filter { section == nil || $0.section == section }
        VStack(spacing: 0) {
            Picker(selection: $section) {
                Text("All", tableName: "Tinykast").tag(DownloadsList.Section?.none)
                ForEach(DownloadsList.Section.allCases) { Text($0.title).tag(Optional($0)) }
            } label: {
                Text("Show", tableName: "Tinykast")
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding(Theme.Spacing.lg)
            if rows.isEmpty {
                ContentUnavailableView {
                    Label {
                        Text("Nothing here yet", tableName: "Tinykast")
                    } icon: {
                        Image(systemName: "arrow.down.circle")
                    }
                }
                .frame(maxHeight: .infinity)
            } else {
                List(rows) { row in
                    DownloadsRowView(row: row) { module.perform($0, on: row) }
                }
                .listStyle(.inset)
            }
            Divider()
            HStack(spacing: Theme.Spacing.md) {
                Text(DownloadsList.countLine(rows)).foregroundStyle(.secondary)
                Spacer()
                if module.hasHeldDistillLinks, section == nil || section == .distill {
                    Button {
                        module.perform(.runDistill)
                    } label: {
                        Text("Run Distill", tableName: "Tinykast")
                    }
                }
                Button {
                    for row in rows where row.actions.contains(.cancel) { module.perform(.cancel, on: row) }
                } label: {
                    Text("Cancel All", tableName: "Tinykast")
                }
                .disabled(!rows.contains { $0.actions.contains(.cancel) })
                Button {
                    module.clear(rows)
                } label: {
                    Text("Clear Finished", tableName: "Tinykast")
                }
                .disabled(!rows.contains { $0.isFinished && $0.actions.contains(.remove) })
            }
            .padding(Theme.Spacing.lg)
        }
        .frame(minWidth: Self.initialSize.width, minHeight: Self.initialSize.height / 2)
    }
}

private struct DownloadsRowView: View {
    let row: DownloadsList.Row
    let perform: (DownloadsList.Action) -> Void

    var body: some View {
        HStack(spacing: Theme.Spacing.md) {
            VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
                Text(row.title).lineLimit(1).truncationMode(.middle)
                Text(row.note)
                    .font(.callout)
                    .foregroundStyle(row.isFailed ? AnyShapeStyle(DialogTone.danger.tint) : AnyShapeStyle(.secondary))
                    .lineLimit(2)
                if let fraction = row.fraction { ProgressView(value: fraction) }
            }
            Spacer(minLength: Theme.Spacing.md)
            ForEach(row.actions.filter { $0 != .copyLink }, id: \.self) { action in
                Button {
                    perform(action)
                } label: {
                    Image(systemName: action.symbol)
                }
                .buttonStyle(.borderless)
                .help(action.title)
                .accessibilityLabel(action.title)
            }
        }
        .contextMenu {
            ForEach(row.actions, id: \.self) { action in
                Button(action.title) { perform(action) }
            }
        }
    }
}

extension DownloadsList.Section {
    var title: String {
        switch self {
        case .downloads: String(localized: "Downloads", table: "Tinykast")
        case .distill: String(localized: "Distill", table: "Tinykast")
        case .torrents: String(localized: "Torrents", table: "Tinykast")
        }
    }
}

extension DownloadsList.Action {
    var title: String {
        switch self {
        case .cancel: String(localized: "Cancel", table: "Tinykast")
        case .retry: String(localized: "Try Again", table: "Tinykast")
        case .reveal: String(localized: "Reveal in Finder", table: "Tinykast")
        case .copyLink: String(localized: "Copy Link", table: "Tinykast")
        case .remove: String(localized: "Remove", table: "Tinykast")
        }
    }

    var symbol: String {
        switch self {
        case .cancel: "xmark.circle"
        case .retry: "arrow.clockwise"
        case .reveal: "folder"
        case .copyLink: "link"
        case .remove: "trash"
        }
    }
}
