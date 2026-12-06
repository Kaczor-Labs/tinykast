import Foundation
import Observation

nonisolated enum DownloadsPillContent: Equatable, Sendable {
    case progress(DownloadsPillModel.Progress)
    case result(DownloadsPillModel.Result)
}

/// The Downloads pill as the module sees it; a suite records what would be shown.
@MainActor
protocol DownloadsPillPresenting: AnyObject {
    func show(_ content: DownloadsPillContent)
    func dismiss()
}

/// Mirrors both queues and the torrents onto the Downloads pill while the module runs.
@MainActor
final class DownloadsHUD {
    private let downloads: DownloadsQueueController
    private let distill: DownloadsQueueController
    private let torrents: TorrentManager
    private let bonding: BondingState
    private let pill: (any DownloadsPillPresenting)?
    private let message: @MainActor (String, DialogTone) -> Void
    private var model = DownloadsPillModel()
    private var shown: DownloadsPillModel.Progress?
    private var running = false

    init(
        downloads: DownloadsQueueController, distill: DownloadsQueueController, torrents: TorrentManager,
        bonding: BondingState, pill: (any DownloadsPillPresenting)?,
        message: @escaping @MainActor (String, DialogTone) -> Void
    ) {
        self.downloads = downloads
        self.distill = distill
        self.torrents = torrents
        self.bonding = bonding
        self.pill = pill
        self.message = message
    }

    func start() {
        guard !running else { return }
        running = true
        refresh()
    }

    /// Silent: the module is going away, so nothing it ends here is reported.
    func stop() {
        guard running else { return }
        running = false
        model = DownloadsPillModel()
        shown = nil
        pill?.dismiss()
    }

    /// Runs once per change of any job; the pill is touched only when its text or whole percent moved.
    private func refresh() {
        guard running else { return }
        let update = withObservationTracking {
            let jobs = downloads.queue?.jobs
            return model.update(
                downloads: jobs, distill: distill.queue?.jobs, torrents: torrents.jobs,
                bonded: (jobs.map(bonding.downloadsBonded) ?? false, bonding.torrentsBonded))
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in self?.refresh() }
        }
        if let failure = update.failure { message(failure, .danger) }
        if update.stopped, update.progress == nil {
            message(String(localized: "Stopped", table: "Tinykast"), .neutral)
        }
        if let result = update.result {
            shown = nil
            pill?.show(.result(result))
        } else if let progress = update.progress {
            guard progress != shown else { return }
            shown = progress
            pill?.show(.progress(progress))
        } else if shown != nil {
            shown = nil
            pill?.dismiss()
        }
    }
}
