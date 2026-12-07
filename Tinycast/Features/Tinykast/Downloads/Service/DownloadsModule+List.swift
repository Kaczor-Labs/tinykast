import Foundation

extension DownloadsModule {
    /// Read by the Downloads window, which redraws as any job changes.
    var rows: [DownloadsList.Row] {
        DownloadsList.rows(
            downloads: downloads.queue?.jobs ?? [],
            distill: context.isEnabled(DownloadsAddon.distillSwitchID) ? distill.queue?.jobs ?? [] : [],
            torrents: torrents.jobs)
    }

    var hasHeldDistillLinks: Bool { distill.queue?.jobs.contains { $0.state == .held } ?? false }

    func perform(_ action: DownloadsList.Action, on row: DownloadsList.Row) {
        guard running, row.actions.contains(action) else { return }
        switch action {
        case .reveal: return environment.reveal(row.files.map { URL(filePath: $0) })
        case .copyLink: return environment.copy(row.link ?? "")
        case .cancel, .retry, .remove: break
        }
        switch row.section {
        case .downloads:
            guard let queue = downloads.queue else { return }
            switch action {
            case .cancel: queue.cancel(row.key)
            case .retry: queue.retry([row.key])
            default: queue.remove([row.key])
            }
        case .distill:
            switch action {
            case .cancel: distill.queue?.cancel(row.key)
            case .retry: perform(DistillAction.retry(row.key))
            default: perform(DistillAction.remove(row.key))
            }
        case .torrents:
            guard let id = UUID(uuidString: row.key) else { return }
            switch action {
            case .cancel: torrents.cancel(id)
            case .retry: retryTorrent(id)
            default: torrents.dismiss(id)
            }
        }
    }

    /// Removes finished rows from the list after one question; a saved file stays where it is.
    func clear(_ rows: [DownloadsList.Row]) {
        let finished = rows.filter { $0.isFinished && $0.actions.contains(.remove) }
        guard !finished.isEmpty else { return }
        Task { [weak self, feedback = context.feedback] in
            let agreed = finished.count == 1 ? true : await feedback.confirm(
                String(localized: "Remove \(finished.count) items from the list?", table: "Tinykast"),
                String(localized: "Saved files stay where they are.", table: "Tinykast"),
                String(localized: "Remove", table: "Tinykast"))
            guard agreed, let self, running else { return }
            remove(finished)
        }
    }

    /// One file write per queue, whatever the number of rows.
    private func remove(_ rows: [DownloadsList.Row]) {
        let keys = { (section: DownloadsList.Section) in rows.filter { $0.section == section }.map(\.key) }
        if case let ids = keys(.downloads), !ids.isEmpty { downloads.queue?.remove(ids) }
        if case let ids = keys(.distill), !ids.isEmpty { distill.queue?.remove(ids) }
        for id in keys(.torrents).compactMap(UUID.init(uuidString:)) { torrents.dismiss(id) }
    }
}
