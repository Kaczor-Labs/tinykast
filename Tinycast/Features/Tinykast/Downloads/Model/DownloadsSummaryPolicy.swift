import Foundation

/// What the Downloads pill says for one queue; pure, so a suite drives it with job lists.
struct DownloadsSummaryPolicy: Equatable, Sendable {
    struct Shown: Equatable, Sendable {
        let title: String?
        let done: Int
        let total: Int
        let progress: Double?
    }

    private var batch: Set<String> = []
    private var failed: Set<String>

    /// Failures already in the queue when it loads were reported by an earlier run.
    init(loaded jobs: [DownloadJob]) {
        failed = Set(jobs.filter(Self.hasFailure).map(\.id))
    }

    mutating func update(
        _ jobs: [DownloadJob]
    ) -> (shown: Shown?, failures: [DownloadJob], saved: [DownloadJob], cancelled: [DownloadJob]) {
        let failures = jobs.filter { Self.hasFailure($0) && !failed.contains($0.id) }
        failed = Set(jobs.filter(Self.hasFailure).map(\.id))
        let pending = jobs.filter(\.state.isDue).map(\.id)
        guard !pending.isEmpty else {
            let saved = jobs.filter { batch.contains($0.id) && $0.state == .done }
            let cancelled = jobs.filter { batch.contains($0.id) && $0.state == .cancelled }
            batch = []
            return (nil, failures, saved, cancelled)
        }
        batch.formUnion(pending)
        let inBatch = jobs.filter { batch.contains($0.id) }
        let current = DownloadsActivity(jobs: jobs)
        return (Shown(title: current.currentTitle, done: inBatch.count { $0.state.isFinished },
                      total: inBatch.count, progress: current.fraction), failures, [], [])
    }

    private static func hasFailure(_ job: DownloadJob) -> Bool {
        job.state == .failed || (job.state == .held && job.detail != nil)
    }

    /// Called with at least one job: "Saved page.html" for one, "Saved 3 items" for a batch; the title when a job left no file.
    static func savedMessage(for jobs: [DownloadJob]) -> String {
        guard jobs.count == 1, let job = jobs.first else {
            return String(localized: "Saved \(jobs.count) items", table: "Tinykast")
        }
        let name = job.output.map { URL(filePath: $0).lastPathComponent } ?? job.title
        return String(localized: "Saved \(name.count > 40 ? String(name.prefix(39)) + "…" : name)",
                      table: "Tinykast")
    }

    static func message(for job: DownloadJob) -> String {
        let title = job.title.count > 40 ? String(job.title.prefix(39)) + "…" : job.title
        guard let detail = job.detail, !detail.isEmpty else { return title }
        return "\(title): \(detail)"
    }
}
