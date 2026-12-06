import Foundation

/// What the Downloads pill says for both queues and the torrents together; pure, so a suite drives it.
nonisolated struct DownloadsPillModel: Sendable {
    enum Queue: String, CaseIterable, Sendable { case downloads, distill }

    /// What the pill's cancel button ends.
    enum Target: Equatable, Sendable {
        case job(Queue, String)
        case torrents
        case everything
    }

    struct Progress: Equatable, Sendable {
        var text: String
        /// Whole percent, so a tick that moves less than one changes nothing on screen.
        var percent: Int?
        var bonded = false
        var target: Target
    }

    enum Tone: Equatable, Sendable { case success, neutral }

    struct Result: Equatable, Sendable {
        var text: String
        var tone: Tone
        /// What Reveal in Finder selects; empty leaves the button out.
        var files: [String] = []
    }

    struct Update: Equatable, Sendable {
        var progress: Progress?
        /// Set once, when the last active job ends.
        var result: Result?
        /// The jobs that failed since the last update, said at once and apart from the progress.
        var failure: String?
        /// A queue went away mid-run, as when its switch goes off.
        var stopped = false
    }

    private var policies: [Queue: DownloadsSummaryPolicy] = [:]
    private var showing: Set<Queue> = []
    private var torrents = TorrentSummaryPolicy()
    private var saved: [String] = []
    private var files: [String] = []
    private var failed = 0
    private var cancelled = 0

    /// A nil queue is one that is not loaded: its switch is off, or it is still starting.
    mutating func update(
        downloads: [DownloadJob]?, distill: [DownloadJob]?, torrents jobs: [TorrentJob],
        bonded: (downloads: Bool, torrents: Bool) = (false, false)
    ) -> Update {
        var update = Update()
        var lines: [(progress: Progress, count: Int)] = []
        var failures: [String] = []
        for (queue, jobs) in [(Queue.downloads, downloads), (.distill, distill)] {
            guard let jobs else {
                if policies.removeValue(forKey: queue) != nil, showing.remove(queue) != nil { update.stopped = true }
                continue
            }
            if policies[queue] == nil { policies[queue] = DownloadsSummaryPolicy(loaded: jobs) }
            guard let step = policies[queue]?.update(jobs) else { continue }
            failures += step.failures.map(DownloadsSummaryPolicy.message)
            cancelled += step.cancelled.count
            for job in step.saved {
                saved.append(job.output.map { URL(filePath: $0).lastPathComponent } ?? job.title)
                if let output = job.output { files.append(output) }
            }
            guard let shown = step.shown, let current = Self.current(jobs) else {
                showing.remove(queue)
                continue
            }
            showing.insert(queue)
            let title = shown.title ?? String(localized: "Downloading", table: "Tinykast")
            let text = shown.total > 1
                ? String(localized: "\(shown.done + 1) of \(shown.total): \(title)", table: "Tinykast") : title
            lines.append((
                Progress(
                    text: text, percent: shown.progress.map(Self.percent),
                    bonded: queue == .downloads && bonded.downloads, target: .job(queue, current)),
                shown.total - shown.done))
        }
        let step = torrents.update(jobs)
        failures += step.failed.map(TorrentSummaryPolicy.failure)
        cancelled += step.cancelled.count
        for job in step.finished {
            saved.append(job.name)
            files += job.files.map(\.path)
        }
        // A torrent that only shares is finished for the user: it stays in the list, off the pill.
        let fetching = jobs.filter { $0.state.isActive && $0.state != .sharing }
        if let progress = step.progress, !fetching.isEmpty {
            lines.append((
                Progress(
                    text: progress.text, percent: progress.fraction.map(Self.percent), bonded: bonded.torrents,
                    target: .torrents),
                fetching.count))
        }
        failed += failures.count
        if failures.count == 1 {
            update.failure = failures[0]
        } else if !failures.isEmpty {
            update.failure = String(localized: "\(failures.count) downloads failed", table: "Tinykast")
        }
        switch lines.count {
        case 0:
            update.result = result()
            (saved, files, failed, cancelled) = ([], [], 0, 0)
        case 1:
            update.progress = lines[0].progress
        default:
            let percents = lines.compactMap(\.progress.percent)
            update.progress = Progress(
                text: String(localized: "\(lines.reduce(0) { $0 + $1.count }) downloads", table: "Tinykast"),
                percent: percents.count == lines.count ? percents.reduce(0, +) / percents.count : nil,
                bonded: lines.contains { $0.progress.bonded }, target: .everything)
        }
        return update
    }

    /// One line for everything that ended since the pill last went quiet; a failure was already said.
    private func result() -> Result? {
        guard !saved.isEmpty else {
            return cancelled > 0 && failed == 0
                ? Result(text: String(localized: "Cancelled", table: "Tinykast"), tone: .neutral) : nil
        }
        var text = saved.count == 1
            ? String(localized: "Saved \(Self.short(saved[0]))", table: "Tinykast")
            : String(localized: "Saved \(saved.count) items", table: "Tinykast")
        if failed > 0 { text = String(localized: "\(text) · \(failed) failed", table: "Tinykast") }
        return Result(text: text, tone: .success, files: files)
    }

    /// The job the pill's cancel ends: the oldest running one, else the next to start.
    private static func current(_ jobs: [DownloadJob]) -> String? {
        (jobs.filter { $0.state == .running }.min { $0.created < $1.created }
            ?? jobs.first { $0.state == .waiting })?.id
    }

    private static func percent(_ fraction: Double) -> Int { Int((min(1, max(0, fraction)) * 100).rounded(.down)) }

    private static func short(_ name: String) -> String { name.count > 40 ? String(name.prefix(39)) + "…" : name }
}
