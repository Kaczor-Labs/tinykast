import Foundation

/// The rows of the Downloads window: every job of both queues and every torrent, with what each allows.
nonisolated enum DownloadsList {
    enum Section: String, CaseIterable, Identifiable, Sendable {
        case downloads, distill, torrents

        var id: String { rawValue }
    }

    enum Action: String, CaseIterable, Sendable {
        case cancel, retry, reveal, copyLink, remove
    }

    struct Row: Identifiable, Equatable, Sendable {
        let section: Section
        /// The job's own id inside its section.
        let key: String
        var title: String
        var note: String
        var fraction: Double?
        var isActive = false
        var isFailed = false
        var link: String?
        var files: [String] = []
        var actions: [Action] = []

        var id: String { section.rawValue + ":" + key }
        var isFinished: Bool { !isActive }
    }

    static func rows(downloads: [DownloadJob], distill: [DownloadJob], torrents: [TorrentJob]) -> [Row] {
        ordered(downloads).map(row) + distillRows(distill) + torrents.map(row)
    }

    /// "2 active · 1 failed", naming only what there is.
    static func countLine(_ rows: [Row]) -> String {
        let active = rows.count(where: \.isActive)
        let failed = rows.count(where: \.isFailed)
        if failed > 0 { return String(localized: "\(active) active · \(failed) failed", table: "Tinykast") }
        return String(localized: "\(active) active", table: "Tinykast")
    }

    /// Unfinished jobs in queue order, then the finished ones, newest first.
    private static func ordered(_ jobs: [DownloadJob]) -> [DownloadJob] {
        let finished = jobs.enumerated().filter { $0.element.state.isFinished }
            .sorted { lhs, rhs in
                let left = lhs.element.finished ?? lhs.element.created
                let right = rhs.element.finished ?? rhs.element.created
                return left != right ? left > right : lhs.offset < rhs.offset
            }
        return jobs.filter { !$0.state.isFinished } + finished.map(\.element)
    }

    private static func row(_ job: DownloadJob) -> Row {
        Row(
            section: .downloads, key: job.id, title: job.title, note: DistillQueueList.note(job),
            fraction: job.state == .running ? job.progress?.fraction : nil, isActive: !job.state.isFinished,
            isFailed: job.state == .failed, link: job.source, files: files(job), actions: actions(job))
    }

    /// Distill keeps its own list rules: dropped files stay out, and a failure a later save fixed is folded.
    private static func distillRows(_ jobs: [DownloadJob]) -> [Row] {
        let byID = Dictionary(jobs.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return DistillQueueList.rows(jobs).compactMap { listed in
            guard let job = byID[listed.id] else { return nil }
            return Row(
                section: .distill, key: job.id, title: listed.name, note: listed.note,
                fraction: job.state == .running ? job.progress?.fraction : nil, isActive: !job.state.isFinished,
                isFailed: job.state == .failed, link: job.source, files: files(job), actions: actions(job))
        }
    }

    private static func row(_ job: TorrentJob) -> Row {
        var actions: [Action] = job.state.isActive ? [.cancel] : []
        if !job.files.isEmpty { actions.append(.reveal) }
        var link: String?
        switch job.input {
        case .magnet(let magnet): link = magnet
        case .remote(let url): link = url.absoluteString
        case .file: link = nil
        }
        if link != nil { actions.append(.copyLink) }
        if !job.state.isActive { actions += job.state == .finished ? [.remove] : [.retry, .remove] }
        var isFailed = false
        if case .failed = job.state { isFailed = true }
        return Row(
            section: .torrents, key: job.id.uuidString, title: job.name, note: note(job),
            fraction: job.state == .downloading ? job.fraction : nil, isActive: job.state.isActive, isFailed: isFailed,
            link: link, files: job.files.map(\.path), actions: actions)
    }

    private static func files(_ job: DownloadJob) -> [String] {
        job.state == .done ? [job.output].compactMap { $0 } : []
    }

    private static func actions(_ job: DownloadJob) -> [Action] {
        guard job.state.isFinished else { return [.cancel, .copyLink] }
        let first: [Action] = job.state == .done ? (job.output == nil ? [] : [.reveal]) : [.retry]
        return first + [.copyLink, .remove]
    }

    private static func note(_ job: TorrentJob) -> String {
        switch job.state {
        case .findingPeers: String(localized: "Finding peers", table: "Tinykast")
        case .downloading:
            TorrentSummaryPolicy.line(
                title: String(localized: "Downloading", table: "Tinykast"), fraction: job.fraction, speed: job.speed,
                secondsLeft: job.secondsLeft, findingPeers: false)
        case .sharing: String(localized: "Sharing", table: "Tinykast")
        case .finished: String(localized: "Finished", table: "Tinykast")
        case .failed(let reason): String(localized: "Failed: \(reason)", table: "Tinykast")
        case .cancelled: String(localized: "Cancelled", table: "Tinykast")
        }
    }
}
